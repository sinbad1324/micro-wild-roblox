--!strict
-- WildInsectService.luau
-- Insectes sauvages PNJ : des CENTAINES sur toute la carte, toutes les espèces d'insectes (InsectData,
-- hors animaux jouables), chacune dans un biome qui lui convient. Corps = mannequin adulte construit
-- par InsectVisualService (même rendu et même animation que les joueurs, tag "WildInsect").
--
-- Passage à l'échelle (centaines d'IA) :
--   * Un PNJ est d'abord une simple table de données (position, état, vie) simulée à 1 Hz sans
--     raycast. Il ne reçoit un CORPS (Model + Humanoid + ~60 parts) que si un joueur est à moins de
--     BODY_RANGE ; corps rendu au pool (ServerStorage, réutilisé par espèce) au-delà de BODY_RELEASE.
--     Au plus MAX_BODIES corps à la fois (les plus proches d'abord), BODY_SPAWNS_PER_TICK créations
--     par tick pour lisser les pics de construction.
--   * Grille spatiale (cellules de GRID_CELL studs) reconstruite à chaque tick de présence : les
--     recherches de voisins (proies, alerte du groupe) ne parcourent pas toute la population.
--   * Avec corps : décisions à 5 Hz, déplacement chaque frame, CFrame envoyé chaque frame près des
--     joueurs (NEAR_RENDER) sinon à 10 Hz.
--
-- Comportement (machine à états selon le régime) :
--   Idle / Wander : flâne autour de son point d'attache ; les volants planent, les aquatiques au fond.
--   Chase   : un carnivore attaque un joueur trop proche (laisse autour du territoire) ; tout insecte
--             mordu riposte. Après chaque morsure : Recoil (recul bref) puis nouvel assaut.
--   Hunt    : un carnivore affamé chasse un PNJ herbivore voisin (écosystème vivant, même sans joueur) :
--             bond rapide au départ puis s'essouffle ; repu après une prise.
--   Flee    : un herbivore fuit un joueur ou un prédateur ; il donne l'alerte et ses voisins herbivores
--             fuient avec lui. Tout insecte très blessé fuit.
--   Stalk   : un prédateur traque d'abord sa cible à pas lents, puis BONDIT quand il est assez près ;
--             en poursuite il vise là où va la cible (anticipation), pas là où elle est.
--   Prudence : un prédateur n'attaque pas un joueur bien plus fort que lui (il s'écarte).
--   Rancune : un PNJ se souvient de qui l'a blessé (il l'attaque ou le fuit en le revoyant).
--   Défense de colonie : insectes sociaux (fourmis, abeilles, termites, guêpes) : attaquer l'un
--             fait venir ses congénères voisins à la rescousse.
--   Jour / nuit : les espèces diurnes se reposent la nuit près de leur gîte, les nocturnes
--             (araignées, scorpion, scolopendre...) chassent davantage.
--   Évite les obstacles (rayon devant lui, contournement) quand un joueur est assez près pour le voir.
-- Mort : carcasse (nourriture) + PE au tueur (anti-farm), réapparition ailleurs après un délai.

local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")

local InsectData = require(ReplicatedStorage.shared.InsectData)
local EvolutionTraits = require(ReplicatedStorage.shared.EvolutionTraits)
local WorldLayout = require(ReplicatedStorage.shared.WorldLayout)
local GameConstants = require(ServerScriptService.constant.GameConstants)
local DamageService = require(ServerScriptService.services.DamageService)
local CarcassService = require(ServerScriptService.services.CarcassService)
local InsectVisualService = require(ServerScriptService.services.InsectVisualService)
local ProgressionService = require(ServerScriptService.services.ProgressionService)
local StatusEffectService = require(ServerScriptService.services.StatusEffectService)

local WildInsectService = {}

local TAG = "WildInsect"
local WILD_TOTAL = 300 -- toutes les espèces au moins une fois, puis des doublons
-- Corps (virtualisation)
local BODY_RANGE = 170 -- un joueur à moins de ça : le PNJ reçoit un corps
local BODY_RELEASE = 210 -- plus aucun joueur à moins de ça : corps rendu au pool
local MAX_BODIES = 90
local BODY_SPAWNS_PER_TICK = 4
local POOL_PER_SPECIES = 4
local NEAR_RENDER = 90 -- CFrame chaque frame en dessous, 10 Hz au-delà
local MID_RENDER_SECONDS = 0.1
-- Cadences
local THINK_SECONDS = 0.2
local GROUND_SECONDS = 0.2
local FAR_TICK_SECONDS = 1
local PRESENCE_SECONDS = 0.5
local GRID_CELL = 64
-- Comportement
local WANDER_RADIUS = 28
local IDLE_MIN, IDLE_MAX = 1.5, 6
local AGGRO_RANGE = 14
local FLEE_RANGE = 12
local ALARM_RANGE = 14 -- voisins herbivores qui fuient avec celui qui donne l'alerte
local LEASH = 55
local CHASE_MAX_SECONDS = 12
local AGGRESSION_MEMORY = 4
local RECOIL_SECONDS = 0.45
local HUNT_RANGE = 30
local HUNT_MAX_SECONDS = 14
local HUNT_BURST_SECONDS = 2.5 -- bond de départ du prédateur (puis il s'essouffle)
local HUNGRY_MIN, HUNGRY_MAX = 25, 70 -- délai avant la prochaine chasse (s)
local SATED_MIN, SATED_MAX = 90, 160 -- après une prise
local BITE_RANGE = 3.5
local BITE_COOLDOWN = 1.6
local BITE_DAMAGE_FACTOR = 0.5 -- contre les joueurs
-- Contre une proie PNJ : embuscade (la proie ne voit pas venir le prédateur, morsure à la nuque).
-- 7-22 dégâts par morsure contre 65-280 PV : la proie fuyait toujours. Ici 1 à 4 morsures.
local HUNT_DAMAGE_FACTOR = 2.5
local PREY_MAX_SIZE_RATIO = 1.2 -- on ne chasse pas plus gros que soi (PV max)
-- Chasse loin des joueurs (sans corps, 1 Hz) : issue tirée au sort, personne ne la voit.
local ABSTRACT_HUNT_SUCCESS = 0.4
local REGEN_PER_SECOND = 0.01 -- part de la vie max récupérée par seconde au calme
local RESPAWN_SECONDS = 60
local KILL_POINTS = math.floor(GameConstants.KILL_EVOLUTION_POINTS * 0.5)
local KILL_REWARD_COOLDOWN = 120 -- même PNJ, même tueur
local MAX_STEP_HEIGHT = 8
local FLY_HEIGHT_MIN, FLY_HEIGHT_MAX = 5, 11
local AVOID_DISTANCE = 5
-- Intelligence
local STALK_RANGE = 26 -- un prédateur repère et traque un joueur à cette distance
local POUNCE_RANGE = 9 -- puis bondit quand il est assez près
local POUNCE_SECONDS = 1.2
local STALK_SPEED = 0.45 -- × vitesse : approche furtive
local LEAD_SECONDS = 0.35 -- anticipation de la trajectoire de la cible
local WARY_HEALTH_RATIO = 2.2 -- joueur à plus de 2.2× sa vie max : trop fort, on ne l'attaque pas
local GRUDGE_SECONDS = 40
local GRUDGE_RANGE = 35
local DEFEND_RANGE = 25
local NOCTURNAL: { [string]: boolean } = {
	VeuveNoire = true, ScorpionEmpereur = true, ScolopendreGeante = true, Luciole = true,
	MoustiqueTigre = true, Nepe = true, Argyronete = true,
}
local DETOUR_SECONDS = 0.7

type Mode = "Wander" | "Idle" | "Stalk" | "Chase" | "Recoil" | "Hunt" | "Flee" | "Dead"

type Wild = {
	Index: number,
	SpeciesId: string,
	Name: string,
	Diet: string,
	Flyer: boolean,
	Aquatic: boolean,
	Home: Vector3,
	Model: Model?,
	Root: BasePart?,
	Humanoid: Humanoid?,
	MaxHealth: number,
	Health: number, -- vie conservée quand le corps est rendu au pool
	HalfHeight: number,
	Position: Vector3, -- pieds au sol (ou au fond de l'eau)
	GroundY: number,
	FlyHeight: number,
	Heading: Vector3,
	Goal: Vector3?,
	Speed: number,
	Mode: Mode,
	ModeSince: number,
	ChaseSince: number,
	Timer: number,
	Target: Player?, -- joueur poursuivi / fui
	Prey: Wild?, -- PNJ chassé
	Threat: Wild?, -- prédateur PNJ fui
	FleeFrom: Vector3?,
	NextBiteAt: number,
	NextHuntAt: number,
	Grudge: Player?, -- dernier joueur qui l'a blessé
	GrudgeUntil: number,
	PounceUntil: number,
	Detour: Vector3?,
	DetourUntil: number,
	PlayerDistance: number,
	ThinkAcc: number,
	GroundAcc: number,
	FarAcc: number,
	RenderAcc: number,
	Seed: number,
}

local wilds: { Wild } = {}
local folder: Folder? = nil
local poolFolder: Folder? = nil
local pool: { [string]: { Model } } = {}
local bodyCount = 0
local playerRoots: { [Player]: BasePart } = {}
local lastKillReward: { [number]: { [number]: number } } = {}
local grid: { [number]: { Wild } } = {}

local landParams = RaycastParams.new()
landParams.FilterType = Enum.RaycastFilterType.Exclude
landParams.IgnoreWater = false -- un insecte terrestre s'arrête au bord de l'eau
local waterParams = RaycastParams.new()
waterParams.FilterType = Enum.RaycastFilterType.Exclude
waterParams.IgnoreWater = true -- un aquatique marche au fond

local function getFolder(): Folder
	if folder and folder.Parent then
		return folder
	end
	local created = Instance.new("Folder")
	created.Name = "WildInsects"
	created.Parent = workspace
	folder = created
	landParams.FilterDescendantsInstances = { created }
	waterParams.FilterDescendantsInstances = { created }
	return created
end

local function getPoolFolder(): Folder
	if poolFolder and poolFolder.Parent then
		return poolFolder
	end
	local created = Instance.new("Folder")
	created.Name = "WildInsectPool"
	created.Parent = ServerStorage -- hors du workspace : ni répliqué, ni simulé
	poolFolder = created
	return created
end

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

-- ============================================================
-- Grille spatiale (voisins sans parcourir toute la population)
-- ============================================================

local function cellKey(cx: number, cz: number): number
	return (cx + 512) * 1024 + (cz + 512)
end

local function rebuildGrid()
	table.clear(grid)
	for _, w in ipairs(wilds) do
		if w.Mode ~= "Dead" then
			local key = cellKey(w.Position.X // GRID_CELL, w.Position.Z // GRID_CELL)
			local cell = grid[key]
			if not cell then
				cell = {}
				grid[key] = cell
			end
			table.insert(cell, w)
		end
	end
end

-- Le plus proche voisin vivant qui satisfait `accept`, dans `radius` (radius <= GRID_CELL).
local function nearestWild(w: Wild, radius: number, accept: (other: Wild) -> boolean): Wild?
	local cx, cz = w.Position.X // GRID_CELL, w.Position.Z // GRID_CELL
	local best: Wild? = nil
	local bestDistance = radius
	for dx = -1, 1 do
		for dz = -1, 1 do
			local cell = grid[cellKey(cx + dx, cz + dz)]
			if cell then
				for _, other in ipairs(cell) do
					if other ~= w and other.Mode ~= "Dead" and accept(other) then
						local distance = (other.Position - w.Position).Magnitude
						if distance < bestDistance then
							best, bestDistance = other, distance
						end
					end
				end
			end
		end
	end
	return best
end

local function forEachWildNear(w: Wild, radius: number, fn: (other: Wild) -> ())
	local cx, cz = w.Position.X // GRID_CELL, w.Position.Z // GRID_CELL
	for dx = -1, 1 do
		for dz = -1, 1 do
			local cell = grid[cellKey(cx + dx, cz + dz)]
			if cell then
				for _, other in ipairs(cell) do
					if other ~= w and other.Mode ~= "Dead" and (other.Position - w.Position).Magnitude <= radius then
						fn(other)
					end
				end
			end
		end
	end
end

-- ============================================================
-- Placement
-- ============================================================

type Biome = { Center: Vector3, Radius: number }
local LAND_BIOMES: { Biome } = {
	{ Center = WorldLayout.STUMP_CENTER, Radius = WorldLayout.STUMP_RADIUS },
	{ Center = WorldLayout.PRAIRIE_CENTER, Radius = WorldLayout.PRAIRIE_RADIUS },
	{ Center = WorldLayout.ROCKS_CENTER, Radius = WorldLayout.ROCKS_RADIUS },
	{ Center = WorldLayout.OAK_CENTER, Radius = WorldLayout.OAK_RADIUS },
}
local AIR_BIOMES: { Biome } = {
	{ Center = WorldLayout.OAK_CENTER, Radius = WorldLayout.OAK_RADIUS },
	{ Center = WorldLayout.PRAIRIE_CENTER, Radius = WorldLayout.PRAIRIE_RADIUS },
	{ Center = WorldLayout.POND_CENTER, Radius = WorldLayout.POND_RADIUS },
	{ Center = WorldLayout.STUMP_CENTER, Radius = WorldLayout.STUMP_RADIUS },
}

local function pondZones(): { BasePart }
	local zones: { BasePart } = {}
	for _, zone in ipairs(CollectionService:GetTagged("PondZone")) do
		if zone:IsA("BasePart") then
			table.insert(zones, zone)
		end
	end
	return zones
end

-- Point au sol (terrestre/volant) ou au fond d'une mare (aquatique), ou nil si rien de valable.
local function findSpot(aquatic: boolean, flyer: boolean, rng: Random): Vector3?
	local limit = WorldLayout.MAP_HALF - 30
	if aquatic then
		local zones = pondZones()
		local level = workspace:GetAttribute("PondWaterLevel")
		if #zones == 0 or type(level) ~= "number" then
			return nil
		end
		for _ = 1, 8 do
			local zone = zones[rng:NextInteger(1, #zones)]
			local local_ = Vector3.new(rng:NextNumber(-0.4, 0.4) * zone.Size.X, 0, rng:NextNumber(-0.4, 0.4) * zone.Size.Z)
			local point = zone.CFrame * local_
			local hit = workspace:Raycast(Vector3.new(point.X, level, point.Z), Vector3.new(0, -60, 0), waterParams)
			if hit and hit.Position.Y < level - 1 then
				return hit.Position
			end
		end
		return nil
	end
	local biomes = if flyer then AIR_BIOMES else LAND_BIOMES
	for _ = 1, 12 do
		local biome = biomes[rng:NextInteger(1, #biomes)]
		local angle = rng:NextNumber(0, math.pi * 2)
		-- Racine carrée : densité uniforme sur le disque (pas d'amas au centre du biome).
		local radius = math.sqrt(rng:NextNumber(0.02, 1)) * biome.Radius * 0.95
		local x = math.clamp(biome.Center.X + math.cos(angle) * radius, -limit, limit)
		local z = math.clamp(biome.Center.Z + math.sin(angle) * radius, -limit, limit)
		local hit = workspace:Raycast(Vector3.new(x, WorldLayout.GROUND_TOP_Y + 120, z), Vector3.new(0, -260, 0), landParams)
		if hit and hit.Material ~= Enum.Material.Water then
			return hit.Position
		end
	end
	return nil
end

-- ============================================================
-- Corps (créé à la demande, réutilisé via le pool)
-- ============================================================

local function render(w: Wild, now: number)
	local root = w.Root
	if not root then
		return
	end
	local lift = 0
	if w.Flyer then
		-- Vol : altitude propre + ondulation lente, plus bas quand il attaque ou chasse.
		local height = if w.Mode == "Chase" or w.Mode == "Hunt" then 2.5 else w.FlyHeight
		lift = height + math.sin(now * 1.7 + w.Seed) * 0.8
	end
	local center = w.Position + Vector3.new(0, w.HalfHeight + lift, 0)
	root.CFrame = CFrame.lookAt(center, center + w.Heading)
end

local onDeath: (w: Wild, model: Model) -> ()
local owners: { [Model]: Wild } = {} -- corps -> PNJ qui l'occupe

local function buildModel(w: Wild): Model
	local species = InsectData[w.SpeciesId]
	local model = Instance.new("Model")
	model.Name = w.Name
	local root = Instance.new("Part")
	root.Name = "HumanoidRootPart"
	root.Size = Vector3.new(2, 2, 1)
	root.Transparency = 1
	root.Anchored = true
	root.CanCollide = false
	root.CanQuery = false
	root.CanTouch = false
	root.CFrame = CFrame.new(w.Position)
	root.Parent = model
	model.PrimaryPart = root
	local humanoid = Instance.new("Humanoid")
	humanoid.DisplayName = w.Name
	humanoid.HipHeight = 0
	humanoid.RequiresNeck = false
	humanoid.BreakJointsOnDeath = false
	humanoid.NameDisplayDistance = 45
	humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.DisplayWhenDamaged
	humanoid.MaxHealth = if species then species.MaxHealth else 100
	humanoid.Health = humanoid.MaxHealth
	humanoid.Parent = model
	model:SetAttribute("SpeciesId", w.SpeciesId)
	model:SetAttribute("HitRadius", 2)
	model:SetAttribute("Flying", if w.Flyer then true else nil) -- lu par InsectAnimationController
	InsectVisualService.ApplyVisual(model, w.SpeciesId, "Adulte", nil)
	humanoid.Died:Connect(function()
		local owner = owners[model]
		if owner then
			onDeath(owner, model)
		end
	end)
	return model
end

-- État de combat d'une vie précédente, effacé au recyclage (les marqueurs du rendu restent).
local COMBAT_ATTRIBUTES = { "LastAttackAt", "LastAttackerUserId", "BiteAt", "Marked", "ActiveArmor", "CamouflageLevel" }

local function acquireBody(w: Wild)
	local stack = pool[w.SpeciesId]
	local model = if stack and #stack > 0 then table.remove(stack) else nil
	if model then
		-- Corps recyclé : plus aucune trace de sa vie précédente (statuts, dernier agresseur...).
		for _, name in ipairs(COMBAT_ATTRIBUTES) do
			model:SetAttribute(name, nil)
		end
		for name in pairs(model:GetAttributes()) do
			if string.sub(name, 1, 7) == "Status_" then
				model:SetAttribute(name, nil)
			end
		end
	else
		model = buildModel(w)
	end
	local body = model :: Model
	local root = body.PrimaryPart :: BasePart
	local humanoid = body:FindFirstChildOfClass("Humanoid") :: Humanoid
	humanoid.Health = math.clamp(w.Health, 1, humanoid.MaxHealth)
	owners[body] = w
	w.Model = body
	w.Root = root
	w.Humanoid = humanoid
	w.HalfHeight = root.Size.Y / 2
	w.GroundAcc = GROUND_SECONDS -- recale au sol dès la première frame
	render(w, os.clock())
	body.Parent = getFolder()
	-- Tag posé après le placement : combat et animation ne voient qu'un insecte complet.
	CollectionService:AddTag(body, TAG)
	bodyCount += 1
end

local function releaseBody(w: Wild)
	local model = w.Model
	if not model then
		return
	end
	local humanoid = w.Humanoid
	if humanoid and humanoid.Health <= 0 then
		onDeath(w, model) -- mort avant que Died n'arrive : carcasse + réapparition, pas de corps à 1 PV
		return
	end
	w.Health = if humanoid then humanoid.Health else w.Health
	CollectionService:RemoveTag(model, TAG)
	StatusEffectService.Clear(model) -- glu, poison... ne suivent pas le corps au pool
	owners[model] = nil
	w.Model, w.Root, w.Humanoid = nil, nil, nil
	bodyCount -= 1
	local stack = pool[w.SpeciesId]
	if not stack then
		stack = {}
		pool[w.SpeciesId] = stack
	end
	if humanoid and humanoid.Health > 0 and #stack < POOL_PER_SPECIES then
		model.Parent = getPoolFolder()
		table.insert(stack, model)
	else
		model:Destroy()
	end
end

local function respawnLater(w: Wild)
	task.delay(RESPAWN_SECONDS, function()
		local spot = findSpot(w.Aquatic, w.Flyer, Random.new())
		if spot then
			w.Home = spot
		end
		w.Position = w.Home
		w.GroundY = w.Home.Y
		w.Health = w.MaxHealth
		w.Goal, w.Target, w.Prey, w.Threat, w.FleeFrom = nil, nil, nil, nil, nil
		w.Mode = "Idle"
		w.ModeSince = os.clock()
		w.Timer = os.clock() + 2
		-- Le corps reviendra tout seul si un joueur est proche (tick de présence).
	end)
end

onDeath = function(w: Wild, model: Model)
	if w.Model ~= model or w.Mode == "Dead" then
		return
	end
	w.Mode = "Dead"
	local root = w.Root
	local ok, err = pcall(function()
		local template = InsectVisualService.BuildCarcassTemplate(model)
		CarcassService.SpawnCarcassFor(if root then root.Position else w.Position, w.Name, false, model:GetScale(), template)
	end)
	if not ok then
		warn("[WildInsectService] carcasse : " .. tostring(err))
	end
	local killerId = model:GetAttribute("LastAttackerUserId")
	local killer = if type(killerId) == "number" then Players:GetPlayerByUserId(killerId) else nil
	if killer then
		local now = os.clock()
		local perWild = lastKillReward[killer.UserId] or {}
		lastKillReward[killer.UserId] = perWild
		local last = perWild[w.Index]
		if not last or now - last >= KILL_REWARD_COOLDOWN then
			perWild[w.Index] = now
			ProgressionService.AddEvolutionPoints(killer, KILL_POINTS)
			ProgressionService.AddExperience(killer, 30, "Chasse")
		end
	end
	owners[model] = nil
	CollectionService:RemoveTag(model, TAG)
	w.Model, w.Root, w.Humanoid = nil, nil, nil
	bodyCount -= 1
	model:Destroy() -- un Humanoid mort ne se recycle pas
	respawnLater(w)
end

-- Mort sans corps (proie tuée loin de tout joueur) : pas de carcasse à montrer.
local function killAbstract(w: Wild)
	if w.Mode == "Dead" then
		return
	end
	w.Mode = "Dead"
	w.Health = 0
	respawnLater(w)
end

-- ============================================================
-- Comportement
-- ============================================================

local function setMode(w: Wild, mode: Mode, now: number)
	if w.Mode ~= mode then
		w.Mode = mode
		w.ModeSince = now
	end
end

local function nearestPlayer(w: Wild, range: number): (Player?, BasePart?, number)
	local best: Player? = nil
	local bestRoot: BasePart? = nil
	local bestDistance = range
	for player, root in pairs(playerRoots) do
		local distance = (root.Position - w.Position).Magnitude
		if distance < bestDistance then
			best, bestRoot, bestDistance = player, root, distance
		end
	end
	return best, bestRoot, bestDistance
end

-- Fuite + alerte : les herbivores voisins au calme fuient la même menace (une seule propagation).
local function startFlee(w: Wild, now: number, player: Player?, threat: Wild?, from: Vector3, alarm: boolean)
	w.Target, w.Threat, w.FleeFrom = player, threat, from
	w.Prey = nil
	setMode(w, "Flee", now)
	if alarm then
		forEachWildNear(w, ALARM_RANGE, function(other)
			if other.Diet == "Herbivore" and (other.Mode == "Idle" or other.Mode == "Wander") then
				startFlee(other, now, player, threat, from, false)
			end
		end)
	end
end

-- Peut-il atteindre cette proie ? (un marcheur n'attrape pas un volant, l'eau reste à part)
local function canHunt(hunter: Wild, prey: Wild): boolean
	if prey.Diet ~= "Herbivore" or prey.Aquatic ~= hunter.Aquatic or prey.MaxHealth > hunter.MaxHealth * PREY_MAX_SIZE_RATIO then
		return false
	end
	return hunter.Flyer or not prey.Flyer
end

local function bite(w: Wild, now: number, damage: number, victim: Model?, prey: Wild?)
	w.NextBiteAt = now + BITE_COOLDOWN
	local model = w.Model
	if model then
		model:SetAttribute("BiteAt", now) -- animé par les clients (mâchoires)
	end
	if victim then
		DamageService.ApplyDamage(victim, damage)
	elseif prey then
		prey.Health -= damage
		if prey.Health <= 0 then
			killAbstract(prey)
		end
	end
end

-- Trop fort pour être attaqué ? (vie max du joueur, qui grandit avec niveau, traits et caste)
local function tooStrong(w: Wild, playerRoot: BasePart): boolean
	local character = playerRoot.Parent
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	return humanoid ~= nil and humanoid.MaxHealth > w.MaxHealth * WARY_HEALTH_RATIO
end

local function startChase(w: Wild, now: number, player: Player, pounce: boolean)
	w.Target, w.Prey = player, nil
	w.ChaseSince = now
	w.PounceUntil = if pounce then now + POUNCE_SECONDS else 0
	setMode(w, "Chase", now)
end

local function isSocialDefender(w: Wild): boolean
	return EvolutionTraits.IsSocial(w.SpeciesId)
end

local function think(w: Wild, now: number)
	local model = w.Model
	local humanoid = w.Humanoid
	local species = InsectData[w.SpeciesId]
	-- Glu / ralentissement / étourdissement (StatusEffectService) appliqués à la vitesse de l'IA.
	local baseSpeed = (if species then species.WalkSpeed else 14) * (if model then StatusEffectService.GetSpeedFactor(model) else 1)
	if w.Flyer then
		baseSpeed *= 1.2
	end
	local health = if humanoid then humanoid.Health else w.Health
	local hurt = health < w.MaxHealth * 0.3
	local damage = (if species then species.Damage else 10) * BITE_DAMAGE_FACTOR

	-- Riposte : un insecte mordu par un joueur poursuit son agresseur (ou fuit s'il est faible).
	if model then
		local lastHit = model:GetAttribute("LastAttackAt")
		local attackerId = model:GetAttribute("LastAttackerUserId")
		local hitRecently = type(lastHit) == "number" and now - lastHit < AGGRESSION_MEMORY
		if hitRecently and type(attackerId) == "number" and w.Mode ~= "Chase" and w.Mode ~= "Recoil" and w.Mode ~= "Flee" then
			local attacker = Players:GetPlayerByUserId(attackerId)
			local attackerRoot = attacker and playerRoots[attacker]
			if attacker and attackerRoot then
				w.Grudge, w.GrudgeUntil = attacker, now + GRUDGE_SECONDS
				local social = isSocialDefender(w)
				if hurt or (w.Diet == "Herbivore" and not social) then
					startFlee(w, now, attacker, nil, attackerRoot.Position, w.Diet == "Herbivore")
				else
					startChase(w, now, attacker, false)
				end
				-- Colonie attaquée : les congénères voisins en état de se battre viennent défendre.
				if social then
					forEachWildNear(w, DEFEND_RANGE, function(other)
						if other.SpeciesId == w.SpeciesId and other.Model and other.Mode ~= "Chase" and other.Mode ~= "Recoil"
							and other.Health > other.MaxHealth * 0.3 then
							other.Grudge, other.GrudgeUntil = attacker, now + GRUDGE_SECONDS
							startChase(other, now, attacker, true)
						end
					end)
				end
			end
		end
	end

	if w.Mode == "Chase" or w.Mode == "Recoil" then
		local target = w.Target
		local targetRoot = target and playerRoots[target]
		if not target or not targetRoot or now - w.ChaseSince > CHASE_MAX_SECONDS or flat(w.Position - w.Home).Magnitude > LEASH then
			w.Target = nil
			setMode(w, "Wander", now)
			w.Goal = w.Home
			w.Speed = baseSpeed * 0.8
			return
		end
		if w.Mode == "Recoil" then
			-- Frappe puis recul : il se replace avant le prochain assaut (pas collé à la cible).
			if now - w.ModeSince >= RECOIL_SECONDS then
				setMode(w, "Chase", now)
			end
			return
		end
		-- Anticipation : vise là où sera la cible dans LEAD_SECONDS (coupe ses virages).
		local velocity = targetRoot.AssemblyLinearVelocity
		local distanceToTarget = (targetRoot.Position - w.Position).Magnitude
		local lead = if distanceToTarget > BITE_RANGE * 2 then Vector3.new(velocity.X, 0, velocity.Z) * LEAD_SECONDS else Vector3.zero
		w.Goal = targetRoot.Position + lead
		w.Speed = baseSpeed * (if now < w.PounceUntil then 1.55 else 1.1)
		local center = w.Position + Vector3.new(0, w.HalfHeight, 0)
		if (targetRoot.Position - center).Magnitude <= BITE_RANGE + (if w.Flyer then 3 else 0) and now >= w.NextBiteAt then
			local character = targetRoot.Parent
			if character and character:IsA("Model") then
				-- Une mort par morsure revient au PNJ, pas au dernier joueur ayant touché la cible.
				character:SetAttribute("LastAttackerUserId", nil)
				bite(w, now, damage, character, nil)
			end
			local away = flat(w.Position - targetRoot.Position)
			away = if away.Magnitude > 0.1 then away.Unit else -w.Heading
			w.Goal = w.Position + away * 6
			w.Speed = baseSpeed * 1.2
			setMode(w, "Recoil", now)
		end
		return
	end

	if w.Mode == "Stalk" then
		local target = w.Target
		local targetRoot = target and playerRoots[target]
		local distance = if targetRoot then (targetRoot.Position - w.Position).Magnitude else math.huge
		if not target or not targetRoot or distance > STALK_RANGE * 1.3 or now - w.ModeSince > 12
			or flat(w.Position - w.Home).Magnitude > LEASH then
			w.Target = nil
			setMode(w, "Wander", now)
			w.Goal = w.Home
			w.Speed = baseSpeed * 0.6
			return
		end
		if distance <= POUNCE_RANGE then
			startChase(w, now, target, true) -- bond !
			return
		end
		-- Approche furtive, en s'arrêtant par moments (comme une mante qui se fige).
		w.Goal = if math.sin(now * 2 + w.Seed) > -0.3 then targetRoot.Position else nil
		w.Speed = baseSpeed * STALK_SPEED
		return
	end

	if w.Mode == "Hunt" then
		local prey = w.Prey
		if not prey or prey.Mode == "Dead" or now - w.ModeSince > HUNT_MAX_SECONDS or flat(w.Position - w.Home).Magnitude > LEASH * 1.5 then
			-- Proie perdue (ou déjà morte) : on rentre, nouvelle chasse plus tard.
			w.Prey = nil
			w.NextHuntAt = now + HUNGRY_MIN + math.random() * (HUNGRY_MAX - HUNGRY_MIN)
			setMode(w, "Wander", now)
			w.Goal = w.Home
			w.Speed = baseSpeed * 0.6
			return
		end
		w.Goal = prey.Position
		-- Bond de départ (embuscade) puis le prédateur s'essouffle : la proie peut s'échapper.
		w.Speed = baseSpeed * (if now - w.ModeSince < HUNT_BURST_SECONDS then 1.45 else 1)
		if (prey.Position - w.Position).Magnitude <= BITE_RANGE + 1 and now >= w.NextBiteAt then
			bite(w, now, damage / BITE_DAMAGE_FACTOR * HUNT_DAMAGE_FACTOR, prey.Model, prey)
			if prey.Mode ~= "Dead" and (prey.Humanoid == nil or prey.Humanoid.Health > 0) then
				if prey.Mode ~= "Flee" then
					startFlee(prey, now, nil, w, w.Position, true)
				end
			else
				-- Prise : il mange sur place puis reste repu longtemps.
				w.Prey = nil
				w.NextHuntAt = now + SATED_MIN + math.random() * (SATED_MAX - SATED_MIN)
				w.Goal = nil
				w.Timer = now + 6
				setMode(w, "Idle", now)
			end
		end
		return
	end

	if w.Mode == "Flee" then
		local target = w.Target
		local targetRoot = target and playerRoots[target]
		local threat = w.Threat
		if targetRoot then
			w.FleeFrom = targetRoot.Position
		elseif threat and threat.Mode ~= "Dead" then
			w.FleeFrom = threat.Position
		end
		local from = w.FleeFrom
		if not from or now - w.ModeSince > 6 then
			w.Target, w.Threat, w.FleeFrom = nil, nil, nil
			setMode(w, "Wander", now)
			return
		end
		local away = flat(w.Position - from)
		away = if away.Magnitude > 0.1 then away.Unit else w.Heading
		w.Goal = w.Position + away * 20
		w.Speed = baseSpeed * 1.25
		return
	end

	-- Au calme : récupère lentement.
	w.Health = math.min(w.MaxHealth, w.Health + w.MaxHealth * REGEN_PER_SECOND * (if model then THINK_SECONDS else FAR_TICK_SECONDS))

	-- Réactions aux joueurs proches (seulement avec un corps : sinon aucun joueur n'est près).
	if model then
		-- Rancune : celui qui l'a blessé est revenu.
		local grudge = w.Grudge
		local grudgeRoot = grudge and playerRoots[grudge]
		if grudge and grudgeRoot and now < w.GrudgeUntil and (grudgeRoot.Position - w.Position).Magnitude < GRUDGE_RANGE then
			if w.Diet == "Herbivore" and not isSocialDefender(w) then
				startFlee(w, now, grudge, nil, grudgeRoot.Position, true)
			else
				startChase(w, now, grudge, false)
			end
			return
		end
		if w.Diet == "Carnivore" then
			local player, playerRoot, distance = nearestPlayer(w, STALK_RANGE)
			if player and playerRoot then
				if tooStrong(w, playerRoot) then
					-- Prudence : trop gros pour lui, il s'écarte s'il est serré de près.
					if distance < FLEE_RANGE then
						startFlee(w, now, player, nil, playerRoot.Position, false)
						return
					end
				elseif distance < AGGRO_RANGE * 0.6 then
					startChase(w, now, player, false) -- trop près pour traquer : attaque directe
					return
				else
					w.Target, w.Prey = player, nil
					setMode(w, "Stalk", now)
					return
				end
			end
		elseif w.Diet == "Herbivore" then
			local player, playerRoot = nearestPlayer(w, FLEE_RANGE)
			if player and playerRoot then
				startFlee(w, now, player, nil, playerRoot.Position, true)
				return
			end
		end
	end

	-- Prédateur affamé : chasse un herbivore voisin (écosystème vivant, même loin des joueurs).
	local night = Lighting.ClockTime < 6 or Lighting.ClockTime > 19
	local nocturnal = NOCTURNAL[w.SpeciesId] == true
	local active = night == nocturnal -- diurnes le jour, nocturnes la nuit
	-- Les nocturnes chassent plus souvent la nuit ; les diurnes ne chassent pas la nuit.
	local huntReady = if night and nocturnal then now >= w.NextHuntAt - 20 else now >= w.NextHuntAt
	if w.Diet == "Carnivore" and not hurt and active and huntReady then
		local prey = nearestWild(w, HUNT_RANGE, function(other)
			return canHunt(w, other)
		end)
		if prey and not w.Model and not prey.Model then
			-- Personne ne regarde : à 1 Hz le prédateur ne rattrape jamais une cible mobile, on tire l'issue.
			if math.random() < ABSTRACT_HUNT_SUCCESS then
				killAbstract(prey)
				w.NextHuntAt = now + SATED_MIN + math.random() * (SATED_MAX - SATED_MIN)
				w.Timer = now + 6
			else
				startFlee(prey, now, nil, w, w.Position, true)
				w.NextHuntAt = now + HUNGRY_MIN + math.random() * (HUNGRY_MAX - HUNGRY_MIN)
			end
			return
		elseif prey then
			w.Prey = prey
			setMode(w, "Hunt", now)
			return
		end
		w.NextHuntAt = now + 5 -- rien à portée : on réessaie un peu plus tard
	end

	if w.Mode == "Idle" then
		w.Goal = nil
		if now >= w.Timer then
			-- Nouvelle destination autour du point d'attache.
			-- Hors de sa période d'activité : repos, petits déplacements près du gîte.
			local angle = math.random() * math.pi * 2
			local radius = math.random() * WANDER_RADIUS * (if active then 1 else 0.3)
			w.Goal = w.Home + Vector3.new(math.cos(angle) * radius, 0, math.sin(angle) * radius)
			w.Speed = baseSpeed * (0.35 + math.random() * 0.3) * (if active then 1 else 0.6)
			setMode(w, "Wander", now)
		end
	else -- Wander
		local goal = w.Goal
		if not goal or flat(goal - w.Position).Magnitude < 1.5 then
			w.Goal = nil
			w.Timer = now + (IDLE_MIN + math.random() * (IDLE_MAX - IDLE_MIN)) * (if active then 1 else 3)
			setMode(w, "Idle", now)
		end
	end
end

local function sampleGround(w: Wild)
	local origin = Vector3.new(w.Position.X, w.Position.Y + MAX_STEP_HEIGHT, w.Position.Z)
	local params = if w.Aquatic then waterParams else landParams
	local hit = workspace:Raycast(origin, Vector3.new(0, -(MAX_STEP_HEIGHT + 20), 0), params)
	if not hit then
		return
	end
	if hit.Material == Enum.Material.Water and not w.Aquatic and not w.Flyer then
		-- Bord de l'eau : demi-tour vers le point d'attache.
		w.Goal = w.Home
		return
	end
	w.GroundY = hit.Position.Y
end

-- Obstacle devant (mur, rocher, racine haute) : contournement par la gauche ou la droite.
local function avoidObstacles(w: Wild, now: number)
	local goal = w.Goal
	if w.Flyer or w.Aquatic or not goal or now < w.DetourUntil then
		return
	end
	local toGoal = flat(goal - w.Position)
	-- Cible toute proche : le rayon toucherait la cible elle-même et le ferait dévier avant la morsure.
	local closeIn = (w.Mode == "Chase" or w.Mode == "Hunt" or w.Mode == "Stalk") and toGoal.Magnitude < AVOID_DISTANCE + BITE_RANGE + 2
	if toGoal.Magnitude < 2 or closeIn then
		w.Detour = nil
		return
	end
	local direction = toGoal.Unit
	local origin = w.Position + Vector3.new(0, math.max(w.HalfHeight, 1), 0)
	local hit = workspace:Raycast(origin, direction * AVOID_DISTANCE, landParams)
	if hit and hit.Normal.Y < 0.6 then
		-- Côté du contournement : celui qui s'écarte le moins du mur, sinon alterné par individu.
		local side = if hit.Normal:Cross(Vector3.yAxis):Dot(direction) > 0 then 1 else -1
		if math.abs(hit.Normal:Cross(Vector3.yAxis):Dot(direction)) < 0.1 then
			side = if w.Seed % 2 < 1 then 1 else -1
		end
		w.Detour = CFrame.fromAxisAngle(Vector3.yAxis, side * math.rad(75)):VectorToWorldSpace(direction)
		w.DetourUntil = now + DETOUR_SECONDS
	else
		w.Detour = nil
	end
end

local function step(w: Wild, dt: number, now: number)
	local goal = w.Goal
	if goal then
		local delta = flat(goal - w.Position)
		local distance = delta.Magnitude
		if distance > 0.3 then
			local direction = delta / distance
			local detour = w.Detour
			if detour and now < w.DetourUntil then
				direction = detour
			end
			w.Position += direction * math.min(w.Speed * dt, distance)
			local blended = w.Heading:Lerp(direction, math.min(1, dt * 6))
			if blended.Magnitude > 0.01 then
				w.Heading = blended.Unit
			end
		end
	end
	local y = w.Position.Y + (w.GroundY - w.Position.Y) * math.min(1, dt * 8)
	w.Position = Vector3.new(w.Position.X, y, w.Position.Z)
end

local function update(w: Wild, dt: number, now: number)
	if w.Model then
		w.ThinkAcc += dt
		if w.ThinkAcc >= THINK_SECONDS then
			w.ThinkAcc %= THINK_SECONDS
			think(w, now)
			if w.PlayerDistance < NEAR_RENDER then
				avoidObstacles(w, now)
			end
		end
		w.GroundAcc += dt
		if w.GroundAcc >= GROUND_SECONDS then
			w.GroundAcc %= GROUND_SECONDS
			sampleGround(w)
		end
		step(w, dt, now)
		if w.PlayerDistance < NEAR_RENDER then
			render(w, now)
		else
			w.RenderAcc += dt
			if w.RenderAcc >= MID_RENDER_SECONDS then
				w.RenderAcc = 0
				render(w, now)
			end
		end
	else
		-- Sans corps : simulation grossière à 1 Hz, aucun raycast, aucune instance.
		w.FarAcc += dt
		if w.FarAcc >= FAR_TICK_SECONDS then
			local elapsed = math.min(w.FarAcc, FAR_TICK_SECONDS * 2)
			w.FarAcc %= FAR_TICK_SECONDS
			think(w, now)
			step(w, elapsed, now)
		end
	end
end

-- Présence des joueurs + attribution des corps (les plus proches d'abord) + grille.
local candidates: { Wild } = {}
local function byDistance(a: Wild, b: Wild): boolean
	return a.PlayerDistance < b.PlayerDistance
end

local function refreshPresence()
	table.clear(playerRoots)
	for _, player in ipairs(Players:GetPlayers()) do
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
			playerRoots[player] = root
		end
	end
	table.clear(candidates)
	for _, w in ipairs(wilds) do
		local nearest = math.huge
		for _, root in pairs(playerRoots) do
			local distance = (root.Position - w.Position).Magnitude
			if distance < nearest then
				nearest = distance
			end
		end
		w.PlayerDistance = nearest
		if w.Mode ~= "Dead" then
			if w.Model and nearest > BODY_RELEASE then
				releaseBody(w)
			elseif nearest <= BODY_RANGE then
				table.insert(candidates, w)
			end
		end
	end
	-- Plafond de corps : les plus proches gardent / reçoivent un corps, les autres le rendent.
	table.sort(candidates, byDistance)
	local spawned = 0
	for rank, w in ipairs(candidates) do
		if rank > MAX_BODIES then
			if w.Model then
				releaseBody(w)
			end
		elseif not w.Model and spawned < BODY_SPAWNS_PER_TICK and bodyCount < MAX_BODIES then
			local ok, err = pcall(acquireBody, w)
			if ok then
				spawned += 1
			else
				warn("[WildInsectService] corps " .. w.Name .. " : " .. tostring(err))
			end
		end
	end
	rebuildGrid()
end

function WildInsectService.Start()
	getFolder()
	-- Espèces d'insectes (pas les animaux jouables), ordre stable pour des index stables.
	local species: { string } = {}
	for id, info in pairs(InsectData) do
		if info.Category ~= "Animal" then
			table.insert(species, id)
		end
	end
	table.sort(species)
	if #species == 0 then
		return
	end

	-- Le monde (terrain, mares) est généré avant : on place après un court délai de sécurité.
	task.delay(3, function()
		local rng = Random.new(20261120)
		local now = os.clock()
		for index = 1, WILD_TOTAL do
			local id = species[(index - 1) % #species + 1]
			local info = InsectData[id]
			local aquatic = info.Category == "Aquatique"
			local flyer = info.Category == "Volant" and info.CanFly
			local home = findSpot(aquatic, flyer, rng)
			if not home then
				continue
			end
			table.insert(wilds, {
				Index = index,
				SpeciesId = id,
				Name = info.Name,
				Diet = info.Diet,
				Flyer = flyer,
				Aquatic = aquatic,
				Home = home,
				Model = nil,
				Root = nil,
				Humanoid = nil,
				MaxHealth = info.MaxHealth,
				Health = info.MaxHealth,
				HalfHeight = 1,
				Position = home,
				GroundY = home.Y,
				FlyHeight = rng:NextNumber(FLY_HEIGHT_MIN, FLY_HEIGHT_MAX),
				Heading = Vector3.new(0, 0, -1),
				Goal = nil,
				Speed = 0,
				Mode = "Idle",
				ModeSince = now,
				ChaseSince = now,
				Timer = now + rng:NextNumber(0, IDLE_MAX),
				Target = nil,
				Prey = nil,
				Threat = nil,
				FleeFrom = nil,
				NextBiteAt = 0,
				-- Faims décalées : les prédateurs ne partent pas tous en chasse en même temps.
				NextHuntAt = now + rng:NextNumber(5, HUNGRY_MAX),
				Grudge = nil,
				GrudgeUntil = 0,
				PounceUntil = 0,
				Detour = nil,
				DetourUntil = 0,
				PlayerDistance = math.huge,
				-- Phases étalées : tous les PNJ ne tiquent pas sur la même frame.
				ThinkAcc = ((index * 0.618) % 1) * THINK_SECONDS,
				GroundAcc = ((index * 0.382) % 1) * GROUND_SECONDS,
				FarAcc = ((index * 0.618) % 1) * FAR_TICK_SECONDS,
				RenderAcc = 0,
				Seed = index * 1.7,
			})
			-- Placement étalé (raycasts de findSpot) : pas de gel du serveur au démarrage.
			if index % 25 == 0 then
				task.wait()
			end
		end
		refreshPresence()
	end)

	local presenceAcc = 0
	RunService.Heartbeat:Connect(function(dt: number)
		presenceAcc += dt
		if presenceAcc >= PRESENCE_SECONDS then
			presenceAcc = 0
			local ok, err = pcall(refreshPresence)
			if not ok then
				warn("[WildInsectService] présence : " .. tostring(err))
			end
		end
		local now = os.clock()
		for _, w in ipairs(wilds) do
			if w.Mode == "Dead" then
				continue
			end
			local ok, err = pcall(update, w, dt, now)
			if not ok then
				warn("[WildInsectService] " .. w.Name .. " : " .. tostring(err))
				w.Goal = nil
				setMode(w, "Idle", now)
			end
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		playerRoots[player] = nil
		lastKillReward[player.UserId] = nil
	end)
end

return WildInsectService
