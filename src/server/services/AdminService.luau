--!strict
-- AdminService.luau
-- Commandes de test réservées aux admins : grandir d'un coup, passer adulte, remplir les stats,
-- se téléporter dans la zone de saison suivante, forcer la météo.
-- Admin = le créateur du jeu (game.CreatorId), les UserId de GameConstants.ADMIN_USER_IDS, ou
-- n'importe qui dans Roblox Studio. Vérifié CÔTÉ SERVEUR à chaque commande : le panneau client
-- (AdminPanelView) n'est qu'une commodité, un exploit qui envoie le remote n'obtient rien.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Remotes = require(ReplicatedStorage.shared.Remotes)
local SeasonConfig = require(ReplicatedStorage.shared.SeasonConfig)
local SeasonZones = require(ReplicatedStorage.shared.SeasonZones)
local WorldEvents = require(ReplicatedStorage.shared.WorldEvents)
local Bosses = require(ReplicatedStorage.shared.Bosses)
local GameConstants = require(ServerScriptService.constant.GameConstants)
local EvolutionDomain = require(ServerScriptService.domain.EvolutionDomain)
local GrowthAndNestService = require(ServerScriptService.services.GrowthAndNestService)
local ProgressionService = require(ServerScriptService.services.ProgressionService)
local SeasonVisualService = require(ServerScriptService.services.SeasonVisualService)
local WorldEventService = require(ServerScriptService.services.WorldEventService)

local AdminService = {}

local COMMAND_COOLDOWN = 0.25
local lastCommand: { [Player]: number } = {}
local nextBoss = 0 -- commande "Boss" : parcourt Bosses.Order
local nextWorldEvent = 0 -- commande "WorldEvent" : parcourt WorldEvents.Order

local function isAdmin(player: Player): boolean
	if RunService:IsStudio() then
		return true
	end
	if game.CreatorType == Enum.CreatorType.User and player.UserId == game.CreatorId then
		return true
	end
	return table.find(GameConstants.ADMIN_USER_IDS, player.UserId) ~= nil
end

local function notify(player: Player, message: string, kind: string)
	Remotes.Get("NotifyClient"):FireClient(player, message, kind)
end

-- Même chemin que la croissance normale (GrowthAndNestService) : stade, stats, corps 3D, PE,
-- mutation et déblocage "Être une Maman" passent tous par SetStage + StageChanged.
local function grow(player: Player, amount: number)
	if player:GetAttribute("HasConfirmedSpawn") ~= true then
		notify(player, "[Admin] Choisis d'abord une espèce dans le menu.", "warning")
		return
	end
	local speciesId = (player:GetAttribute("Species") :: string?) or GameConstants.DEFAULT_SPECIES
	local previousStage = (player:GetAttribute("Stage") :: string?) or "Oeuf"
	local growth = (player:GetAttribute("Growth") :: number?) or 0
	growth = math.clamp(growth + amount, 0, GameConstants.STAGE_THRESHOLDS.MAX_GROWTH)
	player:SetAttribute("IsMolting", false) -- une mue en cours ne doit pas bloquer le saut de stade
	player:SetAttribute("Growth", growth)

	local newStage = EvolutionDomain.GetStageForGrowth(speciesId, growth)
	if newStage == "Adulte" then
		player:SetAttribute("CanLeaveNest", true)
	end
	if newStage ~= previousStage then
		task.spawn(EvolutionDomain.SetStage, player, speciesId, newStage)
		GrowthAndNestService.StageChanged:Fire(player, newStage)
	end
	notify(player, string.format("[Admin] Croissance %d%% (%s)", math.floor(growth), newStage), "info")
end

local function fill(player: Player)
	player:SetAttribute("Hunger", 100)
	player:SetAttribute("Thirst", 100)
	player:SetAttribute("Oxygen", 100)
	player:SetAttribute("BodyTemperature", GameConstants.SHELTER_TEMPERATURE)
	local humanoid = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid.Health > 0 then
		humanoid.Health = humanoid.MaxHealth
	end
	notify(player, "[Admin] Faim, soif, oxygène, température et vie remplis.", "info")
end

-- QA : exactement un niveau, par le chemin normal (choix de trait, stats, notification).
local function levelUp(player: Player)
	local xpNext = player:GetAttribute("XPNext")
	if typeof(xpNext) ~= "number" or xpNext <= 0 then
		notify(player, "[Admin] Niveau maximum déjà atteint.", "info")
		return
	end
	-- XP posée au seuil : le gain infime ci-dessous fait passer le niveau, quels que soient les multiplicateurs.
	player:SetAttribute("XP", xpNext)
	ProgressionService.AddExperience(player, 0.01, "Manger", true)
end

-- QA : téléporte l'admin au centre de la zone de saison suivante (Printemps -> Ete -> ...).
local function nextZone(player: Player)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not character or not root then
		return
	end
	local current = SeasonZones.At(root.Position)
	local index = table.find(SeasonConfig.Order, current) or 0
	local nextSeason = SeasonConfig.Order[(index % #SeasonConfig.Order) + 1]
	local target = SeasonZones.Center(nextSeason)
	-- Pose sur la surface réelle (colline, rocher) plutôt qu'à la hauteur nominale du sol.
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { character }
	local hit = workspace:Raycast(target + Vector3.new(0, 400, 0), Vector3.new(0, -500, 0), params)
	if hit then
		target = hit.Position
	end
	pcall(function()
		player:RequestStreamAroundAsync(target, 5)
	end)
	if character.Parent then
		character:PivotTo(CFrame.new(target + Vector3.new(0, 6, 0)))
	end
	notify(player, "[Admin] Zone : " .. SeasonConfig.Seasons[nextSeason].DisplayName, "info")
end

-- Téléporte à 25 studs du territoire du boss suivant (QA des combats de boss).
local function toNextBoss(player: Player)
	local character = player.Character
	if not character then
		return
	end
	nextBoss = nextBoss % #Bosses.Order + 1
	local boss = Bosses.Defs[Bosses.Order[nextBoss]]
	local home = workspace:GetAttribute("BossHome_" .. boss.Id)
	if typeof(home) ~= "Vector3" then
		notify(player, "[Admin] " .. boss.Name .. " : pas encore placé.", "warning")
		return
	end
	local target = home + Vector3.new(25, 6, 0)
	pcall(function()
		player:RequestStreamAroundAsync(target, 5)
	end)
	if character.Parent then
		character:PivotTo(CFrame.new(target))
	end
	notify(player, "[Admin] Boss : " .. boss.Name, "info")
end

local function onCommand(player: Player, command: unknown, amount: unknown)
	if not isAdmin(player) or typeof(command) ~= "string" then
		return
	end
	local now = os.clock()
	if lastCommand[player] and now - lastCommand[player] < COMMAND_COOLDOWN then
		return
	end
	lastCommand[player] = now

	if command == "Grow" then
		if typeof(amount) ~= "number" or amount ~= amount then
			return
		end
		grow(player, math.clamp(amount :: number, 1, 100))
	elseif command == "Adult" then
		grow(player, 100)
	elseif command == "Fill" then
		fill(player)
	elseif command == "LevelUp" then
		levelUp(player)
	elseif command == "NextZone" then
		task.spawn(nextZone, player) -- RequestStreamAroundAsync cède la main
	elseif command == "Rain" then
		local label = SeasonVisualService.CycleRainOverride()
		notify(player, "[Admin] " .. label, "info")
	elseif command == "Boss" then
		task.spawn(toNextBoss, player)
	elseif command == "WorldEvent" then
		if WorldEventService.IsBusy() then
			notify(player, "[Admin] Un événement est déjà en cours.", "warning")
			return
		end
		nextWorldEvent = nextWorldEvent % #WorldEvents.Order + 1
		local id = WorldEvents.Order[nextWorldEvent]
		notify(player, "[Admin] Événement : " .. WorldEvents.Defs[id].Name, "info")
		task.spawn(WorldEventService.Run, id)
	end
end

function AdminService.Start()
	local function onPlayerAdded(player: Player)
		player:SetAttribute("IsAdmin", isAdmin(player))
	end
	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, player in ipairs(Players:GetPlayers()) do
		onPlayerAdded(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		lastCommand[player] = nil
	end)
	Remotes.Get("AdminCommand").OnServerEvent:Connect(onCommand)
end

return AdminService
