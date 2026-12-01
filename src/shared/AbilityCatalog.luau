--!strict
-- AbilityCatalog.luau
-- Contrat partagé : classifie CHAQUE identifiant d'habileté utilisé dans InsectData/AnimalData
-- sur un petit nombre de "primitives" génériques, pour que le pipeline de combat (CombatService /
-- AbilityService / DamageService) n'ait besoin d'implémenter que ~10 mécaniques au lieu de 75.
--
-- Un agent/服 qui ajoute une capacité NE DOIT PAS inventer une nouvelle primitive sans l'ajouter ici
-- d'abord : AbilityService.Execute ne sait exécuter que les primitives listées dans AbilityPrimitive.

export type AbilityPrimitive =
	"Projectile" -- tir à distance (dégâts + statut optionnel), ligne droite
	| "ConeBurst" -- explosion/onde en cône devant soi (dégâts + statut, plusieurs cibles)
	| "LungeCharge" -- charge/ruée vers l'avant, dégâts d'impact
	| "Leap" -- bond ciblé vers une proie, dégâts à l'atterrissage
	| "Grab" -- agrippe une proie plus petite -> déclenche le QTE d'évasion (RequestGrab/RequestGrabEscape)
	| "StatusBite" -- morsure/piqûre de mêlée qui applique un statut (poison, paralysie, etc.)
	| "Camouflage" -- invisibilité/mimétisme tant qu'immobile ou pendant une durée
	| "ArmorBuff" -- réduction de dégâts temporaire ou passive
	| "SupportAura" -- soigne/nourrit/alerte les membres de la famille à portée
	| "Light" -- lumière ambiante + flash aveuglant optionnel
	| "Utility" -- trait numérique divers (oxygène, portée de détection, capacité de transport...)

export type AbilitySlot = "E" | "R" | "Passive" | "F" | "LeftClick" | "AI"

export type StatusEffectName = "Poison" | "Slow" | "Stun" | "Blind" | "InvertControls" | "Toxic" | "MindControl" | "Bleed" | "Glue"

export type AbilityDefinition = {
	Primitive: AbilityPrimitive,
	Slot: AbilitySlot,
	Cooldown: number, -- secondes
	Power: number, -- dégâts bruts OU magnitude de l'effet (buff %, oxygène bonus, etc.) selon la primitive
	Range: number, -- portée en studs (0 = contact/mêlée)
	Duration: number, -- durée du canal / de l'effet / du buff en secondes (0 = instantané)
	Status: StatusEffectName?,
	StatusDuration: number?,
	StatusMagnitude: number?, -- 0..1, ex: 0.8 = ralentit de 80%
	Description: string,
	-- Champs optionnels (attaques des formes insecte / homme-insecte, voir InsectForms) :
	Name: string?, -- nom affiché (sinon l'identifiant)
	Cone: number?, -- demi-angle du cône de la hitbox en degrés (180 = tout autour ; sinon défaut de la primitive)
	-- Poussée à l'impact. Sur un LeftClick : poussée du coup final du combo. Sur un Grab : la proie
	-- est projetée au relâchement.
	Knockback: number?,
	Anim: string?, -- repère d'animation procédurale envoyé dans AbilityCast ("Bite", "Slam", "Spin"...)
	Color: Color3?, -- teinte des VFX (sinon ABILITY_COLORS de CombatService)
}

export type AbilityExtras = {
	Name: string?,
	Cone: number?,
	Knockback: number?,
	Anim: string?,
	Color: Color3?,
}

local function Def(
	primitive: AbilityPrimitive,
	slot: AbilitySlot,
	cooldown: number,
	power: number,
	range: number,
	duration: number,
	description: string,
	status: StatusEffectName?,
	statusDuration: number?,
	statusMagnitude: number?
): AbilityDefinition
	return {
		Primitive = primitive,
		Slot = slot,
		Cooldown = cooldown,
		Power = power,
		Range = range,
		Duration = duration,
		Status = status,
		StatusDuration = statusDuration,
		StatusMagnitude = statusMagnitude,
		Description = description,
	}
end

-- Ajoute les champs optionnels (nom, cône, poussée, animation, couleur) à une définition.
local function With(def: AbilityDefinition, extra: AbilityExtras): AbilityDefinition
	def.Name = extra.Name
	def.Cone = extra.Cone
	def.Knockback = extra.Knockback
	def.Anim = extra.Anim
	def.Color = extra.Color
	return def
end

local rgb = Color3.fromRGB

local AbilityCatalog: { [string]: AbilityDefinition } = {
	-- ==========================================
	-- A. TERRESTRES
	-- ==========================================
	JetAcideFormique = Def("Projectile", "E", 6, 18, 35, 0, "Jet d'acide formique à distance."),
	PheromonesColonie = Def("SupportAura", "R", 12, 0.15, 25, 6, "Alerte et booste la vitesse de la famille à portée."),
	ForceHerculeenne = Def("Utility", "Passive", 0, 10, 0, 0, "Peut porter des proies/objets 10x plus lourds."),

	PattesRavisseuses = Def("Grab", "F", 8, 0, 8, 0, "Saisit et bloque une proie plus petite instantanément."),
	CamouflageFeuille = Def("Camouflage", "E", 15, 0, 0, 8, "Se fond dans le feuillage tant qu'immobile."),

	ProjectionMandibules = Def("Grab", "F", 10, 25, 7, 0, "Soulève un ennemi et le jette dans le vide depuis une branche."),
	CarapaceBlindee = Def("ArmorBuff", "Passive", 0, 0.2, 0, 0, "Réduit les dégâts reçus de 20% en permanence."),

	ChargeCorne = Def("LungeCharge", "E", 7, 30, 12, 0, "Charge frontale avec la corne, repousse la cible."),
	BouclierChitine = Def("ArmorBuff", "Passive", 0, 0.25, 0, 0, "Carapace la plus résistante du jeu (-25% dégâts)."),

	TisserToilePiege = Def("Utility", "E", 10, 0, 35, 45, "Lance une grande toile piège là où tu vises (sol, mur, branche) : immobilise qui la touche.", "Stun", 2, 1),
	-- Animaux jouables (PlayableAnimals)
	PiqueDuCiel = Def("Leap", "E", 6, 35, 30, 0, "Fond sur une proie depuis le ciel."),
	BourrasqueDAiles = Def("ConeBurst", "R", 9, 14, 14, 0, "Bourrasque d'ailes : repousse et étourdit les insectes devant.", "Stun", 1, 1),
	LangueCollante = Def("Projectile", "E", 5, 22, 35, 0, "Langue collante à longue portée : englue la proie.", "Glue", 3, 0.7),
	CamouflageEcailles = Def("Camouflage", "R", 15, 0, 0, 8, "Change de couleur : presque invisible tant qu'il ne court pas."),
	AspirationEau = Def("ConeBurst", "E", 7, 18, 12, 0, "Aspire l'eau devant lui : ralentit les petites proies.", "Slow", 3, 0.6),
	SautHorsDeLEau = Def("Leap", "R", 8, 26, 20, 0, "Jaillit hors de l'eau sur une proie."),
	PinceBroyeuse = Def("StatusBite", "LeftClick", 3, 34, 0, 0, "Pince qui broie : fait saigner.", "Bleed", 4, 0.5),
	CarapaceCrabe = Def("ArmorBuff", "E", 14, 0.6, 0, 5, "Se replie dans sa carapace : -60% de dégâts, immobile."),
	BondEcureuil = Def("Leap", "E", 5, 26, 24, 0, "Bond agile sur une proie."),
	SecousseBranches = Def("ConeBurst", "R", 10, 14, 16, 0, "Secoue tout autour : étourdit les insectes proches.", "Stun", 1.5, 1),
	-- Araignées : boule de soie visée (englue la proie touchée, sinon laisse une flaque collante).
	TirDeToile = Def("Utility", "R", 2.5, 6, 45, 8, "Tir de toile visé : englue la proie touchée, ou laisse une flaque collante.", "Glue", 3, 0.65),
	MorsureNeurotoxique = Def("StatusBite", "LeftClick", 4, 22, 0, 0, "Morsure venimeuse mortelle à petites doses.", "Poison", 8, 0.6),
	-- Maintenir F : fil de soie accroché là où tu vises, on se balance (Espace = remonter le fil).
	FilDeRappel = Def("Utility", "F", 0.3, 0, 45, 0, "Fil de soie : maintiens F pour te balancer, Espace pour remonter le fil."),

	BondDePrecision = Def("Leap", "E", 6, 20, 16, 0, "Bond ciblé précis, touche même les proies en vol bas."),
	Vision360 = Def("Utility", "Passive", 0, 20, 0, 0, "Détecte les menaces dans toutes les directions (rayon)."),

	PincesBroyeuses = Def("Grab", "F", 9, 15, 6, 0, "Maintient l'ennemi avant le coup de dard."),
	DardVenimeux = Def("StatusBite", "E", 5, 20, 6, 0, "Coup de dard venimeux puissant.", "Poison", 10, 0.7),
	EnfouissementSable = Def("Utility", "Passive", 0, 1, 0, 0, "Peut se cacher/creuser dans le sable chaud."),

	SuperSautCatapulte = Def("Leap", "E", 5, 10, 22, 0, "Saute par-dessus les obstacles pour fuir ou surprendre."),
	CoupDePatteArriere = Def("LungeCharge", "R", 6, 15, 6, 0, "Coup de patte arrière éjecteur."),

	SaignementReflexeToxique = Def("ConeBurst", "E", 10, 8, 6, 0, "Liquide jaune toxique qui aveugle l'attaquant.", "Blind", 3, 1),
	RepliSousCarapace = Def("ArmorBuff", "R", 8, 0.6, 0, 3, "Repli total sous la carapace, très résistant mais immobile."),

	CanonAGlu = Def("Projectile", "E", 7, 6, 20, 0, "Tire une colle collante qui ralentit les ennemis.", "Glue", 5, 0.8),
	CreuserBois = Def("Utility", "Passive", 0, 1, 0, 0, "Peut creuser le bois pourri/mort."),

	EtreinteVenimeuse = Def("Grab", "E", 9, 24, 5, 0, "S'enroule autour de sa proie pour l'étouffer et l'empoisonner.", "Poison", 8, 0.5),
	SprintOndulant = Def("Utility", "Passive", 0, 1.3, 0, 0, "Vitesse de course augmentée de 30% en ligne droite."),

	MimetismeBrindille = Def("Camouflage", "Passive", 0, 0, 0, 0, "100% indiscernable d'une branche quand immobile."),
	AutotomieFuite = Def("Utility", "R", 30, 0, 0, 0, "Sacrifie une patte pour échapper à une prise (annule un Grab)."),

	-- ==========================================
	-- B. VOLANTS
	-- ==========================================
	RecoltePollenMiel = Def("SupportAura", "E", 10, 15, 10, 0, "Rapporte du pollen/miel qui soigne toute la ruche."),
	PiqureUltime = Def("StatusBite", "R", 20, 60, 4, 0, "Piqûre kamikaze: dégâts énormes + poison, mais la fléchit après usage.", "Poison", 6, 0.5),
	ChaleurDeRuche = Def("SupportAura", "Passive", 0, 4, 15, 0, "Les membres de la ruche à proximité gagnent +Température."),

	PiqueAssaut = Def("LungeCharge", "E", 6, 28, 18, 0, "Attaque en piqué à haute vitesse depuis les airs."),
	MarquagePheromoneCible = Def("Utility", "R", 15, 0, 20, 10, "Marque une cible pour appeler tout l'essaim à l'attaquer."),

	Vol360Stationnaire = Def("Utility", "Passive", 0, 1, 0, 0, "Vol avant/arrière/latéral à très haute vitesse."),
	InterceptionAerienne = Def("Grab", "F", 7, 20, 10, 0, "Capture les insectes en plein vol."),

	-- Utility (pas ArmorBuff) : sinon Power=1 compterait comme -75% de dégâts passifs.
	AilesToxiques = Def("Utility", "Passive", 0, 0, 0, 0, "Tout prédateur qui mord ce papillon subit du poison en retour.", "Poison", 6, 0.3),
	CourantAscendant = Def("Utility", "R", 12, 1.4, 0, 6, "Endurance de vol immense, plane sans dépense d'énergie."),

	SuccionDeSangXP = Def("StatusBite", "F", 8, 10, 4, 0, "Boit le sang d'un animal géant ou gros insecte pour un boost d'XP.", "Bleed", 4, 0.2),
	DetectionThermique = Def("Utility", "Passive", 0, 25, 0, 0, "Détecte la chaleur corporelle des cibles à travers le feuillage."),

	LanterneBioluminescente = Def("Light", "Passive", 0, 15, 0, 0, "Éclaire les grottes et la nuit autour de soi."),
	FlashAveuglant = Def("Light", "E", 10, 0, 8, 0, "Flash lumineux qui éblouit un prédateur proche.", "Blind", 3, 1),

	ReflexeEsquive = Def("Utility", "Passive", 0, 0.35, 0, 0, "Chance d'esquiver automatiquement une attaque."),
	OdoratCharogne = Def("Utility", "Passive", 0, 40, 0, 0, "Détecte les carcasses en décomposition à longue portée."),

	SprayChimiqueBouillant = Def("ConeBurst", "E", 9, 26, 7, 0, "Explosion chimique bouillante (100°C) tirée par l'abdomen.", "Stun", 1.5, 1),
	CarapaceResistante = Def("ArmorBuff", "Passive", 0, 0.2, 0, 0, "Carapace renforcée (-20% dégâts)."),

	CriSoniqueEtourdissant = Def("ConeBurst", "E", 14, 5, 14, 0, "Onde sonore qui étourdit tous les ennemis proches.", "Stun", 2.5, 1),
	VieSouterraineLarve = Def("Utility", "Passive", 0, 1, 0, 0, "La larve vit sous terre, invisible et protégée."),

	PiqureControleMental = Def("StatusBite", "R", 18, 14, 4, 0, "Inverse les touches de déplacement de la cible.", "InvertControls", 5, 1),
	VolAcrobatique = Def("Utility", "Passive", 0, 1.15, 0, 0, "Maniabilité en vol accrue de 15%."),

	-- ==========================================
	-- C. AQUATIQUES & SEMI-AQUATIQUES
	-- ==========================================
	PatinageSurface = Def("Utility", "Passive", 0, 1, 0, 0, "Glisse à haute vitesse sur la surface de l'eau."),
	RadarVibrationsEau = Def("Utility", "Passive", 0, 30, 0, 0, "Détecte tout insecte tombé à l'eau par vibration."),

	BulleOxygene = Def("Utility", "Passive", 0, 60, 0, 0, "Réserve d'oxygène portable, plongée longue durée."),
	MachoiresChassePoisson = Def("StatusBite", "LeftClick", 4, 24, 0, 0, "Mâchoires redoutables contre petits poissons en groupe."),

	TubaRespiratoire = Def("Utility", "Passive", 0, 999, 0, 0, "Respire sous l'eau indéfiniment via un siphon caudal."),
	CamouflageFeuilleMorte = Def("Camouflage", "Passive", 0, 0, 0, 0, "Camouflage permanent dans la vase."),
	PincesPiege = Def("Grab", "F", 8, 18, 5, 0, "Pattes avant en piège à loup."),

	NageSurLeDos = Def("Utility", "Passive", 0, 1, 0, 0, "Nage sur le dos, attaque par en dessous."),
	RostrePiqueur = Def("StatusBite", "E", 6, 22, 3, 0, "Rostre perforant, douloureux même pour les gros poissons.", "Bleed", 5, 0.3),

	FourreauArmureCailloux = Def("ArmorBuff", "Passive", 0, 0.8, 0, 0, "Fourreau de cailloux/brindilles (+80% défense)."),
	EnvolAdulte = Def("Utility", "Passive", 0, 1, 0, 0, "Devient volant une fois adulte."),

	ClocheDePlongeeToile = Def("Utility", "Passive", 0, 120, 0, 0, "Cloche d'air tissée sous l'eau : respire, stocke, pond."),
	MorsureSubaquatique = Def("StatusBite", "LeftClick", 5, 20, 0, 0, "Morsure venimeuse sous-marine.", "Poison", 6, 0.4),

	BranchiesAquatiques = Def("Utility", "Passive", 0, 999, 0, 0, "Respire sous l'eau illimité via des branchies."),
	FouisseurDeVase = Def("Camouflage", "R", 10, 0, 0, 10, "S'enterre dans la vase, introuvable."),

	ChasseurDePoisson = Def("Grab", "F", 11, 35, 6, 0, "Assez puissant pour chasser et tuer des poissons en solo."),
	EnzymesDigestives = Def("StatusBite", "E", 7, 30, 0, 0, "Injecte des enzymes digestives dévastatrices.", "Poison", 10, 0.8),
	SaisieGeante = Def("Grab", "Passive", 0, 0, 0, 0, "Prise surpuissante, difficile à briser en QTE."),

	-- ==========================================
	-- D. FORMES INSECTE / HOMME-INSECTE (voir shared/InsectForms)
	-- IF_<Espèce|Rôle>_* = forme insecte, HI_<Espèce|Rôle>_* = forme homme-insecte (plus puissante).
	-- Un LeftClick à Power = 0 garde les dégâts de morsure de l'espèce et n'ajoute que statut / poussée
	-- (sa poussée = celle du coup final du combo). Primitives génériques uniquement (pas d'Utility).
	-- ==========================================

	-- Rôle Tank (lent, encaisse, repousse)
	IF_Tank_Ecrasement = With(Def("StatusBite", "LeftClick", 1.6, 0, 0, 0, "Morsure écrasante : le coup final repousse fort.", "Slow", 1, 0.2), { Name = "Écrasement", Knockback = 40, Anim = "Bite", Color = rgb(200, 160, 90) }),
	IF_Tank_CoupDeBouclier = With(Def("ConeBurst", "E", 9, 16, 9, 0, "Coup de carapace : étourdit et repousse devant soi.", "Stun", 0.8, 1), { Name = "Coup de bouclier", Cone = 60, Knockback = 35, Anim = "Slam", Color = rgb(200, 160, 90) }),
	IF_Tank_Bousculade = With(Def("LungeCharge", "R", 9, 20, 12, 0, "Charge lourde qui renverse la cible."), { Name = "Bousculade", Cone = 50, Knockback = 60, Color = rgb(200, 160, 90) }),
	IF_Tank_Pietinement = With(Def("ConeBurst", "F", 11, 14, 8, 0, "Piétine le sol : ralentit tout autour.", "Slow", 2, 0.4), { Name = "Piétinement", Cone = 180, Knockback = 20, Anim = "Slam", Color = rgb(170, 130, 80) }),
	HI_Tank_Marteau = With(Def("StatusBite", "LeftClick", 1.4, 0, 0, 0, "Poings-marteaux : le coup final projette la cible.", "Slow", 1, 0.3), { Name = "Poings-marteaux", Knockback = 60, Anim = "Bite", Color = rgb(220, 170, 90) }),
	HI_Tank_Seisme = With(Def("ConeBurst", "E", 10, 30, 14, 0, "Frappe le sol des deux poings : onde de choc qui étourdit.", "Stun", 1.2, 1), { Name = "Séisme", Cone = 120, Knockback = 50, Anim = "Slam", Color = rgb(220, 170, 90) }),
	HI_Tank_Belier = With(Def("LungeCharge", "R", 9, 36, 18, 0, "Charge-bélier dévastatrice.", "Stun", 0.8, 1), { Name = "Bélier", Cone = 55, Knockback = 85, Color = rgb(220, 170, 90) }),
	HI_Tank_Etau = With(Def("Grab", "F", 10, 28, 8, 0, "Saisit la cible à bras-le-corps puis la projette."), { Name = "Étau", Knockback = 70, Color = rgb(220, 170, 90) }),

	-- Rôle Assassin (frappe vite, saignement, fragile)
	IF_Assassin_Entaille = With(Def("StatusBite", "LeftClick", 1.2, 0, 0, 0, "Morsure tranchante : fait saigner.", "Bleed", 2, 0.2), { Name = "Entaille", Anim = "Bite", Color = rgb(220, 40, 60) }),
	IF_Assassin_FrappeEclair = With(Def("LungeCharge", "E", 6, 22, 14, 0, "Ruée éclair sur la proie."), { Name = "Frappe éclair", Cone = 40, Knockback = 30, Color = rgb(220, 40, 60) }),
	IF_Assassin_Embuscade = With(Def("Leap", "R", 8, 24, 18, 0, "Bondit depuis l'ombre et sonne la proie.", "Stun", 0.6, 1), { Name = "Embuscade", Cone = 45, Color = rgb(220, 40, 60) }),
	IF_Assassin_CoupBas = With(Def("StatusBite", "F", 8, 18, 5, 0, "Frappe aux pattes : ralentit fortement.", "Slow", 2, 0.5), { Name = "Coup bas", Anim = "Bite", Color = rgb(220, 40, 60) }),
	HI_Assassin_Lacerer = With(Def("StatusBite", "LeftClick", 1.0, 0, 0, 0, "Lames de chitine : saignement profond.", "Bleed", 3, 0.3), { Name = "Lacérer", Knockback = 45, Anim = "Bite", Color = rgb(240, 30, 60) }),
	HI_Assassin_Execution = With(Def("LungeCharge", "E", 7, 40, 20, 0, "Traverse la cible d'un trait : saignement.", "Bleed", 3, 0.4), { Name = "Exécution", Cone = 45, Knockback = 40, Color = rgb(240, 30, 60) }),
	HI_Assassin_Ombre = With(Def("Leap", "R", 9, 38, 26, 0, "Bond d'ombre : étourdit à l'atterrissage.", "Stun", 1, 1), { Name = "Bond d'ombre", Cone = 55, Knockback = 30, Color = rgb(240, 30, 60) }),
	HI_Assassin_Eventail = With(Def("ConeBurst", "F", 9, 26, 9, 0, "Éventail de lames autour de soi.", "Bleed", 3, 0.3), { Name = "Éventail de lames", Cone = 100, Knockback = 30, Anim = "Spin", Color = rgb(240, 30, 60) }),

	-- Rôle Rapide (vitesse, harcèlement, endurance)
	IF_Rapide_Morsure = With(Def("StatusBite", "LeftClick", 1.0, 0, 0, 0, "Morsures en rafale."), { Name = "Morsure vive", Anim = "Bite", Color = rgb(255, 200, 60) }),
	IF_Rapide_Ruee = With(Def("LungeCharge", "E", 5, 16, 16, 0, "Ruée rapide vers l'avant."), { Name = "Ruée", Cone = 45, Knockback = 30, Color = rgb(255, 200, 60) }),
	IF_Rapide_Bond = With(Def("Leap", "R", 6, 14, 16, 0, "Bond agile sur une proie."), { Name = "Bond vif", Cone = 50, Color = rgb(255, 200, 60) }),
	IF_Rapide_Harcelement = With(Def("StatusBite", "F", 6, 14, 4, 0, "Morsure de harcèlement : fait saigner.", "Bleed", 2, 0.2), { Name = "Harcèlement", Anim = "Bite", Color = rgb(255, 200, 60) }),
	HI_Rapide_Rafale = With(Def("StatusBite", "LeftClick", 0.9, 0, 0, 0, "Enchaînement de coups ultra-rapides."), { Name = "Rafale", Knockback = 45, Anim = "Bite", Color = rgb(255, 210, 70) }),
	HI_Rapide_Eclair = With(Def("LungeCharge", "E", 5, 28, 24, 0, "Ruée foudroyante qui renverse."), { Name = "Éclair", Cone = 50, Knockback = 45, Color = rgb(255, 210, 70) }),
	HI_Rapide_Tourbillon = With(Def("ConeBurst", "R", 8, 22, 10, 0, "Tourbillon de coups autour de soi."), { Name = "Tourbillon", Cone = 180, Knockback = 35, Anim = "Spin", Color = rgb(255, 210, 70) }),
	HI_Rapide_BondFurieux = With(Def("Leap", "F", 7, 28, 24, 0, "Bond furieux qui sonne la cible.", "Stun", 0.6, 1), { Name = "Bond furieux", Cone = 55, Knockback = 30, Color = rgb(255, 210, 70) }),

	-- Rôle Volant (mobilité, piqués, bourrasques)
	IF_Volant_Piqure = With(Def("StatusBite", "LeftClick", 1.2, 0, 0, 0, "Piqûre légère : un peu de venin.", "Poison", 2, 0.15), { Name = "Piqûre", Anim = "Bite", Color = rgb(170, 220, 255) }),
	IF_Volant_Pique = With(Def("LungeCharge", "E", 6, 20, 18, 0, "Attaque en piqué."), { Name = "Piqué", Cone = 45, Knockback = 35, Color = rgb(170, 220, 255) }),
	IF_Volant_Bourrasque = With(Def("ConeBurst", "R", 9, 10, 12, 0, "Bourrasque d'ailes qui repousse."), { Name = "Bourrasque", Cone = 55, Knockback = 40, Anim = "Spin", Color = rgb(170, 220, 255) }),
	IF_Volant_Plongeon = With(Def("Leap", "F", 8, 22, 20, 0, "Plonge sur une proie depuis les airs.", "Stun", 0.5, 1), { Name = "Plongeon", Cone = 50, Color = rgb(170, 220, 255) }),
	HI_Volant_Aiguillon = With(Def("StatusBite", "LeftClick", 1.0, 0, 0, 0, "Aiguillons des avant-bras : venin.", "Poison", 3, 0.25), { Name = "Aiguillons", Knockback = 45, Anim = "Bite", Color = rgb(150, 210, 255) }),
	HI_Volant_PiqueFoudroyant = With(Def("LungeCharge", "E", 6, 34, 26, 0, "Piqué foudroyant ailes repliées."), { Name = "Piqué foudroyant", Cone = 50, Knockback = 55, Color = rgb(150, 210, 255) }),
	HI_Volant_Cyclone = With(Def("ConeBurst", "R", 10, 20, 18, 0, "Cyclone d'ailes : repousse et étourdit.", "Stun", 0.8, 1), { Name = "Cyclone", Cone = 90, Knockback = 55, Anim = "Spin", Color = rgb(150, 210, 255) }),
	HI_Volant_ChuteLibre = With(Def("Leap", "F", 8, 38, 28, 0, "Chute libre sur la cible : choc étourdissant.", "Stun", 1, 1), { Name = "Chute libre", Cone = 55, Knockback = 40, Color = rgb(150, 210, 255) }),

	-- Rôle Tisseur (portée, contrôle)
	IF_Tisseur_Crochets = With(Def("StatusBite", "LeftClick", 1.4, 0, 0, 0, "Crochets venimeux.", "Poison", 3, 0.2), { Name = "Crochets", Anim = "Bite", Color = rgb(235, 235, 245) }),
	IF_Tisseur_JetDeSoie = With(Def("Projectile", "E", 6, 10, 30, 0, "Jet de soie collante.", "Glue", 2, 0.5), { Name = "Jet de soie", Anim = "Shoot", Color = rgb(235, 235, 245) }),
	IF_Tisseur_Filet = With(Def("ConeBurst", "R", 10, 8, 12, 0, "Projette un filet : ralentit devant soi.", "Slow", 3, 0.5), { Name = "Filet", Cone = 45, Knockback = 0, Anim = "Shoot", Color = rgb(235, 235, 245) }),
	IF_Tisseur_Ligoter = With(Def("Grab", "F", 9, 10, 6, 0, "Ligote une proie plus petite."), { Name = "Ligoter", Color = rgb(235, 235, 245) }),
	HI_Tisseur_Venin = With(Def("StatusBite", "LeftClick", 1.2, 0, 0, 0, "Crochets-lames : venin puissant.", "Poison", 4, 0.35), { Name = "Crochets-lames", Knockback = 45, Anim = "Bite", Color = rgb(200, 240, 200) }),
	HI_Tisseur_SalveDeSoie = With(Def("Projectile", "E", 6, 20, 40, 0, "Salve de soie lourde : englue.", "Glue", 3, 0.7), { Name = "Salve de soie", Knockback = 25, Anim = "Shoot", Color = rgb(245, 245, 255) }),
	HI_Tisseur_Cocon = With(Def("ConeBurst", "R", 12, 14, 16, 0, "Enveloppe la zone de soie : étourdit.", "Stun", 1.5, 1), { Name = "Cocon", Cone = 70, Knockback = 0, Anim = "Shoot", Color = rgb(245, 245, 255) }),
	HI_Tisseur_Etreinte = With(Def("Grab", "F", 9, 22, 9, 0, "Enserre la proie dans quatre bras : venin.", "Poison", 4, 0.4), { Name = "Étreinte de soie", Color = rgb(245, 245, 255) }),

	-- Rôle Aquatique (eau, remous, prises)
	IF_Aquatique_Happer = With(Def("StatusBite", "LeftClick", 1.3, 0, 0, 0, "Happe la proie : la ralentit.", "Slow", 1, 0.25), { Name = "Happer", Anim = "Bite", Color = rgb(80, 170, 255) }),
	IF_Aquatique_JetDEau = With(Def("Projectile", "E", 6, 14, 26, 0, "Jet d'eau sous pression."), { Name = "Jet d'eau", Knockback = 25, Anim = "Shoot", Color = rgb(80, 170, 255) }),
	IF_Aquatique_Remous = With(Def("ConeBurst", "R", 9, 12, 12, 0, "Remous qui ralentit devant soi.", "Slow", 2, 0.4), { Name = "Remous", Cone = 70, Knockback = 20, Anim = "Spin", Color = rgb(80, 170, 255) }),
	IF_Aquatique_Saisie = With(Def("Grab", "F", 9, 12, 6, 0, "Saisit une proie plus petite."), { Name = "Saisie", Color = rgb(80, 170, 255) }),
	HI_Aquatique_Broyeur = With(Def("StatusBite", "LeftClick", 1.1, 0, 0, 0, "Mâchoires broyeuses : saignement.", "Bleed", 3, 0.3), { Name = "Broyeur", Knockback = 45, Anim = "Bite", Color = rgb(60, 150, 255) }),
	HI_Aquatique_Torrent = With(Def("Projectile", "E", 6, 26, 34, 0, "Torrent qui renverse et ralentit.", "Slow", 2, 0.4), { Name = "Torrent", Knockback = 45, Anim = "Shoot", Color = rgb(60, 150, 255) }),
	HI_Aquatique_Maelstrom = With(Def("ConeBurst", "R", 10, 22, 16, 0, "Maelström tout autour de soi.", "Slow", 3, 0.5), { Name = "Maelström", Cone = 120, Knockback = 30, Anim = "Spin", Color = rgb(60, 150, 255) }),
	HI_Aquatique_Etau = With(Def("Grab", "F", 9, 24, 8, 0, "Étau des pattes ravisseuses, puis projection."), { Name = "Étau abyssal", Knockback = 70, Color = rgb(60, 150, 255) }),

	-- Fourmi Rousse (Rapide) : la forme insecte complète Jet d'acide (E) et Phéromones (R).
	IF_FourmiRousse_MorsureAcide = With(Def("StatusBite", "LeftClick", 1.1, 0, 0, 0, "Morsure imprégnée d'acide formique.", "Poison", 2, 0.15), { Name = "Morsure acide", Anim = "Bite", Color = rgb(230, 220, 60) }),
	IF_FourmiRousse_Mandibules = With(Def("StatusBite", "F", 7, 18, 4, 0, "Mandibules tranchantes : saignement.", "Bleed", 3, 0.3), { Name = "Mandibules", Anim = "Bite", Color = rgb(230, 220, 60) }),
	HI_FourmiRousse_PoingsAcides = With(Def("StatusBite", "LeftClick", 1.0, 0, 0, 0, "Poings ruisselants d'acide.", "Poison", 3, 0.3), { Name = "Poings acides", Knockback = 50, Anim = "Bite", Color = rgb(230, 220, 60) }),
	HI_FourmiRousse_Geyser = With(Def("ConeBurst", "E", 8, 30, 14, 0, "Geyser d'acide formique en cône.", "Poison", 4, 0.4), { Name = "Geyser formique", Cone = 50, Knockback = 30, Anim = "Shoot", Color = rgb(230, 220, 60) }),
	HI_FourmiRousse_Legion = With(Def("LungeCharge", "R", 9, 32, 22, 0, "Charge de la légion : renverse tout."), { Name = "Charge de la légion", Cone = 55, Knockback = 60, Color = rgb(200, 80, 40) }),
	HI_FourmiRousse_Broyeuses = With(Def("StatusBite", "F", 7, 34, 6, 0, "Mandibules géantes : saignement profond.", "Bleed", 4, 0.4), { Name = "Mandibules broyeuses", Knockback = 35, Anim = "Bite", Color = rgb(200, 80, 40) }),

	-- Scarabée Hercule (Tank) : la forme insecte complète Charge de corne (E).
	IF_ScarabeeHercule_CoupDeCorne = With(Def("StatusBite", "LeftClick", 1.6, 0, 0, 0, "Coup de corne : le coup final projette loin."), { Name = "Coup de corne", Knockback = 50, Anim = "Bite", Color = rgb(255, 190, 60) }),
	IF_ScarabeeHercule_Soulevement = With(Def("ConeBurst", "R", 10, 18, 8, 0, "Soulève la cible sur la corne : étourdit.", "Stun", 1, 1), { Name = "Soulèvement", Cone = 50, Knockback = 45, Anim = "Slam", Color = rgb(255, 190, 60) }),
	IF_ScarabeeHercule_Etau = With(Def("Grab", "F", 10, 14, 6, 0, "Coince la proie entre corne et thorax."), { Name = "Étau de corne", Color = rgb(255, 190, 60) }),
	HI_ScarabeeHercule_PoingsTitan = With(Def("StatusBite", "LeftClick", 1.4, 0, 0, 0, "Poings de titan : le coup final projette très loin.", "Slow", 1, 0.3), { Name = "Poings de titan", Knockback = 75, Anim = "Bite", Color = rgb(255, 200, 70) }),
	HI_ScarabeeHercule_ChargeTitan = With(Def("LungeCharge", "E", 8, 55, 22, 0, "Charge de titan corne en avant : étourdit.", "Stun", 1, 1), { Name = "Charge du titan", Cone = 55, Knockback = 95, Color = rgb(255, 200, 70) }),
	HI_ScarabeeHercule_Seisme = With(Def("ConeBurst", "R", 11, 36, 16, 0, "Fracasse le sol : onde de choc.", "Stun", 1.4, 1), { Name = "Fracas d'Hercule", Cone = 140, Knockback = 50, Anim = "Slam", Color = rgb(255, 200, 70) }),
	HI_ScarabeeHercule_Projection = With(Def("Grab", "F", 10, 30, 8, 0, "Soulève la cible au-dessus de sa tête puis la projette."), { Name = "Projection d'Hercule", Knockback = 80, Color = rgb(255, 200, 70) }),

	-- Mante Religieuse (Assassin) : la forme insecte complète Camouflage (E) et Pattes ravisseuses (F).
	IF_ManteReligieuse_Fauchage = With(Def("StatusBite", "LeftClick", 1.2, 0, 0, 0, "Fauche avec les pattes ravisseuses : saignement.", "Bleed", 2, 0.25), { Name = "Fauchage", Anim = "Bite", Color = rgb(140, 230, 90) }),
	IF_ManteReligieuse_Frappe = With(Def("StatusBite", "R", 6, 26, 7, 0, "Frappe ravisseuse foudroyante : sonne la proie.", "Stun", 0.5, 1), { Name = "Frappe ravisseuse", Cone = 40, Anim = "Bite", Color = rgb(140, 230, 90) }),
	HI_ManteReligieuse_Faux = With(Def("StatusBite", "LeftClick", 0.9, 0, 0, 0, "Faux jumelles : saignement profond.", "Bleed", 4, 0.35), { Name = "Faux jumelles", Knockback = 45, Anim = "Bite", Color = rgb(150, 240, 100) }),
	HI_ManteReligieuse_Guillotine = With(Def("LungeCharge", "E", 7, 48, 20, 0, "Guillotine : traverse la cible.", "Bleed", 4, 0.4), { Name = "Guillotine", Cone = 45, Knockback = 40, Color = rgb(150, 240, 100) }),
	HI_ManteReligieuse_DanseDesLames = With(Def("ConeBurst", "R", 9, 32, 10, 0, "Danse des lames tout autour de soi.", "Bleed", 3, 0.35), { Name = "Danse des lames", Cone = 180, Knockback = 35, Anim = "Spin", Color = rgb(150, 240, 100) }),
	HI_ManteReligieuse_Etreinte = With(Def("Grab", "F", 9, 30, 9, 0, "Étreinte mortelle des pattes ravisseuses.", "Bleed", 4, 0.3), { Name = "Étreinte mortelle", Color = rgb(150, 240, 100) }),

	-- Guêpe Émeraude (Assassin) : dard rapide / essaim / contrôle mental (R) / dash piqué.
	IF_GuepeEmeraude_DardRapide = With(Def("StatusBite", "LeftClick", 0.9, 0, 0, 0, "Dard rapide : un peu de venin.", "Poison", 2, 0.15), { Name = "Dard rapide", Anim = "Bite", Color = rgb(40, 220, 160) }),
	IF_GuepeEmeraude_Essaim = With(Def("ConeBurst", "E", 9, 12, 12, 0, "Appelle un essaim piquant devant soi.", "Poison", 3, 0.3), { Name = "Essaim", Cone = 50, Knockback = 10, Anim = "Spin", Color = rgb(40, 220, 160) }),
	IF_GuepeEmeraude_DashPique = With(Def("LungeCharge", "F", 6, 22, 18, 0, "Dash piqué, dard en avant."), { Name = "Dash piqué", Cone = 40, Knockback = 35, Color = rgb(40, 220, 160) }),
	HI_GuepeEmeraude_LamesDards = With(Def("StatusBite", "LeftClick", 0.85, 0, 0, 0, "Lames-dards des avant-bras : venin.", "Poison", 3, 0.3), { Name = "Lames-dards", Knockback = 45, Anim = "Bite", Color = rgb(30, 240, 170) }),
	HI_GuepeEmeraude_TempeteDAiles = With(Def("ConeBurst", "E", 10, 26, 16, 0, "Tempête d'ailes : repousse et étourdit.", "Stun", 0.8, 1), { Name = "Tempête d'ailes", Cone = 120, Knockback = 55, Anim = "Spin", Color = rgb(30, 240, 170) }),
	HI_GuepeEmeraude_Plongeon = With(Def("Leap", "R", 8, 42, 28, 0, "Plongeon émeraude, dard en avant : étourdit.", "Stun", 1, 1), { Name = "Plongeon émeraude", Cone = 55, Knockback = 40, Color = rgb(30, 240, 170) }),
	HI_GuepeEmeraude_DardNeuro = With(Def("StatusBite", "F", 14, 30, 6, 0, "Dard neurotoxique : inverse les contrôles de la cible.", "InvertControls", 4, 1), { Name = "Dard neurotoxique", Anim = "Bite", Color = rgb(200, 30, 40) }),

	-- Veuve Noire (Tisseur) : forme insecte déjà complète (toile, tir, morsure, fil).
	HI_VeuveNoire_CrochetsMortels = With(Def("StatusBite", "LeftClick", 1.1, 0, 0, 0, "Crochets mortels : venin foudroyant.", "Poison", 6, 0.45), { Name = "Crochets mortels", Knockback = 45, Anim = "Bite", Color = rgb(200, 20, 40) }),
	HI_VeuveNoire_SalveVenin = With(Def("Projectile", "E", 6, 24, 40, 0, "Crache une salve de venin.", "Poison", 5, 0.45), { Name = "Salve de venin", Knockback = 20, Anim = "Shoot", Color = rgb(200, 20, 40) }),
	HI_VeuveNoire_FiletGeant = With(Def("ConeBurst", "R", 11, 16, 18, 0, "Filet géant : englue tout devant soi.", "Glue", 3, 0.8), { Name = "Filet géant", Cone = 80, Knockback = 0, Anim = "Shoot", Color = rgb(240, 240, 250) }),
	HI_VeuveNoire_BaiserMortel = With(Def("Grab", "F", 10, 28, 9, 0, "Enlace la proie et la mord : venin.", "Poison", 5, 0.5), { Name = "Baiser de la veuve", Color = rgb(200, 20, 40) }),

	-- Papillon Monarque (Volant fragile) : la forme insecte complète Courant ascendant (R).
	IF_PapillonMonarque_Trompe = With(Def("StatusBite", "LeftClick", 1.3, 0, 0, 0, "Coup de trompe toxique.", "Poison", 2, 0.15), { Name = "Trompe", Anim = "Bite", Color = rgb(255, 140, 30) }),
	IF_PapillonMonarque_Ecailles = With(Def("ConeBurst", "E", 9, 8, 12, 0, "Poudre d'écailles : aveugle devant soi.", "Blind", 2, 1), { Name = "Poudre d'écailles", Cone = 60, Knockback = 10, Anim = "Spin", Color = rgb(255, 170, 60) }),
	IF_PapillonMonarque_Battement = With(Def("ConeBurst", "F", 8, 6, 10, 0, "Grand battement d'ailes qui repousse."), { Name = "Battement d'ailes", Cone = 70, Knockback = 45, Anim = "Spin", Color = rgb(255, 140, 30) }),
	HI_PapillonMonarque_PaumesToxiques = With(Def("StatusBite", "LeftClick", 1.1, 0, 0, 0, "Paumes couvertes d'écailles toxiques.", "Poison", 3, 0.3), { Name = "Paumes toxiques", Knockback = 45, Anim = "Bite", Color = rgb(255, 140, 30) }),
	HI_PapillonMonarque_Tornade = With(Def("ConeBurst", "E", 10, 22, 18, 0, "Tornade d'écailles : aveugle et repousse.", "Blind", 2, 1), { Name = "Tornade d'écailles", Cone = 140, Knockback = 60, Anim = "Spin", Color = rgb(255, 150, 40) }),
	HI_PapillonMonarque_Envol = With(Def("Leap", "R", 8, 30, 30, 0, "Envol foudroyant sur la cible : venin.", "Poison", 3, 0.3), { Name = "Envol foudroyant", Cone = 55, Knockback = 35, Color = rgb(255, 150, 40) }),
	HI_PapillonMonarque_NuageToxique = With(Def("ConeBurst", "F", 12, 18, 14, 0, "Nuage toxique tout autour de soi.", "Poison", 5, 0.4), { Name = "Nuage toxique", Cone = 180, Knockback = 0, Anim = "Spin", Color = rgb(180, 220, 60) }),

	-- Libellule Empereur (Volant, la plus rapide) : la forme insecte complète Interception (F).
	IF_LibelluleEmpereur_Machoires = With(Def("StatusBite", "LeftClick", 1.0, 0, 0, 0, "Mâchoires de chasse : saignement.", "Bleed", 2, 0.2), { Name = "Mâchoires de chasse", Anim = "Bite", Color = rgb(60, 150, 255) }),
	IF_LibelluleEmpereur_Interception = With(Def("LungeCharge", "E", 5, 22, 24, 0, "Fond en ligne droite sur la proie."), { Name = "Interception", Cone = 40, Knockback = 35, Color = rgb(60, 150, 255) }),
	IF_LibelluleEmpereur_Vrille = With(Def("Leap", "R", 7, 18, 24, 0, "Vrille aérienne sur la proie."), { Name = "Vrille", Cone = 55, Color = rgb(60, 150, 255) }),
	HI_LibelluleEmpereur_Serres = With(Def("StatusBite", "LeftClick", 0.85, 0, 0, 0, "Serres-épines : saignement.", "Bleed", 3, 0.3), { Name = "Serres", Knockback = 45, Anim = "Bite", Color = rgb(70, 170, 255) }),
	HI_LibelluleEmpereur_Supersonique = With(Def("LungeCharge", "E", 5, 36, 32, 0, "Ruée supersonique."), { Name = "Ruée supersonique", Cone = 50, Knockback = 60, Color = rgb(70, 170, 255) }),
	HI_LibelluleEmpereur_AilesLames = With(Def("ConeBurst", "R", 9, 22, 14, 0, "Quatre ailes-lames : étourdit et repousse.", "Stun", 0.6, 1), { Name = "Ailes-lames", Cone = 120, Knockback = 50, Anim = "Spin", Color = rgb(70, 170, 255) }),
	HI_LibelluleEmpereur_Rapt = With(Def("Grab", "F", 9, 26, 12, 0, "Rapt aérien : saisit puis projette la proie."), { Name = "Rapt aérien", Knockback = 70, Color = rgb(70, 170, 255) }),

	-- Bousier (Tank bagarreur) : ses pouvoirs d'espèce (InsectData) puis sa forme insecte.
	IF_Bousier_BouleDeFumier = With(Def("Projectile", "E", 7, 22, 24, 0, "Lance une boule de fumier : ralentit.", "Slow", 2, 0.5), { Name = "Boule de fumier", Knockback = 30, Anim = "Shoot", Color = rgb(120, 85, 50) }),
	IF_Bousier_Roulade = With(Def("LungeCharge", "R", 8, 24, 16, 0, "Roule en boule et percute."), { Name = "Roulade", Cone = 50, Knockback = 55, Color = rgb(120, 85, 50) }),
	IF_Bousier_CoupDePelle = With(Def("StatusBite", "LeftClick", 1.5, 0, 0, 0, "Coup de tête-pelle : le coup final projette."), { Name = "Coup de pelle", Knockback = 45, Anim = "Bite", Color = rgb(120, 85, 50) }),
	IF_Bousier_Pelletee = With(Def("ConeBurst", "F", 9, 14, 8, 0, "Pelletée de terre : aveugle devant soi.", "Blind", 2, 1), { Name = "Pelletée de terre", Cone = 70, Knockback = 20, Anim = "Slam", Color = rgb(140, 105, 70) }),
	HI_Bousier_Poings = With(Def("StatusBite", "LeftClick", 1.3, 0, 0, 0, "Poings de bousier : le coup final projette.", "Slow", 1, 0.3), { Name = "Poings de bousier", Knockback = 70, Anim = "Bite", Color = rgb(140, 100, 60) }),
	HI_Bousier_BouleGeante = With(Def("Projectile", "E", 8, 42, 34, 0, "Boule géante : étourdit à l'impact.", "Stun", 1, 1), { Name = "Boule géante", Knockback = 70, Anim = "Shoot", Color = rgb(140, 100, 60) }),
	HI_Bousier_RouleauCompresseur = With(Def("LungeCharge", "R", 9, 46, 24, 0, "Rouleau compresseur."), { Name = "Rouleau compresseur", Cone = 60, Knockback = 85, Color = rgb(140, 100, 60) }),
	HI_Bousier_Eruption = With(Def("ConeBurst", "F", 12, 30, 14, 0, "Éruption de terre tout autour : étourdit.", "Stun", 1.2, 1), { Name = "Éruption de terre", Cone = 160, Knockback = 40, Anim = "Slam", Color = rgb(140, 105, 70) }),

	-- ==========================================
	-- 5 ANIMAUX GÉANTS (pilotés par l'IA, Slot = "AI")
	-- ==========================================
	-- Clé distincte de PiqueDuCiel (Oiseau jouable) : un doublon écrasait le E du joueur.
	PiqueDuCielGeant = Def("LungeCharge", "AI", 8, 90, 40, 0, "L'oiseau fond du ciel à grande vitesse sur une proie à découvert."),
	LangueGrappinCamouflage = Def("Grab", "AI", 10, 55, 22, 0, "Langue grappin ultra-rapide qui colle et avale la proie."),
	AspirationEtSautHorsDeLEau = Def("ConeBurst", "AI", 12, 70, 14, 0, "Aspire les insectes proches puis saute hors de l'eau."),
	CarapaceInvulnerableDeFace = Def("ArmorBuff", "AI", 0, 1, 0, 0, "Invulnérable de face, vulnérable uniquement attaqué par l'arrière."),
	TremblementBranchesEtChuteDeFruits = Def("ConeBurst", "AI", 9, 20, 18, 0, "Fait trembler l'arbre: secoue les insectes grimpeurs et fait tomber des fruits."),
}

return AbilityCatalog
