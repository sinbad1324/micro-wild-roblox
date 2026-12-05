--!strict
-- SeasonVisualService.luau
-- Rend les 4 zones de saison PERMANENTES (GDD §4, voir SeasonZones) visibles et jouables. Tout est
-- posé une seule fois au démarrage, chaque effet dans le quadrant de sa saison :
--   Printemps : rosée sur les plantes, flaques, fleurs riches en nectar, pluie la plus fréquente
--   Été       : fleurs-soleil, un peu de rosée, chute de fruits, presque jamais de pluie
--   Automne   : feuilles mortes au sol, chute de fruits géants
--   Hiver     : congères, petits cours d'eau gelés (attribut Frozen), anneau de glace sur la Mare
-- Météo : un seul cycle global de vent (GlobalWind) et de pluie (RainIntensity/RainHeavy) ; chaque
-- zone l'atténue avec SeasonConfig.RainFactor. L'éclairage par zone appartient au client.
-- Tout ce qui est saisonnier vit dans workspace.SeasonalEffects.
-- Rendu lourd délégué au client (WorldFxController) : tag "FxFalling" + attributs
-- FxFallHeight/FxFallDuration/FxFallStart (+ FxSplash) : la part est posée à sa position FINALE par
-- le serveur, le client anime la chute localement.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Remotes = require(ReplicatedStorage.shared.Remotes)
local SeasonConfig = require(ReplicatedStorage.shared.SeasonConfig)
local SeasonZones = require(ReplicatedStorage.shared.SeasonZones)
local WorldLayout = require(ReplicatedStorage.shared.WorldLayout)
local GameConstants = require(ServerScriptService.constant.GameConstants)
local DamageService = require(ServerScriptService.services.DamageService)

local SeasonVisualService = {}

type SeasonName = SeasonConfig.SeasonName

local GROUND_Y = GameConstants.GROUND_TOP_Y
local TREE_POSITION = WorldLayout.TREE_POSITION
-- Au-dessus de la couronne du Chêne : départ des raycasts vers le sol.
local SKY_HEIGHT = WorldLayout.TRUNK_HEIGHT + 80
-- La carte est immense : on augmente l'échelle de semis tout en gardant un budget mobile raisonnable.
local SCATTER_SCALE = 12
-- Les anciens nombres valaient pour toute la carte 4000x4000 : un quadrant en reçoit le quart,
-- multiplié par l'échelle de la carte (croissance linéaire, budget d'instances maîtrisé).
local ZONE_SCATTER = SCATTER_SCALE / 4 * WorldLayout.MAP_SCALE
-- Largeur de l'anneau de glace de la Mare (le centre reste ouvert : respiration des aquatiques).
local MARE_ICE_RIM = 40
local LEAF_YIELD_EVERY = 300

local seasonalFolder: Folder? = nil
local seasonToken = 0 -- invalide les boucles (vent, pluie, chutes) si le service redémarre
local rng = Random.new()

local function getFolder(): Folder
	if seasonalFolder and seasonalFolder.Parent then
		return seasonalFolder
	end
	local folder = Instance.new("Folder")
	folder.Name = "SeasonalEffects"
	folder.Parent = workspace
	seasonalFolder = folder
	return folder
end

local function anchoredPart(name: string, size: Vector3, cf: CFrame, color: Color3, material: Enum.Material, transparency: number?, collide: boolean?): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cf
	part.Color = color
	part.Material = material
	part.Anchored = true
	part.CanCollide = collide == true
	part.CanQuery = collide == true
	part.CanTouch = false
	part.Transparency = transparency or 0
	part.Parent = getFolder()
	return part
end

local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Exclude
groundParams.IgnoreWater = false

-- Terrain seul : les fruits traversent le feuillage du Chêne et tombent au sol.
local terrainParams = RaycastParams.new()
terrainParams.FilterType = Enum.RaycastFilterType.Include
terrainParams.FilterDescendantsInstances = { workspace.Terrain }

-- Surface la plus haute sous un point (herbe géante, rocher, sol...), en ignorant les effets,
-- les animaux et les personnages (sinon une goutte reste posée sur la tête d'un joueur).
local function surfaceBelow(x: number, z: number): RaycastResult?
	local filter: { Instance } = { getFolder() }
	local animals = workspace:FindFirstChild("Animals")
	if animals then
		table.insert(filter, animals)
	end
	for _, player in ipairs(Players:GetPlayers()) do
		if player.Character then
			table.insert(filter, player.Character)
		end
	end
	groundParams.FilterDescendantsInstances = filter
	return workspace:Raycast(Vector3.new(x, GROUND_Y + SKY_HEIGHT, z), Vector3.new(0, -(SKY_HEIGHT + 60), 0), groundParams)
end

-- Oeufs et cocons sont immobiles et considérés à l'abri : jamais touchés par les impacts.
local function isImpactImmune(player: Player): boolean
	local stage = player:GetAttribute("Stage")
	return stage == "Oeuf" or stage == "Cocon" or player:GetAttribute("InShelterOrColony") == true
end

local function zonePoint(season: SeasonName): (number, number)
	return SeasonZones.RandomPoint(season, rng)
end

local function isPondPosition(position: Vector3, margin: number): boolean
	for _, zone in ipairs(CollectionService:GetTagged("PondZone")) do
		if zone:IsA("BasePart") then
			local relative = zone.CFrame:PointToObjectSpace(position)
			local half = zone.Size * 0.5
			if math.abs(relative.X) <= half.X + margin and math.abs(relative.Z) <= half.Z + margin then
				return true
			end
		end
	end
	return false
end

-- ============================================================
-- Apparence par zone (sol, feuillage) : posée une fois. L'éclairage est géré par le client.
-- ============================================================

local AUTUMN_PALETTE = {
	Color3.fromRGB(225, 90, 40),
	Color3.fromRGB(230, 165, 45),
	Color3.fromRGB(190, 65, 35),
}
local BLOSSOM_COLOR = Color3.fromRGB(245, 160, 195)

local function applyZoneLooks()
	-- Chaque zone a son propre matériau de sol : une couleur par matériau suffit.
	for _, season in ipairs(SeasonConfig.Order) do
		local look = SeasonConfig.Seasons[season].Look
		workspace.Terrain:SetMaterialColor(look.GroundMaterial, look.Grass)
	end

	local seenLeaves: { [Instance]: boolean } = {}
	local painted = 0
	local function paintLeaf(part: BasePart, indexSeed: number)
		if seenLeaves[part] or CollectionService:HasTag(part, "EvergreenLeaf") then
			return
		end
		seenLeaves[part] = true
		local season = SeasonZones.At(part.Position)
		local look = SeasonConfig.Seasons[season].Look
		local targetColor = look.Leaves
		if season == "Printemps" and part:GetAttribute("SpringColor") == "Blossom" then
			targetColor = BLOSSOM_COLOR
		elseif season == "Automne" and indexSeed % 4 ~= 0 then
			targetColor = AUTUMN_PALETTE[(indexSeed % #AUTUMN_PALETTE) + 1]
		end
		local variation = (indexSeed % 5) * 6
		part.Color = targetColor:Lerp(Color3.new(1, 1, 1), variation / 255)
		part.Transparency = look.LeafTransparency
		painted += 1
		if painted % LEAF_YIELD_EVERY == 0 then
			task.wait() -- étale la recoloration sur plusieurs images
		end
	end

	for idx, tagged in ipairs(CollectionService:GetTagged("SeasonalLeaf")) do
		if tagged:IsA("BasePart") then
			paintLeaf(tagged, idx)
		end
	end
	-- Le Grand Chêne est à la jonction des 4 zones : chaque feuille prend la couleur de sa zone.
	local generated = workspace:FindFirstChild("GeneratedWorld")
	local tree = generated and generated:FindFirstChild("GrandChene")
	if tree then
		for idx, part in ipairs(tree:GetChildren()) do
			if part:IsA("BasePart") and string.sub(part.Name, 1, 9) == "Feuillage" then
				paintLeaf(part, (string.byte(part.Name, -1) or idx))
			end
		end
	end
end

-- Chute rendue côté client : la part est déjà à sa position finale, le client la fait tomber
-- de FxFallHeight studs en FxFallDuration secondes. Attributs posés AVANT le tag.
local function markFalling(part: BasePart, height: number, duration: number)
	part:SetAttribute("FxFallHeight", height)
	part:SetAttribute("FxFallDuration", duration)
	part:SetAttribute("FxFallStart", workspace:GetServerTimeNow())
	CollectionService:AddTag(part, "FxFalling")
end

-- ============================================================
-- Eau saisonnière : rosée, flaques
-- ============================================================

local function spawnDrinkDrop(position: Vector3, isPuddle: boolean)
	local size = if isPuddle then Vector3.new(0.3, 7, 7) else Vector3.one * 1.4
	local cf = if isPuddle then CFrame.new(position + Vector3.new(0, 0.15, 0)) * CFrame.Angles(0, 0, math.rad(90)) else CFrame.new(position + Vector3.new(0, 0.7, 0))
	local drop = anchoredPart(if isPuddle then "Flaque" else "GoutteDeRosee", size, cf, Color3.fromRGB(150, 200, 240), Enum.Material.Glass, 0.25)
	drop.Shape = if isPuddle then Enum.PartType.Cylinder else Enum.PartType.Ball
	drop.Reflectance = 0.3
	drop:SetAttribute("DisplayName", if isPuddle then "Flaque" else "Goutte de rosée")
	drop:SetAttribute("NoRespawn", true)
	drop:SetAttribute("Uses", if isPuddle then 6 else 2)
	CollectionService:AddTag(drop, "DrinkSource")
end

-- Rosée de préférence sur les plantes de la Prairie (GDD : "gouttes de rosée sur les plantes"),
-- qui est dans la zone Printemps ; ailleurs, au sol de la zone.
local function spawnDew(count: number, season: SeasonName)
	local generated = workspace:FindFirstChild("GeneratedWorld")
	local prairie = if season == "Printemps" and generated then generated:FindFirstChild("PrairieFleurie") else nil
	local plants: { BasePart } = {}
	if prairie then
		for _, descendant in ipairs(prairie:GetDescendants()) do
			if descendant:IsA("BasePart") then
				table.insert(plants, descendant)
			end
		end
	end
	for i = 1, count do
		if #plants > 0 and i % 2 == 0 then
			local plant = plants[rng:NextInteger(1, #plants)]
			-- Demi-hauteur MONDE : les cylindres redressés portent leur hauteur sur le X local.
			local cf, size = plant.CFrame, plant.Size
			local halfY = (math.abs(cf.RightVector.Y) * size.X + math.abs(cf.UpVector.Y) * size.Y + math.abs(cf.LookVector.Y) * size.Z) / 2
			spawnDrinkDrop(plant.Position + Vector3.new(0, halfY, 0), false)
		else
			local x, z = zonePoint(season)
			local hit = surfaceBelow(x, z)
			if hit and hit.Material ~= Enum.Material.Water and not isPondPosition(hit.Position, 4) then
				spawnDrinkDrop(hit.Position, false)
			end
		end
	end
end

local function spawnPuddles(count: number, season: SeasonName)
	for _ = 1, count do
		local x, z = zonePoint(season)
		local hit = surfaceBelow(x, z)
		if hit and hit.Instance == workspace.Terrain and hit.Material ~= Enum.Material.Water and not isPondPosition(hit.Position, 6) then
			spawnDrinkDrop(hit.Position, true)
		end
	end
end

local function spawnSeasonalFlowers(count: number)
	for _ = 1, count do
		-- Dans le carré inscrit au disque de la Prairie.
		local prairie, reach = WorldLayout.PRAIRIE_CENTER, WorldLayout.PRAIRIE_RADIUS * 0.7
		local x, z = prairie.X + rng:NextNumber(-reach, reach), prairie.Z + rng:NextNumber(-reach, reach)
		local hit = surfaceBelow(x, z)
		if not hit then
			continue
		end
		local base = hit.Position
		anchoredPart("TigeFleur", Vector3.new(0.6, 6, 0.6), CFrame.new(base + Vector3.new(0, 3, 0)), Color3.fromRGB(80, 150, 60), Enum.Material.Grass)
		local petalColor = Color3.fromHSV(rng:NextNumber(), 0.6, 1)
		for i = 1, 5 do
			local angle = i / 5 * math.pi * 2
			local petal = anchoredPart("Petale", Vector3.new(2.2, 0.3, 1.2), CFrame.new(base + Vector3.new(math.cos(angle) * 1.2, 6.1, math.sin(angle) * 1.2)) * CFrame.Angles(0, -angle, 0), petalColor, Enum.Material.SmoothPlastic)
			petal.CanCollide = true
			petal.CanQuery = true
		end
		local heart = anchoredPart("FoodNode_Nectar", Vector3.one * 1.4, CFrame.new(base + Vector3.new(0, 6.5, 0)), Color3.fromRGB(250, 210, 50), Enum.Material.Neon)
		heart.Shape = Enum.PartType.Ball
		heart:SetAttribute("FoodType", if rng:NextNumber() < 0.5 then "Nectar" else "Pollen")
		heart:SetAttribute("Uses", 3)
		heart:SetAttribute("NoRespawn", true)
		CollectionService:AddTag(heart, "FoodNode")
	end
end

-- ============================================================
-- Pluie : "bombes d'eau" (gouttes géantes à l'échelle d'un insecte)
-- ============================================================

-- Gouttes de rosée présentes (dans une zone donnée, ou partout si season est nil).
local function countDewDrops(season: SeasonName?): number
	local drops = 0
	for _, child in ipairs(getFolder():GetChildren()) do
		if child.Name == "GoutteDeRosee" and child:IsA("BasePart") and (season == nil or SeasonZones.At(child.Position) == season) then
			drops += 1
		end
	end
	return drops
end

local function dropWaterBomb()
	local globalRain = (workspace:GetAttribute("RainIntensity") :: number?) or 0
	if globalRain < 0.2 then
		return
	end
	-- Seuls les joueurs dehors, sous une pluie locale assez forte, peuvent être visés. Pluie locale =
	-- pluie globale x facteur de la zone : la bruine d'été ne lâche jamais de bombe.
	local candidates: { BasePart } = {}
	for _, candidate in ipairs(Players:GetPlayers()) do
		local candidateRoot = candidate.Character and candidate.Character:FindFirstChild("HumanoidRootPart") :: BasePart?
		if candidateRoot and candidate:GetAttribute("InShelterOrColony") ~= true then
			local info = SeasonZones.Info(candidateRoot.Position)
			if info.Precipitation == "Rain" and globalRain * info.RainFactor >= 0.2 then
				table.insert(candidates, candidateRoot)
			end
		end
	end
	if #candidates == 0 then
		return
	end
	local root = candidates[rng:NextInteger(1, #candidates)]
	local landing = root.Position + Vector3.new(rng:NextNumber(-12, 12), 0, rng:NextNumber(-12, 12))
	local hit = surfaceBelow(landing.X, landing.Z)
	local ground = if hit then hit.Position else landing
	local drop = anchoredPart("BombeDEau", Vector3.one * 4, CFrame.new(ground + Vector3.new(0, 2, 0)), Color3.fromRGB(160, 200, 245), Enum.Material.Glass, 0.3)
	drop.Shape = Enum.PartType.Ball
	drop:SetAttribute("FxSplash", true) -- éclaboussure locale à l'impact (WorldFxController)
	local fallSeconds = 1.3
	markFalling(drop, 88, fallSeconds)
	task.delay(fallSeconds, function()
		if not drop.Parent then
			return
		end
		drop:Destroy()
		local ok, err = pcall(function()
			-- Une goutte géante qui s'écrase peut laisser une goutte d'eau potable au sol.
			if hit and hit.Material ~= Enum.Material.Water and not isPondPosition(ground, 4) and rng:NextNumber() < 0.4 and countDewDrops() < 50 * ZONE_SCATTER then
				spawnDrinkDrop(ground, false)
			end
			for _, other in ipairs(Players:GetPlayers()) do
				local otherRoot = other.Character and other.Character:FindFirstChild("HumanoidRootPart") :: BasePart?
				if otherRoot and (otherRoot.Position - ground).Magnitude <= 7 and other.Character and not isImpactImmune(other) then
					DamageService.ApplyDamage(other.Character, 6, { IgnoreArmor = true })
					local away = otherRoot.Position - ground
					local flat = Vector3.new(away.X, 0, away.Z)
					Remotes.Get("AbilityCast"):FireClient(other, "Knockback", "Knockback", 0, 0, (if flat.Magnitude > 0.1 then flat.Unit else Vector3.xAxis) * 35 + Vector3.new(0, 25, 0))
					other:SetAttribute("Thirst", math.min(100, ((other:GetAttribute("Thirst") :: number?) or 0) + 15))
					Remotes.Get("NotifyClient"):FireClient(other, "Une goutte de pluie géante vous percute !", "warning")
				end
			end
		end)
		if not ok then
			warn("[SeasonVisualService] " .. tostring(err))
		end
	end)
end

-- ============================================================
-- Automne : feuilles mortes, fruits qui tombent, vent
-- ============================================================

local function spawnDeadLeaves(count: number)
	for _ = 1, count do
		local x, z = zonePoint("Automne")
		local hit = surfaceBelow(x, z)
		if hit and not isPondPosition(hit.Position, 2) then
			local color = Color3.fromRGB(rng:NextInteger(170, 220), rng:NextInteger(80, 130), rng:NextInteger(20, 50))
			local leaf = anchoredPart("FeuilleMorte", Vector3.new(rng:NextNumber(6, 10), 0.25, rng:NextNumber(4, 7)), CFrame.new(hit.Position + Vector3.new(0, 0.15, 0)) * CFrame.Angles(0, rng:NextNumber() * math.pi * 2, 0), color, Enum.Material.Grass, 0, true)
			-- Une feuille sur trois est assez grande pour s'y cacher (GDD "feuilles mortes pour se
			-- camoufler") : toutes en abri rendraient une bonne part de la zone "à l'abri".
			if rng:NextNumber() < 0.33 then
				CollectionService:AddTag(leaf, "Shelter")
			end
		end
	end
end

local FRUITS = {
	{ Food = "Fruit", Name = "Pomme", Color = Color3.fromRGB(200, 40, 35), Size = 6 },
	{ Food = "Fruit", Name = "Baie", Color = Color3.fromRGB(110, 30, 90), Size = 3 },
	{ Food = "Graine", Name = "Gland", Color = Color3.fromRGB(140, 100, 45), Size = 4 },
}

-- Arbre fruitier d'une zone : centre, rayons min/max de chute et hauteur de la couronne.
local function fruitTree(season: SeasonName): (Vector3, number, number, number)
	local generated = workspace:FindFirstChild("GeneratedWorld")
	local colossal = generated and generated:FindFirstChild("ArbreColossal_" .. season)
	if colossal and colossal:IsA("Model") then
		local cf, size = colossal:GetBoundingBox()
		local reach = math.max(size.X, size.Z) / 2
		return cf.Position, math.min(30, reach * 0.5), math.max(reach * 0.8, 30), size.Y
	end
	if season == "Automne" then
		-- Du pied du tronc du Grand Chêne jusque sous le bord de sa canopée.
		return TREE_POSITION, WorldLayout.TRUNK_RADIUS + 10, WorldLayout.CANOPY_RADIUS, WorldLayout.TRUNK_HEIGHT
	end
	local x, z = zonePoint(season)
	return Vector3.new(x, GROUND_Y, z), 0, 40, WorldLayout.TRUNK_HEIGHT
end

local function dropFruit(season: SeasonName)
	local fruit = FRUITS[rng:NextInteger(1, #FRUITS)]
	local center, minRadius, maxRadius, crownHeight = fruitTree(season)
	local angle = rng:NextNumber() * math.pi * 2
	local radius = rng:NextNumber(minRadius, maxRadius)
	local x, z = center.X + math.cos(angle) * radius, center.Z + math.sin(angle) * radius
	local hit = workspace:Raycast(Vector3.new(x, GROUND_Y + SKY_HEIGHT, z), Vector3.new(0, -(SKY_HEIGHT + 60), 0), terrainParams)
	local ground = if hit then hit.Position else Vector3.new(x, GROUND_Y, z)
	local finalCFrame = CFrame.new(ground + Vector3.new(0, fruit.Size / 2, 0))
	local part = anchoredPart("FoodNode_" .. fruit.Food, Vector3.one * fruit.Size, finalCFrame, fruit.Color, Enum.Material.SmoothPlastic)
	part.Shape = Enum.PartType.Ball
	local fallSeconds = 2
	markFalling(part, math.max(GROUND_Y + crownHeight - finalCFrame.Position.Y, 0), fallSeconds)
	task.delay(fallSeconds, function()
		if not part.Parent then
			return
		end
		local ok, err = pcall(function()
			-- Un fruit géant nourrit des dizaines d'insectes (GDD §4 Automne).
			part:SetAttribute("FoodType", fruit.Food)
			part:SetAttribute("Uses", 8)
			part:SetAttribute("NoRespawn", true)
			CollectionService:AddTag(part, "FoodNode")
			for _, player in ipairs(Players:GetPlayers()) do
				local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart") :: BasePart?
				if root and player.Character and (root.Position - ground).Magnitude <= fruit.Size and not isImpactImmune(player) then
					DamageService.ApplyDamage(player.Character, 15, { IgnoreArmor = true })
					Remotes.Get("NotifyClient"):FireClient(player, "Un(e) " .. fruit.Name .. " vous tombe dessus !", "warning")
				end
			end
		end)
		if not ok then
			warn("[SeasonVisualService] " .. tostring(err))
		end
	end)
end

-- ============================================================
-- Hiver : petits cours d'eau gelés, anneau de glace sur la Mare
-- ============================================================

local function freezeWinterWater()
	local waterLevelAttr = workspace:GetAttribute("PondWaterLevel") :: number?
	if not waterLevelAttr then
		return
	end
	local waterLevel: number = waterLevelAttr
	local function iceSlab(minX: number, maxX: number, minZ: number, maxZ: number)
		if maxX - minX < 0.5 or maxZ - minZ < 0.5 then
			return
		end
		local ice = anchoredPart("Glace", Vector3.new(maxX - minX, 1, maxZ - minZ), CFrame.new((minX + maxX) / 2, waterLevel + 0.4, (minZ + maxZ) / 2), Color3.fromRGB(200, 230, 250), Enum.Material.Ice, 0.25, true)
		ice.Reflectance = 0.2
	end
	-- Trou dans l'anneau au-dessus de la rampe immergée (WorldGenerationService, X = mare + 30,
	-- 16 de large, côté +Z) : un nageur ou une larve devenue adulte peut toujours ressortir.
	local holeMinX = WorldLayout.POND_CENTER.X + 30 - 9
	local holeMaxX = WorldLayout.POND_CENTER.X + 30 + 9
	for _, zone in ipairs(CollectionService:GetTagged("PondZone")) do
		if zone:IsA("BasePart") and SeasonZones.At(zone.Position) == "Hiver" then
			local minX, maxX = zone.Position.X - zone.Size.X / 2 - 1, zone.Position.X + zone.Size.X / 2 + 1
			local minZ, maxZ = zone.Position.Z - zone.Size.Z / 2 - 1, zone.Position.Z + zone.Size.Z / 2 + 1
			if zone.Name == "PondZone_Mare" then
				-- Anneau seulement, PAS d'attribut Frozen : les respirateurs à réserve d'air
				-- (Argyronète, Dytique) remontent au centre, et on y boit toujours.
				local rim = MARE_ICE_RIM
				iceSlab(minX, maxX, minZ, minZ + rim) -- bord -Z, toute la largeur
				iceSlab(minX, math.min(holeMinX, maxX), maxZ - rim, maxZ) -- bord +Z, coupé par le trou
				iceSlab(math.max(holeMaxX, minX), maxX, maxZ - rim, maxZ)
				iceSlab(minX, minX + rim, minZ + rim, maxZ - rim) -- bords X, entre les deux autres
				iceSlab(maxX - rim, maxX, minZ + rim, maxZ - rim)
			else
				iceSlab(minX, maxX, minZ, maxZ)
				zone:SetAttribute("Frozen", true)
			end
		end
	end
end

local function spawnSnowDrifts(count: number)
	for _ = 1, count do
		local x, z = zonePoint("Hiver")
		local hit = surfaceBelow(x, z)
		if hit and hit.Instance == workspace.Terrain and hit.Material ~= Enum.Material.Water and not isPondPosition(hit.Position, 5) then
			local w = rng:NextNumber(8, 18)
			local drift = anchoredPart(
				"Congere", Vector3.new(w, rng:NextNumber(2.2, 4.5), w * rng:NextNumber(0.7, 1.1)),
				CFrame.new(hit.Position + Vector3.new(0, 0.8, 0)) * CFrame.Angles(0, rng:NextNumber() * math.pi * 2, 0),
				Color3.fromRGB(238, 244, 252), Enum.Material.Snow, 0, true
			)
			drift.Shape = Enum.PartType.Ball
		end
	end
end

local function spawnSummerBlooms(count: number)
	for _ = 1, count do
		local x, z = zonePoint("Ete")
		local hit = surfaceBelow(x, z)
		if hit and hit.Instance == workspace.Terrain and hit.Material ~= Enum.Material.Water and not isPondPosition(hit.Position, 6) then
			local base = hit.Position
			anchoredPart("TigeFleurEte", Vector3.new(0.7, 7, 0.7), CFrame.new(base + Vector3.new(0, 3.5, 0)), Color3.fromRGB(85, 145, 50), Enum.Material.Grass)
			local head = anchoredPart("FleurSoleil", Vector3.new(4.2, 1.2, 4.2), CFrame.new(base + Vector3.new(0, 7.2, 0)), Color3.fromRGB(255, 200, 35), Enum.Material.SmoothPlastic)
			head.Shape = Enum.PartType.Cylinder
			head.CFrame = CFrame.new(base + Vector3.new(0, 7.2, 0)) * CFrame.Angles(0, 0, math.rad(90))
			local heart = anchoredPart("FoodNode_Pollen", Vector3.one * 1.5, CFrame.new(base + Vector3.new(0, 7.9, 0)), Color3.fromRGB(250, 220, 70), Enum.Material.Neon)
			heart.Shape = Enum.PartType.Ball
			heart:SetAttribute("FoodType", "Pollen")
			heart:SetAttribute("Uses", 3)
			heart:SetAttribute("NoRespawn", true)
			CollectionService:AddTag(heart, "FoodNode")
		end
	end
end

-- ============================================================
-- Vent dynamique & rafales (global, toute l'année)
-- ============================================================

type WindProfile = {
	ForceMin: number,
	ForceMax: number,
	GustThreshold: number,
	CalmMin: number,
	CalmMax: number,
	DurationMin: number,
	DurationMax: number,
}

local MAX_WIND_SPEED = 34

local WIND_PROFILE: WindProfile = {
	ForceMin = 4.5,
	ForceMax = 22,
	GustThreshold = 15.5,
	CalmMin = 45,
	CalmMax = 95,
	DurationMin = 5,
	DurationMax = 12,
}

local function setGlobalWind(vec: Vector3, gustThreshold: number)
	local horizSpeed = Vector3.new(vec.X, 0, vec.Z).Magnitude
	local strength = math.clamp(horizSpeed / MAX_WIND_SPEED, 0, 1)
	local isGust = horizSpeed >= gustThreshold
	workspace:SetAttribute("WindVector", vec)
	workspace:SetAttribute("WindStrength", strength)
	workspace:SetAttribute("WindGust", isGust)
	pcall(function()
		-- L'herbe 3D du Terrain Roblox s'incline proportionnellement à la force exacte du vent.
		workspace.GlobalWind = vec * (1.2 + strength * 0.7)
	end)
end

local function rampWind(token: number, from: Vector3, to: Vector3, steps: number, stepDelay: number, gustThreshold: number): boolean
	for k = 1, steps do
		task.wait(stepDelay)
		if seasonToken ~= token then
			return false
		end
		local alpha = k / steps
		setGlobalWind(from:Lerp(to, alpha), gustThreshold)
	end
	return true
end

local function startWindCycle(token: number)
	local profile = WIND_PROFILE
	local currentAngle = rng:NextNumber() * math.pi * 2
	-- Le vent n'est pas constant : on démarre au calme puis chaque épisode tire aléatoirement
	-- son attente (CalmMin..CalmMax), sa durée (DurationMin..DurationMax) et sa force (ForceMin..ForceMax).
	setGlobalWind(Vector3.zero, profile.GustThreshold)

	task.spawn(function()
		local firstCycle = true
		while seasonToken == token do
			local calmDuration = if firstCycle
				then rng:NextNumber(profile.CalmMin * 0.5, profile.CalmMax * 0.75)
				else rng:NextNumber(profile.CalmMin, profile.CalmMax)
			firstCycle = false

			task.wait(calmDuration)
			if seasonToken ~= token then
				return
			end

			-- Force X aléatoire sur tout le spectre (de la petite brise à la grosse bourrasque).
			local targetSpeed = rng:NextNumber(profile.ForceMin, profile.ForceMax)
			local isStrong = targetSpeed >= profile.GustThreshold
			currentAngle = (currentAngle + rng:NextNumber(-1.25, 1.25)) % (math.pi * 2)
			local verticalLift = if isStrong
				then rng:NextNumber(-0.9, 1.5) * (targetSpeed / MAX_WIND_SPEED)
				else 0
			local target = Vector3.new(math.cos(currentAngle) * targetSpeed, verticalLift, math.sin(currentAngle) * targetSpeed)

			-- 1) Montée progressive jusqu'à la force X tirée
			local rampUpSteps = if isStrong then 5 else 7
			if not rampWind(token, Vector3.zero, target, rampUpSteps, 0.3, profile.GustThreshold) then
				return
			end

			-- 2) Durée X aléatoire du vent, avec une légère respiration autour de la force tirée
			local blowDuration = rng:NextNumber(profile.DurationMin, profile.DurationMax)
			task.wait(blowDuration * 0.5)
			if seasonToken ~= token then
				return
			end
			local swayAngle = currentAngle + rng:NextNumber(-0.3, 0.3)
			local swaySpeed = math.clamp(targetSpeed * rng:NextNumber(0.88, 1.12), profile.ForceMin, profile.ForceMax)
			local swayTarget = Vector3.new(math.cos(swayAngle) * swaySpeed, verticalLift * 0.8, math.sin(swayAngle) * swaySpeed)
			if not rampWind(token, target, swayTarget, 3, 0.25, profile.GustThreshold) then
				return
			end
			task.wait(blowDuration * 0.5)
			if seasonToken ~= token then
				return
			end

			-- 3) Retombée progressive jusqu'au calme plat (0)
			local rampDownSteps = if isStrong then 6 else 8
			if not rampWind(token, swayTarget, Vector3.zero, rampDownSteps, 0.3, profile.GustThreshold) then
				return
			end
			setGlobalWind(Vector3.zero, profile.GustThreshold)
		end
	end)
end

-- ============================================================
-- Pluie dynamique & averses (bruine, averse, déluge / orage)
-- ============================================================

type RainProfile = {
	StartImmediately: boolean,
	IntensityMin: number,
	IntensityMax: number,
	HeavyThreshold: number,
	CalmMin: number,
	CalmMax: number,
	DurationMin: number,
	DurationMax: number,
}

-- Un seul cycle global ; chaque zone en reçoit RainIntensity x RainFactor (Hiver : neige).
local RAIN_PROFILE: RainProfile = {
	StartImmediately = true,
	IntensityMin = 0.42,
	IntensityMax = 1.0,
	HeavyThreshold = 0.72,
	CalmMin = 7,
	CalmMax = 18,
	DurationMin = 16,
	DurationMax = 34,
}

local rainOverrideMode: string? = nil -- nil = cycle auto, "Averse", "Deluge", "Sec"
local rainToken = 0

local function setGlobalRain(intensity: number, heavyThreshold: number)
	local clamped = math.clamp(intensity, 0, 1)
	local isHeavy = clamped >= heavyThreshold
	workspace:SetAttribute("RainIntensity", clamped)
	workspace:SetAttribute("RainHeavy", isHeavy)
end

local function rampRain(myRainToken: number, from: number, to: number, steps: number, stepDelay: number, heavyThreshold: number): boolean
	for k = 1, steps do
		task.wait(stepDelay)
		if rainToken ~= myRainToken or rainOverrideMode ~= nil then
			return false
		end
		local alpha = k / steps
		setGlobalRain(from + (to - from) * alpha, heavyThreshold)
	end
	return true
end

local function startRainCycle()
	rainToken += 1
	local myRainToken = rainToken

	if rainOverrideMode == "Averse" then
		setGlobalRain(0.65, 0.72)
		return
	elseif rainOverrideMode == "Deluge" then
		setGlobalRain(1.0, 0.72)
		return
	elseif rainOverrideMode == "Sec" then
		setGlobalRain(0, 0.72)
		return
	end

	local profile = RAIN_PROFILE

	task.spawn(function()
		local firstEpisode = true
		while rainToken == myRainToken and rainOverrideMode == nil do
			if not (firstEpisode and profile.StartImmediately) then
				local calmDuration = if firstEpisode
					then rng:NextNumber(8, 16)
					else rng:NextNumber(profile.CalmMin, profile.CalmMax)
				setGlobalRain(0, profile.HeavyThreshold)
				task.wait(calmDuration)
				if rainToken ~= myRainToken or rainOverrideMode ~= nil then
					return
				end
			end

			local targetIntensity = if firstEpisode and profile.StartImmediately
				then rng:NextNumber(math.max(0.62, profile.IntensityMin), profile.IntensityMax)
				else rng:NextNumber(profile.IntensityMin, profile.IntensityMax)
			local isHeavy = targetIntensity >= profile.HeavyThreshold

			if firstEpisode and profile.StartImmediately then
				-- Démarre directement sous la pluie au lancement du serveur pour un impact visuel immédiat.
				setGlobalRain(targetIntensity, profile.HeavyThreshold)
			else
				local rampUpSteps = if isHeavy then 5 else 7
				if not rampRain(myRainToken, 0, targetIntensity, rampUpSteps, 0.35, profile.HeavyThreshold) then
					return
				end
			end
			firstEpisode = false

			local rainDuration = rng:NextNumber(profile.DurationMin, profile.DurationMax)
			task.wait(rainDuration * 0.5)
			if rainToken ~= myRainToken or rainOverrideMode ~= nil then
				return
			end

			local pulseIntensity = math.clamp(targetIntensity * rng:NextNumber(0.85, 1.18), profile.IntensityMin, profile.IntensityMax)
			if not rampRain(myRainToken, targetIntensity, pulseIntensity, 4, 0.3, profile.HeavyThreshold) then
				return
			end

			task.wait(rainDuration * 0.5)
			if rainToken ~= myRainToken or rainOverrideMode ~= nil then
				return
			end

			local rampDownSteps = if isHeavy then 6 else 8
			if not rampRain(myRainToken, pulseIntensity, 0, rampDownSteps, 0.35, profile.HeavyThreshold) then
				return
			end
			setGlobalRain(0, profile.HeavyThreshold)
		end
	end)
end

-- Météo forcée par un événement du monde (WorldEventService) : "Averse" | "Deluge" | "Sec" | nil (auto).
function SeasonVisualService.SetRainOverride(mode: string?)
	rainOverrideMode = mode
	startRainCycle()
end

function SeasonVisualService.CycleRainOverride(): string
	local currentIntensity = (workspace:GetAttribute("RainIntensity") :: number?) or 0
	if rainOverrideMode == nil then
		rainOverrideMode = if currentIntensity >= 0.5 then "Deluge" else "Averse"
	elseif rainOverrideMode == "Averse" then
		rainOverrideMode = "Deluge"
	elseif rainOverrideMode == "Deluge" then
		rainOverrideMode = "Sec"
	else
		rainOverrideMode = nil
	end

	startRainCycle()

	if rainOverrideMode == "Averse" then
		return "🌧️ Averse de pluie forcée"
	elseif rainOverrideMode == "Deluge" then
		return "⛈️ Déluge / Orage forcé !"
	elseif rainOverrideMode == "Sec" then
		return "☀️ Pluie coupée (ciel dégagé)"
	else
		return "🔄 Météo automatique (pluie atténuée selon la zone)"
	end
end

-- ============================================================
-- Démarrage : tout est posé une fois, zone par zone
-- ============================================================

local function startLoop(token: number, interval: () -> number, action: () -> ())
	task.spawn(function()
		while seasonToken == token do
			task.wait(interval())
			if seasonToken ~= token then
				break
			end
			local ok, err = pcall(action)
			if not ok then
				warn("[SeasonVisualService] " .. tostring(err))
			end
		end
	end)
end

-- Rosée qui se reforme (Printemps, Été), plafonnée par zone : la rosée non bue ne s'accumule pas.
local function startDewRefill(token: number, season: SeasonName, cap: number, batch: number)
	startLoop(token, function()
		return 90
	end, function()
		if countDewDrops(season) < cap then
			spawnDew(batch, season)
		end
	end)
end

local function populateZones(token: number)
	applyZoneLooks()

	-- Printemps : rosée, flaques, fleurs à nectar.
	spawnDew(math.round(45 * ZONE_SCATTER), "Printemps")
	spawnPuddles(math.round(18 * ZONE_SCATTER), "Printemps")
	spawnSeasonalFlowers(math.round(16 * ZONE_SCATTER))
	startDewRefill(token, "Printemps", 45 * ZONE_SCATTER, math.round(12 * ZONE_SCATTER))

	-- Été : assèchement (peu à boire hors des points d'eau, GDD §4), fleurs-soleil.
	spawnDew(math.round(6 * ZONE_SCATTER), "Ete")
	spawnSummerBlooms(math.round(8 * ZONE_SCATTER))
	startDewRefill(token, "Ete", 6 * ZONE_SCATTER, math.round(2 * ZONE_SCATTER))

	-- Automne : feuilles mortes.
	spawnDeadLeaves(math.round(70 * ZONE_SCATTER))

	-- Hiver : glace et congères.
	freezeWinterWater()
	spawnSnowDrifts(math.round(18 * ZONE_SCATTER))

	-- Fruits mûrs qui tombent des grands arbres (Été, Automne).
	for _, season in ipairs({ "Ete", "Automne" } :: { SeasonName }) do
		startLoop(token, function()
			return rng:NextNumber(15, 28)
		end, function()
			dropFruit(season)
		end)
	end

	print(string.format("[SeasonVisual] %d effets saisonniers", #getFolder():GetDescendants()))
end

function SeasonVisualService.Start()
	seasonToken += 1
	local token = seasonToken
	getFolder():ClearAllChildren()
	startWindCycle(token)
	startRainCycle()

	-- Gouttes géantes ("bombes d'eau") quand il pleut, avec cadence accélérée sous une forte averse.
	startLoop(token, function()
		local intensity = (workspace:GetAttribute("RainIntensity") :: number?) or 0
		if intensity >= 0.72 then
			return rng:NextNumber(3.5, 7)
		end
		return rng:NextNumber(6.5, 12)
	end, dropWaterBomb)

	-- Semis et recoloration cèdent la main (task.wait) : hors du démarrage pour ne pas retarder
	-- les services suivants.
	task.spawn(function()
		local ok, err = pcall(populateZones, token)
		if not ok then
			warn("[SeasonVisualService] " .. tostring(err))
		end
	end)
end

return SeasonVisualService
