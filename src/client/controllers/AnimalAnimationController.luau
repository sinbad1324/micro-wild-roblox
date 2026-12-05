--!strict
-- AnimalAnimationController.luau
-- Animation procédurale locale des grands animaux (tag "Animal") et des statues de la galerie
-- (workspace.Galerie3D.Animaux), côté client (StarterPlayerScripts.controllers).
-- Convention : voir l'en-tête de AnimalModels. Chaque part animable est soudée à "Root" par un Weld
-- "AnimWeld" (enfant de Root) ; on écrit weld.C0 = RestC0 * rotation, toujours depuis le repos
-- (jamais d'accumulation). Les membres forment des CHAÎNES d'articulations de profondeur libre
-- (cou -> tête -> mâchoire, cuisse -> genou, segments de queue...) : un membre porté suit son parent
--   C0 = parentFrame * parentRest:Inverse() * RestC0 * delta   (parentFrame = C0 du parent ce frame).
-- Aussi les animaux JOUÉS (tag "PlayerAnimal", corps posé par InsectVisualService) : leur Humanoid
-- est celui du personnage (vol/chute = pieds hors du sol, mort = pose figée).
-- Rien n'est répliqué : purement cosmétique.
--
-- Mouvements : battement d'ailes de l'oiseau (lié à la vitesse et à la montée/descente, ailes
-- repliées au perchoir), cycles de marche (diagonale pour le caméléon, bonds pour l'écureuil,
-- sautillement de l'oiseau, tétrapodes du crabe), balancement des queues, ondulation du poisson et
-- de ses nageoires, claquements de pinces du crabe, yeux du caméléon pivotant chacun de leur côté,
-- respiration (tête) et coups d'oeil.
-- Naturel : pas en deux temps (APPUI long où la patte posée recule, puis RETOUR rapide patte
-- levée) au lieu d'un balancier symétrique ; le CORPS suit la démarche (rebond à chaque appui,
-- sautillement de l'oiseau, arc des bonds de l'écureuil, bercement du caméléon, roulis du crabe),
-- s'incline dans les virages (l'oiseau en vol s'incline fort et pique / se cabre selon la pente)
-- et la tête regarde dans le virage avant le corps.
--
-- Lissage de la Root (animaux de l'IA seulement) : le serveur pose le CFrame d'une Root ANCRÉE, que
-- Roblox n'interpole pas -> l'animal avancerait par à-coups au rythme réseau (20-30 Hz). On mémorise
-- la dernière valeur serveur (cible) et on y glisse en douceur une copie locale (filtre exponentiel,
-- ~70 ms de retard) ; une écriture serveur se reconnaît à un CFrame différent du dernier écrit ici.
-- Vitesse : la Root est ancrée (AssemblyLinearVelocity = 0), on la déduit donc du déplacement de la
-- Root (lissée) entre deux mises à jour.
-- Perf : aucun tableau alloué par frame, rien au-delà de FAR_DISTANCE, une frame sur deux au-delà
-- de NEAR_DISTANCE, une seule rotation calculée par membre (toutes ses parts la partagent).

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

local AnimalAnimationController = {}

local TAG = "Animal"
local PLAYER_TAG = "PlayerAnimal"
local GALLERY_FOLDER = "Galerie3D"
local GALLERY_ANIMALS = "Animaux"
local WELD_NAME = "AnimWeld"
local NEAR_DISTANCE_SQ = 120 * 120
local FAR_DISTANCE_SQ = 350 * 350
local FRY_FAR_DISTANCE_SQ = 150 * 150 -- alevins : petits et nombreux
local MAX_SPEED = 150 -- au-delà : téléportation / respawn, on ignore la mesure
local SNAP_DURATION = 0.45
local SMOOTH_RATE = 15 -- 1/s : constante de temps ~70 ms
local SMOOTH_SNAP_DISTANCE = 25 -- au-delà : réapparition / téléportation, on saute directement
local TWO_PI = math.pi * 2

local K_LEG = 1
local K_WING = 2
local K_TAIL = 3
local K_FIN = 4
local K_CLAW = 5
local K_HEAD = 6
local K_EYE = 7
local K_KNEE = 8 -- segment bas d'une patte (genou / coude / tarse), porté par Leg
local K_NECK = 9
local K_JAW = 10
local K_EAR = 11
local K_WINGTIP = 12 -- rémiges primaires, portées par Wing

local KIND_CODES: { [string]: number } = {
	Leg = K_LEG,
	Wing = K_WING,
	Tail = K_TAIL,
	Fin = K_FIN,
	Claw = K_CLAW,
	Head = K_HEAD,
	Eye = K_EYE,
	Knee = K_KNEE,
	Neck = K_NECK,
	Jaw = K_JAW,
	Ear = K_EAR,
	WingTip = K_WINGTIP,
}

local S_OTHER = 0
local S_BIRD = 1
local S_CHAMELEON = 2
local S_FISH = 3
local S_CRAB = 4
local S_SQUIRREL = 5

-- Clé = Model.Name posé par AnimalModels (identique pour les animaux vivants et les statues).
local SPECIES_CODES: { [string]: number } = {
	Oiseau = S_BIRD,
	Cameleon = S_CHAMELEON,
	PoissonRouge = S_FISH,
	Alevin = S_FISH,
	Crabe = S_CRAB,
	Ecureuil = S_SQUIRREL,
}

type Record = {
	model: Model,
	root: BasePart?,
	humanoid: Humanoid?,
	owner: Humanoid?, -- animal joué : Humanoid du personnage (sol / vol / mort)
	smooth: boolean, -- Root lissée localement (animal de l'IA uniquement)
	visual: CFrame?, -- CFrame local affiché (nil = recaler sur la cible)
	target: CFrame?, -- dernière valeur reçue du serveur
	written: CFrame?, -- dernier CFrame écrit localement (relu, pour la comparaison exacte)
	smoothAt: number,
	addConn: RBXScriptConnection?,
	attackConn: RBXScriptConnection?,
	dirty: boolean,
	species: number,
	fry: boolean,
	-- Cache en tableaux parallèles (une entrée par part animée).
	count: number,
	welds: { Weld },
	rests: { CFrame }, -- membre porté : parentRest:Inverse() * RestC0
	absRests: { CFrame }, -- RestC0 (repère de Root)
	frames: { CFrame }, -- C0 écrit ce frame (lu par les membres portés)
	kinds: { number },
	sides: { number },
	indices: { number },
	parents: { number }, -- indice de l'entrée parente (0 = aucune) ; toujours < à l'indice courant
	-- Réglages par espèce (posés au rebuild).
	walkRef: number,
	gaitBase: number,
	gaitGain: number,
	gaitMax: number,
	breathRate: number,
	headRange: number,
	headPause: number,
	headSnap: number,
	-- État d'animation.
	seed: number,
	last: number,
	odd: boolean,
	lastPos: Vector3?,
	speed: number,
	climb: number,
	move: number,
	air: number,
	gait: number,
	wingPhase: number,
	headYaw: number,
	headTarget: number,
	nextHead: number,
	eyeYaw: { number }, -- [1] = gauche, [2] = droite
	eyePitch: { number },
	eyeTargetYaw: { number },
	eyeTargetPitch: { number },
	eyeNext: { number },
	earAt: number, -- frémissement d'oreille (écureuil)
	earSide: number,
	snapAt: number,
	snapSide: number,
	nextSnap: number,
	lastLook: Vector3?,
	turn: number, -- vitesse de lacet lissée (rad/s, + = vers la droite)
	bodyOffset: CFrame, -- mouvement du corps (animaux de l'IA : appliqué sur la Root lissée)
	-- Animal joué : inclinaison de la soudure AnimalMount selon la pente (le root du joueur reste droit).
	mount: Weld?,
	mountRest: CFrame, -- C0 posé par le serveur (relu s'il le change : ScaleTo, nouveau corps)
	mountWritten: CFrame?,
	slopePitch: number,
	slopeRoll: number,
	slopeAt: number,
}

local records: { [Instance]: Record } = {}
local started = false

-- Welds de membres portés, ajoutés après leurs parents (réutilisé par rebuild).
local scratchChildren: { Weld } = {}

local function clearCache(rec: Record)
	rec.count = 0
	table.clear(rec.welds)
	table.clear(rec.rests)
	table.clear(rec.absRests)
	table.clear(rec.frames)
	table.clear(rec.kinds)
	table.clear(rec.sides)
	table.clear(rec.indices)
	table.clear(rec.parents)
end

local function numberAttribute(part: BasePart, name: string): number
	local value = part:GetAttribute(name)
	return if type(value) == "number" then value else 0
end

local function addEntry(rec: Record, weld: Weld, rest: CFrame, absRest: CFrame, kind: number, side: number, index: number, parent: number)
	local count = rec.count + 1
	rec.count = count
	rec.welds[count] = weld
	rec.rests[count] = rest
	rec.absRests[count] = absRest
	rec.frames[count] = absRest
	rec.kinds[count] = kind
	rec.sides[count] = side
	rec.indices[count] = index
	rec.parents[count] = parent
end

local function applySpecies(rec: Record)
	local species = rec.species
	-- walkRef = vitesse (studs/s) pour un pas d'amplitude pleine ; cadence = base + gain * vitesse.
	if species == S_BIRD then
		rec.walkRef, rec.gaitBase, rec.gaitGain, rec.gaitMax = 10, 6, 0.6, 14
		rec.breathRate, rec.headRange, rec.headPause, rec.headSnap = 2.2, 1, 0.4, 18
	elseif species == S_CHAMELEON then
		rec.walkRef, rec.gaitBase, rec.gaitGain, rec.gaitMax = 4, 2, 0.8, 8
		rec.breathRate, rec.headRange, rec.headPause, rec.headSnap = 0.9, 0.3, 1.5, 2
	elseif species == S_FISH then
		rec.walkRef, rec.gaitBase, rec.gaitGain, rec.gaitMax = 10, 3, 0.35, 12
		rec.breathRate, rec.headRange, rec.headPause, rec.headSnap = (if rec.fry then 3 else 1.5), 0, 1, 1
	elseif species == S_CRAB then
		rec.walkRef, rec.gaitBase, rec.gaitGain, rec.gaitMax = 8, 5, 0.8, 18
		rec.breathRate, rec.headRange, rec.headPause, rec.headSnap = 1.2, 0, 1, 1
	elseif species == S_SQUIRREL then
		rec.walkRef, rec.gaitBase, rec.gaitGain, rec.gaitMax = 12, 6, 0.5, 16
		rec.breathRate, rec.headRange, rec.headPause, rec.headSnap = 2.6, 0.7, 0.5, 14
	else
		rec.walkRef, rec.gaitBase, rec.gaitGain, rec.gaitMax = 8, 4, 0.6, 16
		rec.breathRate, rec.headRange, rec.headPause, rec.headSnap = 1.5, 0.3, 1, 4
	end
end

-- Reconstruit le cache depuis les welds de la Root (seulement quand le modèle change, jamais par frame).
local function rebuild(rec: Record)
	-- Remet au repos ce qu'on animait : une part qui sort du cache ne reste pas tordue.
	for i = 1, rec.count do
		rec.welds[i].C0 = rec.absRests[i]
	end
	clearCache(rec)
	rec.dirty = false

	local model = rec.model
	rec.species = SPECIES_CODES[model.Name] or S_OTHER
	rec.fry = model.Name == "Alevin"
	applySpecies(rec)
	rec.humanoid = model:FindFirstChildOfClass("Humanoid")
	-- Animal joué : personnage > InsectVisual > modèle.
	if CollectionService:HasTag(model, PLAYER_TAG) then
		local container = model.Parent
		local character = container and container.Parent
		rec.owner = if character then character:FindFirstChildOfClass("Humanoid") else nil
	end
	local root = model.PrimaryPart -- = "Root" (posée par AnimalModels.newBuilder)
	rec.root = root
	if not root then
		return
	end
	local mount = if rec.owner then root:FindFirstChild("AnimalMount") else nil
	if mount ~= rec.mount then
		rec.mount = if mount and mount:IsA("Weld") then mount else nil
		rec.mountWritten = nil -- relit le C0 serveur au prochain frame
	end

	table.clear(scratchChildren)
	for _, instance in ipairs(root:GetChildren()) do
		if instance.Name ~= WELD_NAME or not instance:IsA("Weld") then
			continue
		end
		local child = instance :: Weld
		local part = child.Part1
		if not part then
			continue
		end
		local anim = part:GetAttribute("Anim")
		local rest = part:GetAttribute("RestC0")
		if type(anim) ~= "string" or typeof(rest) ~= "CFrame" then
			continue
		end
		local kind = KIND_CODES[anim]
		if not kind then
			continue
		end
		if part:GetAttribute("ParentAnim") ~= nil then
			table.insert(scratchChildren, child)
			continue
		end
		addEntry(rec, child, rest, rest, kind, numberAttribute(part, "Side"), numberAttribute(part, "Index"), 0)
	end

	-- Membres portés, par passes successives : un membre n'est ajouté qu'après son parent (chaînes
	-- de profondeur libre). Parent pas encore répliqué : DescendantAdded relancera un rebuild.
	local progress = true
	while progress and #scratchChildren > 0 do
		progress = false
		local k = 1
		while k <= #scratchChildren do
			local weld = scratchChildren[k]
			local part = weld.Part1
			local anim = part and part:GetAttribute("Anim")
			local rest = part and part:GetAttribute("RestC0")
			local parentAnim = part and part:GetAttribute("ParentAnim")
			local kind = if type(anim) == "string" then KIND_CODES[anim] else nil
			local parentKind = if type(parentAnim) == "string" then KIND_CODES[parentAnim] else nil
			if not part or not kind or not parentKind or typeof(rest) ~= "CFrame" then
				table.remove(scratchChildren, k)
				continue
			end
			local parentSide = numberAttribute(part, "ParentSide")
			local parentIndex = numberAttribute(part, "ParentIndex")
			local parent = 0
			for j = 1, rec.count do
				if rec.kinds[j] == parentKind and rec.sides[j] == parentSide and rec.indices[j] == parentIndex then
					parent = j
					break
				end
			end
			if parent > 0 then
				addEntry(rec, weld, rec.absRests[parent]:Inverse() * rest, rest, kind, numberAttribute(part, "Side"), numberAttribute(part, "Index"), parent)
				table.remove(scratchChildren, k)
				progress = true
			else
				k += 1
			end
		end
	end
	table.clear(scratchChildren)
end

-- Pas en deux temps : phase -> (balancement -1..1, levée 0..1). Pendant l'APPUI (DUTY de la
-- période) la patte posée recule à vitesse constante ; pendant le RETOUR elle revient vite, levée.
local DUTY = 0.62
local function stride(phase: number): (number, number)
	local p = (phase / TWO_PI) % 1
	if p < DUTY then
		return 1 - 2 * p / DUTY, 0
	end
	local q = (p - DUTY) / (1 - DUTY)
	local eased = q * q * (3 - 2 * q) -- départ et arrivée en douceur
	return -1 + 2 * eased, math.sin(q * math.pi)
end

local function animate(rec: Record, root: BasePart, now: number)
	local elapsed = now - rec.last
	rec.last = now
	local dt = math.min(elapsed, 0.1)
	local t = now + rec.seed
	local species = rec.species

	-- Vitesse mesurée sur la Root (3D : grimper un tronc ou nager compte comme avancer). Root lissée :
	-- on mesure la position cible, pas la Root qui porte le rebond du corps.
	local visual = rec.visual
	local position = if rec.smooth and visual then visual.Position else root.Position
	local lastPos = rec.lastPos
	rec.lastPos = position
	if lastPos and elapsed > 0 and elapsed < 0.5 then
		local delta = position - lastPos
		local speed = delta.Magnitude / elapsed
		local climb = delta.Y / elapsed
		if speed < MAX_SPEED then
			-- Animal joué : sa Root suit la physique locale (pas d'à-coups de réplication), on peut suivre
			-- vite ; sinon les pattes "marchaient" encore ~0,5 s après l'arrêt du joueur.
			local a = math.min(1, dt * (if rec.owner then 18 else 5))
			rec.speed += (speed - rec.speed) * a
			rec.climb += (climb - rec.climb) * a
		end
	end
	local speed, climb = rec.speed, rec.climb

	-- Vitesse de virage (lacet) : inclinaison dans les virages, tête qui regarde où l'on tourne.
	local lookNow = if rec.smooth and visual then visual.LookVector else root.CFrame.LookVector
	local flatLook = Vector3.new(lookNow.X, 0, lookNow.Z)
	local lastLook = rec.lastLook
	if lastLook and flatLook.Magnitude > 0.1 and elapsed > 0 and elapsed < 0.5 then
		local cross = lastLook:Cross(flatLook.Unit).Y
		local yawRate = math.asin(math.clamp(cross, -1, 1)) / elapsed
		rec.turn += (math.clamp(-yawRate, -4, 4) - rec.turn) * math.min(1, dt * 4)
	end
	rec.lastLook = if flatLook.Magnitude > 0.1 then flatLook.Unit else lastLook
	local turn = rec.turn

	local alpha = math.min(1, dt * 6)
	-- Oiseau : au-delà d'une marche rapide, il vole (perché / picorant = immobile). Animal joué :
	-- en l'air = pieds hors du sol (saut, vol, chute) ; l'eau compte comme "sol" pour les nageurs.
	local owner = rec.owner
	local airborne = if owner
		then owner.FloorMaterial == Enum.Material.Air and owner:GetState() ~= Enum.HumanoidStateType.Swimming and species ~= S_FISH
		else species == S_BIRD and speed > 8
	rec.air += ((if airborne then 1 else 0) - rec.air) * alpha
	local air = rec.air
	local moveTarget = if airborne and species == S_BIRD then 0 else math.min(1, speed / rec.walkRef)
	-- Arrêt du joueur : le cycle de marche retombe vite (départ toujours doux).
	local moveAlpha = if owner and moveTarget < rec.move then math.min(1, dt * 14) else alpha
	rec.move += (moveTarget - rec.move) * moveAlpha
	local move = rec.move

	rec.gait = (rec.gait + dt * math.min(rec.gaitBase + speed * rec.gaitGain, rec.gaitMax)) % TWO_PI
	local gait = rec.gait
	local breath = math.sin(t * rec.breathRate)

	-- Ailes : bat plus vite en montée ; en descente / piqué, il plane (amplitude réduite).
	local flapAmp = 0.8
	if species == S_BIRD then
		local wingRate = math.min(9 + speed * 0.12 + math.max(climb, 0) * 0.4, 22)
		rec.wingPhase = (rec.wingPhase + dt * wingRate) % TWO_PI
		flapAmp = 0.8 - 0.55 * math.clamp(-climb / 15, 0, 1)
	elseif species == S_FISH then
		rec.wingPhase = (rec.wingPhase + dt * (5 + speed * 0.3)) % TWO_PI -- battement des pectorales
	end
	local wingPhase = rec.wingPhase

	-- Coups d'oeil : la tête se tourne par à-coups (moins en marchant).
	if rec.headRange > 0 then
		if now >= rec.nextHead then
			rec.headTarget = (math.random() - 0.5) * rec.headRange * (1 - 0.7 * move) * (1 - air)
			rec.nextHead = now + rec.headPause + math.random() * 2
		end
		rec.headYaw += (rec.headTarget - rec.headYaw) * math.min(1, dt * rec.headSnap)
	end
	-- La tête anticipe le virage (regarde où va l'animal avant que le corps ne tourne).
	local headYaw = rec.headYaw - math.clamp(turn * 0.18, -0.5, 0.5) * (1 - air * 0.5)

	-- Caméléon : chaque oeil vise sa propre cible (saccades indépendantes).
	if species == S_CHAMELEON then
		local eyeAlpha = math.min(1, dt * 8)
		for slot = 1, 2 do
			if now >= rec.eyeNext[slot] then
				rec.eyeTargetYaw[slot] = (math.random() - 0.5) * 1.4
				rec.eyeTargetPitch[slot] = (math.random() - 0.5) * 0.8
				rec.eyeNext[slot] = now + 0.6 + math.random() * 1.8
			end
			rec.eyeYaw[slot] += (rec.eyeTargetYaw[slot] - rec.eyeYaw[slot]) * eyeAlpha
			rec.eyePitch[slot] += (rec.eyeTargetPitch[slot] - rec.eyePitch[slot]) * eyeAlpha
		end
	end

	-- Crabe : claquement d'une pince à la fois, plus fréquent quand il se déplace (chasse).
	local snapOpen = 0
	local snapSide = rec.snapSide
	if species == S_CRAB then
		if now >= rec.nextSnap then
			rec.snapAt = now
			rec.snapSide = -rec.snapSide
			snapSide = rec.snapSide
			rec.nextSnap = now + (if move > 0.3 then 0.8 else 2) + math.random() * 2.5
		end
		local u = (now - rec.snapAt) / SNAP_DURATION
		if u >= 0 and u < 1 then
			-- S'ouvre, claque au-delà du repos, revient.
			if u < 0.55 then
				snapOpen = 0.55 * u / 0.55
			elseif u < 0.7 then
				snapOpen = 0.55 - 0.65 * (u - 0.55) / 0.15
			else
				snapOpen = -0.1 * (1 - (u - 0.7) / 0.3)
			end
		end
	end

	-- Écureuil : oreille qui frémit de temps en temps.
	local earFlick = 0
	if species == S_SQUIRREL then
		if now >= rec.earAt + 0.25 and math.random() < dt * 0.6 then
			rec.earAt = now
			rec.earSide = if math.random() < 0.5 then -1 else 1
		end
		local u = (now - rec.earAt) / 0.25
		if u >= 0 and u < 1 then
			earFlick = math.sin(u * math.pi)
		end
	end

	-- Mouvement du CORPS (appliqué sur la Root lissée des animaux de l'IA) : rebond, arc, bercement,
	-- inclinaison dans les virages, cabré / piqué en vol.
	if rec.smooth then
		local lift, pitch, roll, surge = 0, 0, 0, 0
		local groundMove = move * (1 - air)
		if species == S_BIRD then
			-- Sautillement pieds joints au sol ; en vol : roulis fort dans les virages, assiette selon la pente.
			lift = math.abs(math.sin(gait)) * 1.4 * groundMove
			roll = turn * 0.22 * air
			pitch = math.clamp(math.atan2(climb, math.max(speed, 4)), -0.6, 0.6) * air
		elseif species == S_SQUIRREL then
			-- Bond en arc : le corps monte, nez en haut à l'impulsion, nez en bas à la réception.
			lift = math.max(0, math.sin(gait)) * 1.8 * groundMove
			pitch = 0.16 * math.cos(gait) * groundMove
			roll = turn * 0.06
		elseif species == S_CHAMELEON then
			-- Bercement d'avant en arrière (imite une feuille dans le vent) en marchant lentement.
			surge = math.sin(t * 2.2) * 0.35 * groundMove
			lift = math.abs(math.sin(gait)) * 0.15 * groundMove
		elseif species == S_CRAB then
			lift = math.abs(math.sin(gait * 2)) * 0.25 * groundMove
			roll = math.sin(gait) * 0.04 * groundMove + turn * 0.04
		elseif species == S_FISH then
			-- Le poisson s'incline dans ses virages et se cabre pour monter.
			roll = turn * 0.12
			pitch = math.clamp(math.atan2(climb, math.max(speed, 3)), -0.5, 0.5)
		else
			lift = math.abs(math.sin(gait)) * 0.3 * groundMove
			roll = turn * 0.05
		end
		local target = CFrame.new(0, lift, -surge) * CFrame.Angles(pitch, 0, math.clamp(roll, -0.6, 0.6))
		rec.bodyOffset = rec.bodyOffset:Lerp(target, math.min(1, dt * 10))
	end

	-- Poisson : vague du corps (queue, tête en contre-phase, nageoires impaires en retard).
	local tailAmp = 0.18 + 0.3 * math.min(1, speed / 12)
	local wave = math.sin(gait)

	local count = rec.count
	local welds = rec.welds
	local rests = rec.rests
	local kinds = rec.kinds
	local sides = rec.sides
	local indices = rec.indices
	local parents = rec.parents
	local frames = rec.frames
	local lastKind, lastSide, lastIndex = 0, 0, 0
	local rot = CFrame.identity
	for i = 1, count do
		local kind, side, index = kinds[i], sides[i], indices[i]
		-- Les parts d'un même membre se suivent : rotation recalculée seulement au changement de membre.
		if kind ~= lastKind or side ~= lastSide or index ~= lastIndex then
			lastKind, lastSide, lastIndex = kind, side, index
			-- Phase de marche d'une patte (même calcul pour la cuisse et son genou).
			local legPhase: number
			if species == S_CRAB then
				legPhase = gait + (if (index + (if side > 0 then 1 else 0)) % 2 == 0 then 0 else math.pi)
			elseif species == S_SQUIRREL then
				legPhase = gait + (if index == 2 then math.pi else 0)
			elseif species == S_BIRD then
				legPhase = gait -- sautille pieds joints
			else
				legPhase = gait + (if side > 0 then math.pi else 0) + (if index == 2 then math.pi else 0)
			end
			-- Levée de la patte (0..1) : le genou se plie seulement pendant le retour rapide.
			local legSwing, legLift = stride(legPhase)
			local lift = (if species == S_BIRD then math.max(0, math.cos(legPhase)) else legLift) * move
			if kind == K_KNEE then
				if species == S_CRAB then
					-- Pointe qui se relève vers l'extérieur pendant le pas, qui s'enfonce en appui.
					rot = CFrame.Angles(0, 0, side * (0.45 * lift - 0.08 * math.max(0, -math.cos(legPhase)) * move + 0.02 * breath))
				elseif species == S_BIRD then
					-- Tarse replié sous le corps en vol, flexion au sautillement.
					rot = CFrame.Angles(-0.5 * lift - 1.3 * air, 0, 0)
				elseif species == S_SQUIRREL then
					-- Bond : patte arrière qui se replie fort, avant qui amortit.
					rot = CFrame.Angles((if index == 2 then -0.9 else -0.6) * lift - 0.5 * air, 0, 0)
				else
					rot = CFrame.Angles(-0.7 * lift, 0, 0)
				end
			elseif kind == K_LEG then
				if species == S_CRAB then
					-- Tétrapodes alternés ; patte vers l'extérieur : balayage Y en appui, levée Z au retour.
					rot = CFrame.Angles(0, side * 0.3 * legSwing * move, side * (0.3 * lift + 0.02 * breath))
				elseif species == S_BIRD then
					-- Sautille pieds joints au sol ; en vol, pattes repliées vers l'arrière.
					local hop = 0.35 * math.sin(gait) * move
					rot = CFrame.Angles(hop - 0.9 * air, 0, side * 0.1 * air)
				elseif species == S_SQUIRREL then
					-- Bonds : avant puis arrière, les deux côtés ensemble ; grande extension.
					rot = CFrame.Angles(0.6 * legSwing * move, 0, side * 0.12 * lift)
				else
					-- Diagonale (caméléon) : avant-gauche avec arrière-droite ; pas lents et prudents.
					rot = CFrame.Angles(0.35 * legSwing * move, 0, side * 0.22 * lift)
				end
			elseif kind == K_WING then
				-- Déploiement (Y, vers l'extérieur) appliqué AVANT le battement (Z) ; replié au perchoir.
				local flap = air * (0.2 + flapAmp * math.sin(wingPhase)) + (1 - air) * 0.03 * breath
				rot = CFrame.Angles(0, 0, side * flap) * CFrame.Angles(0, side * 1.35 * air, 0)
			elseif kind == K_TAIL then
				-- Queues en chaîne (index = segment depuis la base) : la vague se propage vers la pointe.
				local segment = math.max(index, 1)
				if species == S_FISH then
					rot = CFrame.Angles(0, math.sin(gait - (segment - 1) * 1.1) * tailAmp * (if segment == 1 then 0.7 else 0.9), 0)
				elseif species == S_CHAMELEON then
					-- Spirale qui se déroule un peu en marchant, ondulation lente.
					rot = CFrame.Angles(-0.05 * move + 0.035 * math.sin(t * 0.8 - segment * 0.45), 0.05 * math.sin(t * 0.6 - segment * 0.5) + 0.04 * math.sin(gait - segment * 0.4) * move, 0)
				elseif species == S_SQUIRREL and segment > 1 then
					rot = CFrame.Angles(0.07 * math.sin(t * 1.4 - segment * 0.7) + 0.1 * math.sin(gait - segment * 0.6) * move, 0.08 * math.sin(t * 0.9 - segment * 0.6), 0)
				elseif species == S_BIRD then
					rot = CFrame.Angles(math.sin(t * 2) * 0.06 - 0.15 * air + 0.12 * math.sin(gait) * move, math.sin(t * 1.1) * 0.04, 0)
				elseif species == S_SQUIRREL then
					rot = CFrame.Angles(math.sin(t * 1.3) * 0.08 + 0.25 * math.sin(gait) * move, math.sin(t * 0.9) * 0.12, 0)
				else
					rot = CFrame.Angles(math.sin(t * 0.7) * 0.08, math.sin(t * 0.5) * 0.05 + math.sin(gait) * 0.08 * move, 0)
				end
			elseif kind == K_FIN then
				if index == 1 then
					rot = CFrame.Angles(0, side * (0.15 + 0.2 * math.sin(wingPhase)), side * 0.15 * math.sin(wingPhase + 1))
				elseif index == 2 then
					rot = CFrame.Angles(0, side * 0.1 * math.sin(wingPhase + 2), side * 0.08 * math.sin(wingPhase))
				else
					rot = CFrame.Angles(0, 0, math.sin(gait - 1) * 0.15)
				end
			elseif kind == K_CLAW then
				local open = if side == snapSide then snapOpen else 0
				if index == 1 then
					-- Bras : se lève avec le claquement, léger bercement au repos.
					rot = CFrame.Angles(math.sin(t * 1.2 + side) * 0.06 + 0.35 * math.max(open, 0) + 0.04 * breath, side * 0.05 * math.sin(gait) * move, 0)
				else
					-- Doigt mobile : s'ouvre vers le haut puis claque.
					rot = CFrame.Angles(0.06 + 0.03 * math.sin(t * 2.1 + side) + open, 0, 0)
				end
			elseif kind == K_NECK then
				-- Oiseau : la tête "pompe" d'avant en arrière à chaque pas (stabilisation).
				rot = CFrame.Angles(0.18 * math.sin(gait * 2) * move - 0.25 * air + 0.03 * breath, headYaw * 0.4, 0)
			elseif kind == K_JAW then
				local open: number
				if species == S_FISH then
					open = 0.12 + 0.12 * math.sin(t * 3.2) -- respiration bouche ouverte / fermée
				elseif species == S_SQUIRREL then
					open = 0.12 * math.max(0, math.sin(t * 16)) * (1 - move) -- grignote à l'arrêt
				elseif species == S_BIRD then
					open = 0.25 * math.max(0, math.sin(t * 0.7)) ^ 12 -- pépiement bref
				else
					open = 0.04 + 0.04 * breath
				end
				rot = CFrame.Angles(-open, 0, 0)
			elseif kind == K_EAR then
				local flick = if side == rec.earSide then earFlick else 0
				rot = CFrame.Angles(0.05 * breath - 0.25 * flick, 0, side * (0.3 * flick + 0.04 * math.sin(t * 0.7 + side)))
			elseif kind == K_WINGTIP then
				-- Rémiges : battement en retard sur le bras (fouet), pointe repliée au perchoir.
				rot = CFrame.Angles(0, side * 0.25 * air, side * air * 0.45 * math.sin(wingPhase - 0.9))
			elseif kind == K_HEAD then
				if species == S_FISH then
					rot = CFrame.Angles(0.03 * breath, -wave * tailAmp * 0.25, 0)
				elseif species == S_BIRD then
					-- Le cou porte déjà le hochement : la tête ne fait que regarder.
					rot = CFrame.Angles(0.02 * breath, headYaw * 0.6, 0)
				else
					rot = CFrame.Angles(0.04 * breath + 0.05 * math.sin(gait * 2) * move, headYaw, 0)
				end
			elseif kind == K_EYE then
				if species == S_CHAMELEON then
					local slot = if side > 0 then 2 else 1
					rot = CFrame.Angles(rec.eyePitch[slot], rec.eyeYaw[slot], 0)
				else
					-- Pédoncules du crabe.
					rot = CFrame.Angles(math.sin(t * 1.7 + side) * 0.1, side * math.sin(t * 1.1 + side) * 0.1, 0)
				end
			else
				rot = CFrame.identity
			end
		end
		local p = parents[i]
		local frame = if p > 0 then frames[p] * rests[i] * rot else rests[i] * rot
		frames[i] = frame
		welds[i].C0 = frame
	end
end

-- Glisse la Root vers la dernière position serveur (voir l'en-tête).
local function smoothRoot(rec: Record, root: BasePart, now: number)
	local dt = math.min(now - rec.smoothAt, 0.1)
	rec.smoothAt = now
	local current = root.CFrame
	if current ~= rec.written then
		rec.target = current -- nouvelle valeur serveur
	end
	local target = rec.target or current
	local visual = rec.visual
	-- Tenu par un prédateur (suivi serveur à chaque frame) ou saut trop grand : pas de retard.
	if not visual or rec.model:GetAttribute("GrabbedBy") ~= nil or (visual.Position - target.Position).Magnitude > SMOOTH_SNAP_DISTANCE then
		visual = target
	else
		visual = visual:Lerp(target, 1 - math.exp(-dt * SMOOTH_RATE))
		-- Convergé : on se cale exactement (plus aucune écriture tant que le serveur ne bouge pas).
		if (visual.Position - target.Position).Magnitude < 0.01 and visual.LookVector:Dot(target.LookVector) > 0.99999 and visual.UpVector:Dot(target.UpVector) > 0.99999 then
			visual = target
		end
	end
	rec.visual = visual
	-- Corps : rebond / inclinaison de la démarche par-dessus la position lissée (purement local).
	local shown = visual * rec.bodyOffset
	if shown ~= current then
		root.CFrame = shown
		rec.written = root.CFrame -- relu : valeur stockée exacte
	else
		rec.written = current
	end
end

local function untrack(instance: Instance)
	local rec = records[instance]
	if not rec then
		return
	end
	records[instance] = nil
	if rec.addConn then
		rec.addConn:Disconnect()
	end
	if rec.attackConn then
		rec.attackConn:Disconnect()
	end
	clearCache(rec)
end

local function track(instance: Instance)
	if records[instance] or not instance:IsA("Model") then
		return
	end
	local rec: Record = {
		model = instance :: Model,
		root = nil,
		humanoid = nil,
		owner = nil,
		smooth = CollectionService:HasTag(instance, TAG) and not CollectionService:HasTag(instance, PLAYER_TAG),
		visual = nil,
		target = nil,
		written = nil,
		smoothAt = os.clock(),
		addConn = nil,
		attackConn = nil,
		dirty = true,
		species = S_OTHER,
		fry = false,
		count = 0,
		welds = {},
		rests = {},
		absRests = {},
		frames = {},
		kinds = {},
		sides = {},
		indices = {},
		parents = {},
		walkRef = 8,
		gaitBase = 4,
		gaitGain = 0.6,
		gaitMax = 16,
		breathRate = 1.5,
		headRange = 0,
		headPause = 1,
		headSnap = 1,
		seed = math.random() * 10,
		last = os.clock(),
		odd = math.random() < 0.5,
		lastPos = nil,
		speed = 0,
		climb = 0,
		move = 0,
		air = 0,
		gait = math.random() * TWO_PI,
		wingPhase = 0,
		headYaw = 0,
		headTarget = 0,
		nextHead = 0,
		eyeYaw = { 0, 0 },
		eyePitch = { 0, 0 },
		eyeTargetYaw = { 0, 0 },
		eyeTargetPitch = { 0, 0 },
		eyeNext = { 0, 0 },
		earAt = -10,
		earSide = 1,
		snapAt = -10,
		snapSide = 1,
		nextSnap = os.clock() + math.random() * 3,
		lastLook = nil,
		turn = 0,
		bodyOffset = CFrame.identity,
		mount = nil,
		mountRest = CFrame.identity,
		mountWritten = nil,
		slopePitch = 0,
		slopeRoll = 0,
		slopeAt = os.clock(),
	}
	records[instance] = rec
	-- Les parts et leurs Welds arrivent par vagues à la réplication (et au streaming).
	rec.addConn = instance.DescendantAdded:Connect(function()
		rec.dirty = true
	end)
	-- Crabe : la pince claque sur le vrai coup serveur (côté de la cible), pas seulement au hasard.
	if SPECIES_CODES[instance.Name] == S_CRAB then
		rec.attackConn = instance:GetAttributeChangedSignal("AttackAt"):Connect(function()
			local side = instance:GetAttribute("AttackSide")
			local now = os.clock()
			rec.snapAt = now
			rec.snapSide = if side == -1 then -1 else 1
			rec.nextSnap = now + 2 + math.random() * 2
		end)
	end
end

-- Animal joué : le modèle s'incline selon le sol sous le root du joueur (un rayon par frame), autour
-- du point de contact, comme le corps des insectes (InsectAnimationController). Le root reste droit.
local SLOPE_MAX_TILT = 0.9 -- rad (~52°, comme le corps des insectes : InsectAnimationController)
local slopeParams = RaycastParams.new()
slopeParams.FilterType = Enum.RaycastFilterType.Exclude
slopeParams.IgnoreWater = true
slopeParams.RespectCanCollide = true
local function tiltMount(rec: Record, owner: Humanoid, now: number)
	local mount = rec.mount
	local playerRoot = mount and mount.Part0
	if not mount or not playerRoot or not mount.Parent then
		return
	end
	-- Le serveur a réécrit le C0 (ScaleTo, nouveau corps) : nouveau repos.
	if rec.mountWritten == nil or mount.C0 ~= rec.mountWritten then
		rec.mountRest = mount.C0
	end
	local dt = math.min(now - rec.slopeAt, 0.1)
	rec.slopeAt = now
	local c = owner.HipHeight + playerRoot.Size.Y * 0.5
	local pitch, roll = 0, 0
	if owner.FloorMaterial ~= Enum.Material.Air and not owner.PlatformStand then
		slopeParams.FilterDescendantsInstances = { owner.Parent :: Instance }
		-- + Size.Z : sur une pente la boîte repose sur son arête et flotte (~Z/2 * pente au-dessus du sol).
		local hit = workspace:Raycast(playerRoot.Position, playerRoot.CFrame.UpVector * -(c + playerRoot.Size.Z), slopeParams)
		if hit then
			local n = playerRoot.CFrame:VectorToObjectSpace(hit.Normal)
			pitch = math.clamp(math.atan2(n.Z, n.Y), -SLOPE_MAX_TILT, SLOPE_MAX_TILT)
			roll = math.clamp(math.atan2(-n.X, n.Y), -SLOPE_MAX_TILT, SLOPE_MAX_TILT)
		end
	end
	local alpha = math.min(1, dt * 10)
	rec.slopePitch += (pitch - rec.slopePitch) * alpha
	rec.slopeRoll += (roll - rec.slopeRoll) * alpha
	local written = CFrame.new(0, -c, 0) * CFrame.Angles(rec.slopePitch, 0, rec.slopeRoll) * CFrame.new(0, c, 0) * rec.mountRest
	mount.C0 = written
	rec.mountWritten = mount.C0 -- relu : la comparaison exacte tient malgré l'arrondi du moteur
end

local function onHeartbeat()
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	local cameraPosition = camera.CFrame.Position
	local now = os.clock()

	for instance, rec in records do
		local model = rec.model
		if not model.Parent then
			untrack(instance) -- statue retirée (les animaux tagués passent par le signal de tag)
			continue
		end
		local root = rec.root
		if not root or root.Parent ~= model then
			root = model.PrimaryPart
			rec.root = root
			rec.dirty = true
		end
		if not root then
			continue
		end
		local humanoid = rec.humanoid
		-- Mort : on fige la pose (le serveur détruit le modèle et pose la carcasse).
		if humanoid and humanoid.Parent == model and humanoid.Health <= 0 then
			continue
		end
		local owner = rec.owner
		if owner and owner.Health <= 0 then
			continue
		end

		local offset = root.Position - cameraPosition
		local distanceSq = offset.X * offset.X + offset.Y * offset.Y + offset.Z * offset.Z
		if distanceSq > (if rec.fry then FRY_FAR_DISTANCE_SQ else FAR_DISTANCE_SQ) then
			rec.lastPos = nil -- pas de pic de vitesse au retour dans le champ
			rec.visual = nil -- recalage direct au retour
			continue
		end
		-- Lissage à chaque frame (avant le demi-régime) : sinon les animaux à mi-distance repasseraient
		-- par à-coups.
		if rec.smooth then
			smoothRoot(rec, root, now)
		end
		rec.odd = not rec.odd
		if distanceSq > NEAR_DISTANCE_SQ and rec.odd then
			continue
		end

		if rec.dirty then
			rebuild(rec)
		end
		if owner and rec.mount then
			tiltMount(rec, owner, now)
		end
		if rec.count > 0 then
			animate(rec, root, now)
		end
	end
end

-- Statues de la galerie : pas de tag "Animal" (pas d'IA), mêmes modèles -> mêmes animations au repos.
local function watchGallery()
	local gallery = workspace:WaitForChild(GALLERY_FOLDER, 120)
	if not gallery then
		return
	end
	local animals = gallery:WaitForChild(GALLERY_ANIMALS, 60)
	if not animals then
		return
	end
	animals.ChildAdded:Connect(track)
	animals.ChildRemoved:Connect(untrack)
	for _, child in ipairs(animals:GetChildren()) do
		track(child)
	end
end

function AnimalAnimationController.Start()
	if started then
		return
	end
	started = true

	CollectionService:GetInstanceAddedSignal(TAG):Connect(track)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(untrack)
	for _, instance in ipairs(CollectionService:GetTagged(TAG)) do
		track(instance)
	end
	-- Animaux joués : même animation que les animaux de l'IA (sans être une cible "Animal").
	CollectionService:GetInstanceAddedSignal(PLAYER_TAG):Connect(track)
	CollectionService:GetInstanceRemovedSignal(PLAYER_TAG):Connect(untrack)
	for _, instance in ipairs(CollectionService:GetTagged(PLAYER_TAG)) do
		track(instance)
	end

	RunService.Heartbeat:Connect(onHeartbeat)
	task.spawn(watchGallery)
end

return AnimalAnimationController
