--!strict
-- NestPanelView.luau
-- Panneau "Mon nid" de la Maman joueur (visible seulement si IsMother == true) :
--   * réserve de nourriture du nid (attribut StoredFood du modèle, publié par FoodService)
--   * PV du nid (Humanoid du cœur "CoeurDuNid")
--   * liste des bébés de la famille (FamilyId identique, Stage ~= "Adulte") avec jauge de faim
--     et bouton "Nourrir" (RequestFeedLarva(userId)) + "Nourrir tous" (RequestFeedLarva(nil)).
-- Aucune donnée réseau dédiée : tout vient des attributs répliqués. Le serveur revalide tout
-- (FoodService.onFeedLarva : rôle, distance, famille, stade, réserve, cadence).
-- Rafraîchi à 2 Hz uniquement pendant que le panneau est affiché.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes = require(ReplicatedStorage.shared.Remotes)
local UiTheme = require(script.Parent.UiTheme)

local NestPanelView = {}

local player = Players.LocalPlayer
local Colors = UiTheme.Colors
local mounted = false

local REFRESH_SECONDS = 0.5
local FEED_COOLDOWN = 0.4 -- même cadence que le serveur (évite les clics refusés)
local MAX_ROWS = 8

local STAGE_NAMES: { [string]: string } = {
	Oeuf = "🥚 Œuf",
	Larve = "🐛 Larve",
	Mue = "🦎 Mue",
	Cocon = "🐚 Cocon",
}

type Row = { Box: Frame, Label: TextLabel, Fill: Frame, Button: TextButton, UserId: number? }

local function numberAttribute(instance: Instance, name: string, default: number): number
	local value = instance:GetAttribute(name)
	return if typeof(value) == "number" then value else default
end

-- Le modèle du nid de la Maman : enfant de workspace.Nests portant son FamilyId.
local function findNestModel(familyId: string): Model?
	local folder = workspace:FindFirstChild("Nests")
	if not folder then
		return nil
	end
	for _, child in ipairs(folder:GetChildren()) do
		if child:IsA("Model") and child:GetAttribute("FamilyId") == familyId then
			return child
		end
	end
	return nil
end

function NestPanelView.Mount()
	if mounted then
		return
	end
	mounted = true

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "NestPanelGui"
	screenGui.ResetOnSpawn = false
	screenGui.DisplayOrder = 4
	screenGui.ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets
	screenGui.Enabled = false
	screenGui.Parent = player:WaitForChild("PlayerGui")

	-- Mi-hauteur à gauche : ni le chat (haut-gauche), ni le HUD (bas-gauche au PC, haut-gauche sur
	-- mobile), ni le stick virtuel (bas-gauche).
	local touchOnly = UiTheme.IsTouchOnly()
	local panel = Instance.new("Frame")
	panel.Name = "NestPanel"
	panel.Position = UDim2.new(0, 12, 0.5, -40)
	panel.Size = UDim2.fromOffset(232, 0)
	panel.AutomaticSize = Enum.AutomaticSize.Y
	panel.BackgroundTransparency = 0.12
	panel.Parent = screenGui
	UiTheme.StylePanel(panel, 12, Colors.Gold, 0.5)
	UiTheme.Padding(panel, 10, 8)
	UiTheme.BindScale(panel, 760, 560, 0.6, 1.05)
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 5)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = panel

	-- En-tête cliquable : replie / déplie le panneau.
	local header = Instance.new("TextButton")
	header.Name = "Header"
	header.LayoutOrder = 0
	header.Size = UDim2.new(1, 0, 0, 20)
	header.BackgroundTransparency = 1
	header.AutoButtonColor = false
	header.Font = Enum.Font.GothamBlack
	header.TextSize = 14
	header.TextColor3 = Colors.Gold
	header.TextXAlignment = Enum.TextXAlignment.Left
	header.Parent = panel

	local body = Instance.new("Frame")
	body.Name = "Body"
	body.LayoutOrder = 1
	body.Size = UDim2.new(1, 0, 0, 0)
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.BackgroundTransparency = 1
	body.Parent = panel
	local bodyLayout = Instance.new("UIListLayout")
	bodyLayout.Padding = UDim.new(0, 5)
	bodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
	bodyLayout.Parent = body

	local status = UiTheme.Label(body, Enum.Font.GothamMedium, 12, Colors.Text)
	status.LayoutOrder = 0
	status.Size = UDim2.new(1, 0, 0, 0)
	status.AutomaticSize = Enum.AutomaticSize.Y
	status.TextWrapped = true

	local hpTrack = Instance.new("Frame")
	hpTrack.LayoutOrder = 1
	hpTrack.Size = UDim2.new(1, 0, 0, 5)
	hpTrack.BackgroundColor3 = Colors.Track
	hpTrack.BorderSizePixel = 0
	hpTrack.Parent = body
	UiTheme.Corner(hpTrack, 3)
	local hpFill = Instance.new("Frame")
	hpFill.Size = UDim2.fromScale(1, 1)
	hpFill.BackgroundColor3 = Colors.Accent
	hpFill.BorderSizePixel = 0
	hpFill.Parent = hpTrack
	UiTheme.Corner(hpFill, 3)

	local emptyLabel = UiTheme.Label(body, Enum.Font.GothamMedium, 11, Colors.Muted)
	emptyLabel.LayoutOrder = 2
	emptyLabel.Size = UDim2.new(1, 0, 0, 16)
	emptyLabel.Text = "Aucun bébé dans le nid pour l'instant."

	local lastFeed = 0
	local function feed(targetUserId: number?)
		local now = os.clock()
		if now - lastFeed < FEED_COOLDOWN then
			return
		end
		lastFeed = now
		Remotes.Get("RequestFeedLarva"):FireServer(targetUserId)
	end

	-- Lignes recyclées (jamais détruites) : leurs connexions ne fuient pas.
	local rows: { Row } = {}
	local function row(index: number): Row
		local existing = rows[index]
		if existing then
			return existing
		end
		local box = Instance.new("Frame")
		box.LayoutOrder = 10 + index
		box.Size = UDim2.new(1, 0, 0, 30)
		box.BackgroundTransparency = 1
		box.Parent = body
		local label = UiTheme.Label(box, Enum.Font.GothamBold, 11, Colors.Text)
		label.Size = UDim2.new(1, -66, 0, 15)
		label.TextTruncate = Enum.TextTruncate.AtEnd
		local track = Instance.new("Frame")
		track.Position = UDim2.fromOffset(0, 19)
		track.Size = UDim2.new(1, -66, 0, 6)
		track.BackgroundColor3 = Colors.Track
		track.BorderSizePixel = 0
		track.Parent = box
		UiTheme.Corner(track, 3)
		local fill = Instance.new("Frame")
		fill.Size = UDim2.fromScale(1, 1)
		fill.BackgroundColor3 = Colors.Warning
		fill.BorderSizePixel = 0
		fill.Parent = track
		UiTheme.Corner(fill, 3)
		local button = Instance.new("TextButton")
		button.AnchorPoint = Vector2.new(1, 0.5)
		button.Position = UDim2.new(1, 0, 0.5, 0)
		button.Size = UDim2.fromOffset(60, 24)
		button.AutoButtonColor = false
		button.BackgroundColor3 = Colors.Accent
		button.BorderSizePixel = 0
		button.Font = Enum.Font.GothamBold
		button.TextSize = 11
		button.TextColor3 = Colors.AccentDark
		button.Text = "Nourrir"
		button.Parent = box
		UiTheme.Corner(button, 6)
		UiTheme.BindButtonFX(button)
		local created: Row = { Box = box, Label = label, Fill = fill, Button = button, UserId = nil }
		button.MouseButton1Click:Connect(function()
			if created.UserId then
				feed(created.UserId)
			end
		end)
		rows[index] = created
		return created
	end

	local feedAll = Instance.new("TextButton")
	feedAll.Name = "FeedAll"
	feedAll.LayoutOrder = 100
	feedAll.Size = UDim2.new(1, 0, 0, 26)
	feedAll.AutoButtonColor = false
	feedAll.BackgroundColor3 = Colors.Gold
	feedAll.BorderSizePixel = 0
	feedAll.Font = Enum.Font.GothamBold
	feedAll.TextSize = 12
	feedAll.TextColor3 = Colors.GoldDark
	feedAll.Text = "🍯 Nourrir tous"
	feedAll.Parent = body
	UiTheme.Corner(feedAll, 7)
	UiTheme.BindButtonFX(feedAll)
	feedAll.MouseButton1Click:Connect(function()
		feed(nil)
	end)

	local collapsed = touchOnly -- replié par défaut sur mobile (petit écran)
	local function refresh()
		local familyId = player:GetAttribute("FamilyId")
		local nest = if typeof(familyId) == "string" then findNestModel(familyId) else nil
		header.Text = (if collapsed then "▸ " else "▾ ") .. "👑 Mon nid"
		body.Visible = not collapsed
		if collapsed then
			return
		end
		if not nest or typeof(familyId) ~= "string" then
			status.Text = "Nid introuvable…"
			hpTrack.Visible = false
			emptyLabel.Visible = false
			feedAll.Visible = false
			for _, r in ipairs(rows) do
				r.Box.Visible = false
				r.UserId = nil
			end
			return
		end

		local stored = math.floor(numberAttribute(nest, "StoredFood", 0))
		local heartModel = nest:FindFirstChild("CoeurDuNid")
		local heart = if heartModel then heartModel:FindFirstChildOfClass("Humanoid") else nil
		local hpRatio = if heart then math.clamp(heart.Health / math.max(heart.MaxHealth, 1), 0, 1) else 0
		status.Text = string.format("🍯 Réserve : %d   ·   ❤ PV : %d%%", stored, math.floor(hpRatio * 100))
		hpTrack.Visible = heart ~= nil
		hpFill.Size = UDim2.fromScale(hpRatio, 1)
		hpFill.BackgroundColor3 = if hpRatio < 0.4 then Colors.Danger else Colors.Accent

		local count = 0
		for _, other in ipairs(Players:GetPlayers()) do
			local stage = other:GetAttribute("Stage")
			if other ~= player and other:GetAttribute("FamilyId") == familyId
				and typeof(stage) == "string" and stage ~= "Adulte" and count < MAX_ROWS
			then
				count += 1
				local r = row(count)
				local hunger = math.clamp(numberAttribute(other, "Hunger", 100), 0, 100)
				r.UserId = other.UserId
				r.Label.Text = string.format("%s  ·  %s", other.DisplayName, STAGE_NAMES[stage] or stage)
				r.Fill.Size = UDim2.fromScale(hunger / 100, 1)
				r.Fill.BackgroundColor3 = if hunger < 25 then Colors.Danger elseif hunger < 75 then Colors.Warning else Colors.Accent
				r.Box.Visible = true
			end
		end
		for i = count + 1, #rows do
			rows[i].Box.Visible = false
			rows[i].UserId = nil
		end
		emptyLabel.Visible = count == 0
		feedAll.Visible = count > 0
	end

	header.MouseButton1Click:Connect(function()
		collapsed = not collapsed
		refresh()
		if not collapsed then
			UiTheme.Pop(body, 0.92, 0.2)
		end
	end)

	-- Boucle 2 Hz liée à un jeton : elle s'arrête d'elle-même quand IsMother repasse à faux.
	local activeToken = 0
	local function syncRole()
		local isMother = player:GetAttribute("IsMother") == true
		if isMother == screenGui.Enabled then
			return
		end
		activeToken += 1
		screenGui.Enabled = isMother
		if not isMother then
			return
		end
		local token = activeToken
		task.spawn(function()
			while token == activeToken do
				refresh()
				task.wait(REFRESH_SECONDS)
			end
		end)
	end
	player:GetAttributeChangedSignal("IsMother"):Connect(syncRole)
	syncRole()
end

return NestPanelView
