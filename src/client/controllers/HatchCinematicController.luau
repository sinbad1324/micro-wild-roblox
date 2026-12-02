--!strict
-- HatchCinematicController.luau
-- Courtes cinématiques locales de naissance (client uniquement, aucun réseau) :
--   * Intro : HasConfirmedSpawn passe à vrai alors que l'on est un oeuf → lent travelling de 2 s
--     autour de l'oeuf dans son nid, avec bandes noires.
--   * Éclosion : Stage passe de "Oeuf" à "Larve" → gros plan de 2,5 s, éclats de coquille,
--     flash blanc et son.
-- Ignoré pour les naissances directement adultes (animaux, Mamans : Growth déjà à 100 / Oeuf → Adulte).
-- Met CameraController en pause le temps du plan, rend toujours la caméra (Custom + sujet) et
-- s'interrompt si le personnage meurt ou si la vie change (LifeToken).

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local CameraController = require(script.Parent.CameraController)
local SfxController = require(script.Parent.SfxController)
local UiTheme = require(script.Parent.Parent.views.UiTheme)

local HatchCinematicController = {}

local player = Players.LocalPlayer
local started = false

local INTRO_SECONDS = 2
local HATCH_SECONDS = 2.5
local SHARD_COUNT = 7
local BAR_HEIGHT = 0.11 -- part de l'écran occupée par chaque bande noire
local RENDER_NAME = "MicroWildHatchCinematic"
local STAGE_LARVE_GROWTH = 10 -- Growth à partir duquel on n'est plus un oeuf (cf. SurvivalHudView.STAGE_LARVE)

local cinematicToken = 0
local stopCurrent: (() -> ())? = nil -- termine proprement le plan en cours (un seul à la fois)
local gui: ScreenGui? = nil
local topBar: Frame? = nil
local bottomBar: Frame? = nil
local flash: Frame? = nil

local function ensureGui(): ScreenGui
	local existing = gui
	if existing and existing.Parent then
		return existing
	end
	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "HatchCinematicGui"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = true
	screenGui.DisplayOrder = 12
	screenGui.Enabled = false
	screenGui.Parent = player:WaitForChild("PlayerGui")
	local function bar(anchorY: number): Frame
		local frame = Instance.new("Frame")
		frame.AnchorPoint = Vector2.new(0, anchorY)
		frame.Position = UDim2.fromScale(0, anchorY)
		frame.Size = UDim2.fromScale(1, 0)
		frame.BackgroundColor3 = Color3.new(0, 0, 0)
		frame.BorderSizePixel = 0
		frame.Parent = screenGui
		return frame
	end
	topBar = bar(0)
	bottomBar = bar(1)
	local white = Instance.new("Frame")
	white.Size = UDim2.fromScale(1, 1)
	white.BackgroundColor3 = Color3.new(1, 1, 1)
	white.BackgroundTransparency = 1
	white.BorderSizePixel = 0
	white.Parent = screenGui
	flash = white
	gui = screenGui
	return screenGui
end

local function setBars(shown: boolean)
	local height = if shown then BAR_HEIGHT else 0
	for _, frame in ipairs({ topBar, bottomBar }) do
		if frame then
			UiTheme.Tween(frame, 0.35, { Size = UDim2.fromScale(1, height) })
		end
	end
end

-- Éclats de coquille locaux, projetés autour de l'oeuf puis nettoyés par Debris.
local function burstShell(at: Vector3, scale: number)
	local size = math.max(scale, 0.15) * 0.35
	for i = 1, SHARD_COUNT do
		local angle = (i / SHARD_COUNT) * math.pi * 2 + math.random() * 0.6
		local shard = Instance.new("Part")
		shard.Name = "ShellShard"
		shard.Size = Vector3.new(size, size * 0.3, size * 0.8)
		shard.Color = Color3.fromRGB(240, 232, 205)
		shard.Material = Enum.Material.SmoothPlastic
		shard.CanCollide = false -- ne pousse pas notre propre personnage (physique client)
		shard.CanQuery = false
		shard.CanTouch = false
		shard.CastShadow = false
		shard.CFrame = CFrame.new(at) * CFrame.Angles(math.random() * 6, angle, math.random() * 6)
		shard.Parent = workspace
		local speed = 6 * math.max(scale, 0.3)
		shard.AssemblyLinearVelocity = Vector3.new(math.cos(angle) * speed, speed * 1.4, math.sin(angle) * speed)
		shard.AssemblyAngularVelocity = Vector3.new(math.random() * 10, math.random() * 10, math.random() * 10)
		UiTheme.Tween(shard, 1.6, { Transparency = 1 }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		Debris:AddItem(shard, 1.8)
	end
end

-- Joue un plan caméra. `shot(t, rootPos, extent)` rend la CFrame de caméra à l'instant t (0..1).
local function play(duration: number, shot: (number, Vector3, number) -> CFrame, onStart: ((Vector3, number) -> ())?)
	local character = player.Character
	local found = if character then character:FindFirstChildOfClass("Humanoid") else nil
	local camera = workspace.CurrentCamera
	local startRoot = if found then found.RootPart else nil
	if not character or not found or found.Health <= 0 or not startRoot or not camera then
		return
	end
	local humanoid: Humanoid = found
	local previous = stopCurrent
	if previous then
		previous() -- rend la caméra avant de la reprendre
	end
	cinematicToken += 1
	local token = cinematicToken
	local lifeToken = player:GetAttribute("LifeToken")
	local extent = math.max(character:GetExtentsSize().Magnitude, 0.5)
	local connections: { RBXScriptConnection } = {}
	local finished = false

	local function finish()
		if finished then
			return
		end
		finished = true
		if stopCurrent == finish then
			stopCurrent = nil
		end
		for _, connection in ipairs(connections) do
			connection:Disconnect()
		end
		table.clear(connections)
		RunService:UnbindFromRenderStep(RENDER_NAME)
		-- Une cinématique plus récente a déjà pris la main : on ne lui rend pas la caméra.
		if token ~= cinematicToken then
			return
		end
		setBars(false)
		CameraController.Paused = false
		local currentCamera = workspace.CurrentCamera
		if currentCamera then
			currentCamera.CameraType = Enum.CameraType.Custom
			local currentCharacter = player.Character
			local currentHumanoid = if currentCharacter then currentCharacter:FindFirstChildOfClass("Humanoid") else nil
			if currentHumanoid then
				currentCamera.CameraSubject = currentHumanoid
			end
		end
	end

	ensureGui().Enabled = true
	setBars(true)
	CameraController.Paused = true
	camera.CameraType = Enum.CameraType.Scriptable
	local startedAt = os.clock()
	stopCurrent = finish
	if onStart then
		onStart(startRoot.Position, extent)
	end

	table.insert(connections, humanoid.Died:Connect(finish))
	table.insert(connections, player.CharacterRemoving:Connect(finish))
	table.insert(connections, player:GetAttributeChangedSignal("LifeToken"):Connect(function()
		if player:GetAttribute("LifeToken") ~= lifeToken then
			finish()
		end
	end))
	-- Après la caméra Roblox et CameraController (en pause de toute façon).
	RunService:BindToRenderStep(RENDER_NAME, Enum.RenderPriority.Camera.Value + 2, function()
		local root = humanoid.RootPart
		local cam = workspace.CurrentCamera
		local t = (os.clock() - startedAt) / duration
		if token ~= cinematicToken or not root or not cam or t >= 1 then
			finish()
			return
		end
		cam.CFrame = shot(t, root.Position, extent)
	end)
	-- Filet de sécurité : la caméra est rendue même si le rendu s'arrête (fenêtre réduite…).
	task.delay(duration + 0.5, finish)
end

local function smooth(t: number): number
	return t * t * (3 - 2 * t)
end

-- Intro : demi-tour lent autour de l'oeuf, légèrement plongeant.
local function playIntro()
	local camera = workspace.CurrentCamera
	local startYaw = 0
	if camera then
		local look = camera.CFrame.LookVector
		startYaw = math.atan2(-look.X, -look.Z)
	end
	play(INTRO_SECONDS, function(t: number, rootPos: Vector3, extent: number): CFrame
		local yaw = startYaw + smooth(t) * math.rad(150)
		local distance = extent * (4.2 - 1.2 * smooth(t))
		local offset = Vector3.new(math.sin(yaw) * distance, extent * 1.6, math.cos(yaw) * distance)
		return CFrame.lookAt(rootPos + offset, rootPos)
	end)
end

-- Éclosion : gros plan qui se resserre, flash blanc et coquille qui vole en éclats.
local function playHatch()
	local yaw = math.random() * math.pi * 2
	play(HATCH_SECONDS, function(t: number, rootPos: Vector3, extent: number): CFrame
		local angle = yaw + t * math.rad(40)
		local distance = extent * (2.4 - 0.9 * smooth(t))
		local offset = Vector3.new(math.sin(angle) * distance, extent * 0.8, math.cos(angle) * distance)
		return CFrame.lookAt(rootPos + offset, rootPos)
	end, function(rootPos: Vector3, extent: number)
		burstShell(rootPos, extent / 3)
		SfxController.Play("Snap")
		SfxController.Play("Evolve")
		local white = flash
		if white then
			white.BackgroundTransparency = 0.15
			UiTheme.Tween(white, 0.6, { BackgroundTransparency = 1 })
		end
	end)
end

function HatchCinematicController.Start()
	if started then
		return
	end
	started = true

	local lastStage = player:GetAttribute("Stage")
	player:GetAttributeChangedSignal("Stage"):Connect(function()
		local stage = player:GetAttribute("Stage")
		local previous = lastStage
		lastStage = stage
		-- Oeuf → Adulte (animaux, Mamans) : pas d'éclosion à montrer.
		if previous == "Oeuf" and stage == "Larve" and player:GetAttribute("HasConfirmedSpawn") == true then
			playHatch()
		end
	end)

	player:GetAttributeChangedSignal("HasConfirmedSpawn"):Connect(function()
		if player:GetAttribute("HasConfirmedSpawn") ~= true then
			return
		end
		-- Les naissances adultes posent Growth = 100 AVANT HasConfirmedSpawn (SpawnMenuNetworkService).
		local growth = player:GetAttribute("Growth")
		if player:GetAttribute("Stage") ~= "Oeuf" or (typeof(growth) == "number" and growth >= STAGE_LARVE_GROWTH) then
			return
		end
		-- Laisse le serveur poser l'oeuf dans son nid (PivotTo juste après) avant de filmer.
		task.delay(0.3, function()
			if player:GetAttribute("Stage") == "Oeuf" and player:GetAttribute("HasConfirmedSpawn") == true then
				playIntro()
			end
		end)
	end)
end

return HatchCinematicController
