--!strict
-- CarcassService.luau
-- Système de carcasse & pourrissement (GDD section 7.B) : 4 étapes de décomposition partagées
-- par les insectes-joueurs ET les 5 animaux géants.
--
-- Contrat utilisé par PlayerLifecycleService et par l'IA des animaux (Phase C) :
--   CarcassService.SpawnCarcassFor(position, ownerName, isGiantAnimal, sizeScale, visualTemplate?)
-- visualTemplate est un Model optionnel (le cadavre "propre" déjà positionné, ex: le modèle
-- d'insecte procédural ou le modèle de l'animal) ; si absent, un simple bloc coloré est utilisé.

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes = require(ReplicatedStorage.shared.Remotes)

local CarcassService = {}

-- Durées en secondes, alignées sur le GDD (0-3min / 3-8min / 8-12min / 12min+).
local FRESH_SECONDS = 180
local PUTREFACTION_SECONDS = 300 -- cumulés: 180+300 = 8 min
local ADVANCED_SECONDS = 240 -- cumulés: 8min+240 = 12 min
local SKELETON_LIFETIME_SECONDS = 360 -- reste comme abri ~6 min de plus avant de s'effriter

-- Décomposition continue (façon ARK) : la carcasse s'affaisse peu à peu dès la mort.
local DECAY_TICK_SECONDS = 10
local SHRIVEL_FRACTION = 0.4 -- taille perdue à la fin du pourrissement
local FLIES_AFTER_SECONDS = 45
-- Fin de vie : le squelette s'effrite en fondu au lieu de disparaître d'un coup.
local CRUMBLE_STEPS = 8
local CRUMBLE_STEP_SECONDS = 0.75

-- Changement de couleur adouci : quelques paliers espacés (pas de tween serveur image par image).
local COLOR_EASE_STEPS = 6
local COLOR_EASE_STEP_SECONDS = 1.5

local carcassesFolder: Folder? = nil

-- Plafond FIFO des petites carcasses (joueurs, Mères, alevins) ; les festins Kaiju n'y entrent pas.
local MAX_SMALL_CARCASSES = 25
local smallCarcasses: { Model } = {}

-- Fait glisser chaque BasePart du modèle vers `target` (fraction `amount`) en paliers lissés ;
-- `material` éventuel appliqué à mi-parcours (os qui blanchissent).
local function easeColors(model: Model, target: Color3, amount: number, material: Enum.Material?)
	local parts: { BasePart } = {}
	local starts: { Color3 } = {}
	for _, descendant in ipairs(model:GetDescendants()) do
		if descendant:IsA("BasePart") then
			table.insert(parts, descendant)
			table.insert(starts, descendant.Color)
		end
	end
	task.spawn(function()
		for step = 1, COLOR_EASE_STEPS do
			if not model.Parent then
				return
			end
			local t = step / COLOR_EASE_STEPS
			local eased = amount * t * t * (3 - 2 * t) -- smoothstep
			for i, part in ipairs(parts) do
				if part.Parent then
					part.Color = starts[i]:Lerp(target, eased)
					if material and step == COLOR_EASE_STEPS // 2 then
						part.Material = material
					end
				end
			end
			if step < COLOR_EASE_STEPS then
				task.wait(COLOR_EASE_STEP_SECONDS)
			end
		end
	end)
end

local function getCarcassesFolder(): Folder
	if carcassesFolder and carcassesFolder.Parent then
		return carcassesFolder
	end
	local folder = workspace:FindFirstChild("Carcasses")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "Carcasses"
		folder.Parent = workspace
	end
	carcassesFolder = folder :: Folder
	return carcassesFolder :: Folder
end

local function buildFallbackVisual(ownerName: string, sizeScale: number): Model
	local model = Instance.new("Model")
	model.Name = "Carcasse_" .. ownerName

	local body = Instance.new("Part")
	body.Name = "CarcassBody"
	body.Size = Vector3.new(3, 1.4, 5) * math.clamp(sizeScale, 0.3, 12)
	body.Anchored = true
	body.CanCollide = true
	body.Material = Enum.Material.Mud
	body.Color = Color3.fromRGB(96, 74, 58)
	body.Parent = model

	model.PrimaryPart = body
	return model
end

local function spawnMushroomsAround(model: Model, position: Vector3, count: number, radius: number)
	local foliage = getCarcassesFolder()
	-- Anneau hors de l'emprise de la carcasse (un géant couché déborde largement des 14 studs).
	radius = math.max(radius, model:GetExtentsSize().Magnitude * 0.5 + 2)
	-- Sol inégal : chaque champignon est recalé sur le terrain (ni enterré, ni flottant).
	local groundParams = RaycastParams.new()
	groundParams.FilterType = Enum.RaycastFilterType.Exclude
	-- Le sol seulement : ni joueurs, ni animaux, ni nourriture debout à cet endroit.
	local ignore: { Instance } = { foliage }
	for _, other in ipairs(game:GetService("Players"):GetPlayers()) do
		if other.Character then
			table.insert(ignore, other.Character)
		end
	end
	local animalsFolder = workspace:FindFirstChild("Animals")
	if animalsFolder then
		table.insert(ignore, animalsFolder)
	end
	groundParams.FilterDescendantsInstances = ignore
	for i = 1, count do
		local angle = (i / count) * math.pi * 2
		local offset = Vector3.new(math.cos(angle) * radius, 0, math.sin(angle) * radius)
		local mushroomPos = position + offset + Vector3.new(0, 0.4, 0)
		local hit = workspace:Raycast(position + offset + Vector3.new(0, 20, 0), Vector3.new(0, -60, 0), groundParams)
		if hit then
			mushroomPos = hit.Position + Vector3.new(0, 0.4, 0)
		end

		local mushroom = Instance.new("Part")
		mushroom.Name = "FoodNode_Champignon"
		mushroom.Shape = Enum.PartType.Cylinder
		mushroom.Size = Vector3.new(0.6, 0.8, 0.8)
		-- Relevé d'une demi-hauteur : position = point de sol, le champignon ne doit pas être enterré.
		mushroom.CFrame = CFrame.new(mushroomPos) * CFrame.Angles(0, 0, math.rad(90))
		mushroom.Anchored = true
		mushroom.CanCollide = false
		mushroom.Material = Enum.Material.Neon
		mushroom.Color = Color3.fromRGB(200, 120, 90)
		mushroom.Parent = foliage

		mushroom:SetAttribute("FoodType", "Champignon")
		mushroom:SetAttribute("NoRespawn", true)
		mushroom:SetAttribute("Uses", 3)
		CollectionService:AddTag(mushroom, "FoodNode")
		Debris:AddItem(mushroom, ADVANCED_SECONDS + SKELETON_LIFETIME_SECONDS)
	end
end

local function addOdorCloud(parent: BasePart)
	local attachment = Instance.new("Attachment")
	attachment.Name = "OdorAttachment"
	attachment.Parent = parent

	local emitter = Instance.new("ParticleEmitter")
	emitter.Name = "OdorParticles"
	emitter.Color = ColorSequence.new(Color3.fromRGB(120, 200, 90))
	emitter.Lifetime = NumberRange.new(2, 3)
	emitter.Rate = 6
	emitter.Speed = NumberRange.new(1, 2)
	emitter.Size = NumberSequence.new(1.2)
	emitter.Transparency = NumberSequence.new(0.4, 1)
	emitter.Parent = attachment
end

local function addFlies(parent: BasePart)
	local attachment = Instance.new("Attachment")
	attachment.Name = "FliesAttachment"
	attachment.Parent = parent

	local emitter = Instance.new("ParticleEmitter")
	emitter.Name = "Flies"
	emitter.Color = ColorSequence.new(Color3.fromRGB(20, 20, 20))
	emitter.LightInfluence = 1
	emitter.Lifetime = NumberRange.new(1.5, 2.5)
	emitter.Rate = 5
	emitter.Speed = NumberRange.new(1, 3)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Acceleration = Vector3.new(0, 0.5, 0)
	emitter.RotSpeed = NumberRange.new(-300, 300)
	emitter.Size = NumberSequence.new(0.12)
	emitter.Transparency = NumberSequence.new(0, 1)
	emitter.Parent = attachment
end

-- Affaissement progressif (pivot au sol) + mouches : la décomposition se voit dès la première minute.
local function startDecay(model: Model)
	local box, size = model:GetBoundingBox()
	model.WorldPivot = CFrame.new(box.Position - Vector3.new(0, size.Y / 2, 0))
	local baseScale = model:GetScale()
	local total = FRESH_SECONDS + PUTREFACTION_SECONDS + ADVANCED_SECONDS
	task.spawn(function()
		local elapsed = 0
		local hasFlies = false
		while elapsed < total do
			task.wait(DECAY_TICK_SECONDS)
			if not model.Parent then
				return
			end
			elapsed += DECAY_TICK_SECONDS
			model:ScaleTo(baseScale * (1 - SHRIVEL_FRACTION * math.min(elapsed / total, 1)))
			if not hasFlies and elapsed >= FLIES_AFTER_SECONDS and model.PrimaryPart then
				hasFlies = true
				addFlies(model.PrimaryPart)
			end
		end
	end)
end

local function crumble(model: Model)
	for _, descendant in ipairs(model:GetDescendants()) do
		if descendant:IsA("ParticleEmitter") then
			descendant.Enabled = false
		end
	end
	for step = 1, CRUMBLE_STEPS do
		if not model.Parent then
			return
		end
		local t = step / CRUMBLE_STEPS
		for _, descendant in ipairs(model:GetDescendants()) do
			if descendant:IsA("BasePart") then
				descendant.Transparency = math.max(descendant.Transparency, t)
			end
		end
		task.wait(CRUMBLE_STEP_SECONDS)
	end
	model:Destroy()
end

function CarcassService.SpawnCarcassFor(
	position: Vector3,
	ownerName: string,
	isGiantAnimal: boolean,
	sizeScale: number?,
	visualTemplate: Model?
): Model
	local scale = sizeScale or 1

	local model: Model
	if visualTemplate then
		model = visualTemplate
		model.Name = "Carcasse_" .. ownerName
	else
		model = buildFallbackVisual(ownerName, scale)
	end

	if not model.PrimaryPart then
		local anyPart = model:FindFirstChildWhichIsA("BasePart", true)
		if anyPart then
			model.PrimaryPart = anyPart
		end
	end
	-- Un gabarit (corps 3D figé) est déjà posé à l'endroit de la mort ; le bloc de secours, lui,
	-- doit être déplacé EN ENTIER (PivotTo), pas seulement sa PrimaryPart.
	if not visualTemplate then
		-- Relevé d'une demi-hauteur : position = point de sol, le bloc ne doit pas être à moitié enterré.
		local body = model.PrimaryPart
		local halfHeight = if body then body.Size.Y / 2 else 0
		model:PivotTo(CFrame.new(position + Vector3.new(0, halfHeight, 0)))
	end

	model:SetAttribute("OwnerName", ownerName)
	model:SetAttribute("IsGiantAnimal", isGiantAnimal)
	model:SetAttribute("Stage", "Frais")
	model:SetAttribute("SpawnedAt", os.clock())
	model:SetAttribute("CarcassFoodType", "CarcasseFraiche")
	-- Viande disponible (FoodService la consomme bouchée par bouchée).
	model:SetAttribute("MeatLeft", if isGiantAnimal then 2500 else math.floor(60 * math.max(scale, 0.5)))
	CollectionService:AddTag(model, "Carcass")
	model.Parent = getCarcassesFolder()
	startDecay(model)

	if isGiantAnimal then
		local kaijuEvent = Remotes.Get("KaijuFeastEvent")
		kaijuEvent:FireAllClients(ownerName, position)
	else
		-- Purge les carcasses déjà détruites ailleurs (durée de vie, mangées) : sinon on évince une vivante trop tôt.
		for i = #smallCarcasses, 1, -1 do
			if not smallCarcasses[i].Parent then
				table.remove(smallCarcasses, i)
			end
		end
		table.insert(smallCarcasses, model)
		while #smallCarcasses > MAX_SMALL_CARCASSES do
			local oldest = table.remove(smallCarcasses, 1) :: Model
			if oldest.Parent then
				oldest:Destroy()
			end
		end
	end

	-- Un seul thread chaîné par carcasse : il s'arrête dès que la carcasse est détruite (mangée, évincée).
	task.spawn(function()
		task.wait(FRESH_SECONDS)
		if not model.Parent then
			return
		end
		model:SetAttribute("Stage", "Putrefaction")
		if ((model:GetAttribute("MeatLeft") :: number?) or 0) > 0 then
			model:SetAttribute("CarcassFoodType", "CarcassePutride")
		end
		easeColors(model, Color3.fromRGB(95, 110, 60), 0.45, nil)
		if model.PrimaryPart then
			addOdorCloud(model.PrimaryPart)
		end

		task.wait(PUTREFACTION_SECONDS)
		if not model.Parent then
			return
		end
		model:SetAttribute("Stage", "Pourrissement")
		model:SetAttribute("CarcassFoodType", nil)
		easeColors(model, Color3.fromRGB(45, 40, 30), 0.5, nil)
		spawnMushroomsAround(model, position, if isGiantAnimal then 8 else 2, if isGiantAnimal then 14 else 3)

		task.wait(ADVANCED_SECONDS)
		if not model.Parent then
			return
		end
		model:SetAttribute("Stage", "Squelette")
		model:SetAttribute("CarcassFoodType", nil)
		CollectionService:AddTag(model, "Shelter")
		easeColors(model, Color3.fromRGB(225, 220, 205), 1, Enum.Material.Limestone)

		task.wait(SKELETON_LIFETIME_SECONDS)
		crumble(model)
	end)

	return model
end

return CarcassService
