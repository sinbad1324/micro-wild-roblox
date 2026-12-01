--!strict
-- CombatFxController.luau
-- Rend localement TOUS les VFX de combat diffusés par le serveur via le remote "CombatFx"
-- (voir shared/Remotes) : projectiles, éclats d'impact, cônes, télégraphes de charge/bond,
-- apparition des toiles, auras de statut, chiffres de dégâts, flash de surbrillance sur la cible
-- touchée, micro-pause d'impact et coup de caméra. Le serveur ne crée ni n'anime aucune part.
--
-- Budget mobile : un seul dossier local, parts ancrées sans collision ni requête, tout est animé
-- par TweenService (aucune boucle par frame), effets lointains ignorés, chiffres et surbrillances
-- plafonnés. Aucun son : aucun asset importé.

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Remotes = require(ReplicatedStorage.shared.Remotes)
local AbilityController = require(script.Parent.AbilityController)
local StatusEffectController = require(script.Parent.StatusEffectController)
local SfxController = require(script.Parent.SfxController)

local CombatFxController = {}

local MAX_FX_DISTANCE = 160 -- au-delà, l'effet d'un autre joueur n'est pas rendu
local MAX_DAMAGE_NUMBERS = 20
local HIGHLIGHT_POOL_SIZE = 3 -- les Highlight sont limités par le moteur : petit pool réutilisé
local QUIET_MERGE_SECONDS = 0.6 -- dégâts continus (poison, prise) regroupés en un seul chiffre
local HIT_STOP_SECONDS = 0.06 -- micro-pause de l'éclat quand c'est NOTRE coup qui porte
local FOV_PUNCH = 3
local CONE_DROPLETS = 6
local TELEGRAPH_COLOR = Color3.fromRGB(255, 70, 50)
local WHITE = Color3.fromRGB(255, 255, 255)

local STATUS_COLORS: { [string]: Color3 } = {
	Poison = Color3.fromRGB(110, 230, 80),
	Toxic = Color3.fromRGB(170, 230, 40),
	Bleed = Color3.fromRGB(200, 20, 30),
	Glue = Color3.fromRGB(245, 240, 210),
	Slow = Color3.fromRGB(120, 170, 255),
	Blind = Color3.fromRGB(255, 250, 200),
	InvertControls = Color3.fromRGB(80, 255, 170),
	MindControl = Color3.fromRGB(80, 255, 170),
}

type Aura = {
	Instance: Instance,
	ExpiresAt: number,
	Connection: RBXScriptConnection,
}

local player = Players.LocalPlayer
local started = false
local fxFolder: Folder? = nil
local raycastParams = RaycastParams.new()
raycastParams.FilterType = Enum.RaycastFilterType.Exclude

local activeNumbers = 0
local highlightPool: { Highlight } = {}
local nextHighlight = 1
local quietPending: { [Model]: number } = {}
local auras: { [Model]: { [string]: Aura } } = {}
local baseFov = 70
local punchTween: Tween? = nil

-- ============================================================
-- Utilitaires
-- ============================================================

local function tween(instance: Instance, seconds: number, goals: { [string]: any }, style: Enum.EasingStyle?, delayTime: number?): Tween
	local created = TweenService:Create(
		instance,
		TweenInfo.new(seconds, style or Enum.EasingStyle.Quad, Enum.EasingDirection.Out, 0, false, delayTime or 0),
		goals
	)
	created:Play()
	return created
end

local function nearCamera(position: Vector3): boolean
	local camera = workspace.CurrentCamera
	return camera ~= nil and (camera.CFrame.Position - position).Magnitude <= MAX_FX_DISTANCE
end

local function modelRoot(model: Model): BasePart?
	local root = model.PrimaryPart or model:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root
	end
	return nil
end

local function asModel(value: unknown): Model?
	if typeof(value) == "Instance" and (value :: Instance):IsA("Model") then
		return value :: Model
	end
	return nil
end

local function makePart(shape: Enum.PartType, color: Color3, size: Vector3, cframe: CFrame, transparency: number): Part
	local part = Instance.new("Part")
	part.Shape = shape
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = Enum.Material.Neon
	part.Color = color
	part.Size = size
	part.CFrame = cframe
	part.Transparency = transparency
	part.Parent = fxFolder
	return part
end

-- Sol sous une position (télégraphes posés au sol), le personnage lanceur ignoré.
local function groundAt(position: Vector3, ignore: Instance?): Vector3
	local filter: { Instance } = {}
	if fxFolder then
		table.insert(filter, fxFolder)
	end
	if ignore then
		table.insert(filter, ignore)
	end
	raycastParams.FilterDescendantsInstances = filter
	local result = workspace:Raycast(position + Vector3.new(0, 2, 0), Vector3.new(0, -30, 0), raycastParams)
	if result then
		return result.Position
	end
	return position - Vector3.new(0, 1.5, 0)
end

-- ============================================================
-- Briques visuelles
-- ============================================================

-- ---------- Rafales de particules (recettes roblox-anime-vfx, échelle insecte) ----------
-- Une rafale = une part invisible + Attachment + émetteurs désactivés déclenchés par :Emit().
-- Règles : LightInfluence 0 partout, ZOffset explicite, une couche sombre de contraste par effet,
-- tailles "snap & hang", étincelles freinées (Drag 15). Tout est détruit après la plus longue vie.

type Keys = { { number } } -- { {temps, valeur}, ... } ; valeurs multipliées par l'échelle
type Layer = {
	Texture: number,
	Count: number,
	Life: { number },
	Size: Keys,
	Color: Color3?, -- nil = teinte de l'effet
	LE: number?,
	Bri: number?,
	ZO: number?,
	Speed: { number }?,
	Spread: number?,
	Drag: number?,
	Accel: Vector3?,
	Orient: Enum.ParticleOrientation?,
	Rot: { number }?,
	RotSpeed: { number }?,
	Grid: Enum.ParticleFlipbookLayout?,
	Transp: Keys?,
	Squash: Keys?,
	Delay: number?,
}

local function keys(list: Keys, factor: number): NumberSequence
	local points = {}
	for _, k in ipairs(list) do
		table.insert(points, NumberSequenceKeypoint.new(k[1], k[2] * factor))
	end
	return NumberSequence.new(points)
end

-- `cframe` : l'axe +Y (direction "Top" des émetteurs) = direction de projection.
local function burst(cframe: CFrame, scale: number, tint: Color3, layers: { Layer }, hold: number?)
	local host = makePart(Enum.PartType.Block, WHITE, Vector3.one * 0.1, cframe, 1)
	local attachment = Instance.new("Attachment")
	attachment.Parent = host
	local longest = 0
	for _, layer in ipairs(layers) do
		local emitter = Instance.new("ParticleEmitter")
		emitter.Enabled = false
		emitter.Texture = "rbxassetid://" .. layer.Texture
		emitter.Color = ColorSequence.new(layer.Color or tint)
		emitter.LightInfluence = 0
		emitter.LightEmission = layer.LE or 0
		emitter.Brightness = layer.Bri or 1
		emitter.ZOffset = layer.ZO or 0
		emitter.Lifetime = NumberRange.new(layer.Life[1], layer.Life[2] or layer.Life[1])
		emitter.Size = keys(layer.Size, scale)
		emitter.Transparency = if layer.Transp then keys(layer.Transp, 1) else NumberSequence.new(0, 1)
		local speed = layer.Speed or { 0.001 } -- > 0 : les orientations par vitesse en ont besoin
		emitter.Speed = NumberRange.new(speed[1] * scale, (speed[2] or speed[1]) * scale)
		emitter.SpreadAngle = Vector2.new(layer.Spread or 0, layer.Spread or 0)
		emitter.Drag = layer.Drag or 0
		emitter.Acceleration = (layer.Accel or Vector3.zero) * scale
		emitter.Orientation = layer.Orient or Enum.ParticleOrientation.FacingCamera
		local rot = layer.Rot or { 0 }
		emitter.Rotation = NumberRange.new(rot[1], rot[2] or rot[1])
		local spin = layer.RotSpeed or { 0 }
		emitter.RotSpeed = NumberRange.new(spin[1], spin[2] or spin[1])
		if layer.Squash then
			emitter.Squash = keys(layer.Squash, 1)
		end
		if layer.Grid then
			emitter.FlipbookLayout = layer.Grid
			emitter.FlipbookMode = Enum.ParticleFlipbookMode.OneShot -- joue sur la durée de vie
		end
		emitter.Parent = attachment
		local delayTime = (hold or 0) + (layer.Delay or 0)
		if delayTime > 0 then
			task.delay(delayTime, function()
				if emitter.Parent then
					emitter:Emit(layer.Count)
				end
			end)
		else
			emitter:Emit(layer.Count)
		end
		longest = math.max(longest, delayTime + (layer.Life[2] or layer.Life[1]))
	end
	Debris:AddItem(host, longest + 0.2)
end

local BLACK = Color3.new(0, 0, 0)
local SNAP_TRANSP: Keys = { { 0, 1 }, { 0.1, 0.6 }, { 0.5, 0.7 }, { 1, 1 } } -- disque de fond

-- Contact de morsure / coup (base "Ember Headbutt Spark", ~1.5 stud × échelle) : disque noir de
-- contraste, éclair étoile très bref, double flipbook d'impact, étincelles blanches + teintées
-- projetées loin de l'attaquant, croissants de vent.
local HIT_LAYERS: { Layer } = {
	{ Texture = 8133065785, Count = 1, Life = { 0.25 }, Color = BLACK, ZO = 0, Size = { { 0, 0 }, { 0.2, 2.6 }, { 1, 3 } }, Transp = SNAP_TRANSP, Rot = { -180, 180 } },
	{ Texture = 130296383221950, Count = 1, Life = { 0.08 }, LE = 1, Bri = 3, ZO = 4, Size = { { 0, 3.2 }, { 1, 1.2 } }, Rot = { -45, 45 } },
	{ Texture = 97791845516200, Count = 2, Life = { 0.3 }, LE = 0.5, Bri = 4, ZO = 3, Size = { { 0, 1.6 }, { 1, 1.2 } }, Rot = { -360, 360 }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 16924383752, Count = 10, Life = { 0.2, 0.4 }, Color = WHITE, LE = 0.5, Bri = 6, ZO = 2, Speed = { 10, 16 }, Spread = 55, Drag = 15,
		Orient = Enum.ParticleOrientation.VelocityParallel, Rot = { 90 }, Size = { { 0, 0 }, { 0.2, 0.06 }, { 1, 0.65 } }, Squash = { { 0, 0.01 }, { 1, -0.34 } } },
	{ Texture = 16924383752, Count = 10, Life = { 0.2, 0.4 }, LE = 0.5, Bri = 6, ZO = 2, Speed = { 9, 14 }, Spread = 70, Drag = 15,
		Orient = Enum.ParticleOrientation.VelocityParallel, Rot = { 90 }, Size = { { 0, 0 }, { 0.2, 0.05 }, { 1, 0.6 } } },
	{ Texture = 12506449597, Count = 3, Life = { 0.2, 0.35 }, Color = WHITE, ZO = 1, Speed = { 0.01 }, Spread = 40,
		Orient = Enum.ParticleOrientation.VelocityPerpendicular, Rot = { -360, 360 }, RotSpeed = { 200 }, Size = { { 0, 0.3 }, { 0.5, 1.3 }, { 1, 1.7 } } },
}

-- Impact de projectile liquide (venin, acide, soie) : éclaboussure sombre + claire, gouttes qui
-- retombent, anneau plat au sol.
local SPLASH_LAYERS: { Layer } = {
	{ Texture = 14944433028, Count = 1, Life = { 0.35 }, Color = BLACK, ZO = 0, Size = { { 0, 1.4 }, { 1, 2.6 } }, Transp = { { 0, 0.4 }, { 1, 1 } }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 14944433028, Count = 2, Life = { 0.35 }, LE = 0.5, Bri = 3, ZO = 2, Size = { { 0, 1.2 }, { 1, 2.2 } }, Rot = { -360, 360 }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 12942158384, Count = 12, Life = { 0.4, 0.7 }, LE = 0.3, ZO = 1, Speed = { 8, 14 }, Spread = 70, Drag = 3, Accel = Vector3.new(0, -35, 0),
		Size = { { 0, 0.35 }, { 1, 0 } } },
	{ Texture = 15667561065, Count = 1, Life = { 0.3 }, LE = 0.5, Bri = 2, ZO = 1, Orient = Enum.ParticleOrientation.VelocityPerpendicular,
		Size = { { 0, 0.5 }, { 1, 2.6 } }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
}

-- Atterrissage d'un bond d'attaque : nuage de poussière (couche sombre), onde plate au sol,
-- débris de terre qui retombent, éclat rouge très bref (c'est une attaque).
local DUST = Color3.fromRGB(138, 106, 72)
local LANDING_LAYERS: { Layer } = {
	{ Texture = 15072761142, Count = 6, Life = { 0.5, 0.7 }, Color = DUST, ZO = 0, Speed = { 6, 10 }, Spread = 80, Drag = 8,
		Size = { { 0, 1 }, { 1, 3.2 } }, Transp = { { 0, 0.2 }, { 1, 1 } }, Rot = { -180, 180 }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 15667561065, Count = 1, Life = { 0.35 }, Color = Color3.fromRGB(240, 225, 200), LE = 0.3, ZO = 1, Orient = Enum.ParticleOrientation.VelocityPerpendicular,
		Size = { { 0, 1 }, { 1, 7 } }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 9556807995, Count = 8, Life = { 0.5, 0.8 }, Color = Color3.fromRGB(96, 72, 48), ZO = 1, Speed = { 12, 18 }, Spread = 50, Accel = Vector3.new(0, -60, 0),
		Size = { { 0, 0.4 }, { 1, 0.3 } }, Rot = { -360, 360 }, RotSpeed = { -300, 300 } },
	{ Texture = 130296383221950, Count = 1, Life = { 0.1 }, LE = 1, Bri = 3, ZO = 3, Size = { { 0, 4 }, { 1, 1.5 } } },
}

-- Claquement de mandibules (morsure prédite localement) : deux croissants qui se croisent + éclat.
local SNAP_LAYERS: { Layer } = {
	{ Texture = 12506449597, Count = 2, Life = { 0.15 }, Color = WHITE, ZO = 2, Size = { { 0, 1.4 }, { 1, 0.6 } }, Rot = { -60, 60 } },
	{ Texture = 130296383221950, Count = 1, Life = { 0.07 }, LE = 1, Bri = 2, ZO = 3, Size = { { 0, 1.6 }, { 1, 0.5 } } },
}

-- Éclat générique de pouvoir (taille 1..30) : disque noir, éclair étoile, anneau d'impact, specks.
local FLASH_LAYERS: { Layer } = {
	{ Texture = 8133065785, Count = 1, Life = { 0.3 }, Color = BLACK, ZO = 0, Size = { { 0, 0 }, { 0.2, 1.1 }, { 1, 1.25 } }, Transp = SNAP_TRANSP, Rot = { -180, 180 } },
	{ Texture = 130296383221950, Count = 1, Life = { 0.12 }, LE = 1, Bri = 3, ZO = 4, Size = { { 0, 1.4 }, { 1, 0.5 } }, Rot = { -45, 45 } },
	{ Texture = 97791845516200, Count = 1, Life = { 0.35 }, LE = 0.5, Bri = 3, ZO = 3, Size = { { 0, 0.7 }, { 1, 1 } }, Rot = { -360, 360 }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 16718212610, Count = 14, Life = { 0.3, 0.6 }, LE = 0.4, ZO = 2, Speed = { 3, 6 }, Spread = 180, Drag = 6, Size = { { 0, 0.12 }, { 1, 0 } } },
}

-- ---------- Combat développé (recettes "Crescent Combo Slash", "Jump Launch Burst", auras) ----------
-- Croissant de morsure : arc vertical (hôte orienté pour que +Y = direction du coup, flipbook
-- demi-cercle OneShot ~0.2 s), copie sombre derrière pour le contraste, étincelles à la pointe.
local CRESCENT = 18919350112 -- flipbook 4x4 d'arc
local SLASH_LAYERS: { Layer } = {
	{ Texture = CRESCENT, Count = 1, Life = { 0.22 }, Color = BLACK, ZO = 0, Orient = Enum.ParticleOrientation.VelocityPerpendicular,
		Size = { { 0, 3.4 }, { 1, 3.8 } }, Transp = { { 0, 0.35 }, { 1, 1 } }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = CRESCENT, Count = 1, Life = { 0.2 }, LE = 0.6, Bri = 4, ZO = 1, Orient = Enum.ParticleOrientation.VelocityPerpendicular,
		Size = { { 0, 3 }, { 1, 3.4 } }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 16924383752, Count = 8, Life = { 0.2, 0.35 }, Color = WHITE, LE = 0.5, Bri = 5, ZO = 2, Speed = { 12, 20 }, Spread = 35, Drag = 18,
		Orient = Enum.ParticleOrientation.VelocityParallel, Rot = { 90 }, Size = { { 0, 0 }, { 0.2, 0.05 }, { 1, 0.5 } } },
}

-- Coup final / contre : onde au sol + double éclair + poussière (le coup qui repousse).
local FINISHER_LAYERS: { Layer } = {
	{ Texture = 8133065785, Count = 1, Life = { 0.35 }, Color = BLACK, ZO = 0, Size = { { 0, 0 }, { 0.2, 6 }, { 1, 7 } }, Transp = SNAP_TRANSP, Rot = { -180, 180 } },
	{ Texture = 130296383221950, Count = 2, Life = { 0.12 }, LE = 1, Bri = 4, ZO = 4, Size = { { 0, 6 }, { 1, 2 } }, Rot = { -45, 45 } },
	{ Texture = 13460763338, Count = 1, Life = { 0.4 }, LE = 0.6, Bri = 3, ZO = 2, Orient = Enum.ParticleOrientation.VelocityPerpendicular,
		Size = { { 0, 1 }, { 0.6, 5 }, { 1, 7 } }, Transp = { { 0, 0.2 }, { 1, 1 } } },
	{ Texture = 15635861050, Count = 5, Life = { 0.45, 0.7 }, Color = DUST, ZO = 0, Speed = { 6, 10 }, Spread = 80, Drag = 10,
		Size = { { 0, 1 }, { 1, 2.6 } }, Transp = { { 0, 0.3 }, { 1, 1 } }, Rot = { -180, 180 }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
}

-- Attaque chargée relâchée : onde de choc plate, débris, poussière, gros éclair (taille × charge).
local HEAVY_LAYERS: { Layer } = {
	{ Texture = 8133065785, Count = 1, Life = { 0.4 }, Color = BLACK, ZO = 0, Size = { { 0, 0 }, { 0.2, 7 }, { 1, 8 } }, Transp = SNAP_TRANSP, Rot = { -180, 180 } },
	{ Texture = 130296383221950, Count = 1, Life = { 0.14 }, LE = 1, Bri = 5, ZO = 5, Size = { { 0, 8 }, { 1, 3 } } },
	{ Texture = 15667561065, Count = 1, Life = { 0.45 }, LE = 0.5, Bri = 3, ZO = 2, Orient = Enum.ParticleOrientation.VelocityPerpendicular,
		Size = { { 0, 1 }, { 1, 10 } }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 13460763338, Count = 1, Life = { 0.6 }, LE = 0.4, ZO = 1, Orient = Enum.ParticleOrientation.VelocityPerpendicular,
		Size = { { 0, 2 }, { 1, 13 } }, Transp = { { 0, 0.3 }, { 1, 1 } } },
	{ Texture = 15072761142, Count = 8, Life = { 0.5, 0.8 }, Color = DUST, ZO = 0, Speed = { 8, 14 }, Spread = 85, Drag = 8,
		Size = { { 0, 1.2 }, { 1, 3.6 } }, Transp = { { 0, 0.2 }, { 1, 1 } }, Rot = { -180, 180 }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 9556807995, Count = 10, Life = { 0.5, 0.9 }, Color = Color3.fromRGB(96, 72, 48), ZO = 1, Speed = { 14, 22 }, Spread = 45, Accel = Vector3.new(0, -60, 0),
		Size = { { 0, 0.45 }, { 1, 0.3 } }, Rot = { -360, 360 }, RotSpeed = { -300, 300 } },
}

-- Esquive : traînée de vent + specks ; esquive parfaite : éclair blanc + croissants (moment "flash").
local DODGE_LAYERS: { Layer } = {
	{ Texture = 12506449597, Count = 3, Life = { 0.25 }, Color = WHITE, ZO = 1, Speed = { 0.01 }, Spread = 30,
		Orient = Enum.ParticleOrientation.VelocityPerpendicular, Rot = { -360, 360 }, RotSpeed = { 300 }, Size = { { 0, 0.6 }, { 1, 2.4 } }, Transp = { { 0, 0.3 }, { 1, 1 } } },
	{ Texture = 16718212610, Count = 10, Life = { 0.3, 0.5 }, Color = WHITE, LE = 0.4, ZO = 1, Speed = { 3, 6 }, Spread = 180, Drag = 6, Size = { { 0, 0.15 }, { 1, 0 } } },
}
local PERFECT_DODGE_LAYERS: { Layer } = {
	{ Texture = 8133065785, Count = 1, Life = { 0.3 }, Color = BLACK, ZO = 0, Size = { { 0, 0 }, { 0.2, 5 }, { 1, 5.5 } }, Transp = SNAP_TRANSP },
	{ Texture = 15753396972, Count = 1, Life = { 0.15 }, LE = 1, Bri = 6, ZO = 4, Size = { { 0, 6 }, { 1, 2 } }, Rot = { -20, 20 } },
	{ Texture = 12506449597, Count = 4, Life = { 0.3 }, Color = WHITE, ZO = 2, Speed = { 0.01 }, Spread = 180,
		Orient = Enum.ParticleOrientation.VelocityPerpendicular, Rot = { -360, 360 }, RotSpeed = { 400 }, Size = { { 0, 1 }, { 1, 4 } } },
}

-- Transformation homme-insecte : disque sombre, double éclair, onde au sol, gerbe d'étincelles
-- qui montent (teinte de l'espèce), poussière d'énergie tout autour, croissants de vent.
local TRANSFORM_LAYERS: { Layer } = {
	{ Texture = 8133065785, Count = 1, Life = { 0.4 }, Color = BLACK, ZO = 0, Size = { { 0, 0 }, { 0.2, 5 }, { 1, 6 } }, Transp = SNAP_TRANSP, Rot = { -180, 180 } },
	{ Texture = 130296383221950, Count = 2, Life = { 0.15 }, LE = 1, Bri = 5, ZO = 4, Size = { { 0, 7 }, { 1, 2 } }, Rot = { -45, 45 } },
	{ Texture = 15667561065, Count = 1, Life = { 0.5 }, LE = 0.5, Bri = 3, ZO = 2, Orient = Enum.ParticleOrientation.VelocityPerpendicular,
		Size = { { 0, 1 }, { 1, 9 } }, Grid = Enum.ParticleFlipbookLayout.Grid4x4 },
	{ Texture = 16924383752, Count = 18, Life = { 0.4, 0.7 }, LE = 0.6, Bri = 5, ZO = 3, Speed = { 14, 24 }, Spread = 35, Drag = 6,
		Orient = Enum.ParticleOrientation.VelocityParallel, Rot = { 90 }, Size = { { 0, 0 }, { 0.2, 0.08 }, { 1, 0.8 } } },
	{ Texture = 16718212610, Count = 24, Life = { 0.6, 1 }, LE = 0.4, ZO = 1, Speed = { 4, 9 }, Spread = 180, Drag = 4, Accel = Vector3.new(0, 6, 0),
		Size = { { 0, 0.2 }, { 1, 0 } } },
	{ Texture = 12506449597, Count = 4, Life = { 0.35 }, Color = WHITE, ZO = 2, Speed = { 0.01 }, Spread = 180, Delay = 0.05,
		Orient = Enum.ParticleOrientation.VelocityPerpendicular, Rot = { -360, 360 }, RotSpeed = { 300 }, Size = { { 0, 1 }, { 1, 4.5 } }, Transp = { { 0, 0.2 }, { 1, 1 } } },
}

-- Base orientée : l'axe +Y (direction des émetteurs) pointe vers `direction`.
local function aimed(position: Vector3, direction: Vector3): CFrame
	if direction.Magnitude < 0.01 then
		return CFrame.new(position)
	end
	local unit = direction.Unit
	if math.abs(unit.Y) > 0.99 then -- vertical : lookAt dégénère, +Y suffit (ou retourné)
		return if unit.Y > 0 then CFrame.new(position) else CFrame.new(position) * CFrame.Angles(math.pi, 0, 0)
	end
	return CFrame.lookAt(position, position + direction.Unit) * CFrame.Angles(-math.pi / 2, 0, 0)
end

-- Sphère qui gonfle et s'efface. `hold` > 0 = micro-pause d'impact avant l'expansion.
local function flash(position: Vector3, color: Color3, size: number, hold: number)
	local part = makePart(Enum.PartType.Ball, color, Vector3.one * (size * 0.35), CFrame.new(position), 0.1)
	tween(part, 0.25, { Size = Vector3.one * size, Transparency = 1 }, Enum.EasingStyle.Quad, hold)
	Debris:AddItem(part, hold + 0.3)
end

local function showNumber(root: BasePart, text: string, color: Color3, big: boolean)
	if activeNumbers >= MAX_DAMAGE_NUMBERS then
		return
	end
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return
	end
	activeNumbers += 1

	local billboard = Instance.new("BillboardGui")
	billboard.Name = "DamageNumber"
	billboard.Size = if big then UDim2.fromOffset(96, 40) else UDim2.fromOffset(64, 26)
	billboard.AlwaysOnTop = true
	billboard.LightInfluence = 0
	billboard.MaxDistance = MAX_FX_DISTANCE
	billboard.ResetOnSpawn = false
	billboard.Adornee = root
	local offset = Vector3.new((math.random() - 0.5) * 2, 2.5, (math.random() - 0.5) * 2)
	billboard.StudsOffsetWorldSpace = offset

	local label = Instance.new("TextLabel")
	label.AnchorPoint = Vector2.new(0.5, 0.5)
	label.Position = UDim2.fromScale(0.5, 0.5)
	label.Size = UDim2.fromScale(1.5, 1.5) -- "pop" : part gros puis se pose
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.TextColor3 = color
	label.TextStrokeTransparency = 0.2
	label.Text = text
	label.Parent = billboard
	billboard.Parent = playerGui

	tween(label, 0.12, { Size = UDim2.fromScale(1, 1) }, Enum.EasingStyle.Back)
	tween(billboard, 0.75, { StudsOffsetWorldSpace = offset + Vector3.new(0, 2.5, 0) })
	tween(label, 0.45, { TextTransparency = 1, TextStrokeTransparency = 1 }, Enum.EasingStyle.Quad, 0.3)
	task.delay(0.8, function()
		billboard:Destroy()
		activeNumbers -= 1
	end)
end

local function flashHighlight(model: Model)
	local highlight = highlightPool[nextHighlight]
	if not highlight then
		return
	end
	nextHighlight = nextHighlight % #highlightPool + 1
	highlight.Adornee = model
	highlight.FillTransparency = 0.2
	highlight.OutlineTransparency = 0.3
	highlight.Enabled = true
	local fade = tween(highlight, 0.2, { FillTransparency = 1, OutlineTransparency = 1 })
	fade.Completed:Connect(function(state)
		-- Une surbrillance réutilisée entre-temps est annulée : elle reste allumée pour le nouveau coup.
		if state == Enum.PlaybackState.Completed then
			highlight.Enabled = false
			highlight.Adornee = nil
		end
	end)
end

-- Coup de caméra (FOV) : revient toujours au FOV de base, même sous une rafale de coups.
local function cameraPunch()
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	if punchTween then
		punchTween:Cancel()
	else
		baseFov = camera.FieldOfView
	end
	camera.FieldOfView = baseFov - FOV_PUNCH
	local created = TweenService:Create(camera, TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { FieldOfView = baseFov })
	punchTween = created
	created.Completed:Connect(function()
		if punchTween == created then
			punchTween = nil
		end
	end)
	created:Play()
end

-- ============================================================
-- Handlers par type d'effet
-- ============================================================

local function queueQuiet(model: Model, amount: number)
	local pending = quietPending[model]
	quietPending[model] = (pending or 0) + amount
	if pending ~= nil then
		return -- un affichage est déjà programmé pour cette cible
	end
	task.delay(QUIET_MERGE_SECONDS, function()
		local total = quietPending[model] or 0
		quietPending[model] = nil
		local root = modelRoot(model)
		if root and model.Parent then
			showNumber(root, tostring(math.max(1, math.floor(total + 0.5))), Color3.fromRGB(170, 230, 120), false)
		end
	end)
end

local function onHit(victim: unknown, amount: unknown, attackerUserId: unknown, quiet: unknown)
	local model = asModel(victim)
	if not model or typeof(amount) ~= "number" then
		return
	end
	local root = modelRoot(model)
	if not root then
		return
	end
	local isMine = attackerUserId == player.UserId
	local isMe = model == player.Character
	if not isMine and not isMe and not nearCamera(root.Position) then
		return
	end
	if quiet == true then
		queueQuiet(model, amount :: number)
		return
	end

	local color = if isMe then Color3.fromRGB(255, 80, 70) elseif isMine then Color3.fromRGB(255, 230, 90) else WHITE
	showNumber(root, tostring(math.max(1, math.floor((amount :: number) + 0.5))), color, isMine or isMe)
	local radius = (model:GetAttribute("HitRadius") :: number?) or 1.5
	-- Étincelles projetées loin de l'attaquant (vers le haut si on ne le connaît pas).
	local attacker = if typeof(attackerUserId) == "number" then Players:GetPlayerByUserId(attackerUserId :: number) else nil
	local attackerRoot = attacker and attacker.Character and modelRoot(attacker.Character)
	local away = if attackerRoot then root.Position - attackerRoot.Position else Vector3.yAxis
	-- Teintes saturées (règle VFX) : or = notre coup, rouge = on est touché, ambre pâle sinon.
	local tint = if isMe then Color3.fromRGB(255, 34, 34) elseif isMine then Color3.fromRGB(255, 176, 32) else Color3.fromRGB(255, 214, 150)
	burst(aimed(root.Position, away), math.clamp(radius * 0.8, 0.6, 5), tint, HIT_LAYERS, if isMine then HIT_STOP_SECONDS else 0)
	SfxController.Play(if isMe then "Hurt" elseif isMine then "BiteHeavy" else "Bite", root.Position)
	flashHighlight(model)
	if isMine then
		cameraPunch()
		StatusEffectController.Shake(0.25, 0.12)
	elseif isMe then
		StatusEffectController.Shake(0.6, 0.25)
	end
end

local function onProjectile(from: unknown, to: unknown, color: unknown, travel: unknown)
	if typeof(from) ~= "Vector3" or typeof(to) ~= "Vector3" or typeof(color) ~= "Color3" or typeof(travel) ~= "number" then
		return
	end
	local startPosition = from :: Vector3
	local endPosition = to :: Vector3
	local tint = color :: Color3
	if not nearCamera(startPosition) and not nearCamera(endPosition) then
		return
	end
	local seconds = math.clamp(travel :: number, 0.05, 2)
	local ball = makePart(Enum.PartType.Ball, tint, Vector3.one * 0.9, CFrame.new(startPosition), 0)

	local top = Instance.new("Attachment")
	top.Position = Vector3.new(0, 0.3, 0)
	top.Parent = ball
	local bottom = Instance.new("Attachment")
	bottom.Position = Vector3.new(0, -0.3, 0)
	bottom.Parent = ball
	local trail = Instance.new("Trail")
	trail.Attachment0 = top
	trail.Attachment1 = bottom
	trail.Color = ColorSequence.new(tint)
	trail.Transparency = NumberSequence.new(0.2, 1)
	trail.Lifetime = 0.18
	trail.LightEmission = 1
	trail.FaceCamera = true
	trail.Parent = ball

	-- Gouttelettes laissées en vol (espace monde : elles restent derrière le projectile).
	local drip = Instance.new("ParticleEmitter")
	drip.Texture = "rbxassetid://867619398"
	drip.Color = ColorSequence.new(tint)
	drip.LightInfluence = 0
	drip.LightEmission = 0.4
	drip.Rate = 40
	drip.Lifetime = NumberRange.new(0.2, 0.3)
	drip.Speed = NumberRange.new(0.001)
	drip.Size = NumberSequence.new(0.7, 0)
	drip.Parent = top

	tween(ball, seconds, { CFrame = CFrame.new(endPosition) }, Enum.EasingStyle.Linear)
	SfxController.Play("Spit", startPosition)
	task.delay(seconds, function()
		ball:Destroy()
		burst(CFrame.new(endPosition), 1, tint, SPLASH_LAYERS)
		SfxController.Play("Splash", endPosition)
	end)
end

local function onFlash(position: unknown, color: unknown, size: unknown)
	if typeof(position) ~= "Vector3" or typeof(color) ~= "Color3" or typeof(size) ~= "number" then
		return
	end
	if nearCamera(position :: Vector3) then
		burst(CFrame.new(position :: Vector3), math.clamp(size :: number, 1, 30), color :: Color3, FLASH_LAYERS)
		SfxController.Play("Power", position :: Vector3)
	end
end

local function onCone(origin: unknown, vector: unknown, color: unknown)
	if typeof(origin) ~= "Vector3" or typeof(vector) ~= "Vector3" or typeof(color) ~= "Color3" then
		return
	end
	local start = origin :: Vector3
	local reach = vector :: Vector3
	local tint = color :: Color3
	local range = math.min(reach.Magnitude, 60)
	if range < 0.1 or not nearCamera(start) then
		return
	end
	local look = reach.Unit
	flash(start + look * 1.5, tint, 3, 0)
	for i = 1, CONE_DROPLETS do
		-- Gouttes réparties sur ±35° (même ouverture visuelle que le cône serveur).
		local angle = math.rad(-35 + 70 * (i - 1) / (CONE_DROPLETS - 1) + (math.random() - 0.5) * 8)
		local direction = CFrame.fromAxisAngle(Vector3.yAxis, angle):VectorToWorldSpace(look)
		local droplet = makePart(Enum.PartType.Ball, tint, Vector3.one * 0.6, CFrame.new(start + direction * 1.5), 0.1)
		tween(droplet, 0.32, {
			CFrame = CFrame.new(start + direction * range),
			Size = Vector3.one * (1.2 + range * 0.12),
			Transparency = 1,
		})
		Debris:AddItem(droplet, 0.4)
	end
end

local function onTelegraph(caster: unknown, primitive: unknown, vector: unknown, windupSeconds: unknown)
	if typeof(vector) ~= "Vector3" then
		return
	end
	local casterModel = asModel(caster)
	local target = vector :: Vector3
	-- Délai envoyé par le serveur (absent sur un ancien serveur : valeurs par défaut).
	local windup = if typeof(windupSeconds) == "number" then math.clamp(windupSeconds :: number, 0.05, 1.5) else nil
	if primitive == "Lunge" then
		-- Traînée rouge au sol qui se déploie devant le chargeur (la charge frappe `windup` s après).
		local root = casterModel and modelRoot(casterModel)
		local flat = Vector3.new(target.X, 0, target.Z)
		if not root or flat.Magnitude < 0.5 or not nearCamera(root.Position) then
			return
		end
		local range = math.min(flat.Magnitude, 60)
		local direction = flat.Unit
		local ground = groundAt(root.Position, casterModel)
		local width = math.clamp(casterModel and casterModel:GetScale() * 1.6 or 1.6, 1, 8)
		local basis = CFrame.lookAt(ground, ground + direction) + Vector3.new(0, 0.1, 0)
		local streak = makePart(Enum.PartType.Block, TELEGRAPH_COLOR, Vector3.new(width, 0.12, 0.5), basis * CFrame.new(0, 0, -0.25), 0.25)
		local lungeWindup = windup or 0.25
		SfxController.Play("Whoosh", root.Position)
		tween(streak, lungeWindup * 0.6, { Size = Vector3.new(width, 0.12, range), CFrame = basis * CFrame.new(0, 0, -range / 2) })
		tween(streak, 0.35, { Transparency = 1 }, Enum.EasingStyle.Quad, lungeWindup * 0.8)
		Debris:AddItem(streak, lungeWindup + 0.4)
	elseif primitive == "Leap" then
		-- Disque d'atterrissage qui se resserre pendant le bond (`windup` s) : la proie voit où il tombe.
		if not nearCamera(target) then
			return
		end
		local ground = groundAt(target, casterModel)
		local flatDisc = CFrame.new(ground + Vector3.new(0, 0.12, 0)) * CFrame.Angles(0, 0, math.rad(90))
		local disc = makePart(Enum.PartType.Cylinder, TELEGRAPH_COLOR, Vector3.new(0.1, 12, 12), flatDisc, 0.55)
		local airtime = windup or 0.6
		tween(disc, airtime, { Size = Vector3.new(0.1, 3, 3), Transparency = 0.2 }, Enum.EasingStyle.Quad)
		tween(disc, 0.2, { Transparency = 1 }, Enum.EasingStyle.Quad, airtime)
		Debris:AddItem(disc, airtime + 0.3)
		local landingScale = math.clamp(if casterModel then casterModel:GetScale() else 1, 0.6, 4)
		local casterRoot = casterModel and modelRoot(casterModel)
		SfxController.Play("Whoosh", if casterRoot then casterRoot.Position else ground)
		task.delay(airtime, function()
			burst(CFrame.new(ground + Vector3.new(0, 0.3, 0)), landingScale, TELEGRAPH_COLOR, LANDING_LAYERS)
			SfxController.Play("Slam", ground)
		end)
	end
end

local function onWeb(web: unknown)
	if typeof(web) ~= "Instance" or not (web :: Instance):IsA("BasePart") then
		return -- part pas encore répliquée (streaming) : la toile apparaît simplement sans animation
	end
	local part = web :: BasePart
	if not nearCamera(part.Position) then
		return
	end
	-- Changement local seulement (le serveur garde la vraie taille pour la détection).
	local fullSize = part.Size
	part.Size = Vector3.new(fullSize.X * 0.15, fullSize.Y, fullSize.Z * 0.15)
	tween(part, 0.35, { Size = fullSize }, Enum.EasingStyle.Back)
	flash(part.Position, WHITE, 4, 0)
end

-- ============================================================
-- Toiles d'araignée : tissage local (rayons + spirale) sur le volume serveur invisible
-- ============================================================

local SILK = Color3.fromRGB(242, 242, 248)
local WEB_APPEAR_SECONDS = 0.6

-- Fil de soie fin entre deux points (repère de la toile).
local function thread(parent: Instance, a: Vector3, b: Vector3, width: number): Part
	local delta = b - a
	local part = Instance.new("Part")
	part.Name = "Silk"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = Enum.Material.SmoothPlastic
	part.Color = SILK
	part.Size = Vector3.new(width, width, math.max(delta.Magnitude, 0.01))
	part.CFrame = CFrame.lookAt(a:Lerp(b, 0.5), b)
	part.Transparency = 0.15
	part.Parent = parent
	return part
end

-- Toile orbiculaire : rayons irréguliers, spirale de capture (anneaux reliant les rayons), légère
-- poche vers l'intérieur au centre. Déterministe (même toile pour tous) : graine = position.
local function weaveWeb(web: BasePart)
	if not fxFolder or not web:IsDescendantOf(workspace) then
		return
	end
	local trap = web:GetAttribute("WebKind") ~= "Patch"
	local radius = math.min(web.Size.X, web.Size.Z) * 0.5
	local spokes = if trap then 11 else 7
	local rings = if trap then 6 else 2
	local width = math.clamp(radius * 0.012, 0.025, 0.08)
	local seed = math.floor(web.Position.X * 7 + web.Position.Z * 13 + web.Position.Y * 3)
	local rng = Random.new(seed)
	local frame = web.CFrame
	local model = Instance.new("Model")
	model.Name = "SpiderWebVisual"

	-- Angles et longueurs des rayons légèrement irréguliers (toile tissée, pas un dessin parfait).
	local angles: { number } = {}
	local reach: { number } = {}
	for i = 1, spokes do
		angles[i] = (i - 1) / spokes * math.pi * 2 + rng:NextNumber(-0.18, 0.18)
		reach[i] = radius * rng:NextNumber(0.82, 1)
	end
	-- Point sur le rayon i à la fraction f, en monde (petite poche : le centre est un peu plus bas).
	local function at(i: number, f: number): Vector3
		local angle = angles[i]
		local sag = (1 - f) * radius * 0.06
		return frame * Vector3.new(math.cos(angle) * reach[i] * f, 0.05 - sag, math.sin(angle) * reach[i] * f)
	end

	local parts: { { Part: Part, Delay: number } } = {}
	for i = 1, spokes do
		local spoke = thread(model, at(i, 0), at(i, 1), width)
		table.insert(parts, { Part = spoke, Delay = (i - 1) / spokes * 0.18 })
	end
	for r = 1, rings do
		local f = 0.18 + (r - 1) / math.max(rings - 1, 1) * 0.8
		for i = 1, spokes do
			local j = i % spokes + 1
			local wobble = rng:NextNumber(-0.03, 0.03)
			local ring = thread(model, at(i, f + wobble), at(j, f - wobble), width * 0.8)
			table.insert(parts, { Part = ring, Delay = 0.18 + (r - 1) / rings * 0.35 + (i - 1) / spokes * 0.06 })
		end
	end
	-- Moyeu dense au centre.
	local hub = thread(model, at(1, 0.06), at(math.floor(spokes / 2) + 1, 0.06), width * 2.2)
	table.insert(parts, { Part = hub, Delay = 0 })
	model.Parent = fxFolder

	-- Toile qui vient d'être posée : elle se tisse sous les yeux (rayons puis spirale).
	local born = web:GetAttribute("BornAt")
	local fresh = type(born) == "number" and workspace:GetServerTimeNow() - born < WEB_APPEAR_SECONDS
	if fresh and nearCamera(web.Position) then
		for _, entry in ipairs(parts) do
			entry.Part.Transparency = 1
			tween(entry.Part, 0.18, { Transparency = 0.15 }, Enum.EasingStyle.Quad, entry.Delay)
		end
		flash(web.Position, WHITE, radius * 0.6, 0)
	end

	-- La toile serveur disparaît (durée, remplacement) : le tissage local aussi.
	local connection: RBXScriptConnection? = nil
	connection = web.AncestryChanged:Connect(function(_, parent)
		if parent == nil then
			if connection then
				connection:Disconnect()
			end
			for _, entry in ipairs(parts) do
				tween(entry.Part, 0.3, { Transparency = 1 })
			end
			Debris:AddItem(model, 0.35)
		end
	end)
end

-- Fil de soie lancé : petite boule de soie + fil tendu derrière elle depuis le lanceur.
local function onSilk(from: unknown, to: unknown, travel: unknown, caster: unknown)
	if typeof(from) ~= "Vector3" or typeof(to) ~= "Vector3" or typeof(travel) ~= "number" then
		return
	end
	local startPosition = from :: Vector3
	local endPosition = to :: Vector3
	if not nearCamera(startPosition) and not nearCamera(endPosition) then
		return
	end
	local seconds = math.clamp(travel :: number, 0.03, 2)
	local blob = makePart(Enum.PartType.Ball, SILK, Vector3.one * 0.35, CFrame.new(startPosition), 0)
	blob.Material = Enum.Material.SmoothPlastic
	local tip = Instance.new("Attachment")
	tip.Parent = blob

	-- Le fil part de l'abdomen du lanceur s'il est visible, sinon du point de départ.
	local origin: Attachment
	local casterModel = asModel(caster)
	local casterRoot = if casterModel then modelRoot(casterModel) else nil
	local holder: BasePart? = nil
	if casterRoot then
		origin = Instance.new("Attachment")
		origin.Parent = casterRoot
	else
		local fixed = makePart(Enum.PartType.Ball, SILK, Vector3.one * 0.05, CFrame.new(startPosition), 1)
		holder = fixed
		origin = Instance.new("Attachment")
		origin.Parent = fixed
	end
	local strandBeam = Instance.new("Beam")
	strandBeam.Attachment0 = origin
	strandBeam.Attachment1 = tip
	strandBeam.Width0 = 0.06
	strandBeam.Width1 = 0.04
	strandBeam.Color = ColorSequence.new(SILK)
	strandBeam.Transparency = NumberSequence.new(0.1)
	strandBeam.FaceCamera = true
	strandBeam.Segments = 1
	strandBeam.Parent = blob

	tween(blob, seconds, { CFrame = CFrame.new(endPosition) }, Enum.EasingStyle.Linear)
	task.delay(seconds, function()
		flash(endPosition, SILK, 1.6, 0)
		-- Le fil reste tendu un instant après l'impact puis s'efface.
		tween(blob, 0.25, { Transparency = 1 })
		task.delay(0.15, function()
			strandBeam.Transparency = NumberSequence.new(0.6)
		end)
		task.delay(0.3, function()
			blob:Destroy()
			origin:Destroy()
			if holder then
				holder:Destroy()
			end
		end)
	end)
end

local function endAura(model: Model, status: string)
	local list = auras[model]
	local aura = list and list[status]
	if not list or not aura then
		return
	end
	list[status] = nil
	if next(list) == nil then
		auras[model] = nil
	end
	aura.Connection:Disconnect()
	local instance = aura.Instance
	if instance:IsA("ParticleEmitter") then
		instance.Enabled = false -- les particules déjà émises finissent leur vie
		Debris:AddItem(instance, 1.5)
	else
		instance:Destroy()
	end
end

local function buildAura(root: BasePart, status: string, scale: number): Instance
	if status == "Stun" then
		local billboard = Instance.new("BillboardGui")
		billboard.Name = "StunAura"
		billboard.Size = UDim2.fromOffset(72, 26)
		billboard.StudsOffsetWorldSpace = Vector3.new(0, 2.2 * scale, 0)
		billboard.AlwaysOnTop = false
		billboard.LightInfluence = 0
		billboard.MaxDistance = MAX_FX_DISTANCE
		local label = Instance.new("TextLabel")
		label.Size = UDim2.fromScale(1, 1)
		label.BackgroundTransparency = 1
		label.Font = Enum.Font.GothamBlack
		label.TextScaled = true
		label.TextColor3 = Color3.fromRGB(255, 225, 60)
		label.TextStrokeTransparency = 0.3
		label.Text = "★ ★ ★"
		label.Parent = billboard
		-- Rotation en boucle par tween (pas de boucle par frame).
		TweenService:Create(label, TweenInfo.new(1.2, Enum.EasingStyle.Linear, Enum.EasingDirection.In, -1), { Rotation = 360 }):Play()
		billboard.Parent = root -- détruit avec le modèle
		return billboard
	end

	local color = STATUS_COLORS[status] or WHITE
	local emitter = Instance.new("ParticleEmitter")
	emitter.Name = "StatusAura_" .. status
	emitter.LightInfluence = 0
	-- Gouttes (sang, glu), bulles (poison) ou lueurs douces (le reste).
	emitter.Texture = "rbxassetid://" .. (if status == "Bleed" or status == "Glue" then "12942158384"
		elseif status == "Poison" or status == "Toxic" then "16879797476"
		else "96463120013995")
	emitter.Color = ColorSequence.new(color)
	emitter.LightEmission = 0.4
	emitter.Lifetime = NumberRange.new(0.7, 1.1)
	emitter.Rate = 9
	emitter.Speed = NumberRange.new(1.5, 3)
	emitter.SpreadAngle = Vector2.new(35, 35)
	emitter.Size = NumberSequence.new(0.35 * scale, 0.1 * scale)
	emitter.Transparency = NumberSequence.new(0.15, 1)
	if status == "Bleed" or status == "Glue" then
		-- Gouttes de sang / filaments de glu qui pendent et tombent.
		emitter.Acceleration = Vector3.new(0, -14, 0)
		emitter.Speed = NumberRange.new(0.5, 1.5)
		emitter.Rate = if status == "Glue" then 7 else 12
	elseif status == "Poison" or status == "Toxic" then
		-- Bulles qui montent.
		emitter.Acceleration = Vector3.new(0, 3, 0)
		emitter.Size = NumberSequence.new(0.2 * scale, 0.5 * scale)
	else
		emitter.RotSpeed = NumberRange.new(-180, 180)
	end
	emitter.Parent = root -- détruit avec le modèle
	return emitter
end

local function onStatus(victim: unknown, status: unknown, duration: unknown)
	local model = asModel(victim)
	if not model or typeof(status) ~= "string" or typeof(duration) ~= "number" then
		return
	end
	local name = status :: string
	local seconds = math.clamp(duration :: number, 0, 60)
	local root = modelRoot(model)
	if not root or seconds <= 0 or (model ~= player.Character and not nearCamera(root.Position)) then
		return
	end
	local expiresAt = os.clock() + seconds
	local list = auras[model]
	if not list then
		list = {}
		auras[model] = list
	end
	local existing = list[name]
	if existing then
		-- Statut rafraîchi/fusionné par le serveur : on prolonge l'aura, pas de doublon.
		existing.ExpiresAt = math.max(existing.ExpiresAt, expiresAt)
	else
		local scale = math.clamp(model:GetScale(), 0.3, 6)
		list[name] = {
			Instance = buildAura(root, name, scale),
			ExpiresAt = expiresAt,
			-- Vérité serveur : l'attribut disparaît à l'expiration ou au nettoyage (mort...).
			Connection = model:GetAttributeChangedSignal("Status_" .. name):Connect(function()
				if model:GetAttribute("Status_" .. name) == nil then
					endAura(model, name)
				end
			end),
		}
	end
	-- Borne haute si l'attribut n'arrive jamais (modèle détruit, streaming).
	task.delay(seconds + 0.3, function()
		local current = auras[model] and auras[model][name]
		if current and os.clock() >= current.ExpiresAt then
			endAura(model, name)
		end
	end)
end

-- Morsure prédite localement : petit claquement blanc devant les mandibules, dès l'appui.
local function onLocalBite()
	local character = player.Character
	local root = character and modelRoot(character)
	if not character or not root then
		return
	end
	local scale = math.clamp(character:GetScale(), 0.5, 4)
	burst(CFrame.new(root.Position + root.CFrame.LookVector * (2.2 * scale)), scale, WHITE, SNAP_LAYERS)
	SfxController.Play("Snap")
end

-- Morsure enchaînée : croissant qui tourne à chaque coup du combo ; le coup final (3e, ou 4e en
-- homme-insecte) ou un contre explose.
local COMBO_TINTS = { Color3.fromRGB(255, 214, 150), Color3.fromRGB(255, 176, 32), Color3.fromRGB(255, 70, 40) }
local COMBO_TILTS = { math.rad(35), math.rad(-35), math.rad(90), math.rad(-60) }
local function onCombo(attacker: unknown, step: unknown, at: unknown, counter: unknown)
	local model = asModel(attacker)
	local root = model and modelRoot(model)
	if not model or not root or typeof(step) ~= "number" or typeof(at) ~= "Vector3" or not nearCamera(at :: Vector3) then
		return
	end
	-- Longueur du combo : 4 coups pour un homme-insecte (CombatService.HYBRID_COMBO_MULTIPLIERS).
	local owner = Players:GetPlayerFromCharacter(model)
	local finalStep = if owner and owner:GetAttribute("Transformed") == true then 4 else 3
	local index = math.clamp(math.floor(step :: number), 1, finalStep)
	local finisher = index == finalStep
	local tint = if finisher then COMBO_TINTS[3] else COMBO_TINTS[math.min(index, 2)]
	local target = at :: Vector3
	local forward = target - root.Position
	local scale = math.clamp(model:GetScale(), 0.6, 4)
	-- Plan de l'arc : incliné d'un coup à l'autre (droite, gauche, vertical...) comme un vrai combo.
	local base = aimed(target, forward)
	burst(base * CFrame.Angles(0, COMBO_TILTS[index], 0), scale, tint, SLASH_LAYERS)
	if finisher or counter == true then
		burst(CFrame.new(target), scale, if counter == true then WHITE else COMBO_TINTS[3], FINISHER_LAYERS)
		SfxController.Play("Slam", target)
	end
end

-- Transformation homme-insecte (entering = true) ou retour à la forme insecte (false).
-- Payload serveur (TransformService) : (personnage, couleur de l'espèce, entering).
local function onTransform(target: unknown, color: unknown, entering: unknown)
	local model = asModel(target)
	local root = model and modelRoot(model)
	if not model or not root or not nearCamera(root.Position) then
		return
	end
	local tint = if typeof(color) == "Color3" then color :: Color3 else WHITE
	local scale = math.clamp(model:GetScale(), 0.6, 4)
	local position = root.Position
	if entering == true then
		burst(CFrame.new(position), scale, tint, TRANSFORM_LAYERS)
		burst(CFrame.new(groundAt(position, model) + Vector3.new(0, 0.3, 0)), scale, tint, FINISHER_LAYERS)
		flash(position, tint, 6 * scale, 0.05)
		SfxController.Play("Transform", position)
	else
		burst(CFrame.new(position), scale, tint, FLASH_LAYERS)
		flash(position, tint, 3.5 * scale, 0)
		SfxController.Play("Evolve", position)
	end
	flashHighlight(model)
	if model == player.Character then
		cameraPunch() -- la secousse vient du serveur (CameraShake), ici le coup de FOV
	end
end

local function onHeavy(at: unknown, charge: unknown, _look: unknown, _caster: unknown)
	if typeof(at) ~= "Vector3" or typeof(charge) ~= "number" or not nearCamera(at :: Vector3) then
		return
	end
	local ground = groundAt(at :: Vector3, nil)
	local scale = 0.8 + 0.7 * math.clamp(charge :: number, 0, 1)
	burst(CFrame.new(ground + Vector3.new(0, 0.3, 0)), scale, Color3.fromRGB(255, 150, 40), HEAVY_LAYERS)
	SfxController.Play("Slam", ground)
	SfxController.Play("Power", ground)
end

local function onDodge(target: unknown, perfect: unknown)
	local model = asModel(target)
	local root = model and modelRoot(model)
	if not model or not root or not nearCamera(root.Position) then
		return
	end
	local scale = math.clamp(model:GetScale(), 0.6, 4)
	if perfect == true then
		burst(CFrame.new(root.Position), scale, WHITE, PERFECT_DODGE_LAYERS)
		SfxController.Play("Evolve", root.Position)
		if model == player.Character then
			showNumber(root, "ESQUIVE !", Color3.fromRGB(160, 230, 255), true)
		end
	else
		burst(CFrame.new(root.Position), scale, WHITE, DODGE_LAYERS)
		SfxController.Play("Whoosh", root.Position)
	end
end

-- Aura de charge (attribut "Charging" posé par le serveur) : étincelles qui montent + lueur.
local chargeAuras: { [Model]: ParticleEmitter } = {}
local function watchCharging(model: Model)
	local function refresh()
		local charging = model:GetAttribute("Charging") == true
		local existing = chargeAuras[model]
		if charging and not existing then
			local root = modelRoot(model)
			if not root then
				return
			end
			local emitter = Instance.new("ParticleEmitter")
			emitter.Texture = "rbxassetid://16924383752"
			emitter.Color = ColorSequence.new(Color3.fromRGB(255, 170, 50))
			emitter.LightInfluence = 0
			emitter.LightEmission = 0.6
			emitter.Brightness = 3
			emitter.Rate = 40
			emitter.Lifetime = NumberRange.new(0.25, 0.4)
			emitter.Speed = NumberRange.new(6, 10)
			emitter.SpreadAngle = Vector2.new(25, 25)
			emitter.Orientation = Enum.ParticleOrientation.VelocityParallel
			emitter.Rotation = NumberRange.new(90)
			local scale = math.clamp(model:GetScale(), 0.6, 4)
			emitter.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0), NumberSequenceKeypoint.new(0.2, 0.08 * scale), NumberSequenceKeypoint.new(1, 0.6 * scale) })
			emitter.Parent = root
			chargeAuras[model] = emitter
			SfxController.Play("Power", root.Position)
		elseif not charging and existing then
			chargeAuras[model] = nil
			existing.Enabled = false
			Debris:AddItem(existing, 0.5)
		end
	end
	model:GetAttributeChangedSignal("Charging"):Connect(refresh)
	model.Destroying:Connect(function()
		chargeAuras[model] = nil
	end)
end

local function dispatch(kind: unknown, a: unknown, b: unknown, c: unknown, d: unknown)
	if kind == "Hit" then
		onHit(a, b, c, d)
	elseif kind == "Proj" then
		onProjectile(a, b, c, d)
	elseif kind == "Flash" then
		onFlash(a, b, c)
	elseif kind == "Cone" then
		onCone(a, b, c)
	elseif kind == "Tele" then
		onTelegraph(a, b, c, d)
	elseif kind == "Web" then
		onWeb(a)
	elseif kind == "Silk" then
		onSilk(a, b, c, d)
	elseif kind == "Combo" then
		onCombo(a, b, c, d)
	elseif kind == "Heavy" then
		onHeavy(a, b, c, d)
	elseif kind == "Dodge" then
		onDodge(a, b)
	elseif kind == "Status" then
		onStatus(a, b, c)
	elseif kind == "Transform" then
		onTransform(a, b, c)
	end
end

function CombatFxController.Start()
	if started then
		return
	end
	started = true

	local folder = Instance.new("Folder")
	folder.Name = "CombatFxLocal"
	folder.Parent = workspace
	fxFolder = folder

	for _ = 1, HIGHLIGHT_POOL_SIZE do
		local highlight = Instance.new("Highlight")
		highlight.Name = "HitFlash"
		highlight.FillColor = WHITE
		highlight.OutlineColor = WHITE
		highlight.FillTransparency = 1
		highlight.OutlineTransparency = 1
		highlight.DepthMode = Enum.HighlightDepthMode.Occluded
		highlight.Enabled = false
		highlight.Parent = folder
		table.insert(highlightPool, highlight)
	end

	Remotes.Get("CombatFx").OnClientEvent:Connect(function(kind: unknown, a: unknown, b: unknown, c: unknown, d: unknown)
		-- Un effet raté ne doit jamais casser les suivants.
		local ok, err = pcall(dispatch, kind, a, b, c, d)
		if not ok then
			warn("[CombatFxController] " .. tostring(err))
		end
	end)
	AbilityController.LocalBite.Event:Connect(onLocalBite)

	-- Aura de charge : sur tous les personnages joueurs (présents et à venir).
	local function watchPlayer(other: Player)
		other.CharacterAdded:Connect(watchCharging)
		if other.Character then
			watchCharging(other.Character)
		end
	end
	Players.PlayerAdded:Connect(watchPlayer)
	for _, other in ipairs(Players:GetPlayers()) do
		watchPlayer(other)
	end

	-- Toiles d'araignée (posées avant ou après notre arrivée) : tissées localement.
	CollectionService:GetInstanceAddedSignal("SpiderWeb"):Connect(function(instance)
		if instance:IsA("BasePart") then
			weaveWeb(instance)
		end
	end)
	for _, instance in ipairs(CollectionService:GetTagged("SpiderWeb")) do
		if instance:IsA("BasePart") then
			weaveWeb(instance)
		end
	end
end

return CombatFxController
