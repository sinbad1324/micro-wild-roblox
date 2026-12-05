--!strict
-- SurvivalService.luau
-- Service gérant la Faim, la Soif, la Température corporelle et l'Oxygène, + le cycle jour/nuit.
--
-- Contrat monde (posé par le futur générateur de monde, Phase A) :
--   workspace:GetAttribute("PondWaterLevel"): number -- hauteur Y de la surface de la mare
--   CollectionService tag "PondZone" sur les parties délimitant la mare (test horizontal)
--   CollectionService tag "Shelter" sur tout abri (galerie creusée, écorce, carcasse en squelette...)
-- Un joueur est "submergé" s'il est sous PondWaterLevel ET à l'intérieur d'une PondZone.
-- Tant que ce contrat n'est pas rempli (avant Phase A), IsSubmerged reste toujours faux : pas de
-- noyade prématurée sur une carte vide.

local Players = game:GetService("Players")
local Lighting = game:GetService("Lighting")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Breathing = require(ReplicatedStorage.shared.Breathing)
local Remotes = require(ReplicatedStorage.shared.Remotes)
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local InsectData = require(ReplicatedStorage.shared.InsectData)
local InsectBodyPlans = require(ReplicatedStorage.shared.InsectBodyPlans)
local WorldEvents = require(ReplicatedStorage.shared.WorldEvents)
local Stealth = require(ReplicatedStorage.shared.Stealth)
local Difficulty = require(ReplicatedStorage.shared.Difficulty)
local SeasonConfig = require(ReplicatedStorage.shared.SeasonConfig)
local SeasonZones = require(ReplicatedStorage.shared.SeasonZones)
local AbilityCatalog = require(ReplicatedStorage.shared.AbilityCatalog)
local GameConstants = require(ServerScriptService.constant.GameConstants)
local MathUtils = require(ServerScriptService.utils.MathUtils)
local MovementService = require(ServerScriptService.services.MovementService)
local GrowthAndNestService = require(ServerScriptService.services.GrowthAndNestService)

local SurvivalService = {}

local DAY_NIGHT_CYCLE_SECONDS = 600 -- un cycle complet de 24h toutes les 10 minutes réelles
-- Le serveur démarre à 8h du matin : un nouveau joueur ne naît pas en pleine nuit froide.
local DAY_START_OFFSET_SECONDS = DAY_NIGHT_CYCLE_SECONDS * 8 / 24
-- Horloge déterministe basée sur GetServerTimeNow : le client (WorldFxController) recalcule la même
-- heure à chaque image pour un soleil parfaitement fluide ; le serveur ne l'écrit qu'à ~2 Hz
-- (gameplay jour/nuit + clients sans contrôleur), ce qui limite la réplication.
local DAY_NIGHT_WRITE_SECONDS = 0.5
local HYPOTHERMIA_MODIFIER_KEY = "Hypothermia"

-- Tick fin (1 s max) : les jauges descendent en douceur au lieu de marches toutes les 2 s.
-- Tous les taux ci-dessous sont PAR SECONDE et multipliés par TICK_SECONDS.
local TICK_SECONDS = math.min(GameConstants.SURVIVAL_TICK_INTERVAL, 1)
-- Équilibrage carte 1500x1500 : ~14 min de 100 à 0 en Faim, ~11 min en Soif (7 min en été).
local HUNGER_PER_SECOND = 0.12
local THIRST_PER_SECOND = 0.15
local OVERHEAT_THIRST_PER_SECOND = 0.25
local STARVE_DAMAGE_PER_SECOND = 1
local DEHYDRATION_DAMAGE_PER_SECOND = 1.25
-- Le corps se refroidit/réchauffe lentement dehors (≈20-35 s d'exploration en hiver avant
-- l'hypothermie pour un minimum de 15-18°C, plus pour les espèces rustiques) et vite à l'abri :
-- on peut sortir, mais il faut revenir.
local TEMP_RATE_OUTSIDE = 0.008
local TEMP_RATE_SHELTER = 0.1
-- Dégâts de froid progressifs : plein tarif à 10°C sous le minimum de l'espèce.
local HYPOTHERMIA_DAMAGE_PER_SECOND = 0.75
-- Oxygène : vitesses par mode respiratoire dans shared/Breathing. À 0 : dégâts en part de la vie max.
local SUFFOCATE_DAMAGE_FRACTION = 0.05 -- par seconde
local SUFFOCATE_WARNING = 35 -- avertissement sous ce niveau
local OUT_OF_WATER_SLOW = 0.2 -- un poisson hors de l'eau ne fait que se débattre
local OUT_OF_WATER_MODIFIER_KEY = "OutOfWater"
local SWIM_DRINK_PER_SECOND = 3
local SNOW_MODIFIER_KEY = "Neige"

-- Listes taguées relues UNE fois par tick (pas une allocation par joueur et par fonction).
local warmSpots: { Instance } = {}
local pondZones: { Instance } = {}
local shelters: { Instance } = {}


-- Sous terre (galerie creusée, salle de la souche, terrier) = du Terrain solide au-dessus de la
-- tête. L'eau est ignorée : nager au fond de la mare n'est pas "être à l'abri".
local undergroundParams = RaycastParams.new()
undergroundParams.FilterType = Enum.RaycastFilterType.Include
undergroundParams.FilterDescendantsInstances = { workspace.Terrain }
undergroundParams.IgnoreWater = true

-- Matériau sous les pattes (neige, glace) : raycast vers le bas, personnage exclu.
local floorParams = RaycastParams.new()
floorParams.FilterType = Enum.RaycastFilterType.Exclude
floorParams.IgnoreWater = true

local function isUnderground(rootPart: BasePart): boolean
	return workspace:Raycast(rootPart.Position, Vector3.new(0, 30, 0), undergroundParams) ~= nil
end

-- Bonus de chaleur : tag "WarmSpot" (nid d'oiseau, hotte de l'écureuil...) avec attribut
-- WarmBonus/WarmRadius, et la "Chaleur de ruche" d'une abeille de la même famille à proximité.
local function getWarmthBonus(player: Player, rootPart: BasePart): number
	local bonus = 0
	for _, spot in ipairs(warmSpots) do
		if spot:IsA("BasePart") then
			local radius = (spot:GetAttribute("WarmRadius") :: number?) or 20
			if (spot.Position - rootPart.Position).Magnitude <= radius then
				bonus = math.max(bonus, (spot:GetAttribute("WarmBonus") :: number?) or 10)
			end
		end
	end
	local familyId = player:GetAttribute("FamilyId")
	if familyId then
		for _, other in ipairs(Players:GetPlayers()) do
			if other ~= player and other:GetAttribute("FamilyId") == familyId and other:GetAttribute("Species") == "AbeilleMellifere" then
				local otherRoot = other.Character and other.Character:FindFirstChild("HumanoidRootPart") :: BasePart?
				if otherRoot and (otherRoot.Position - rootPart.Position).Magnitude <= 15 then
					bonus += 4
					break
				end
			end
		end
	end
	return bonus
end

-- Zone d'eau (PondZone) contenant le point sur XZ, ou nil.
local function pondZoneAtXZ(position: Vector3): BasePart?
	for _, zonePart in ipairs(pondZones) do
		if zonePart:IsA("BasePart") then
			local relative = zonePart.CFrame:PointToObjectSpace(position)
			local halfSize = zonePart.Size * 0.5
			if math.abs(relative.X) <= halfSize.X and math.abs(relative.Z) <= halfSize.Z then
				return zonePart
			end
		end
	end
	return nil
end

-- `floatY` : point de flottaison (centre du root ; ventre de l'homme-insecte, comme SwimController).
local function isPlayerSubmerged(rootPart: BasePart, floatY: number): boolean
	local waterLevel = workspace:GetAttribute("PondWaterLevel") :: number?
	if not waterLevel or floatY >= waterLevel then
		return false
	end
	return pondZoneAtXZ(rootPart.Position) ~= nil
end

local function isPlayerSheltered(player: Player, rootPart: BasePart): boolean
	local stage = player:GetAttribute("Stage")
	if stage == "Oeuf" or stage == "Cocon" then
		return true -- immobile dans le nid natal, toujours protégé
	end

	local radius = GameConstants.SHELTER_CHECK_RADIUS

	local ownerNestUserId = player:GetAttribute("OwnerNestUserId") :: number?
	if ownerNestUserId then
		local nest = GrowthAndNestService.ActiveNests[ownerNestUserId]
		if nest and (nest.Position - rootPart.Position).Magnitude <= radius then
			return true
		end
	elseif player:GetAttribute("IsMother") == true then
		local nest = GrowthAndNestService.ActiveNests[player.UserId]
		if nest and (nest.Position - rootPart.Position).Magnitude <= radius then
			return true
		end
	end

	if isUnderground(rootPart) then
		return true
	end

	for _, shelterInstance in ipairs(shelters) do
		local position: Vector3? = nil
		if shelterInstance:IsA("BasePart") then
			position = shelterInstance.Position
		elseif shelterInstance:IsA("Model") and shelterInstance.PrimaryPart then
			position = (shelterInstance :: Model).PrimaryPart.Position
		end
		if position and (position - rootPart.Position).Magnitude <= radius then
			return true
		end
	end

	return false
end


local function advanceDayNightCycle()
	local now = (workspace:GetServerTimeNow() + DAY_START_OFFSET_SECONDS) % DAY_NIGHT_CYCLE_SECONDS
	-- Éclipse (WorldEventService) : nuit noire en plein jour, avec tous les effets de la nuit.
	Lighting.ClockTime = if workspace:GetAttribute("WorldEvent") == "Eclipse" then 0 else (now / DAY_NIGHT_CYCLE_SECONDS) * 24
end

local function survivalTick(player: Player, seasonInfo: SeasonConfig.SeasonInfo, ambientTemp: number)
	local character = player.Character
	local rootPart = if character then character:FindFirstChild("HumanoidRootPart") :: BasePart? else nil
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
	if not humanoid or not rootPart or humanoid.Health <= 0 then
		return
	end

	local speciesId = (player:GetAttribute("Species") :: string) or GameConstants.DEFAULT_SPECIES
	local species = InsectData[speciesId] or InsectData[GameConstants.DEFAULT_SPECIES]
	local stage = (player:GetAttribute("Stage") :: string) or "Oeuf"

	local hunger = (player:GetAttribute("Hunger") :: number) or 100
	local thirst = (player:GetAttribute("Thirst") :: number) or 100

	local mode = Difficulty.Get(player:GetAttribute("Difficulty"))
	local drainFactor = (if stage == "Oeuf" then 0.1 elseif stage == "Cocon" then 0.2 else 1.0) * mode.Drain
	hunger = math.clamp(hunger - (HUNGER_PER_SECOND * TICK_SECONDS * drainFactor), 0, 100)
	thirst = math.clamp(thirst - (THIRST_PER_SECOND * TICK_SECONDS * drainFactor * seasonInfo.ThirstDrainMultiplier), 0, 100)

	local inShelter = isPlayerSheltered(player, rootPart)
	player:SetAttribute("InShelterOrColony", inShelter)
	local floatY = rootPart.Position.Y - (if player:GetAttribute("Transformed") == true then rootPart.Size.Y * 0.25 else 0)
	local inWater = isPlayerSubmerged(rootPart, floatY)
	-- Événement du monde (WorldEventService) : ses effets ne touchent que les insectes à découvert.
	local event = if inShelter then nil else WorldEvents.Get(workspace:GetAttribute("WorldEvent"))
	if event and event.ThirstMult then
		thirst = math.clamp(thirst - THIRST_PER_SECOND * TICK_SECONDS * drainFactor * seasonInfo.ThirstDrainMultiplier * (event.ThirstMult - 1), 0, 100)
	end
	local windFactor = if event then (event.OutdoorSpeed or 1) * (if species.CanFly then event.FlyerSpeed or 1 else 1) else 1
	if windFactor < 1 then
		MovementService.AddModifier(player, "WorldEvent", "Multiplier", windFactor)
	else
		MovementService.RemoveModifier(player, "WorldEvent")
	end
	-- Pluie globale atténuée par la zone (Hiver : jamais de pluie, il neige).
	local rainIntensity = if not inShelter and seasonInfo.Precipitation == "Rain"
		then math.clamp(((workspace:GetAttribute("RainIntensity") :: number?) or 0) * seasonInfo.RainFactor, 0, 1)
		else 0
	if rainIntensity > 0 then
		-- Sous la pluie à découvert : les gouttelettes réhydratent doucement l'insecte et rafraîchissent l'air.
		thirst = math.clamp(thirst + 0.35 * rainIntensity * TICK_SECONDS, 0, 100)
	end
	local outdoorTemp = ambientTemp - 2.5 * rainIntensity + (if event then event.OutdoorTemp or 0 else 0)
	local targetTemp = if inShelter then math.max(GameConstants.SHELTER_TEMPERATURE, ambientTemp) else outdoorTemp
	if inWater then
		-- L'eau sous la glace reste froide mais ne gèle pas : les nids aquatiques de l'Hiver survivent.
		targetTemp = math.max(targetTemp, GameConstants.SHELTER_TEMPERATURE)
	end
	targetTemp += getWarmthBonus(player, rootPart)
	local bodyTemp = (player:GetAttribute("BodyTemperature") :: number) or 20
	local tempRate = if inShelter then TEMP_RATE_SHELTER else TEMP_RATE_OUTSIDE
	bodyTemp = MathUtils.Lerp(bodyTemp, targetTemp, 1 - (1 - tempRate) ^ TICK_SECONDS)

	-- Mutations "Adapté au froid / à la chaleur" : élargissent la plage de confort de l'espèce.
	local mutation = InsectBodyPlans.Mutations[(player:GetAttribute("Mutation") :: string?) or ""]
	local tempMin = species.IdealTempMin - (mutation and mutation.ColdResist or 0)
	local tempMax = species.IdealTempMax + (mutation and mutation.HeatResist or 0)
	if bodyTemp > tempMax then
		-- Surchauffe : la soif descend bien plus vite (GDD section 3).
		thirst = math.clamp(thirst - OVERHEAT_THIRST_PER_SECOND * TICK_SECONDS, 0, 100)
	end

	local isHypothermic = bodyTemp < tempMin
	player:SetAttribute("FlightBlocked", isHypothermic)
	if isHypothermic then
		MovementService.AddModifier(player, HYPOTHERMIA_MODIFIER_KEY, "Multiplier", 0.5)
		local severity = math.clamp((tempMin - bodyTemp) / 10, 0.2, 1)
		humanoid:TakeDamage(HYPOTHERMIA_DAMAGE_PER_SECOND * severity * TICK_SECONDS)
	else
		MovementService.RemoveModifier(player, HYPOTHERMIA_MODIFIER_KEY)
	end

	-- Oxygène : seules les espèces plongeuses sans passif respiratoire se noient. Les petits
	-- des espèces aquatiques (oeuf, larve, nymphe, cocon) respirent sous l'eau (branchies).
	local aquaticYoung = stage ~= "Adulte" and (GameConstants.AQUATIC_LARVA_SPECIES[speciesId] == true or species.Category == "Aquatique")
	local breathing = Breathing.For(speciesId, aquaticYoung)
	local waterLevel = workspace:GetAttribute("PondWaterLevel") :: number?
	local depth = if waterLevel and inWater then waterLevel - floatY else 0
	-- Bon milieu pour respirer ? (l'oeuf et le cocon, immobiles au nid, ne s'asphyxient pas)
	local canBreathe: boolean
	if stage == "Oeuf" or stage == "Cocon" then
		canBreathe = true
	elseif Breathing.BreathesWater(breathing) then
		canBreathe = inWater
	elseif breathing.Kind == "Tuba" then
		canBreathe = not inWater or depth <= Breathing.SNORKEL_DEPTH -- siphon hors de l'eau
	else
		-- Air / réserve : on flotte à la surface, on ne se noie que la tête sous l'eau.
		canBreathe = not inWater or depth < Breathing.AIR_SUBMERGED_DEPTH
	end
	local oxygen = (player:GetAttribute("Oxygen") :: number?) or 100
	local before = oxygen
	if canBreathe then
		oxygen = math.clamp(oxygen + breathing.Regen * TICK_SECONDS, 0, 100)
	else
		oxygen = math.clamp(oxygen - breathing.Drain * TICK_SECONDS, 0, 100)
		if oxygen <= 0 then
			humanoid:TakeDamage(humanoid.MaxHealth * SUFFOCATE_DAMAGE_FRACTION * TICK_SECONDS)
		end
	end
	if before >= SUFFOCATE_WARNING and oxygen < SUFFOCATE_WARNING then
		Remotes.Get("NotifyClient"):FireClient(
			player,
			if Breathing.BreathesWater(breathing) then "🐟 Vous suffoquez hors de l'eau : retournez dans l'eau !" else "🫧 Plus d'air : remontez respirer !",
			"warning"
		)
	end
	player:SetAttribute("Oxygen", MathUtils.RoundToDecimal(oxygen, 1))
	-- Branchies hors de l'eau : on se débat sur place (le client fait les sursauts).
	if breathing.Kind == "Branchies" and not inWater and stage ~= "Oeuf" and stage ~= "Cocon" then
		MovementService.AddModifier(player, OUT_OF_WATER_MODIFIER_KEY, "Multiplier", OUT_OF_WATER_SLOW)
	else
		MovementService.RemoveModifier(player, OUT_OF_WATER_MODIFIER_KEY)
	end

	-- Boire en nageant / en patinant (sauf sur une eau gelée de l'Hiver).
	-- Pieds (et non centre) : un homme-insecte qui patine a le centre bien au-dessus de l'eau.
	local feetY = rootPart.Position.Y - humanoid.HipHeight - rootPart.Size.Y / 2
	if (species.CanSwim or species.CanWalkOnWater) and waterLevel and feetY < waterLevel + 2.5 then
		local zone = pondZoneAtXZ(rootPart.Position)
		if zone and zone:GetAttribute("Frozen") ~= true then
			thirst = math.clamp(thirst + SWIM_DRINK_PER_SECOND * TICK_SECONDS, 0, 100)
		end
	end

	-- Neige / glace sous les pattes : la marche ralentit (pas à l'abri).
	floorParams.FilterDescendantsInstances = { character :: Model }
	local floorHit = workspace:Raycast(rootPart.Position, Vector3.new(0, -(rootPart.Size.Y / 2 + humanoid.HipHeight + 3), 0), floorParams)
	local onSnow = floorHit ~= nil and (floorHit.Material == Enum.Material.Snow or floorHit.Material == Enum.Material.Glacier)
	if onSnow and not inShelter then
		MovementService.AddModifier(player, SNOW_MODIFIER_KEY, "Multiplier", SeasonConfig.SNOW_WALK_MULTIPLIER)
	else
		MovementService.RemoveModifier(player, SNOW_MODIFIER_KEY)
	end

	-- Discrétion face aux prédateurs (shared/Stealth) : valeur de base, la nuit et l'abri sont ajoutés par les IA.
	player:SetAttribute("Detectability", math.round(Stealth.Base({
		CarryingFood = player:GetAttribute("CarriedFoodType") ~= nil,
		Camouflaged = (character :: Model):GetAttribute("Camouflaged") ~= nil,
		MutationStealth = (mutation and mutation.Stealth or 1) * mode.Detect,
	}) * 20) / 20)

	-- Déshydratation : ralentissement (la vision trouble est gérée côté client).
	if thirst < 15 then
		MovementService.AddModifier(player, "Thirsty", "Multiplier", 0.75)
	else
		MovementService.RemoveModifier(player, "Thirsty")
	end

	if hunger <= 0 then
		humanoid:TakeDamage(STARVE_DAMAGE_PER_SECOND * TICK_SECONDS)
	end
	if thirst <= 0 then
		humanoid:TakeDamage(DEHYDRATION_DAMAGE_PER_SECOND * TICK_SECONDS)
	end

	-- 2 décimales : arrondir à 0.1 avec des pas aussi fins fausserait les taux (et figerait la température).
	player:SetAttribute("Hunger", MathUtils.RoundToDecimal(hunger, 2))
	player:SetAttribute("Thirst", MathUtils.RoundToDecimal(thirst, 2))
	player:SetAttribute("BodyTemperature", MathUtils.RoundToDecimal(bodyTemp, 2))
end

function SurvivalService.Start()
	-- Le serveur démarre à 8h : l'origine du cycle est recalée sur l'heure serveur actuelle.
	DAY_START_OFFSET_SECONDS -= workspace:GetServerTimeNow() % DAY_NIGHT_CYCLE_SECONDS
	workspace:SetAttribute("DayCycleSeconds", DAY_NIGHT_CYCLE_SECONDS)
	workspace:SetAttribute("DayStartOffset", DAY_START_OFFSET_SECONDS)
	advanceDayNightCycle()
	local sinceWrite = 0
	RunService.Heartbeat:Connect(function(dt: number)
		sinceWrite += dt
		if sinceWrite >= DAY_NIGHT_WRITE_SECONDS then
			sinceWrite = 0
			advanceDayNightCycle()
		end
	end)

	task.spawn(function()
		while true do
			task.wait(TICK_SECONDS)

			local isNight = Lighting.ClockTime < 6 or Lighting.ClockTime > 19
			warmSpots = CollectionService:GetTagged("WarmSpot")
			pondZones = CollectionService:GetTagged("PondZone")
			shelters = CollectionService:GetTagged("Shelter")

			for _, player in ipairs(Players:GetPlayers()) do
				-- Saison de la zone où se trouve le joueur (Printemps tant qu'il n'a pas de corps).
				local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart") :: BasePart?
				local seasonInfo = if root then SeasonZones.Info(root.Position) else SeasonConfig.Seasons.Printemps
				local ambientTemp = if isNight then seasonInfo.NightAmbientTemp else seasonInfo.DayAmbientTemp
				local ok, err = pcall(survivalTick, player, seasonInfo, ambientTemp)
				if not ok then
					warn("[SurvivalService] " .. player.Name .. " : " .. tostring(err))
				end
			end
		end
	end)
end

return SurvivalService
