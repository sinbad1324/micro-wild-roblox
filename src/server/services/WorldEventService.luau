--!strict
-- WorldEventService.luau
-- Événements du monde à conséquences (docs/REFONTE_EVOLUTION.md, phase 3), catalogue dans
-- shared/WorldEvents. Toutes les 7-11 min, un événement tiré au hasard (jamais deux à la fois) :
--   * ORAGE : déluge forcé. À la fin, un nid sans défenseur perd des pièces (NestBuildingService)
--     et des CHAMPIGNONS LUMINESCENTS (ressource rare, FoodNode "ChampignonLumineux", sans repousse)
--     poussent dans les zones arrosées : en manger ouvre la mutation Mycélienne.
--   * SÉCHERESSE / GEL / VENT : effets à découvert appliqués par SurvivalService (un abri protège).
--   * ÉCLIPSE : nuit noire (SurvivalService, WorldFxController) ; se métamorphoser pendant une
--     éclipse est la seule façon d'obtenir la mutation secrète "Éclipse".
-- Chaque joueur vivant à la fin gagne des PE et compte l'action "Evenement" (objectifs).
-- État répliqué : workspace "WorldEvent" (Id ou nil) et "WorldEventEndsAt".

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Players = game:GetService("Players")

local Remotes = require(ReplicatedStorage.shared.Remotes)
local SeasonZones = require(ReplicatedStorage.shared.SeasonZones)
local WorldEvents = require(ReplicatedStorage.shared.WorldEvents)
local SeasonVisualService = require(ServerScriptService.services.SeasonVisualService)
local NestBuildingService = require(ServerScriptService.services.NestBuildingService)
local ProgressionService = require(ServerScriptService.services.ProgressionService)

local WorldEventService = {}

local CALM_MIN, CALM_MAX = 7 * 60, 11 * 60
local MUSHROOMS_PER_STORM = 6
local MUSHROOM_USES = 3
local MUSHROOM_LIFETIME = 6 * 60 -- disparaissent s'ils ne sont pas mangés
-- Zones où il pleut (l'Hiver neige, l'Été est presque sec mais garde une petite chance).
local MUSHROOM_ZONES = { "Printemps", "Printemps", "Automne", "Automne", "Ete" }

local rng = Random.new()
local busy = false
local mushroomFolder: Folder? = nil

local function announce(message: string)
	Remotes.Get("NotifyClient"):FireAllClients(message, "info")
end

local function setEvent(name: string?, seconds: number?)
	workspace:SetAttribute("WorldEvent", name)
	workspace:SetAttribute("WorldEventEndsAt", if seconds then workspace:GetServerTimeNow() + seconds else nil)
end

local function getMushroomFolder(): Folder
	local folder = mushroomFolder
	if not folder or not folder.Parent then
		folder = Instance.new("Folder")
		folder.Name = "RareMushrooms"
		folder.Parent = workspace
		mushroomFolder = folder
	end
	return folder :: Folder
end

-- Pose un champignon luminescent au sol d'un point au hasard d'une zone arrosée.
local function spawnMushroom(): boolean
	local season = MUSHROOM_ZONES[rng:NextInteger(1, #MUSHROOM_ZONES)]
	local x, z = SeasonZones.RandomPoint(season :: any, rng, 40)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { getMushroomFolder() }
	local hit = workspace:Raycast(Vector3.new(x, 600, z), Vector3.new(0, -800, 0), params)
	if not hit or hit.Material == Enum.Material.Water then
		return false
	end
	local cap = Instance.new("Part")
	cap.Name = "ChampignonLumineux"
	cap.Shape = Enum.PartType.Ball
	cap.Size = Vector3.new(2.6, 1.4, 2.6)
	cap.Color = Color3.fromRGB(120, 255, 200)
	cap.Material = Enum.Material.Neon
	cap.Anchored = true
	cap.CanCollide = false
	cap.CFrame = CFrame.new(hit.Position + Vector3.new(0, 1.3, 0))
	local stem = Instance.new("Part")
	stem.Name = "Pied"
	stem.Size = Vector3.new(0.6, 1.2, 0.6)
	stem.Color = Color3.fromRGB(230, 240, 220)
	stem.Material = Enum.Material.SmoothPlastic
	stem.Anchored = true
	stem.CanCollide = false
	stem.CanQuery = false
	stem.CFrame = CFrame.new(hit.Position + Vector3.new(0, 0.6, 0))
	stem.Parent = cap
	local light = Instance.new("PointLight")
	light.Color = cap.Color
	light.Range = 14
	light.Brightness = 2
	light.Parent = cap
	local sparkles = Instance.new("ParticleEmitter")
	sparkles.Color = ColorSequence.new(cap.Color)
	sparkles.LightEmission = 1
	sparkles.Size = NumberSequence.new(0.25, 0)
	sparkles.Lifetime = NumberRange.new(1, 2)
	sparkles.Rate = 6
	sparkles.Speed = NumberRange.new(0.5, 1.5)
	sparkles.Parent = cap
	-- Contrat FoodService : FoodNode + FoodType ; NoRespawn => détruit une fois épuisé.
	cap:SetAttribute("FoodType", "ChampignonLumineux")
	cap:SetAttribute("Uses", MUSHROOM_USES)
	cap:SetAttribute("NoRespawn", true)
	cap.Parent = getMushroomFolder()
	CollectionService:AddTag(cap, "FoodNode")
	task.delay(MUSHROOM_LIFETIME, function()
		if cap.Parent then
			cap:Destroy()
		end
	end)
	return true
end

local function growMushrooms()
	local grown = 0
	for _ = 1, MUSHROOMS_PER_STORM * 3 do -- quelques essais ratés (eau, vide) tolérés
		if grown >= MUSHROOMS_PER_STORM then
			break
		end
		if spawnMushroom() then
			grown += 1
		end
	end
	if grown > 0 then
		announce(string.format("🍄 %d champignons luminescents ont poussé après l'orage (Printemps, Automne...). Ils ne dureront pas !", grown))
	end
end

-- Survivants : tout joueur incarné et vivant à la fin de l'événement.
local function rewardSurvivors(def: WorldEvents.Def)
	for _, player in ipairs(Players:GetPlayers()) do
		local humanoid = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
		if player:GetAttribute("HasConfirmedSpawn") == true and humanoid and humanoid.Health > 0 then
			ProgressionService.AddEvolutionPoints(player, WorldEvents.SURVIVOR_POINTS)
			ProgressionService.ActionHook(player, "Evenement", 1)
			Remotes.Get("NotifyClient"):FireClient(player, string.format("%s %s surmonté : +%d PE", def.Icon, def.Name, WorldEvents.SURVIVOR_POINTS), "success")
		end
	end
end

-- Déroule un événement (bloquant). Ignoré si un autre est en cours.
local function play(def: WorldEvents.Def)
	if busy then
		return
	end
	busy = true
	setEvent(def.Id, def.Seconds)
	announce(def.Icon .. " " .. def.Start)
	if def.Rain then
		SeasonVisualService.SetRainOverride(def.Rain)
	end
	task.wait(def.Seconds)
	if def.Rain then
		SeasonVisualService.SetRainOverride(nil)
	end
	setEvent(nil)
	announce(def.Icon .. " " .. def.End)
	if def.Id == "Orage" then
		NestBuildingService.StormDamage()
		growMushrooms()
	end
	rewardSurvivors(def)
	busy = false
end

-- Lance un événement (bloquant) ; une erreur ne doit jamais laisser `busy` coincé à vrai.
function WorldEventService.Run(id: string)
	local def = WorldEvents.Get(id)
	if not def then
		return
	end
	local ok, err = pcall(play, def)
	if not ok then
		busy = false
		setEvent(nil)
		SeasonVisualService.SetRainOverride(nil)
		warn("[WorldEventService] " .. tostring(err))
	end
end

function WorldEventService.IsBusy(): boolean
	return busy
end

function WorldEventService.Start()
	task.spawn(function()
		while true do
			task.wait(rng:NextNumber(CALM_MIN, CALM_MAX))
			WorldEventService.Run(WorldEvents.Pick(rng:NextNumber()).Id)
		end
	end)
end

return WorldEventService
