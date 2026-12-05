--!strict
-- InsectAnimationController.luau
-- Animation procédurale locale des insectes de TOUS les joueurs visibles et des Mamans PNJ (tag
-- "NpcMother", NpcMotherService) (StarterPlayerScripts.controllers).
-- Le serveur construit le conteneur "InsectVisual" (voir la CONVENTION D'ANIMATION en tête de
-- InsectVisualService) ; ici chaque client écrit Weld.C0 = RestC0 * rotation, toujours à partir du
-- repos (jamais d'accumulation). Rien n'est répliqué : c'est purement cosmétique.
--
-- Pattes : CINÉMATIQUE INVERSE (IK) procédurale. Chaque patte cherche son appui par raycast dans
-- le repère du corps (marche aussi au mur/plafond), reste plantée pendant que le corps avance, puis
-- fait un pas en arc (tripodes alternés) ; une IK à 2 os place le genou pour que le pied touche
-- exactement le sol, qu'il soit plus haut (marche, caillou) ou plus bas (creux, bord).
-- Mouvements : marche en tripodes alternés (vitesse), respiration + balancement des antennes,
-- battement d'ailes en l'air (repliées au sol), élytres ouverts en vol, brasses sous l'eau,
-- ondulation des larves, léger bercement de l'oeuf/du cocon, coup de mâchoires/pinces/queue
-- quand un joueur mord (remote AbilityCast pour soi, attribut LastAttackAt de la victime pour les autres).
--
-- Perf : aucun tableau alloué par frame, rien au-delà de FAR_DISTANCE, une frame sur deux au-delà
-- de NEAR_DISTANCE, une seule rotation calculée par membre (toutes ses parts la partagent).
-- Mamans PNJ : Root ancrée déplacée par CFrame (vitesse nulle), on déduit donc la vitesse du
-- déplacement de la Root entre deux mises à jour, lissé ; elles marchent toujours (jamais en vol).

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local InsectBodyPlans = require(ReplicatedStorage.shared.InsectBodyPlans)
local InsectData = require(ReplicatedStorage.shared.InsectData)
local Remotes = require(ReplicatedStorage.shared.Remotes)

local InsectAnimationController = {}

local CONTAINER_NAME = "InsectVisual"
-- Repos des parts NON étiquetées (oeuf/cocon), mémorisé côté client pour ne jamais relire un C0 déjà animé.
local LOCAL_REST_ATTRIBUTE = "AnimRestC0"
local NEAR_DISTANCE_SQ = 60 * 60 -- au-delà : une frame sur deux
local FAR_DISTANCE_SQ = 150 * 150 -- au-delà : plus animé du tout
-- Mamans PNJ : plus grosses (MOTHER_SCALE) et peu nombreuses -> visibles de plus loin.
local NPC_TAG = "NpcMother"
local WILD_TAG = "WildInsect" -- insectes sauvages PNJ (WildInsectService), animés comme les Mamans
local NPC_NEAR_DISTANCE_SQ = 60 * 60
local NPC_FAR_DISTANCE_SQ = 150 * 150
local MAX_SPEED = 150 -- au-delà : téléportation / réapparition, on ignore la mesure
local BITE_DURATION = 0.3
local BITE_LUNGE = 0.25 -- avancée du corps au claquement (fraction de l'échelle)
local BITE_DIP = 0.1 -- rad : la tête plonge vers la proie
local ZONE_REFRESH_PERIOD = 2
local TWO_PI = math.pi * 2

-- IK des pattes
local IK_RANGE_SQ = 60 * 60 -- au-delà : pattes au repos (pas de raycast)
local STEP_IDLE = 0.22 -- à l'arrêt : petits pas de recalage (fraction de la longueur de patte)
local STEP_MIN_DURATION = 0.03
-- Durée d'un pas = STRIDE_TIME * foulée / vitesse : un cycle (2 tripodes) laisse le corps avancer d'une
-- foulée pendant qu'un pied peut en rattraper ~1.5 -> les pattes ne prennent jamais de retard.
local STRIDE_TIME = 0.5
-- Ordre à respecter : appui accepté (REACH_OK) < pas d'urgence (REACH_STRETCH) < 1 (pied bloqué par l'IK).
local REACH_OK = 0.95
local REACH_STRETCH = 0.98
local STEP_MAX_DURATION = 0.2

local K_LEG = 1
local K_WING = 2
local K_ELYTRON = 3
local K_ANTENNA = 4
local K_ABDOMEN = 5
local K_TAIL = 6
local K_JAW = 7
local K_CLAW = 8
local K_SEGMENT = 9
local K_WHOLE = 10
local K_STATIC = 11 -- part sans articulation (thorax, tête...) : ne suit que la pose du corps / de la tête
local K_FOREARM = 12 -- dérivé (jamais dans KIND_CODES) : part "Claw" portant Elbow, pliée au coude

-- Corps : suit le plan des pieds posés (pente, marche) et se tasse un peu à chaque pas.
-- Raide = petits angles plafonnés + lissage rapide (pas de ballottement).
local BODY_TILT = 1 -- fraction de la pente des pieds reprise par le corps (pivot au sol : rien ne traverse)
local BODY_MAX_TILT = 0.9 -- rad (~52° : les pentes que StepAssist aide à gravir)
local BODY_STIFFNESS = 10
-- Tête du joueur local : suit un peu la caméra (fraction de l'angle, plafonnée).
local HEAD_FOLLOW = 0.45
local HEAD_MAX_YAW = 0.5
local HEAD_MAX_PITCH = 0.3
local HEAD_RATE = 8
-- Homme-insecte (conteneur Form = "Hybride") : 2 jambes presque tendues au repos, que l'appui par
-- raycast des tripodes ne pose jamais. Cycle marche/course bipède procédural (fractions de la jambe, rad) :
local BIPED_STRIDE = 0.30 -- demi-foulée en marche
local BIPED_RUN_STRIDE = 0.46 -- demi-foulée en course (limite de portée de l'IK)
local BIPED_LIFT = 0.18 -- levée du pied en marche
local BIPED_RUN_LIFT = 0.40 -- course : talon vers la fesse
local BIPED_LIFT_SKEW = 0.85 -- exposant < 1 : sommet de l'arc tôt dans l'envol (marche)...
local BIPED_RUN_LIFT_SKEW = 0.65 -- ...encore plus tôt en course
local BIPED_HEEL_STRIKE = 0.3 -- pointe relevée à l'attaque du talon (marche)
local BIPED_RUN_HEEL_STRIKE = 0.08 -- course : attaque médio-pied
local BIPED_TOE_OFF = 0.5 -- pointe baissée à la poussée (talon levé, pivot sur la pointe)
local BIPED_FOOT_MAX_SLOPE = 0.75 -- le pied épouse la pente jusque-là
local BIPED_SIDE_STEP = 0.45 -- pas chassés raccourcis : les pieds ne se croisent pas
-- L'IK vise la cheville : le genou est déjà plié ~28° au repos.
local BIPED_CROUCH = 0.03 -- genoux fléchis à l'arrêt
local BIPED_WALK_CROUCH = 0.03 -- flexion en plus en marchant
local BIPED_RUN_CROUCH = 0.12 -- flexion en plus en course
local BIPED_BOB = 0.05 -- marche : point haut à mi-appui (pendule)
local BIPED_RUN_BOB = 0.04 -- course : point bas à mi-appui, haut pendant le vol (ressort)
local BIPED_LEAN = 0.08 -- buste penché en marche
local BIPED_RUN_LEAN = 0.22 -- en course
local BIPED_BRAKE_LEAN = 0.14 -- penché au démarrage, en arrière au freinage
local BIPED_MAX_LEAN = 0.38 -- plafonds du tangage cumulé (avant / arrière)
local BIPED_MAX_BACK_LEAN = 0.18
local BIPED_SWAY = 0.07 -- bassin au-dessus du pied d'appui (x0.4 en course)
local BIPED_ROLL = 0.06 -- dandinement vers le pied d'appui (x0.4 en course)
local BIPED_HIP_YAW = 0.12 -- le bassin tourne avec la jambe qui avance...
local BIPED_CHEST_TWIST = 1.4 -- ...le buste à contre-sens (> 1 : épaules opposées aux hanches)
-- Course dès 4 jambes/s, complète à 12 (au clavier, 20-30 studs/s, on court toujours).
local BIPED_RUN_FROM = 4
local BIPED_RUN_FULL = 12
-- Cadence plafonnée selon la vitesse (la cadence exacte serait frénétique). Au plafond, l'appui raccourcit
-- (phase de vol) pour que le pied posé recule à la vitesse du corps : ~30 % de glissement au lieu de ~85 %.
local BIPED_CADENCE_PER_REACH = 0.19 -- cycles/s par (vitesse / jambe)
local BIPED_MIN_CADENCE_CAP = 2.4 -- cycles/s
local BIPED_MAX_CADENCE = 5.0 -- cycles/s
local BIPED_WALK_DUTY = 0.6 -- part du cycle où un pied est au sol en marche (double appui)
local BIPED_MIN_DUTY = 0.25 -- en course : en dessous, les pieds ne semblent plus toucher le sol
local BIPED_DEADZONE = 0.8 -- studs/s : rafale, micro-glissade sans faire un pas
local BIPED_START_RATE = 14 -- 1/s
local BIPED_STOP_RATE = 25 -- 1/s : arrêt net (~0,12 s)
local BIPED_LAND_SQUASH = 0.14 -- tassement à la réception d'un saut
local BIPED_LAND_PITCH = 0.1
local BIPED_LAND_TIME = 0.22 -- s
local BIPED_LAND_MIN_FALL = 8 -- studs/s de chute : en dessous, pas de tassement
local BIPED_LAND_FULL_FALL = 50
local BIPED_MAX_DROP = 0.4 -- pied posé sur le relief : descente / montée max
local BIPED_MAX_RISE = 0.7
local BIPED_GROUND_RATE = 15 -- lissage du sol sous chaque pied
-- Vie : inclinaison dans les virages, respiration et transfert de poids à l'arrêt, retard du buste et des
-- bras sur les hanches (sinon tout bouge d'un bloc, comme une statue).
local BIPED_BANK = 0.0025 -- rad par (rad/s x studs/s) : penché dans les virages
local BIPED_MAX_BANK = 0.22
local BIPED_BREATH_RATE = 1.6 -- rad/s (~4 s par respiration)
local BIPED_BREATH = 0.008 -- hauteur (fraction de la jambe)
local BIPED_BREATH_PITCH = 0.035 -- rad : le buste se gonfle
local BIPED_SHIFT_RATE = 0.45 -- rad/s : appui qui passe lentement d'une jambe à l'autre
local BIPED_SHIFT = 0.03
local BIPED_SHIFT_ROLL = 0.025
local BIPED_LAG = 0.3 -- rad de phase : buste puis bras suivent les hanches
local BIPED_LOOK = 0.2 -- rad : la tête regarde autour à l'arrêt (autres joueurs, PNJ)
-- Vol de l'homme-insecte : le corps se couche avec la vitesse, suit la montée / le piqué et les virages ;
-- jambes pendantes en stationnaire, traînées le long du corps à pleine vitesse.
local BIPED_FLY_AFTER = 0.45 -- s en l'air (autres joueurs : FlightController ne tourne que chez son joueur)
local BIPED_FLY_MAX_FALL = 30 -- studs/s : au-delà on tombe, on ne vole pas
local BIPED_FLY_BLEND = 5 -- 1/s : entrée / sortie de la pose de vol
local BIPED_FLY_FOLLOW = 3 -- 1/s : le corps suit la vitesse avec inertie
local BIPED_FLY_FULL = 18 -- vitesse (jambes/s) de la pose couchée complète
local BIPED_FLY_HOVER_LEAN = 0.18 -- rad : stationnaire, presque droit
local BIPED_FLY_LEAN = 1.15 -- rad (~66°) : couché à pleine vitesse
local BIPED_FLY_CLIMB = 0.45 -- rad : plus droit en montée, plus couché en piqué
local BIPED_FLY_MAX_PITCH = 1.4
local BIPED_FLY_ARCH = 0.2 -- rad : buste cambré en vol rapide (épaules et tête relevées)
local BIPED_FLY_BANK = 0.004 -- rad par (rad/s x studs/s), en plus du roulis du root
local BIPED_FLY_MAX_BANK = 0.45
local BIPED_FLY_BOB = 0.05 -- stationnaire : le corps monte et descend avec les coups d'aile
local BIPED_FLY_BOB_RATE = 3.4 -- rad/s
local BIPED_FLY_DANGLE_RATE = 2.4 -- rad/s : jambes qui pédalent lentement en stationnaire
local BIPED_HANG_FOOT = CFrame.Angles(-0.5, 0, 0) -- pointe tendue, jambe pendante (repère du root)
local BIPED_TRAIL_FOOT = CFrame.Angles(-1.0, 0, 0) -- pointe dans l'axe de la jambe traînée (repère du corps)
-- Bras selon FrontLimbs : balancement marche/course, port en avant en course, écart latéral,
-- coude plié marche/course, voûte du buste ; en vol : stationnaire (balancier) puis pleine vitesse (rad).
type ArmProfile = {
	swing: number,
	runSwing: number,
	carry: number,
	splay: number,
	elbow: number,
	runElbow: number,
	hunch: number,
	hoverX: number,
	hoverSplay: number,
	hoverElbow: number,
	flyX: number,
	flySplay: number,
	flyElbow: number,
}
-- Poings : bras écartés en balancier, puis plaqués le long du corps en piqué.
local ARMS_FISTS: ArmProfile = {
	swing = 0.5, runSwing = 0.75, carry = 0.15, splay = 0.04, elbow = 0.3, runElbow = 1.2, hunch = 0,
	hoverX = 0.35, hoverSplay = 0.3, hoverElbow = 0.6, flyX = -0.25, flySplay = 0.15, flyElbow = 0.1,
}
-- Mante : faux toujours en garde devant.
local ARMS_MANTIS: ArmProfile = {
	swing = 0.12, runSwing = 0.2, carry = 0.2, splay = 0, elbow = 0.1, runElbow = 0.25, hunch = 0.08,
	hoverX = 0.5, hoverSplay = 0.05, hoverElbow = 0.3, flyX = 0.9, flySplay = 0, flyElbow = 0.3,
}
-- Scorpion : pinces lourdes portées devant.
local ARMS_PINCERS: ArmProfile = {
	swing = 0.28, runSwing = 0.38, carry = 0.1, splay = 0.12, elbow = 0.25, runElbow = 0.5, hunch = 0.04,
	hoverX = 0.4, hoverSplay = 0.2, hoverElbow = 0.4, flyX = 0.5, flySplay = 0.1, flyElbow = 0.5,
}
-- Scolopendre : pliage max entre deux anneaux voisins (rad). Plus petit = corps plus raide.
local SEGMENT_MAX_BEND = 0.28
-- Parts non étiquetées qui appartiennent à la tête (les antennes / mâchoires le sont par leur Anim).
local HEAD_NAMES: { [string]: boolean } = {
	Head = true,
	LarvaHead = true,
	NymphHead = true,
	GrubHead = true,
	CaterpillarHead = true,
	Muzzle = true,
	Clypeus = true,
	Ocellus = true,
	Eye = true,
	EyeMain = true,
	EyeSide = true,
	EyeShine = true,
	HeadHorn = true,
	HornTooth = true,
	Proboscis = true,
	Rostrum = true,
	GlueNozzle = true,
	GlueDrop = true,
	Pedipalp = true,
	Mask = true,
	MouthBrush = true,
}

local KIND_CODES: { [string]: number } = {
	Leg = K_LEG,
	Wing = K_WING,
	Elytron = K_ELYTRON,
	Antenna = K_ANTENNA,
	Abdomen = K_ABDOMEN,
	Tail = K_TAIL,
	Jaw = K_JAW,
	Claw = K_CLAW,
	Segment = K_SEGMENT,
}

local FREEFALL = Enum.HumanoidStateType.Freefall
local JUMPING = Enum.HumanoidStateType.Jumping

type IKLeg = {
	group: number, -- 0 / 1 : tripodes alternés
	side: number,
	index: number, -- n° de paire (= n° d'anneau chez la scolopendre)
	neighbors: { IKLeg }, -- corps segmenté : pattes qui ne doivent pas lever en même temps (vague)
	lastHome: Vector3?, -- point d'appui de repos au frame précédent (vitesse mesurée)
	homeVel: Vector3,
	upperWelds: { Weld },
	upperRests: { CFrame },
	lowerWelds: { Weld },
	lowerRests: { CFrame },
	hip: Vector3, -- articulation de la hanche (repère du root, échelle actuelle)
	knee: Vector3, -- offset hanche -> genou au repos
	toe: Vector3, -- offset hanche -> bout de la chaîne IK au repos (pointe du pied, ou cheville si IKAnkle)
	pole: Vector3, -- direction de pliage du genou (perpendiculaire à hanche -> pied au repos)
	a: number, -- longueur hanche -> genou
	b: number, -- longueur genou -> pied
	foot: Vector3?, -- position monde du pied (planté ou en vol)
	stepping: boolean,
	stepT: number,
	stepDuration: number,
	stepFrom: Vector3,
	stepTo: Vector3,
	stepArc: number,
	planted: boolean, -- false après un vol / une nage / un vide : un pas d'atterrissage le replante
	upperBasis: CFrame, -- inverse du repère (corde, normale du plan de patte) au repos
	lowerBasis: CFrame,
	ground: number, -- bipède : hauteur du sol au point de contact (repère du root, 0 = sol de repos)
	footWelds: { Weld }, -- LegSeg "Foot" (homme-insecte) : pied pivotant à la cheville
	footRests: { CFrame },
	sole: Vector3, -- cheville -> pointe du pied au repos (zéro : pas de cheville, `toe` = pointe)
	plane: number, -- bipède : sol sous le pied ramené à x = z = 0 (repère du root), lissé
	normal: Vector3, -- bipède : normale lissée du sol sous le pied (repère du root)
}

type Record = {
	player: Player?, -- nil pour une Maman PNJ
	character: Model,
	nearSq: number,
	farSq: number,
	lastPos: Vector3?, -- PNJ : vitesse mesurée sur la Root ancrée
	speed: number,
	root: BasePart?,
	humanoid: Humanoid?,
	container: Instance?,
	charConn: RBXScriptConnection?,
	containerConn: RBXScriptConnection?,
	attackConn: RBXScriptConnection?,
	dirty: boolean,
	whole: boolean, -- oeuf/cocon : tout le visuel se berce d'un bloc
	wantWhole: boolean, -- stade du conteneur lié (fixe : un nouveau stade = un nouveau conteneur)
	-- Cache en tableaux parallèles (une entrée par part animée).
	count: number,
	welds: { Weld },
	rests: { CFrame },
	kinds: { number },
	sides: { number },
	indices: { number },
	spreads: { number }, -- ailes : angle Y (signé) pour les déployer sur le côté
	biases: { number }, -- ailes : centre du battement
	heads: { boolean }, -- part portée par la tête (tourne avec le cou)
	neck: Vector3?, -- pivot du cou (repère du root), nil = pas de tête animable
	bodyHeight: number,
	bodyPitch: number,
	bodyRoll: number,
	pivotY: number, -- plan des pointes de pied au repos (sol, repère du root) : pivot de l'inclinaison
	headYaw: number,
	headPitch: number,
	drawnBody: Vector3?, -- dernière pose écrite sur les parts fixes (nil = à réécrire)
	drawnHead: Vector3,
	-- Corps segmenté (scolopendre) : chaque anneau suit le chemin de la tête (follow-the-leader).
	segmented: boolean,
	segCount: number,
	segLeader: Vector3, -- centre de l'anneau 1 au repos (repère du root), rigide avec le root
	segDist: { number }, -- distance de chaque anneau derrière l'anneau 1, le long du chemin
	segOf: { number }, -- anneau qui porte la part (0 = aucun)
	segFrames: { CFrame }, -- transformation de chaque anneau dans le repère du root
	trailPos: { Vector3 }, -- chemin de la tête (le plus récent en premier)
	trailUp: { Vector3 },
	trailSpacing: number,
	trailCap: number,
	segRoot: CFrame?, -- root au dernier calcul des anneaux (immobile => rien à recalculer)
	segMoved: boolean,
	-- État d'animation.
	seed: number,
	last: number,
	odd: boolean,
	gait: number,
	wingPhase: number,
	move: number,
	air: number,
	swim: number,
	biteAt: number,
	scale: number,
	manyLegs: boolean,
	biped: boolean, -- homme-insecte : cycle bipède au lieu des tripodes
	bipedReach: number, -- longueur moyenne d'une jambe (studs)
	run: number, -- bipède : 0 marche .. 1 course
	duty: number, -- bipède : part du cycle où un pied est au sol
	stride: number, -- bipède : demi-foulée (studs)
	moveGap: number, -- bipède : cible - move avant lissage (> 0 démarre, < 0 freine)
	fall: number, -- bipède : vitesse de chute max du saut en cours
	land: number, -- bipède : tassement de réception 1 -> 0
	arms: ArmProfile,
	elbows: { Vector3 }, -- K_FOREARM : coude depuis l'épaule (repère du root), zéro sinon
	pelvisIndex: number, -- bipède : part "Pelvis" (suit le bassin, le reste suit le buste), 0 = aucune
	waist: Vector3, -- bipède : milieu des hanches (pivot bassin / buste)
	walkDir: Vector3, -- bipède : sens de marche lissé (repère du root, -Z = devant, norme <= 1)
	canFly: boolean, -- espèce volante (InsectData.CanFly)
	airTime: number, -- bipède : temps passé en l'air sans interruption
	fly: number, -- bipède : 0 au sol / saut .. 1 pose de vol
	flyDrag: number, -- bipède : vitesse de vol vers l'avant lissée (0 stationnaire .. 1 couché)
	flyClimb: number, -- bipède : montée (> 0) / piqué (< 0) lissés
	scorpion: boolean,
	wingRate: number,
	wingIdle: number,
	legs: { IKLeg },
	walkOnWater: boolean, -- gerris : les pattes prennent appui sur la surface de l'étang
	distSq: number,
	velocity: Vector3,
	lastRot: CFrame?,
	omega: Vector3, -- vitesse angulaire mesurée (la Root d'un grimpeur / d'une PNJ n'en a pas)
}

-- Clé = Player pour un joueur, Model pour une Maman PNJ.
local records: { [Instance]: Record } = {}
local started = false

local pondZones: { Instance } = {}
local nextZoneRefresh = 0
local frameWaterLevel: number? = nil
local frameWind = Vector3.zero

-- Tables de travail réutilisées par rebuild (clé = Side * 10 + Index).
local scratchSpread: { [number]: number } = {}
local scratchBias: { [number]: number } = {}
local scratchLegs: { [number]: IKLeg } = {}
local scratchSegments: { [number]: Vector3 } = {}

-- Rayons des pieds : ignorent TOUS les personnages animés (sinon un pied se pose sur la Root d'un voisin).
local legRayParams = RaycastParams.new()
legRayParams.FilterType = Enum.RaycastFilterType.Exclude
legRayParams.IgnoreWater = true
legRayParams.RespectCanCollide = true
local rayFilter: { Instance } = {}

-- Repère d'un segment de patte : X = corde, Z = normale du plan de la patte (sans roulis parasite).
local function legFrame(chord: Vector3, normal: Vector3): CFrame
	local x = chord.Unit
	local n = (normal - x * normal:Dot(x)).Unit
	return CFrame.fromMatrix(Vector3.zero, x, n:Cross(x), n)
end

local function isInPondZone(position: Vector3): boolean
	for _, zone in ipairs(pondZones) do
		if zone:IsA("BasePart") then
			local relative = zone.CFrame:PointToObjectSpace(position)
			local half = zone.Size * 0.5
			if math.abs(relative.X) <= half.X and math.abs(relative.Z) <= half.Z then
				return true
			end
		end
	end
	return false
end

local function clearCache(rec: Record)
	rec.count = 0
	table.clear(rec.welds)
	table.clear(rec.rests)
	table.clear(rec.kinds)
	table.clear(rec.sides)
	table.clear(rec.indices)
	table.clear(rec.spreads)
	table.clear(rec.biases)
	table.clear(rec.heads)
	table.clear(rec.legs)
	table.clear(rec.elbows)
	rec.pelvisIndex = 0
	rec.neck = nil
	rec.drawnBody = nil
	table.clear(rec.segDist)
	table.clear(rec.segOf)
	table.clear(rec.segFrames)
	table.clear(rec.trailPos)
	table.clear(rec.trailUp)
	rec.segmented = false
	rec.biped = false
	rec.pivotY = 0
	rec.segCount = 0
	rec.segRoot = nil
	rec.segMoved = true
end

-- Reconstruit le cache depuis le conteneur (appelé seulement quand il change : jamais par frame).
local function rebuild(rec: Record, whole: boolean)
	-- Remet d'abord au repos ce qu'on animait : une part qui sort du cache ne reste pas tordue.
	for i = 1, rec.count do
		rec.welds[i].C0 = rec.rests[i]
	end
	for _, leg in ipairs(rec.legs) do
		for i, weld in ipairs(leg.upperWelds) do
			weld.C0 = leg.upperRests[i]
		end
		for i, weld in ipairs(leg.lowerWelds) do
			weld.C0 = leg.lowerRests[i]
		end
		for i, weld in ipairs(leg.footWelds) do
			weld.C0 = leg.footRests[i]
		end
	end
	clearCache(rec)
	rec.dirty = false
	rec.whole = whole

	local container = rec.container
	if not container then
		return
	end

	local player = rec.player
	local species = if player then player:GetAttribute("Species") else rec.character:GetAttribute("SpeciesId")
	local plan = InsectBodyPlans.Get(if type(species) == "string" then species else "")
	local wings = plan.Wings
	rec.scorpion = plan.Tail == "ScorpionTail"
	rec.wingRate = if wings == "Butterfly" then 14 elseif wings == "Mayfly" then 28 elseif wings == "Dragonfly" then 45 else 65
	rec.wingIdle = if wings == "Butterfly" then 0.3 else 0
	local info = InsectData[if type(species) == "string" then species else ""]
	rec.walkOnWater = info ~= nil and info.CanWalkOnWater
	rec.canFly = info ~= nil and info.CanFly == true
	-- ScaleTo (transition de stade) met à l'échelle C0/C1 des Welds mais PAS l'attribut RestC0 :
	-- on ramène donc les repos de l'échelle de construction ("AnimScale") à l'échelle actuelle.
	local scale = rec.character:GetScale()
	local authored = container:GetAttribute("AnimScale")
	local authorScale: number = if type(authored) == "number" and authored > 0 then authored else scale
	local ratio = scale / authorScale
	rec.scale = scale

	table.clear(scratchSpread)
	table.clear(scratchBias)
	table.clear(scratchLegs)
	local maxLegIndex = 0
	local count = 0
	for _, child in ipairs(container:GetChildren()) do
		if not child:IsA("BasePart") then
			continue
		end
		-- Ancrages au sol (feuille, fils de soie, crémaster) : gardent leur C0 serveur.
		if whole and (child.Name == "EggPad" or child.Name == "SilkThread" or child.Name == "Cremaster") then
			continue
		end
		-- Mue : la vieille peau reste posée au sol à côté, elle ne suit pas le corps.
		if child.Name == "Exuviae" then
			continue
		end
		local weld = child:FindFirstChild("Weld")
		if not weld or not weld:IsA("Weld") then
			continue
		end
		local anim = child:GetAttribute("Anim")
		local rest = child:GetAttribute("RestC0")
		local code = 0
		local restCf: CFrame? = nil
		if type(anim) == "string" and typeof(rest) == "CFrame" then
			code = KIND_CODES[anim] or 0
			restCf = rest
		end
		if code == 0 then
			restCf = nil -- étiquette inconnue : traitée comme une part fixe (C0 = offset complet)
		end
		if whole or code == 0 then
			code = if whole then K_WHOLE else K_STATIC
			if not restCf then
				local saved = child:GetAttribute(LOCAL_REST_ATTRIBUTE)
				if typeof(saved) == "CFrame" then
					restCf = saved
				else
					-- Mémorisé à l'échelle de construction, comme RestC0.
					local c0 = weld.C0
					restCf = c0.Rotation + c0.Position / ratio
					child:SetAttribute(LOCAL_REST_ATTRIBUTE, restCf)
				end
			end
		end
		if code == 0 or not restCf then
			continue
		end
		if ratio ~= 1 then
			restCf = restCf.Rotation + restCf.Position * ratio
		end
		-- Avant-bras de l'homme-insecte : plié au coude après la rotation de l'épaule.
		local elbow = Vector3.zero
		if code == K_CLAW then
			local offset = child:GetAttribute("Elbow")
			if typeof(offset) == "Vector3" then
				code = K_FOREARM
				elbow = offset * ratio
			end
		end

		local sideValue = child:GetAttribute("Side")
		local indexValue = child:GetAttribute("Index")
		local side: number = if type(sideValue) == "number" then sideValue else 0
		local index: number = if type(indexValue) == "number" then indexValue else 0

		-- Patte à IK : rangée dans sa structure de patte, pas dans le cache générique.
		local segment = child:GetAttribute("LegSeg")
		if code == K_LEG and (segment == "Upper" or segment == "Lower" or segment == "Foot") then
			maxLegIndex = math.max(maxLegIndex, index)
			local key = side * 10 + index
			local leg = scratchLegs[key]
			if not leg then
				leg = {
					group = (index + (if side > 0 then 1 else 0)) % 2,
					side = side,
					index = index,
					neighbors = {},
					lastHome = nil,
					homeVel = Vector3.zero,
					upperWelds = {},
					upperRests = {},
					lowerWelds = {},
					lowerRests = {},
					hip = restCf.Position,
					knee = Vector3.zero,
					toe = Vector3.zero,
					pole = Vector3.yAxis,
					a = 0,
					b = 0,
					foot = nil,
					stepping = false,
					stepT = 0,
					stepDuration = STEP_MAX_DURATION,
					stepFrom = Vector3.zero,
					stepTo = Vector3.zero,
					stepArc = 0,
					planted = false,
					upperBasis = CFrame.identity,
					lowerBasis = CFrame.identity,
					ground = 0,
					footWelds = {},
					footRests = {},
					sole = Vector3.zero,
					plane = 0,
					normal = Vector3.yAxis,
				}
				scratchLegs[key] = leg
			end
			local ikLeg = leg :: IKLeg
			if segment == "Upper" then
				table.insert(ikLeg.upperWelds, weld)
				table.insert(ikLeg.upperRests, restCf)
			elseif segment == "Foot" then
				table.insert(ikLeg.footWelds, weld)
				table.insert(ikLeg.footRests, restCf)
			else
				table.insert(ikLeg.lowerWelds, weld)
				table.insert(ikLeg.lowerRests, restCf)
			end
			local kneeOffset = child:GetAttribute("IKKnee")
			local toeOffset = child:GetAttribute("IKToe")
			if typeof(kneeOffset) == "Vector3" and typeof(toeOffset) == "Vector3" then
				ikLeg.knee = kneeOffset * ratio
				ikLeg.toe = toeOffset * ratio
				local ankleOffset = child:GetAttribute("IKAnkle")
				if typeof(ankleOffset) == "Vector3" then
					-- Homme-insecte : l'IK vise la CHEVILLE (genou plié vers l'avant), la pointe devient le contact.
					ikLeg.toe = ankleOffset * ratio
					ikLeg.sole = (toeOffset - ankleOffset) * ratio
				end
			end
			continue
		end
		local spread = 0
		local bias = 0.15
		if code == K_LEG then
			maxLegIndex = math.max(maxLegIndex, index)
		elseif code == K_WING then
			-- Toutes les parts d'une même aile doivent partager exactement le même angle.
			local key = side * 10 + index
			local known = scratchSpread[key]
			if known then
				spread = known
				bias = scratchBias[key]
			else
				-- Direction de l'aile au repos (racine -> centre de la part), dans le repère du root.
				local dir = (restCf * weld.C1:Inverse()).Position - restCf.Position
				local theta = side * 1.3 - math.atan2(dir.X, dir.Z)
				if theta > math.pi then
					theta -= TWO_PI
				elseif theta < -math.pi then
					theta += TWO_PI
				end
				-- On ne fait qu'OUVRIR vers l'extérieur : une aile déjà étalée (libellule, papillon) reste telle quelle.
				spread = if side * theta > 0 then theta else 0
				-- Aile dressée à la verticale (éphémère) : elle bat vers l'extérieur, pas vers le haut.
				if dir.Y > math.sqrt(dir.X * dir.X + dir.Z * dir.Z) then
					bias = -0.75
				end
				scratchSpread[key] = spread
				scratchBias[key] = bias
			end
		end

		count += 1
		rec.welds[count] = weld
		rec.rests[count] = restCf
		rec.kinds[count] = code
		rec.sides[count] = side
		rec.indices[count] = index
		rec.spreads[count] = spread
		rec.biases[count] = bias
		rec.elbows[count] = elbow
		if child.Name == "Pelvis" then
			rec.pelvisIndex = count
		end
		if code == K_SEGMENT and not scratchSegments[index] then
			scratchSegments[index] = restCf.Position
		end
		local onHead = HEAD_NAMES[child.Name] == true or code == K_ANTENNA or code == K_JAW
		rec.heads[count] = onHead
		if onHead and code == K_STATIC and not rec.neck and string.sub(child.Name, -4) == "Head" then
			-- Cou : arrière de la tête (l'avant regarde -Z).
			rec.neck = restCf.Position + Vector3.new(0, 0, child.Size.Z * 0.4)
		end
	end
	rec.count = count
	for _, leg in pairs(scratchLegs) do
		if leg.sole == Vector3.zero and #leg.footWelds > 0 then
			-- "Foot" sans IKAnkle (rig Studio partiel) : pied soudé au tibia, comme avant.
			for i, weld in ipairs(leg.footWelds) do
				table.insert(leg.lowerWelds, weld)
				table.insert(leg.lowerRests, leg.footRests[i])
			end
			table.clear(leg.footWelds)
			table.clear(leg.footRests)
		end
		local a = leg.knee.Magnitude
		local b = (leg.toe - leg.knee).Magnitude
		-- > 0.01 : sinon le min de math.clamp dans solveLeg dépasse son max (erreur à chaque frame).
		if a > 0.01 and b > 0.01 and leg.toe.Magnitude > 1e-3 then
			leg.a = a
			leg.b = b
			local restDir = leg.toe.Unit
			local pole = leg.knee - restDir * leg.knee:Dot(restDir)
			-- Patte droite au repos : n'importe quelle perpendiculaire (le pôle doit rester ⟂ à la corde).
			leg.pole = if pole.Magnitude > 1e-3
				then pole.Unit
				else restDir:Cross(if math.abs(restDir.X) < 0.9 then Vector3.xAxis else Vector3.yAxis).Unit
			local normal = leg.pole:Cross(restDir)
			leg.upperBasis = legFrame(leg.knee, normal):Inverse()
			leg.lowerBasis = legFrame(leg.toe - leg.knee, normal):Inverse()
			table.insert(rec.legs, leg)
		end
	end
	table.clear(scratchLegs)
	local groundSum = 0
	for _, leg in ipairs(rec.legs) do
		groundSum += leg.hip.Y + leg.toe.Y + leg.sole.Y
	end
	rec.pivotY = if #rec.legs > 0 then groundSum / #rec.legs else 0
	rec.manyLegs = maxLegIndex > 4 -- scolopendre : vague le long du corps plutôt que tripodes
	-- Rig Studio sans jambes à IK : rien à faire marcher, on reste sur le chemin générique.
	rec.biped = container:GetAttribute("Form") == "Hybride" and #rec.legs > 0
	if rec.biped then
		local reachSum, hipSum = 0, Vector3.zero
		for _, leg in ipairs(rec.legs) do
			reachSum += leg.a + leg.b
			hipSum += leg.hip
		end
		rec.bipedReach = reachSum / #rec.legs
		rec.waist = hipSum / #rec.legs
		local front = plan.FrontLimbs
		rec.arms = if front == "Raptorial" then ARMS_MANTIS elseif front == "Pincers" then ARMS_PINCERS else ARMS_FISTS
	else
		rec.pelvisIndex = 0 -- hors bipède : tout suit le corps
	end

	-- Corps segmenté (anneaux 1..n consécutifs + pattes à IK) : chaque anneau suivra le chemin de la tête.
	local segCount = 0
	while scratchSegments[segCount + 1] do
		segCount += 1
	end
	rec.segmented = segCount >= 3 and #rec.legs > 0
	if rec.segmented then
		local leader = scratchSegments[1]
		rec.segLeader = leader
		rec.segCount = segCount
		for k = 1, segCount do
			rec.segDist[k] = math.max(0, scratchSegments[k].Z - leader.Z)
			rec.segFrames[k] = CFrame.identity
		end
		local length = rec.segDist[segCount]
		rec.trailSpacing = math.max(0.02, length / (segCount - 1) * 0.5)
		rec.trailCap = math.ceil(length / rec.trailSpacing) + 6
		-- Pattes voisines (vis-à-vis + même côté, anneaux ±1) : jamais levées ensemble -> vague.
		local byKey: { [number]: IKLeg } = {}
		for _, leg in ipairs(rec.legs) do
			byKey[leg.index * 2 + (if leg.side > 0 then 1 else 0)] = leg
		end
		for _, leg in ipairs(rec.legs) do
			local own = if leg.side > 0 then 1 else 0
			for _, key in ipairs({ leg.index * 2 + 1 - own, (leg.index - 1) * 2 + own, (leg.index + 1) * 2 + own }) do
				local other = byKey[key]
				if other then
					table.insert(leg.neighbors, other)
				end
			end
		end
	end
	for i = 1, count do
		local kind, index = rec.kinds[i], rec.indices[i]
		rec.segOf[i] = if not rec.segmented
			then 0
			elseif kind == K_TAIL then segCount
			elseif (kind == K_SEGMENT or kind == K_LEG) and index >= 1 and index <= segCount then index
			else 0
	end
	table.clear(scratchSegments)
end

-- IK à 2 os (hanche -> genou -> pied) puis écriture des Welds : C0 = M * repos, où M est la
-- transformation rigide du segment dans le repère du root.
local function solveLeg(leg: IKLeg, footLocal: Vector3, body: CFrame, footRot: CFrame?)
	local hip, a, b = leg.hip, leg.a, leg.b
	local toHip = footLocal - hip
	local distance = toHip.Magnitude
	local direction = if distance > 1e-4 then toHip / distance else leg.toe.Unit
	distance = math.clamp(distance, math.abs(a - b) + 0.01, a + b - 0.001)
	-- Genou plié du même côté qu'au repos (vers le haut / l'extérieur).
	local pole = leg.pole - direction * leg.pole:Dot(direction)
	if pole.Magnitude < 1e-3 then
		pole = Vector3.yAxis - direction * direction.Y
	end
	pole = if pole.Magnitude > 1e-4 then pole.Unit else Vector3.xAxis
	local cosine = math.clamp((a * a + distance * distance - b * b) / (2 * a * distance), -1, 1)
	local sine = math.sqrt(1 - cosine * cosine)
	local knee = hip + direction * (a * cosine) + pole * (a * sine)
	local foot = hip + direction * distance

	-- Rotation de chaque segment = repère résolu * inverse du repère de repos (corde + plan de la patte).
	local normal = pole:Cross(direction)
	local upper = body * CFrame.new(hip) * legFrame(knee - hip, normal) * leg.upperBasis * CFrame.new(-hip)
	local lower = body * CFrame.new(knee) * legFrame(foot - knee, normal) * leg.lowerBasis * CFrame.new(-(hip + leg.knee))
	for i, weld in ipairs(leg.upperWelds) do
		weld.C0 = upper * leg.upperRests[i]
	end
	for i, weld in ipairs(leg.lowerWelds) do
		weld.C0 = lower * leg.lowerRests[i]
	end
	-- Pied (homme-insecte) : tourne autour de la cheville RÉSOLUE (l'IK peut plafonner), orienté dans le
	-- repère du root : il reste à plat sur le sol quelle que soit la pose du bassin.
	if #leg.footWelds > 0 then
		local m = CFrame.new(body * foot) * (footRot or CFrame.identity) * CFrame.new(-(hip + leg.toe))
		for i, weld in ipairs(leg.footWelds) do
			weld.C0 = m * leg.footRests[i]
		end
	end
end

-- Appui sous `from` à portée de `anchor` (la hanche, ou sa position prévue à l'atterrissage du pas),
-- ou nil (vide, bord, trop bas pour la patte).
local function groundBelow(rec: Record, from: Vector3, hip: Vector3, anchor: Vector3, up: Vector3, reach: number): (Vector3?, Vector3)
	-- Le rayon part de la hanche vers le haut du pied : sous une feuille / un surplomb, il ne passe pas au-dessus.
	local start = from + up * (reach * 0.9)
	local rise = start - hip
	if rise.Magnitude > 1e-3 then
		local block = workspace:Raycast(hip, rise, legRayParams)
		if block then
			start = block.Position - rise.Unit * 0.05
		end
	end
	local direction = up * (-reach * 1.9)
	local hit = workspace:Raycast(start, direction, legRayParams)
	local position = if hit then hit.Position else nil
	local normal = if hit then hit.Normal else up
	-- Gerris : la surface de l'étang porte (le flotteur de SwimController n'existe que chez son propriétaire).
	local level = frameWaterLevel
	if rec.walkOnWater and level and up.Y > 0.8 then
		local t = (level - start.Y) / direction.Y
		if t >= 0 and t <= 1 and (position == nil or position.Y < level) and isInPondZone(start) then
			position = start + direction * t
			normal = up
		end
	end
	if position and (position - anchor).Magnitude <= reach * REACH_OK then
		return position, normal
	end
	return nil, up
end

-- Cycle d'un pied bipède (phase dans [0, 2pi[) : envol sur [0, swingEnd[ (de l'arrière vers l'avant, levé),
-- puis appui (recul à vitesse constante : pas de patinage en début/fin d'appui).
-- Renvoie l'avancée (-1 arrière .. 1 avant) et la levée (0..1).
local function bipedFoot(phase: number, swingEnd: number): (number, number)
	if phase < swingEnd then
		local u = phase / swingEnd
		return -math.cos(math.pi * u), math.sin(math.pi * u)
	end
	return 1 - 2 * (phase - swingEnd) / (TWO_PI - swingEnd), 0
end

-- Avance du pied gauche sur le droit (-1..1) à la phase donnée : lacet du bassin et du buste.
local function bipedStepAhead(phase: number, swingEnd: number): number
	local p = phase % TWO_PI
	local left = bipedFoot(p, swingEnd)
	local right = bipedFoot((p + math.pi) % TWO_PI, swingEnd)
	return (left - right) * 0.5
end

-- Pas planté / pas en arc pour chaque patte, puis IK. `grounded` = corps posé (sol, mur, plafond).
local function updateLegs(rec: Record, root: BasePart, dt: number, elapsed: number, air: number, swim: number, body: CFrame)
	local legs = rec.legs
	if #legs == 0 then
		return
	end
	local segmented = rec.segmented
	local segFrames = rec.segFrames
	if rec.distSq > IK_RANGE_SQ then
		-- Loin : pattes au repos, aucun raycast (une seule écriture, sauf anneaux qui bougent encore).
		for _, leg in ipairs(legs) do
			if leg.foot ~= nil or (segmented and rec.segMoved) then
				leg.foot = nil
				leg.stepping = false
				leg.planted = false
				leg.lastHome = nil
				leg.ground = 0
				leg.plane = 0
				leg.normal = Vector3.yAxis
				local frame = if segmented then segFrames[leg.index] or CFrame.identity else CFrame.identity
				for i, weld in ipairs(leg.upperWelds) do
					weld.C0 = frame * leg.upperRests[i]
				end
				for i, weld in ipairs(leg.lowerWelds) do
					weld.C0 = frame * leg.lowerRests[i]
				end
				for i, weld in ipairs(leg.footWelds) do
					weld.C0 = frame * leg.footRests[i]
				end
			end
		end
		return
	end

	if rec.biped then
		-- shortcut: pieds pilotés par la phase dans le repère du root (seule la hauteur vient du sol) : ~40 %
		-- de glissement au plafond de cadence. Passer à des appuis plantés (monde) si ça se voit en course.
		local reach, move, run = rec.bipedReach, rec.move, rec.run
		local grounded = air < 0.5 and swim < 0.5
		local swingEnd = TWO_PI * (1 - rec.duty)
		local liftAmp = (BIPED_LIFT + (BIPED_RUN_LIFT - BIPED_LIFT) * run) * reach * move
		local skew = BIPED_LIFT_SKEW + (BIPED_RUN_LIFT_SKEW - BIPED_LIFT_SKEW) * run
		local dir = rec.walkDir
		-- Déroulé talon -> pointe en avançant, inversé à reculons, nul en pas chassé.
		local strike = (BIPED_HEEL_STRIKE + (BIPED_RUN_HEEL_STRIKE - BIPED_HEEL_STRIKE) * run) * move * -dir.Z
		local toeOff = BIPED_TOE_OFF * move * -dir.Z
		-- Pas chassés raccourcis (les pieds ne se croisent pas) ; pente raide : pas plus courts (portée de l'IK).
		local along = Vector3.new(dir.X * BIPED_SIDE_STEP, 0, dir.Z)
		local stride = rec.stride * move * math.clamp(math.min(legs[1].normal.Y, legs[#legs].normal.Y), 0.6, 1)
		-- Saut : jambes tendues en montée et à la réception, genoux remontés au sommet.
		local tuck = 0.12 + 0.22 * math.clamp(1 - math.abs(rec.velocity.Y) / 40, 0, 1)
		local rootCFrame = root.CFrame
		local up = rootCFrame.UpVector
		local frame = rootCFrame * body
		local follow = math.min(1, dt * BIPED_GROUND_RATE)
		-- Sol de repos : le Humanoid tient le root à HipHeight + demi-hauteur au-dessus (sur le plat, un pied lit 0).
		local humanoid = rec.humanoid
		local floorY = if humanoid and humanoid.HipHeight > 0
			then -(humanoid.HipHeight + root.Size.Y * 0.5)
			else legs[1].hip.Y + legs[1].toe.Y + legs[1].sole.Y
		local fly, drag, t = rec.fly, rec.flyDrag, rec.last + rec.seed
		local trailFoot = body.Rotation * BIPED_TRAIL_FOOT
		for _, leg in ipairs(legs) do
			local home = leg.hip + leg.toe + leg.sole -- pointe du pied au repos : le contact au sol
			local phase = (rec.gait + (if leg.side > 0 then math.pi else 0)) % TWO_PI
			local step, lift, pitch = Vector3.zero, 0, 0
			local planeTarget, normalTarget = 0, Vector3.yAxis
			if grounded then
				local probeStep: Vector3
				if phase < swingEnd then
					local u = phase / swingEnd
					step = along * (-stride * math.cos(math.pi * u)) -- de l'arrière vers l'avant
					-- Sommet tôt : le talon remonte derrière, le genou passe devant, puis le pied redescend.
					lift = liftAmp * math.sin(math.pi * u ^ skew)
					pitch = strike * u * u - toeOff * (1 - u) * (1 - u) -- pointe tendue au décollage, relevée avant l'attaque
					probeStep = along * stride -- sol de l'atterrissage, anticipé pendant l'envol (marche franchie)
				else
					local k = (phase - swingEnd) / (TWO_PI - swingEnd)
					step = along * (stride * (1 - 2 * k)) -- recul à vitesse constante
					-- Talon posé puis pied à plat ; talon levé en fin d'appui.
					pitch = strike * math.max(0, 1 - 6 * k) - toeOff * math.max(0, (k - 0.55) / 0.45)
					probeStep = step
				end
				local probe = rootCFrame * (home + probeStep)
				local hit, hitNormal = groundBelow(rec, probe, frame * leg.hip, probe, up, reach)
				local hn = rootCFrame:VectorToObjectSpace(hitNormal)
				if hit and hn.Y > 0.5 then
					local q = rootCFrame:PointToObjectSpace(hit)
					-- Plan ramené à x = z = 0 : constant sur une pente uniforme, le lissage ne traîne pas derrière le pied.
					planeTarget = q.Y - floorY + (hn.X * q.X + hn.Z * q.Z) / hn.Y
					normalTarget = hn
				end
			else
				-- Saut : une jambe devant. Nage : battements alternés. Pointes tendues.
				step = Vector3.new(0, 0, -reach * (0.16 * leg.side * air + 0.25 * swim * math.sin(phase)))
				lift = reach * tuck * air
				pitch = -(0.35 * air + 0.4 * swim)
			end
			leg.plane += (planeTarget - leg.plane) * follow
			leg.normal = leg.normal:Lerp(normalTarget, follow)
			local n = leg.normal
			local contact = home + step
			leg.ground = math.clamp(leg.plane - (n.X * contact.X + n.Z * contact.Z) / n.Y, -BIPED_MAX_DROP * reach, BIPED_MAX_RISE * reach)
			contact += Vector3.new(0, leg.ground + lift, 0)
			-- Pied épousant la pente ; talon levé (pitch < 0) : pivot sur la pointe ; pointe levée : sur la cheville.
			local slopePitch = math.clamp(math.atan2(n.Z, n.Y), -BIPED_FOOT_MAX_SLOPE, BIPED_FOOT_MAX_SLOPE)
			local slopeRoll = math.clamp(-math.atan2(n.X, n.Y), -0.35, 0.35)
			local pivot = CFrame.Angles(slopePitch + math.min(0, pitch), 0, slopeRoll)
			local ankle = contact - pivot:VectorToWorldSpace(leg.sole)
			local footRot = if pitch > 0 then CFrame.Angles(slopePitch + pitch, 0, slopeRoll) else pivot
			if fly > 0.001 then
				-- Vol : jambes pendantes qui pédalent en stationnaire (repère du root : elles pendent),
				-- traînées le long du corps couché à pleine vitesse (repère du corps), pointes tendues.
				local pedal = math.sin(t * BIPED_FLY_DANGLE_RATE + leg.side * 1.3)
				local hang = home + Vector3.new(0, reach * (0.12 + 0.05 * pedal), reach * (0.1 + 0.12 * pedal))
				local trail = body * (home + Vector3.new(0, reach * 0.05, reach * (0.12 + 0.03 * pedal)))
				local flyRot = BIPED_HANG_FOOT:Lerp(trailFoot, drag)
				ankle = ankle:Lerp(hang:Lerp(trail, drag) - flyRot:VectorToWorldSpace(leg.sole), fly)
				footRot = footRot:Lerp(flyRot, fly)
			end
			leg.foot = contact -- non nil : le retour au repos hors portée s'appliquera
			solveLeg(leg, body:PointToObjectSpace(ankle), body, footRot)
		end
		return
	end

	-- Hanches dans le repère du CORPS (incliné / tassé) ; sondes du sol selon le vrai haut du root.
	local rootCFrame = root.CFrame * body
	local rootPosition = rootCFrame.Position
	local rootUp = root.CFrame.UpVector
	local rootBack = -root.CFrame.LookVector
	local grounded = air < 0.5 and swim < 0.5
	local velocity = rec.velocity
	local omega = rec.omega
	local busy0, busy1 = 0, 0
	for _, leg in ipairs(legs) do
		if leg.stepping then
			if leg.group == 0 then
				busy0 += 1
			else
				busy1 += 1
			end
		end
	end

	for _, leg in ipairs(legs) do
		local reach = leg.a + leg.b
		-- Corps segmenté : la patte suit SON anneau (repère, haut et vitesse propres).
		local legBody = if segmented then segFrames[leg.index] or body else body
		local frame = if segmented then root.CFrame * legBody else rootCFrame
		local up = if segmented then frame.UpVector else rootUp
		local back = if segmented then -frame.LookVector else rootBack
		local hipWorld = frame * leg.hip
		local homeWorld = frame * (leg.hip + leg.toe)
		local lastHome = leg.lastHome
		leg.lastHome = homeWorld
		if lastHome and elapsed > 0 and elapsed < 0.5 and (homeWorld - lastHome).Magnitude < reach * 6 then
			-- PNJ : Root ancrée répliquée par à-coups -> lissage lent, comme rec.velocity.
			local rate = if rec.player then 12 else 5
			leg.homeVel = leg.homeVel:Lerp((homeWorld - lastHome) / elapsed, math.min(1, dt * rate))
		else
			leg.homeVel = Vector3.zero
		end
		local current: Vector3

		if not grounded then
			-- En vol : pattes pendantes, traînées vers l'arrière. À la nage : les tripodes rament en alternance.
			local stroke = if swim > 0.01 then math.sin(rec.gait + leg.group * math.pi) * reach * 0.4 * swim else 0
			local tucked = homeWorld:Lerp(hipWorld, 0.3) - up * (reach * 0.35 * air) + back * (reach * 0.25 * air + stroke)
			current = (leg.foot or tucked):Lerp(tucked, math.min(1, dt * 12))
			leg.stepping = false
			leg.planted = false
		elseif leg.stepping then
			leg.stepT += dt / leg.stepDuration
			local t = math.min(1, leg.stepT)
			local ease = t * t * (3 - 2 * t)
			current = leg.stepFrom:Lerp(leg.stepTo, ease) + up * (math.sin(math.pi * t) * leg.stepArc)
			if t >= 1 then
				leg.stepping = false
				leg.planted = true
				current = leg.stepTo
				if leg.group == 0 then
					busy0 -= 1
				else
					busy1 -= 1
				end
			end
		else
			-- Bord / trou : la patte agrippe la lèvre plus près du corps.
			local ground = groundBelow(rec, homeWorld, hipWorld, hipWorld, up, reach)
				or groundBelow(rec, homeWorld:Lerp(hipWorld, 0.5), hipWorld, hipWorld, up, reach)
			local foot = leg.foot
			if not ground and foot and leg.planted and (foot - hipWorld).Magnitude <= reach then
				-- Sonde ratée (relief, bord) mais pied encore à portée : il reste planté au lieu de flotter.
				current = foot
			elseif not ground then
				-- Rien à portée : la patte pend dans le vide.
				local hang = homeWorld:Lerp(hipWorld, 0.3) - up * (reach * 0.3)
				current = (foot or hang):Lerp(hang, math.min(1, dt * 8))
				leg.planted = false
			elseif not foot then
				current = ground
				leg.planted = true
			else
				current = foot
				local stepTarget: Vector3? = nil
				local duration, arc = 0, 0
				if not leg.planted then
					-- Atterrissage (après un saut, la nage ou un vide) : pas immédiat, hors cadence des tripodes.
					stepTarget, duration, arc = ground, 0.08, reach * 0.1
				else
					local offset = ground - foot
					local along = offset:Dot(up)
					local planar = offset - up * along
					local drift = planar.Magnitude
					if drift > reach * 6 then
						current = ground -- téléportation / réapparition : on replante directement
					else
						-- Vitesse du point d'attache : translation + rotation du corps (virage sur place).
						local homeVelocity = if segmented
							then leg.homeVel
							else velocity + omega:Cross(homeWorld - rootPosition)
						homeVelocity -= up * homeVelocity:Dot(up)
						local homeSpeed = homeVelocity.Magnitude
						local moving = homeSpeed > 0.4
						local stride = if moving
							then math.clamp(homeSpeed * 0.11, reach * 0.5, reach)
							else reach * STEP_IDLE * 2
						local stepDistance = stride * 0.5
						local heading = if moving then homeVelocity / homeSpeed else Vector3.zero
						-- En marche, seul le retard compte : un pied posé devant attend que le corps le dépasse.
						local late = if moving
							then planar:Dot(heading) > stepDistance or drift > stride
							else drift > stepDistance
						-- Patte trop tendue : elle part tout de suite, sans attendre l'autre tripode (sinon elle traîne).
						local overstretched = (foot - hipWorld).Magnitude > reach * REACH_STRETCH
						-- Tripodes : l'autre groupe doit être posé. Corps segmenté : seulement les voisines (vague).
						local free = (if leg.group == 0 then busy1 else busy0) == 0
						if segmented then
							free = true
							for _, other in ipairs(leg.neighbors) do
								if other.stepping then
									free = false
									break
								end
							end
						end
						if overstretched or ((late or math.abs(along) > reach * 0.6) and free) then
							-- Le pied se pose une demi-foulée DEVANT l'endroit où sera la hanche à l'atterrissage.
							-- À l'arrêt, pas de recalage : plus vif chez le joueur (les 2 tripodes posés en ~0,2 s).
							duration = if moving
								then math.clamp(stride * STRIDE_TIME / homeSpeed, STEP_MIN_DURATION, STEP_MAX_DURATION)
								elseif rec.player then 0.1
								else 0.16
							local travel = homeVelocity * duration
							local landingHip = hipWorld + travel
							local landingHome = homeWorld + travel
							local aim = landingHome + heading * stepDistance
							-- Portée jugée depuis la hanche À L'ATTERRISSAGE ; repli progressif vers le repos prévu,
							-- jamais directement sous la hanche actuelle (le pied retomberait déjà en retard).
							local target = groundBelow(rec, aim, hipWorld, landingHip, up, reach)
								or groundBelow(rec, aim:Lerp(landingHome, 0.5), hipWorld, landingHip, up, reach)
								or groundBelow(rec, landingHome, hipWorld, landingHip, up, reach)
								or ground
							if (target - foot).Magnitude > reach * 0.08 then
								stepTarget = target
								arc = math.clamp(drift * 0.45, reach * 0.12, reach * 0.45)
									+ math.max(0, (target - foot):Dot(up))
							end
						end
					end
				end
				if stepTarget then
					leg.stepFrom = foot
					leg.stepTo = stepTarget
					leg.stepT = 0
					leg.stepDuration = duration
					leg.stepArc = arc
					leg.stepping = true
					if leg.group == 0 then
						busy0 += 1
					else
						busy1 += 1
					end
				end
			end
		end
		leg.foot = current
		solveLeg(leg, frame:PointToObjectSpace(current), legBody)
	end
end

-- Point (et normale) à la distance `d` derrière le meneur, le long du chemin de la tête.
local function trailPoint(rec: Record, leader: Vector3, up: Vector3, d: number): (Vector3, Vector3)
	local prev, prevUp = leader, up
	local trail, ups = rec.trailPos, rec.trailUp
	for k = 1, #trail do
		local point, pointUp = trail[k], ups[k]
		local len = (point - prev).Magnitude
		if d <= len then
			local t = if len > 1e-6 then d / len else 0
			return prev:Lerp(point, t), prevUp:Lerp(pointUp, t)
		end
		d -= len
		prev, prevUp = point, pointUp
	end
	-- Au-delà du chemin mémorisé : prolongé tout droit.
	local before = if #trail >= 2 then trail[#trail - 1] else leader
	local direction = prev - before
	return (if direction.Magnitude > 1e-6 then prev + direction.Unit * d else prev), prevUp
end

-- Follow-the-leader : l'anneau 1 est rigide avec le root (la tête mène), chaque anneau suivant se
-- place là où est passée la tête, orienté le long du chemin (il prend les coins mur/sol un par un).
local function updateSegments(rec: Record, root: BasePart, fresh: boolean)
	local rootCFrame = root.CFrame
	local leaderRest = rec.segLeader
	local leader = rootCFrame * leaderRest
	local up = rootCFrame.UpVector
	local trail, ups = rec.trailPos, rec.trailUp
	local spacing = rec.trailSpacing
	local count = rec.segCount
	local dist = rec.segDist
	local length = dist[count]
	local lastRoot = rec.segRoot
	rec.segRoot = rootCFrame
	rec.segMoved = fresh or lastRoot == nil or not rootCFrame:FuzzyEq(lastRoot, 1e-4)
	if not rec.segMoved then
		return -- immobile : anneaux inchangés
	end
	if fresh or #trail == 0 or (leader - trail[1]).Magnitude > length then
		for _, leg in ipairs(rec.legs) do
			leg.lastHome = nil -- pas de pic de vitesse mesurée au recalage
		end
		-- Apparition / retour dans le champ / téléportation : corps droit derrière la tête.
		table.clear(trail)
		table.clear(ups)
		local back = -rootCFrame.LookVector
		for k = 1, rec.trailCap do
			trail[k] = leader + back * (k * spacing)
			ups[k] = up
		end
	else
		-- Marche arrière : la tête recule sur son propre chemin -> on le raccourcit devant et on le
		-- prolonge derrière (le corps est repoussé le long du chemin au lieu de se replier).
		while #trail >= 2 and (leader - trail[1]):Dot(trail[1] - trail[2]) < 0 do
			table.remove(trail, 1)
			table.remove(ups, 1)
			local last = trail[#trail]
			local before = if #trail >= 2 then trail[#trail - 1] else leader
			local direction = last - before
			trail[#trail + 1] = if direction.Magnitude > 1e-6 then last + direction.Unit * spacing else last
			ups[#ups + 1] = ups[#ups]
		end
	end
	if (leader - trail[1]).Magnitude >= spacing then
		table.insert(trail, 1, leader)
		table.insert(ups, 1, up)
		if #trail > rec.trailCap then
			trail[#trail] = nil
			ups[#ups] = nil
		end
	end
	local inverse = rootCFrame:Inverse()
	local frames = rec.segFrames
	frames[1] = CFrame.identity
	-- Chaîne RIGIDE : chaque anneau vise le chemin de la tête, mais reste à distance fixe du
	-- précédent et ne plie pas plus de SEGMENT_MAX_BEND par articulation (corps de scolopendre raide).
	local previousUp = up
	local previousPos = leader
	local previousDir = rootCFrame.LookVector
	for k = 2, count do
		local d = dist[k]
		local position, pointUp = trailPoint(rec, leader, up, d)
		local toPrevious = previousPos - position
		local tangent = if toPrevious.Magnitude > 1e-5 then toPrevious.Unit else previousDir
		local bend = math.acos(math.clamp(previousDir:Dot(tangent), -1, 1))
		if bend > SEGMENT_MAX_BEND then
			local axis = previousDir:Cross(tangent)
			tangent = if axis.Magnitude > 1e-5
				then CFrame.fromAxisAngle(axis.Unit, SEGMENT_MAX_BEND) * previousDir
				else previousDir
		end
		position = previousPos - tangent * (d - dist[k - 1])
		previousPos, previousDir = position, tangent
		-- Normale rendue ⟂ au corps (sinon lookAt vrille sur une arête mur/sol).
		local ortho = pointUp - tangent * pointUp:Dot(tangent)
		pointUp = if ortho.Magnitude > 1e-3 then ortho.Unit else previousUp
		previousUp = pointUp
		local world = CFrame.lookAt(position, position + tangent, pointUp)
		frames[k] = inverse * world * CFrame.new(-(leaderRest + Vector3.new(0, 0, d)))
	end
end

-- Pose du corps (repère du root) : hauteur + tangage + roulis repris du plan des pieds posés.
-- Renvoie aussi le buste relatif au corps (homme-insecte : contre-rotation ; sinon identité).
local function updateBody(rec: Record, root: BasePart, dt: number): (CFrame, CFrame)
	if rec.biped then
		if rec.distSq > IK_RANGE_SQ then
			-- Hors portée IK : jambes au repos, corps aussi.
			rec.bodyHeight, rec.bodyPitch, rec.bodyRoll = 0, 0, 0
			return CFrame.identity, CFrame.identity
		end
		-- Sans lissage (move, run et sol le sont déjà) : le rebond suit chaque pas.
		local reach, gait, run, arms = rec.bipedReach, rec.gait, rec.run, rec.arms
		local ground = 1 - math.max(rec.air, rec.swim) -- en l'air / dans l'eau : pas de cycle de marche
		local move = rec.move * ground
		local swingEnd = TWO_PI * (1 - rec.duty)
		-- +1 : poids sur le pied gauche (milieu de son appui), -1 : sur le droit.
		local stance = math.cos(gait - math.pi - swingEnd * 0.5)
		-- Marche : point haut à mi-appui ; course : point bas à mi-appui, haut pendant le vol.
		local bob = (BIPED_BOB - (BIPED_RUN_BOB + BIPED_BOB) * run) * (2 * stance * stance - 1) * move
		-- Bassin abaissé vers le pied le plus bas (pente, marche) : sols du frame précédent (updateLegs passe après).
		local drop = 0
		for _, leg in ipairs(rec.legs) do
			drop = math.min(drop, leg.ground)
		end
		local land = rec.land * rec.land * (3 - 2 * rec.land)
		-- Vie à l'arrêt : respiration et appui qui passe lentement d'une jambe à l'autre.
		local t = rec.last + rec.seed
		local idle = (1 - rec.move) * ground
		local breath = math.sin(t * BIPED_BREATH_RATE) * idle
		local shift = math.sin(t * BIPED_SHIFT_RATE) * idle
		local walkHeight = drop
			- reach * (BIPED_CROUCH + (BIPED_WALK_CROUCH + (BIPED_RUN_CROUCH - BIPED_WALK_CROUCH) * run) * move - bob + BIPED_LAND_SQUASH * land)
			+ reach * BIPED_BREATH * breath
		-- Penché : course + démarrage / freinage + réception + voûte d'espèce, plafonné.
		local walkPitch = math.clamp(
			-((BIPED_LEAN + (BIPED_RUN_LEAN - BIPED_LEAN) * run) * move * math.max(0, -rec.walkDir.Z) + BIPED_BRAKE_LEAN * rec.moveGap * ground * (1 - land) + BIPED_LAND_PITCH * land + arms.hunch),
			-BIPED_MAX_LEAN,
			BIPED_MAX_BACK_LEAN
		)
		local sway = (1 - 0.6 * run) * move * stance
		local swayRoll = BIPED_ROLL * sway + BIPED_SHIFT_ROLL * shift
		-- Virage : tout le corps penche vers l'intérieur (omega.Y > 0 = virage à gauche, roulis > 0 = vers -X).
		local v = rec.velocity
		local hspeed = math.sqrt(v.X * v.X + v.Z * v.Z)
		local bank = math.clamp(rec.omega.Y * hspeed * BIPED_BANK, -BIPED_MAX_BANK, BIPED_MAX_BANK) * ground
		-- Hanche gauche en avant avec le pied gauche (lacet > 0 avance le côté +X) ; le buste suit en retard.
		local yaw = -BIPED_HIP_YAW * move * bipedStepAhead(gait, swingEnd)
		local chestYaw = BIPED_CHEST_TWIST * BIPED_HIP_YAW * move * bipedStepAhead(gait - BIPED_LAG, swingEnd)
		-- Vol : couché avec la vitesse, redressé en montée, plongé en piqué, penché dans les virages.
		local fly = rec.fly
		local flyPitch, flyRoll, flyHeight, drag = 0, 0, 0, rec.flyDrag
		if fly > 0.001 then
			flyPitch = math.clamp(
				-(BIPED_FLY_HOVER_LEAN + (BIPED_FLY_LEAN - BIPED_FLY_HOVER_LEAN) * drag) + BIPED_FLY_CLIMB * rec.flyClimb,
				-BIPED_FLY_MAX_PITCH,
				0.3
			)
			flyRoll = math.clamp(rec.omega.Y * hspeed * BIPED_FLY_BANK, -BIPED_FLY_MAX_BANK, BIPED_FLY_MAX_BANK)
			flyHeight = reach * BIPED_FLY_BOB * math.sin(t * BIPED_FLY_BOB_RATE) * (1 - drag)
		end
		local walk = 1 - fly
		rec.bodyHeight = walkHeight * walk + flyHeight * fly
		-- Marche : 40 % du penché au bassin, 60 % au buste. Vol : tout le corps pivote, le buste se cambre.
		local pelvisPitch = walkPitch * 0.4 * walk + flyPitch * fly
		local chestPitch = (walkPitch * 0.6 + BIPED_BREATH_PITCH * breath) * walk + BIPED_FLY_ARCH * drag * fly
		rec.bodyPitch = pelvisPitch + chestPitch
		rec.bodyRoll = (swayRoll + bank) * walk + flyRoll * fly
		local toWaist, fromWaist = CFrame.new(rec.waist), CFrame.new(-rec.waist)
		local pelvis = CFrame.new(-reach * (BIPED_SWAY * sway + BIPED_SHIFT * shift) * walk, rec.bodyHeight, 0)
			* toWaist
			* CFrame.fromEulerAnglesYXZ(pelvisPitch, yaw * walk, rec.bodyRoll)
			* fromWaist
		-- Buste : contre-rotation (épaules opposées aux hanches), épaules presque à plat (le virage, lui, reste).
		local chest = toWaist * CFrame.fromEulerAnglesYXZ(chestPitch, chestYaw * walk, -swayRoll * 0.7 * walk) * fromWaist
		return pelvis, chest
	end
	local targetHeight, targetPitch, targetRoll = 0, 0, 0
	local legs = rec.legs
	if #legs > 0 and not rec.segmented and rec.distSq <= IK_RANGE_SQ and rec.air < 0.5 and rec.swim < 0.5 then
		-- Moins de 3 pieds posés (tripode levé) : on garde la pose au lieu de retomber à plat.
		targetHeight, targetPitch, targetRoll = rec.bodyHeight, rec.bodyPitch, rec.bodyRoll
		local rootCFrame = root.CFrame
		local n, stepping, reachSum = 0, 0, 0
		local sx, sz, sy, sxx, szz, sxz, sxy, szy = 0, 0, 0, 0, 0, 0, 0, 0
		for _, leg in ipairs(legs) do
			local foot = leg.foot
			if leg.stepping then
				stepping += 1
			elseif foot and leg.planted then
				-- Écart vertical du pied par rapport à son appui de repos (positif = sol plus haut).
				local home = leg.hip + leg.toe
				local dy = rootCFrame:PointToObjectSpace(foot).Y - home.Y
				n += 1
				reachSum += leg.a + leg.b
				sx += home.X
				sz += home.Z
				sy += dy
				sxx += home.X * home.X
				szz += home.Z * home.Z
				sxz += home.X * home.Z
				sxy += home.X * dy
				szy += home.Z * dy
			end
		end
		if n >= 3 then
			-- Plan des moindres carrés dy = a + slopeX*x + slopeZ*z (ajustement conjoint : sans faux roulis
			-- quand un seul tripode est posé et que x et z de ses pieds sont corrélés).
			local reach = reachSum / n
			local mx, mz, my = sx / n, sz / n, sy / n
			local cxx, czz, cxz = sxx / n - mx * mx, szz / n - mz * mz, sxz / n - mx * mz
			local cxy, czy = sxy / n - mx * my, szy / n - mz * my
			local det = cxx * czz - cxz * cxz
			local slopeX, slopeZ = 0, 0
			if math.abs(det) > 1e-6 then
				slopeX = (czz * cxy - cxz * czy) / det
				slopeZ = (cxx * czy - cxz * cxy) / det
			else
				slopeX = if cxx > 1e-4 then cxy / cxx else 0
				slopeZ = if czz > 1e-4 then czy / czz else 0
			end
			targetRoll = math.clamp(math.atan(slopeX) * BODY_TILT, -BODY_MAX_TILT, BODY_MAX_TILT)
			targetPitch = math.clamp(-math.atan(slopeZ) * BODY_TILT, -BODY_MAX_TILT, BODY_MAX_TILT)
			-- Moitié de l'écart moyen des pieds + léger tassement quand des pattes sont levées.
			targetHeight = math.clamp(my * 0.5 - reach * 0.06 * stepping / #legs, -reach * 0.2, reach * 0.2)
		end
	end
	-- Hors portée IK : les pattes reviennent au repos d'un coup, le corps aussi (sinon ils se décollent).
	local alpha = if rec.distSq > IK_RANGE_SQ then 1 else math.min(1, dt * BODY_STIFFNESS)
	rec.bodyHeight += (targetHeight - rec.bodyHeight) * alpha
	rec.bodyPitch += (targetPitch - rec.bodyPitch) * alpha
	rec.bodyRoll += (targetRoll - rec.bodyRoll) * alpha
	-- Rotation autour du sol sous l'insecte : sur une pente, tête et pinces restent à leur hauteur de repos.
	local p = rec.pivotY
	return CFrame.new(0, rec.bodyHeight + p, 0) * CFrame.Angles(rec.bodyPitch, 0, rec.bodyRoll) * CFrame.new(0, -p, 0), CFrame.identity
end

-- Rotation du cou (repère du corps). Joueur local seulement : la caméra des autres n'est pas connue ici.
local function updateHead(rec: Record, root: BasePart, body: CFrame, dt: number): CFrame
	local neck = rec.neck
	if not neck then
		return CFrame.identity
	end
	local targetYaw, targetPitch = 0, 0
	local camera = workspace.CurrentCamera
	if camera and rec.player ~= nil and rec.player == Players.LocalPlayer then
		local look = (root.CFrame * body):VectorToObjectSpace(camera.CFrame.LookVector)
		local yaw = math.atan2(-look.X, -look.Z)
		-- Caméra face à l'insecte (|yaw| -> pi) : la tête revient droite au lieu de basculer d'un côté à l'autre.
		local horizontal = math.sqrt(look.X * look.X + look.Z * look.Z)
		-- Caméra quasi alignée sur le haut du corps (mur, vue du dessus) : lacet indéfini, la tête reste droite.
		local fade = math.clamp((2.6 - math.abs(yaw)) / 0.8, 0, 1) * math.clamp((horizontal - 0.2) / 0.3, 0, 1)
		local pitch = math.atan2(look.Y, horizontal)
		targetYaw = math.clamp(yaw * HEAD_FOLLOW, -HEAD_MAX_YAW, HEAD_MAX_YAW) * fade
		targetPitch = math.clamp(pitch * HEAD_FOLLOW, -HEAD_MAX_PITCH, HEAD_MAX_PITCH) * fade
	elseif rec.biped then
		-- Homme-insecte vu par les autres : le regard balaie lentement les alentours à l'arrêt.
		local t, still = rec.last + rec.seed, 1 - rec.move
		targetYaw = BIPED_LOOK * math.sin(t * 0.29) * still
		targetPitch = 0.3 * BIPED_LOOK * math.sin(t * 0.41) * still
	end
	local alpha = math.min(1, dt * HEAD_RATE)
	rec.headYaw += (targetYaw - rec.headYaw) * alpha
	rec.headPitch += (targetPitch - rec.headPitch) * alpha
	-- Homme-insecte : la tête garde l'horizon quand le buste se penche (et regarde devant en vol couché).
	local level = if rec.biped then math.clamp(rec.bodyPitch * (0.5 + 0.25 * rec.fly), -0.9, 0.3) else 0
	return CFrame.new(neck) * CFrame.fromEulerAnglesYXZ(rec.headPitch - level, rec.headYaw, 0) * CFrame.new(-neck)
end

local function animate(rec: Record, root: BasePart, humanoid: Humanoid, now: number)
	local elapsed = now - rec.last
	local dt = math.clamp(elapsed, 0, 0.1)
	rec.last = now
	local t = now + rec.seed
	local count = rec.count
	local welds = rec.welds
	local rests = rec.rests

	if rec.whole then
		-- Oeuf / cocon : quelque chose vit là-dedans.
		local rock = CFrame.Angles(math.sin(t * 1.3) * 0.025, 0, math.sin(t * 0.9) * 0.02)
			+ Vector3.new(0, math.sin(t * 2.2) * 0.015 * rec.scale, 0)
		for i = 1, count do
			welds[i].C0 = rock * rests[i]
		end
		return
	end

	local position = root.Position
	local speed: number
	if rec.player then
		rec.velocity = root.AssemblyLinearVelocity
		speed = rec.velocity.Magnitude
		if rec.biped then
			-- Bipède : vitesse dans le plan du root (un tremblement vertical à l'arrêt ne fait pas marcher).
			local v = root.CFrame:VectorToObjectSpace(rec.velocity)
			speed = math.sqrt(v.X * v.X + v.Z * v.Z)
			if speed > 0.3 * rec.bipedReach then
				-- Sens de marche : recul / pas chassé en caméra verrouillée ; lissé (virages, demi-tour sans NaN).
				rec.walkDir = rec.walkDir:Lerp(Vector3.new(v.X, 0, v.Z) / speed, math.min(1, dt * 8))
			end
		end
	else
		-- Root ancrée : vitesse = déplacement lissé (la réplication arrive par à-coups).
		local lastPos = rec.lastPos
		rec.lastPos = position
		if lastPos and elapsed > 0 and elapsed < 0.5 then
			local delta = (position - lastPos) / elapsed
			local measured = delta.Magnitude
			if measured < MAX_SPEED then
				rec.speed += (measured - rec.speed) * math.min(1, dt * 5)
				rec.velocity = rec.velocity:Lerp(delta, math.min(1, dt * 5))
			end
		end
		speed = rec.speed
	end
	-- Vitesse angulaire déduite de la rotation (un grimpeur a AssemblyAngularVelocity = 0, une PNJ est ancrée).
	local rotation = root.CFrame.Rotation
	local lastRot = rec.lastRot
	local fresh = lastRot == nil -- premier frame ou retour dans le champ
	rec.lastRot = rotation
	if lastRot and elapsed > 0 and elapsed < 0.5 then
		local axis, angle = (lastRot:Inverse() * rotation):ToAxisAngle()
		local rate = angle / elapsed
		if rate < 30 then
			local measured = if angle > 1e-5 then lastRot:VectorToWorldSpace(axis) * rate else Vector3.zero
			rec.omega = rec.omega:Lerp(measured, math.min(1, dt * 10))
		end
	end
	local waterLevel = frameWaterLevel
	-- Bipède (homme-insecte) : nage dès le ventre (même point que SwimController).
	local floatY = position.Y - (if rec.biped then root.Size.Y * 0.25 else 0)
	local swimming = waterLevel ~= nil and floatY < waterLevel and isInPondZone(position)
	local airborne = false
	-- "Flying" : posé par WildInsectService (PNJ, répliqué) ou par FlightController (joueur local seulement).
	local flyingTag = rec.character:GetAttribute("Flying") == true
	if not swimming and rec.player then
		local state = humanoid:GetState()
		-- UpVector : un grimpeur collé à un mur est aussi en "Freefall", mais penché. Le vol (jamais en grimpant)
		-- passe outre : roulis + tangage du root en virage piqué frôlent la limite.
		airborne = flyingTag or ((state == FREEFALL or state == JUMPING) and root.CFrame.UpVector.Y > 0.8)
	elseif not swimming and flyingTag then
		airborne = true -- PNJ volant (WildInsectService) : ailes battantes, pattes pendantes
	end

	if rec.biped then
		-- Vol : étiquette "Flying" ; autres joueurs (étiquette non répliquée) : en l'air depuis un moment sans
		-- tomber comme une pierre (le vol annule la gravité).
		rec.airTime = if airborne then rec.airTime + dt else 0
		local flying = airborne
			and rec.canFly
			and (flyingTag or (rec.player ~= Players.LocalPlayer and rec.airTime > BIPED_FLY_AFTER and rec.velocity.Y > -BIPED_FLY_MAX_FALL))
		rec.fly += ((if flying then 1 else 0) - rec.fly) * math.min(1, dt * BIPED_FLY_BLEND)
		if rec.fly > 0.001 then
			-- Le corps suit la vitesse avec inertie : couché quand on fonce, droit en stationnaire.
			local v = root.CFrame:VectorToObjectSpace(rec.velocity)
			local full = BIPED_FLY_FULL * rec.bipedReach
			local follow = math.min(1, dt * BIPED_FLY_FOLLOW)
			rec.flyDrag += (math.clamp(-v.Z / full, 0, 1) - rec.flyDrag) * follow
			rec.flyClimb += (math.clamp(rec.velocity.Y / full, -1, 1) - rec.flyClimb) * follow
		else
			rec.flyDrag, rec.flyClimb = 0, 0
		end
		-- Réception d'un saut : tassement proportionnel à la vitesse de chute max.
		if airborne then
			rec.fall = math.max(rec.fall, -rec.velocity.Y)
		else
			if rec.fall > BIPED_LAND_MIN_FALL and not swimming then
				rec.land = math.min(1, rec.fall / BIPED_LAND_FULL_FALL)
			end
			rec.fall = 0
		end
		rec.land = math.max(0, rec.land - dt / BIPED_LAND_TIME)
	end

	local alpha = math.min(1, dt * 10)
	rec.air += ((if airborne then 1 else 0) - rec.air) * alpha
	rec.swim += ((if swimming then 1 else 0) - rec.swim) * alpha
	local moveTarget = if airborne then 0 else math.min(1, speed / 3)
	-- Joueur qui s'arrête : le cycle retombe en ~0,1 s (départ inchangé).
	local moveRate = if rec.player and moveTarget < rec.move then 20 else 10
	if rec.biped then
		-- Bipède : zone morte (rafale, micro-glissade), départ vif, arrêt net.
		moveTarget = if airborne then 0 else math.clamp((speed - BIPED_DEADZONE) / 3, 0, 1)
		rec.moveGap = if airborne then 0 else moveTarget - rec.move
		moveRate = if moveTarget < rec.move then BIPED_STOP_RATE else BIPED_START_RATE
	end
	rec.move += (moveTarget - rec.move) * math.min(1, dt * moveRate)
	local air, swim, move = rec.air, rec.swim, rec.move

	local gaitRate = if swimming then 4 + speed * 0.5 else math.min(6 + speed * 0.8, 22)
	if rec.biped and not swimming then
		local reach = rec.bipedReach
		local run = math.clamp((speed / reach - BIPED_RUN_FROM) / (BIPED_RUN_FULL - BIPED_RUN_FROM), 0, 1)
		rec.run += (run - rec.run) * alpha
		local stride = (BIPED_STRIDE + (BIPED_RUN_STRIDE - BIPED_STRIDE) * rec.run) * reach
		-- Cadence sans glissement (pied au sol BIPED_WALK_DUTY du cycle), plafonnée selon la vitesse relative à la jambe.
		local cadence = math.min(
			BIPED_WALK_DUTY * 0.5 * speed / stride,
			math.clamp(BIPED_CADENCE_PER_REACH * speed / reach, BIPED_MIN_CADENCE_CAP, BIPED_MAX_CADENCE)
		)
		-- Au plafond : appui raccourci pour que le pied posé recule à la vitesse du corps (lissé : la vitesse
		-- répliquée des autres joueurs est bruitée).
		local duty = if speed > 0.1
			then math.clamp(2 * cadence * stride / speed, BIPED_MIN_DUTY, BIPED_WALK_DUTY)
			else BIPED_WALK_DUTY
		rec.duty += (duty - rec.duty) * alpha
		rec.stride = stride
		gaitRate = TWO_PI * cadence * move
	end
	rec.gait = (rec.gait + dt * gaitRate) % TWO_PI
	-- Pas de phase plafonné : évite le repliement (battement stroboscopique) à bas FPS.
	rec.wingPhase = (rec.wingPhase + math.min(dt * rec.wingRate, 1.2)) % TWO_PI
	local gait, wingPhase = rec.gait, rec.wingPhase

	-- Morsure : les mâchoires s'ouvrent (> 0) puis claquent au-delà du repos (< 0) et reviennent.
	-- Le corps recule un peu (armé) puis se détend vers l'avant au claquement et revient.
	local jawOpen = 0
	local lunge = 0
	local u = (now - rec.biteAt) / BITE_DURATION
	if u >= 0 and u < 1 then
		if u < 0.4 then
			jawOpen = 0.6 * u / 0.4
			lunge = -0.3 * u / 0.4
		elseif u < 0.55 then
			jawOpen = 0.6 - 0.85 * (u - 0.4) / 0.15
			lunge = -0.3 + 1.3 * (u - 0.4) / 0.15
		else
			jawOpen = -0.25 * (1 - (u - 0.55) / 0.45)
			lunge = 1 - (u - 0.55) / 0.45
		end
	end

	local body, waist = updateBody(rec, root, dt)
	local segmented = rec.segmented
	-- Pas de bond pour un corps segmenté : les anneaux suivent le chemin, la tête s'en décollerait.
	local lungeZ, lungePitch = 0, 0
	if lunge ~= 0 and not segmented then
		lungeZ = -lunge * BITE_LUNGE * rec.scale
		lungePitch = -lunge * BITE_DIP
		if rec.biped then
			-- Homme-insecte : le buste frappe, bassin et pieds restent en place.
			waist = CFrame.new(0, 0, lungeZ) * waist * CFrame.Angles(lungePitch, 0, 0)
		else
			body = CFrame.new(0, 0, lungeZ) * body * CFrame.Angles(lungePitch, 0, 0)
		end
	end
	if segmented then
		updateSegments(rec, root, fresh)
	end
	local segOf, segFrames = rec.segOf, rec.segFrames
	local chest = body * waist
	local headCf = chest * updateHead(rec, root, chest, dt)
	-- Parts fixes : réécrites seulement quand la pose bouge (sinon des centaines de C0 par frame et par insecte).
	local bodySig = Vector3.new(rec.bodyHeight + lungeZ, rec.bodyPitch + lungePitch, rec.bodyRoll)
	local headSig = Vector3.new(rec.headYaw, rec.headPitch, 0)
	local drawn = rec.drawnBody
	-- Seuil ~0.1° / 2 millièmes de studs : le lissage ne réécrit pas tout pour des écarts invisibles.
	-- Bipède proche : bassin / buste tournent, respirent et volent sans que bodySig le voie.
	local bodyPosed = drawn == nil or (bodySig - drawn).Magnitude > 2e-3 or (rec.biped and rec.distSq <= IK_RANGE_SQ)
	local headPosed = bodyPosed or (headSig - rec.drawnHead).Magnitude > 2e-3
	if bodyPosed then
		rec.drawnBody = bodySig
	end
	if headPosed then
		rec.drawnHead = headSig
	end
	local heads = rec.heads

	local kinds = rec.kinds
	local sides = rec.sides
	local indices = rec.indices
	local manyLegs = rec.manyLegs
	local localWind = if not swimming and frameWind.Magnitude > 0.5 then root.CFrame:VectorToObjectSpace(frameWind) else Vector3.zero
	local windStrength = math.clamp(localWind.Magnitude / 26, 0, 1)
	local windFlutter = math.sin(t * (7 + windStrength * 8)) * 0.09 * windStrength
	local windPitch = math.clamp(localWind.Z * 0.015, -0.32, 0.32)
	local windYaw = math.clamp(-localWind.X * 0.014, -0.28, 0.28)
	local swingEnd = TWO_PI * (1 - rec.duty)
	local pelvisIndex = rec.pelvisIndex
	local lastKind, lastSide, lastIndex = 0, 0, 0
	local rot = CFrame.identity
	for i = 1, count do
		local kind, side, index = kinds[i], sides[i], indices[i]
		local seg = segOf[i]
		if kind == K_STATIC and seg == 0 and not (if heads[i] then headPosed else bodyPosed) then
			continue
		end
		-- Les parts d'un même membre se suivent : la rotation n'est recalculée qu'au changement de membre.
		if kind ~= lastKind or side ~= lastSide or index ~= lastIndex then
			lastKind, lastSide, lastIndex = kind, side, index
			if kind == K_LEG then
				local phase: number
				if manyLegs then
					phase = gait + index * 0.8 + (if side > 0 then math.pi else 0)
				else
					phase = gait + (if (index + (if side > 0 then 1 else 0)) % 2 == 0 then 0 else math.pi)
				end
				-- Pied en avant quand swing > 0 ; levé pendant qu'il avance, posé pendant qu'il pousse.
				local swing = 0.4 * math.sin(phase) * move
				local lift = 0.28 * math.max(0, math.cos(phase)) * move
				if swim > 0.01 then
					-- Brasse : gauche et droite rament ensemble, les paires se décalent.
					swing = swing * (1 - swim) + (math.sin(gait + index * 1.1) * 0.55 - 0.15) * swim
					lift *= 1 - swim
				end
				-- En vol : pattes pendantes, traînées vers l'arrière.
				swing -= 0.3 * air
				lift -= 0.2 * air
				rot = CFrame.Angles(0, side * swing, side * lift)
			elseif kind == K_WING then
				local flap = air * (rec.biases[i] + 0.7 * math.sin(wingPhase + index * 0.7))
					+ (1 - air) * (rec.wingIdle * math.sin(t * 1.5) + windFlutter * 0.45)
				-- Déploiement (Y) appliqué AVANT le battement (Z) : d'où le produit dans cet ordre.
				rot = CFrame.Angles(0, 0, side * flap) * CFrame.Angles(0, rec.spreads[i] * air, 0)
			elseif kind == K_ELYTRON then
				rot = CFrame.Angles(0, 0, side * air * (0.45 + 0.04 * math.sin(wingPhase)))
					* CFrame.Angles(0, side * 0.75 * air, 0)
			elseif kind == K_ANTENNA then
				rot = CFrame.Angles(
					math.sin(t * 2.1 + side) * 0.08 + math.sin(gait * 2) * 0.08 * move + 0.2 * air + windPitch + windFlutter,
					side * math.sin(t * 1.4 + index) * 0.1 + windYaw,
					0
				)
			elseif kind == K_ABDOMEN then
				rot = CFrame.Angles(
					math.sin(t * 2.4) * 0.035 + math.sin(gait * 2) * 0.05 * move + 0.18 * air + math.sin(gait) * 0.1 * swim,
					math.sin(gait) * 0.04 * move,
					0
				)
			elseif kind == K_TAIL then
				local rx = math.sin(t * 1.6) * 0.05
				if rec.scorpion then
					-- La queue se recourbe en marchant et fouette vers l'avant avec la morsure.
					rx -= 0.08 * move + 0.7 * math.abs(jawOpen)
				end
				rot = CFrame.Angles(rx, math.sin(t * 1.1 + side * 1.3) * 0.06 + math.sin(gait) * 0.2 * swim, 0)
			elseif kind == K_JAW then
				rot = CFrame.Angles(0, -side * (0.04 + 0.04 * math.sin(t * 3.1) + jawOpen), 0)
			elseif kind == K_CLAW or kind == K_FOREARM then
				local armX, armZ, flex = 0, 0, 0
				if rec.biped then
					-- Homme-insecte : le bras avance quand le pied du même côté recule (+X = vers l'avant), en retard
					-- sur le buste ; l'avant-bras suit encore après (le coude fouette au lieu de bouger d'un bloc).
					local arms, run = rec.arms, rec.run
					local amp = -(arms.swing + (arms.runSwing - arms.swing) * run) * move
					local phase = gait + (if side > 0 then math.pi else 0) - 2 * BIPED_LAG
					local swing = amp * bipedFoot(phase % TWO_PI, swingEnd)
					local late = amp * bipedFoot((phase - BIPED_LAG) % TWO_PI, swingEnd)
					armX = swing + arms.carry * run * move
					armZ = side * arms.splay * move
					flex = (arms.elbow + (arms.runElbow - arms.elbow) * run) * move + 0.3 * math.max(0, late)
					local fly = rec.fly
					if fly > 0.001 then
						-- Vol : bras en balancier en stationnaire, plaqués (poings) ou en garde (faux, pinces) en vitesse.
						local drag = rec.flyDrag
						local balance = math.sin(t * 1.9 + side) * 0.1 * (1 - drag)
						armX += ((arms.hoverX + balance) * (1 - drag) + arms.flyX * drag - armX) * fly
						armZ += (side * (arms.hoverSplay * (1 - drag) + arms.flySplay * drag) - armZ) * fly
						flex += (arms.hoverElbow * (1 - drag) + arms.flyElbow * drag - flex) * fly
					end
				end
				rot = CFrame.Angles(math.sin(t * 1.3 + side) * 0.04 + 0.7 * jawOpen + armX, 0, armZ)
				if kind == K_FOREARM then
					-- Coude APRÈS l'épaule : plié en marchant, armé puis détendu à la frappe.
					local elbow = rec.elbows[i]
					rot = rot * CFrame.new(elbow) * CFrame.Angles(math.max(-0.1, flex + 0.6 * jawOpen), 0, 0) * CFrame.new(-elbow)
				end
			elseif kind == K_SEGMENT and segmented then
				rot = CFrame.identity -- la courbure vient du chemin de la tête
			elseif kind == K_SEGMENT then
				local wave = gait - index * 0.9
				local drive = move + swim
				rot = CFrame.Angles(
					math.sin(t * 2 - index * 0.5) * 0.03,
					math.sin(wave) * (0.2 * move + 0.3 * swim) + math.sin(t * 1.2 - index * 0.7) * 0.04,
					0
				) + Vector3.new(math.cos(wave) * 0.05 * rec.scale * math.min(1, drive), 0, 0)
			else
				rot = CFrame.identity
			end
		end
		welds[i].C0 = (if seg > 0 then segFrames[seg] elseif heads[i] then headCf elseif i == pelvisIndex then body else chest)
			* rests[i]
			* rot
	end
	updateLegs(rec, root, dt, elapsed, air, swim, body)
end

local function bindContainer(rec: Record, container: Instance?)
	local conn = rec.containerConn
	if conn then
		conn:Disconnect()
		rec.containerConn = nil
	end
	clearCache(rec) -- l'ancien conteneur est détruit : inutile de le remettre au repos
	rec.container = container
	rec.dirty = true
	local stage = if container then container:GetAttribute("Stage") else nil
	rec.wantWhole = stage == "Oeuf" or stage == "Cocon"
	if container then
		-- Les parts (et leurs Welds) arrivent par vagues à la réplication.
		rec.containerConn = container.DescendantAdded:Connect(function()
			rec.dirty = true
		end)
	end
end

-- FilterDescendantsInstances est copié à l'affectation : on le réaffecte à chaque changement.
local function refreshRayFilter()
	table.clear(rayFilter)
	for _, rec in records do
		table.insert(rayFilter, rec.character)
	end
	legRayParams.FilterDescendantsInstances = rayFilter
end

local function untrack(key: Instance)
	local rec = records[key]
	if not rec then
		return
	end
	records[key] = nil
	refreshRayFilter()
	if rec.charConn then
		rec.charConn:Disconnect()
	end
	if rec.containerConn then
		rec.containerConn:Disconnect()
	end
	if rec.attackConn then
		rec.attackConn:Disconnect()
	end
	clearCache(rec)
end

local function track(key: Instance, player: Player?, character: Model)
	untrack(key)
	local rec: Record = {
		player = player,
		character = character,
		nearSq = if player then NEAR_DISTANCE_SQ else NPC_NEAR_DISTANCE_SQ,
		farSq = if player then FAR_DISTANCE_SQ else NPC_FAR_DISTANCE_SQ,
		lastPos = nil,
		speed = 0,
		root = nil,
		humanoid = nil,
		container = nil,
		charConn = nil,
		containerConn = nil,
		attackConn = nil,
		dirty = true,
		whole = false,
		wantWhole = false,
		count = 0,
		welds = {},
		rests = {},
		kinds = {},
		sides = {},
		indices = {},
		spreads = {},
		biases = {},
		heads = {},
		neck = nil,
		bodyHeight = 0,
		bodyPitch = 0,
		bodyRoll = 0,
		pivotY = 0,
		headYaw = 0,
		headPitch = 0,
		drawnBody = nil,
		drawnHead = Vector3.zero,
		segmented = false,
		segCount = 0,
		segLeader = Vector3.zero,
		segDist = {},
		segOf = {},
		segFrames = {},
		trailPos = {},
		trailUp = {},
		trailSpacing = 0.1,
		trailCap = 0,
		segRoot = nil,
		segMoved = true,
		seed = math.random() * 10,
		last = os.clock(),
		odd = math.random() < 0.5, -- étale les mises à mi-cadence sur les deux frames
		gait = 0,
		wingPhase = 0,
		move = 0,
		air = 0,
		swim = 0,
		biteAt = -10,
		scale = 1,
		manyLegs = false,
		biped = false,
		bipedReach = 1,
		run = 0,
		duty = BIPED_WALK_DUTY,
		stride = 0,
		moveGap = 0,
		fall = 0,
		land = 0,
		arms = ARMS_FISTS,
		elbows = {},
		pelvisIndex = 0,
		waist = Vector3.zero,
		walkDir = Vector3.new(0, 0, -1),
		canFly = false,
		airTime = 0,
		fly = 0,
		flyDrag = 0,
		flyClimb = 0,
		scorpion = false,
		wingRate = 65,
		wingIdle = 0,
		legs = {},
		walkOnWater = false,
		distSq = 0,
		velocity = Vector3.zero,
		lastRot = nil,
		omega = Vector3.zero,
	}
	records[key] = rec
	refreshRayFilter()
	-- Changement de stade : le serveur détruit le conteneur et en crée un nouveau.
	rec.charConn = character.ChildAdded:Connect(function(child)
		if child.Name == CONTAINER_NAME then
			bindContainer(rec, child)
		end
	end)
	-- Morsure des AUTRES joueurs : DamageService date chaque coup sur la victime (attributs répliqués).
	-- shortcut: seuls les coups qui touchent un joueur sont visibles ; un attribut posé par
	-- CombatService sur l'attaquant couvrirait aussi les morsures dans le vide ou sur un animal.
	-- Une Maman PNJ date sa propre morsure (attribut "BiteAt") : une seule connexion pour les deux.
	rec.attackConn = character.AttributeChanged:Connect(function(name: string)
		if name == "BiteAt" then
			if player == nil then
				rec.biteAt = os.clock()
			end
			return
		elseif name ~= "LastAttackAt" then
			return
		end
		local attackerId = character:GetAttribute("LastAttackerUserId")
		if type(attackerId) ~= "number" then
			return
		end
		local attacker = Players:GetPlayerByUserId(attackerId)
		if attacker and attacker ~= Players.LocalPlayer then
			local attackerRec = records[attacker]
			if attackerRec then
				attackerRec.biteAt = os.clock()
			end
		end
	end)
	bindContainer(rec, character:FindFirstChild(CONTAINER_NAME))
end

local function onHeartbeat()
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	local cameraPosition = camera.CFrame.Position
	local now = os.clock()

	local waterLevel = workspace:GetAttribute("PondWaterLevel")
	frameWaterLevel = if type(waterLevel) == "number" then waterLevel else nil
	local windAttr = workspace:GetAttribute("WindVector")
	frameWind = if typeof(windAttr) == "Vector3" then windAttr else Vector3.zero
	if now >= nextZoneRefresh then
		nextZoneRefresh = now + ZONE_REFRESH_PERIOD
		pondZones = CollectionService:GetTagged("PondZone")
	end

	for _, rec in records do
		local character = rec.character
		local root = rec.root
		if not root or root.Parent ~= character then
			local found = character:FindFirstChild("HumanoidRootPart")
			root = if found and found:IsA("BasePart") then found else nil
			rec.root = root
		end
		local humanoid = rec.humanoid
		if not humanoid or humanoid.Parent ~= character then
			humanoid = character:FindFirstChildOfClass("Humanoid")
			rec.humanoid = humanoid
		end
		local container = rec.container
		if container and container.Parent ~= character then
			bindContainer(rec, nil)
			container = nil
		end
		-- Mort : on fige la pose (le serveur clone la carcasse de son côté).
		if not root or not humanoid or not container or humanoid.Health <= 0 then
			continue
		end

		local offset = root.Position - cameraPosition
		local distanceSq = offset.X * offset.X + offset.Y * offset.Y + offset.Z * offset.Z
		if distanceSq > rec.farSq then
			rec.lastPos = nil -- pas de pic de vitesse au retour dans le champ
			rec.lastRot = nil
			continue
		end
		rec.odd = not rec.odd
		if distanceSq > rec.nearSq and rec.odd then
			continue
		end

		local whole = rec.wantWhole
		if rec.dirty or whole ~= rec.whole or character:GetScale() ~= rec.scale then
			rebuild(rec, whole)
		end
		rec.distSq = distanceSq
		if rec.count > 0 or #rec.legs > 0 then
			animate(rec, root, humanoid, now)
		end
	end
end

local function onPlayerAdded(player: Player)
	player.CharacterAdded:Connect(function(character)
		track(player, player, character)
	end)
	player.CharacterRemoving:Connect(function(character)
		local rec = records[player]
		if rec and rec.character == character then
			untrack(player)
		end
	end)
	local character = player.Character
	if character then
		track(player, player, character)
	end
end

local function onNpcAdded(instance: Instance)
	if instance:IsA("Model") then
		track(instance, nil, instance)
	end
end

function InsectAnimationController.Start()
	if started then
		return
	end
	started = true

	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(untrack)
	for _, player in ipairs(Players:GetPlayers()) do
		onPlayerAdded(player)
	end

	CollectionService:GetInstanceAddedSignal(NPC_TAG):Connect(onNpcAdded)
	CollectionService:GetInstanceRemovedSignal(NPC_TAG):Connect(untrack)
	for _, instance in ipairs(CollectionService:GetTagged(NPC_TAG)) do
		onNpcAdded(instance)
	end
	CollectionService:GetInstanceAddedSignal(WILD_TAG):Connect(onNpcAdded)
	CollectionService:GetInstanceRemovedSignal(WILD_TAG):Connect(untrack)
	for _, instance in ipairs(CollectionService:GetTagged(WILD_TAG)) do
		onNpcAdded(instance)
	end

	RunService.Heartbeat:Connect(onHeartbeat)

	-- AbilityCast n'est envoyé qu'au joueur qui mord : il anime l'insecte local (même dans le vide).
	task.spawn(function()
		Remotes.Get("AbilityCast").OnClientEvent:Connect(function(_slot: unknown, primitive: unknown)
			-- "Shoot" / "Slam" / "Spin" : indices Anim des attaques data-driven (AbilityCatalog), même geste.
			if primitive == "Bite" or primitive == "Lunge" or primitive == "Shoot" or primitive == "Slam" or primitive == "Spin" then
				local rec = records[Players.LocalPlayer]
				if rec then
					rec.biteAt = os.clock()
				end
			end
		end)
	end)
end

return InsectAnimationController
