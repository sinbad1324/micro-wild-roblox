--!strict
-- CodexView.luau
-- Encyclopédie biologique (touche J ou bouton 📖) : espèces menées à l'âge adulte, formes adultes,
-- mutations et variantes uniques. Ce qui est inconnu reste une SILHOUETTE noire avec "???", sa
-- rareté et un indice : on sait que ça existe, pas comment l'obtenir exactement.
-- Données : attribut joueur "Codex" (JSON, ProgressionService) ; définitions partagées (Genetics,
-- InsectBodyPlans, InsectData).

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Genetics = require(ReplicatedStorage.shared.Genetics)
local InsectBodyPlans = require(ReplicatedStorage.shared.InsectBodyPlans)
local Bosses = require(ReplicatedStorage.shared.Bosses)
local InsectData = require(ReplicatedStorage.shared.InsectData)
local UiTheme = require(script.Parent.UiTheme)
local CreatureViewport = require(script.Parent.CreatureViewport)
local SfxController = require(script.Parent.Parent.controllers.SfxController)

local CodexView = {}

-- Remplacés par Mount : ouvre / ferme le panneau ; affiche la carte de métamorphose.
function CodexView.SetOpen(_open: boolean) end
function CodexView.ShowReveal(_payload: { [string]: any }) end

local player = Players.LocalPlayer
local Colors = UiTheme.Colors
local PREVIEW_SPECIES = "ScarabeeHercule" -- modèle de démonstration hors vie en cours

type Entry = {
	Id: string,
	Name: string,
	Rarity: Genetics.Rarity,
	Description: string,
	Hint: string,
	Species: string?, -- modèle à montrer (nil = espèce du joueur)
	Mutation: string?,
}
type Tab = { Key: string, Title: string, Entries: { Entry } }

local function rarityRank(entry: Entry): number
	return Genetics.RARITIES[entry.Rarity].Rank
end

local function buildTabs(): { Tab }
	local species: { Entry } = {}
	for id, info in pairs(InsectData) do
		if info.Category ~= "Animal" then -- les animaux jouables naissent adultes : rien à mériter
			table.insert(species, {
				Id = id, Name = info.Name, Rarity = "Commun", Description = info.Description,
				Hint = string.format("%s, %s. Menez-la jusqu'à l'âge adulte.", info.Category, string.lower(info.Diet)),
				Species = id,
			})
		end
	end
	table.sort(species, function(a, b) return a.Name < b.Name end)

	local mutations: { Entry } = {}
	for _, id in ipairs(InsectBodyPlans.MutationOrder) do
		local m = InsectBodyPlans.Mutations[id]
		table.insert(mutations, { Id = id, Name = m.Name, Rarity = m.Rarity, Description = m.Description, Hint = m.Hint, Mutation = id })
	end
	table.sort(mutations, function(a, b) return rarityRank(a) < rarityRank(b) end)

	local morphs: { Entry } = {}
	for i = #Genetics.MORPHS, 1, -1 do -- la commune d'abord
		local m = Genetics.MORPHS[i]
		table.insert(morphs, { Id = m.Id, Name = m.Name, Rarity = m.Rarity, Description = m.Description, Hint = m.Hint })
	end

	local combos: { Entry } = {}
	for _, c in ipairs(Genetics.COMBOS) do
		table.insert(combos, { Id = c.Id, Name = c.Name, Rarity = "Unique", Description = c.Description, Hint = c.Hint, Mutation = c.Mutation })
	end

	-- Boss : nom et légende visibles d'emblée (ils motivent la traque), faiblesse révélée une fois vaincu.
	local bosses: { Entry } = {}
	for _, id in ipairs(Bosses.Order) do
		local b = Bosses.Defs[id]
		table.insert(bosses, {
			Id = b.Id, Name = b.Name, Rarity = "Legendaire", Species = b.SpeciesId,
			Description = b.Legend .. "\nFaiblesse : " .. b.WeaknessText,
			Hint = b.Legend .. " (" .. b.Zone .. ")\nIndice : " .. b.Hint,
		})
	end

	return {
		{ Key = "Species", Title = "🐞 Espèces", Entries = species },
		{ Key = "Morphs", Title = "🦋 Formes", Entries = morphs },
		{ Key = "Mutations", Title = "🧬 Mutations", Entries = mutations },
		{ Key = "Combos", Title = "✨ Variantes", Entries = combos },
		{ Key = "Bosses", Title = "👑 Boss", Entries = bosses },
	}
end

local function readCodex(): { [string]: { [string]: boolean } }
	local result: { [string]: { [string]: boolean } } = {}
	local raw = player:GetAttribute("Codex")
	local ok, data = pcall(function()
		return if type(raw) == "string" then HttpService:JSONDecode(raw) else nil
	end)
	if ok and type(data) == "table" then
		for key, ids in pairs(data :: { [string]: any }) do
			local set = {}
			if type(ids) == "table" then
				for _, id in ipairs(ids) do
					set[id] = true
				end
			end
			result[key] = set
		end
	end
	return result
end

function CodexView.Mount()
	local tabs = buildTabs()
	local total = 0
	for _, tab in ipairs(tabs) do
		total += #tab.Entries
	end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "CodexGui"
	screenGui.ResetOnSpawn = false
	screenGui.DisplayOrder = 20
	screenGui.Parent = player:WaitForChild("PlayerGui")

	-- ---------- Bouton d'ouverture (aussi pour mobile/manette) ----------
	local openButton = Instance.new("TextButton")
	openButton.Name = "OpenCodex"
	-- PC : coin bas-droit (libre, la barre de pouvoirs est centrée). Mobile : bord gauche, au-dessus
	-- du panneau de nid (le bas-droit est pris par le bouton de saut, la droite par les défis).
	if UiTheme.IsTouchOnly() then
		openButton.AnchorPoint = Vector2.new(0, 0.5)
		openButton.Position = UDim2.new(0, 12, 0.32, 0)
	else
		openButton.AnchorPoint = Vector2.new(1, 1)
		openButton.Position = UDim2.new(1, -16, 1, -24)
	end
	openButton.Size = UDim2.fromOffset(46, 46)
	openButton.Text = "📖"
	openButton.TextSize = 24
	openButton.Font = Enum.Font.GothamBold
	openButton.TextColor3 = Colors.Text
	openButton.AutoButtonColor = false
	openButton.Parent = screenGui
	local openStroke = UiTheme.StyleCard(openButton, 12, Colors.Gold, 0.4)
	UiTheme.BindButtonFX(openButton)

	-- ---------- Panneau ----------
	local panel = Instance.new("Frame")
	panel.Name = "Codex"
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = UDim2.fromOffset(700, 440)
	panel.Visible = false
	panel.Parent = screenGui
	UiTheme.StylePanel(panel, 16, Colors.Gold, 0.35)
	UiTheme.Padding(panel, 14, 12)
	UiTheme.BindScale(panel, 760, 520, 0.5, 1.2)

	local title = UiTheme.Label(panel, Enum.Font.GothamBlack, 20, Colors.Gold)
	title.Size = UDim2.new(1, -40, 0, 24)

	local close = Instance.new("TextButton")
	close.AnchorPoint = Vector2.new(1, 0)
	close.Position = UDim2.new(1, 0, 0, 0)
	close.Size = UDim2.fromOffset(28, 28)
	close.Text = "✕"
	close.Font = Enum.Font.GothamBold
	close.TextSize = 16
	close.TextColor3 = Colors.Text
	close.AutoButtonColor = false
	close.Parent = panel
	UiTheme.StyleCard(close, 8)
	UiTheme.BindButtonFX(close)

	local tabBar = Instance.new("Frame")
	tabBar.Position = UDim2.fromOffset(0, 32)
	tabBar.Size = UDim2.new(1, 0, 0, 30)
	tabBar.BackgroundTransparency = 1
	tabBar.Parent = panel
	local tabLayout = Instance.new("UIListLayout")
	tabLayout.FillDirection = Enum.FillDirection.Horizontal
	tabLayout.Padding = UDim.new(0, 6)
	tabLayout.Parent = tabBar

	local grid = Instance.new("ScrollingFrame")
	grid.Position = UDim2.fromOffset(0, 70)
	grid.Size = UDim2.new(0.56, 0, 1, -70)
	grid.BackgroundTransparency = 1
	grid.BorderSizePixel = 0
	grid.ScrollBarThickness = 5
	grid.AutomaticCanvasSize = Enum.AutomaticSize.Y
	grid.CanvasSize = UDim2.new()
	grid.Parent = panel
	local gridLayout = Instance.new("UIGridLayout")
	gridLayout.CellSize = UDim2.fromOffset(122, 44)
	gridLayout.CellPadding = UDim2.fromOffset(6, 6)
	gridLayout.SortOrder = Enum.SortOrder.LayoutOrder
	gridLayout.Parent = grid

	local detail = Instance.new("Frame")
	detail.AnchorPoint = Vector2.new(1, 0)
	detail.Position = UDim2.new(1, 0, 0, 70)
	detail.Size = UDim2.new(0.42, 0, 1, -70)
	detail.Parent = panel
	UiTheme.StyleCard(detail, 12)
	UiTheme.Padding(detail, 10, 8)

	local previewHolder = Instance.new("Frame")
	previewHolder.Size = UDim2.new(1, 0, 0.5, 0)
	previewHolder.BackgroundTransparency = 1
	previewHolder.Parent = detail
	local preview = CreatureViewport.Create(previewHolder, true)

	local detailName = UiTheme.Label(detail, Enum.Font.GothamBlack, 17, Colors.Text)
	detailName.Position = UDim2.new(0, 0, 0.5, 4)
	detailName.Size = UDim2.new(1, 0, 0, 20)
	detailName.TextTruncate = Enum.TextTruncate.AtEnd
	local detailRarity = UiTheme.Label(detail, Enum.Font.GothamBold, 13, Colors.Muted)
	detailRarity.Position = UDim2.new(0, 0, 0.5, 26)
	detailRarity.Size = UDim2.new(1, 0, 0, 16)
	local detailText = UiTheme.Label(detail, Enum.Font.Gotham, 13, Colors.Text)
	detailText.Position = UDim2.new(0, 0, 0.5, 46)
	detailText.Size = UDim2.new(1, 0, 0.5, -46)
	detailText.TextWrapped = true
	detailText.TextYAlignment = Enum.TextYAlignment.Top

	local currentTab = tabs[1]
	local selected: Entry? = nil
	local codex = readCodex()
	local tabButtons: { [string]: TextButton } = {}

	local function known(tab: Tab, entry: Entry): boolean
		local set = codex[tab.Key]
		return set ~= nil and set[entry.Id] == true
	end

	-- Silhouette : tout le modèle en noir mat, sans lumière.
	local function setSilhouette(on: boolean)
		local viewport = preview.Viewport
		viewport.Ambient = if on then Color3.new() else Color3.fromRGB(165, 182, 168)
		viewport.LightColor = if on then Color3.new() else Color3.fromRGB(255, 246, 222)
		if on then
			for _, part in ipairs(viewport:GetDescendants()) do
				if part:IsA("BasePart") then
					part.Color = Color3.new()
					part.Material = Enum.Material.SmoothPlastic
				end
			end
		end
	end

	local function showDetail(entry: Entry)
		selected = entry
		local isKnown = known(currentTab, entry)
		local rarity = Genetics.RARITIES[entry.Rarity]
		local secret = entry.Rarity == "Secret" and not isKnown
		local ownSpecies = player:GetAttribute("Species")
		local species = entry.Species or (if type(ownSpecies) == "string" and InsectData[ownSpecies] then ownSpecies else PREVIEW_SPECIES)
		preview.SetCreature(species, "Adulte", if isKnown then entry.Mutation else nil, false)
		setSilhouette(not isKnown)
		preview.SetTurntableActive(true)
		detailName.Text = if isKnown or currentTab.Key == "Species" or currentTab.Key == "Bosses" then entry.Name else "???"
		detailRarity.Text = if secret then "◆ ???" else "◆ " .. rarity.Name
		detailRarity.TextColor3 = if secret then Colors.Muted else Genetics.Color(entry.Rarity)
		detailText.Text = if isKnown then entry.Description else "🔒 Indice : " .. entry.Hint
		detailText.TextColor3 = if isKnown then Colors.Text else Colors.Muted
	end

	local function countKnown(): number
		local n = 0
		for _, tab in ipairs(tabs) do
			for _, entry in ipairs(tab.Entries) do
				if known(tab, entry) then
					n += 1
				end
			end
		end
		return n
	end

	local function render()
		for _, child in ipairs(grid:GetChildren()) do
			if child:IsA("GuiButton") then
				child:Destroy()
			end
		end
		for index, entry in ipairs(currentTab.Entries) do
			local isKnown = known(currentTab, entry)
			local secret = entry.Rarity == "Secret" and not isKnown
			local cell = Instance.new("TextButton")
			cell.LayoutOrder = index
			cell.AutoButtonColor = false
			cell.Font = Enum.Font.GothamBold
			cell.TextSize = 12
			cell.TextWrapped = true
			cell.Text = if isKnown or currentTab.Key == "Species" or currentTab.Key == "Bosses" then entry.Name else "???"
			cell.TextColor3 = if isKnown then Colors.Text else Colors.Muted
			cell.Parent = grid
			UiTheme.StyleCard(cell, 8, if secret then Colors.Border else Genetics.Color(entry.Rarity), if isKnown then 0.1 else 0.6)
			if not isKnown then
				cell.BackgroundColor3 = Colors.PanelDeep
			end
			cell.Activated:Connect(function()
				showDetail(entry)
			end)
		end
		for key, button in pairs(tabButtons) do
			button.BackgroundColor3 = if key == currentTab.Key then Colors.CardSelected else Colors.Card
		end
		local n = countKnown()
		local collections = 0
		for _ in pairs(codex.Collections or {}) do
			collections += 1
		end
		-- Collections (fin de jeu, ProgressionService) : un onglet complet = une collection.
		title.Text = string.format("📖 Codex biologique  ·  %d/%d découvertes (%d %%)  ·  🏆 %d/%d collections",
			n, total, math.floor(100 * n / math.max(total, 1)), collections, #tabs)
		local first = currentTab.Entries[1]
		local current = selected
		if current and table.find(currentTab.Entries, current) then
			showDetail(current)
		elseif first then
			showDetail(first)
		end
	end

	for _, tab in ipairs(tabs) do
		local button = Instance.new("TextButton")
		button.Size = UDim2.fromOffset(112, 28)
		button.AutoButtonColor = false
		button.Font = Enum.Font.GothamBold
		button.TextSize = 13
		button.TextColor3 = Colors.Text
		button.Text = tab.Title
		button.Parent = tabBar
		UiTheme.StyleCard(button, 8)
		UiTheme.BindButtonFX(button)
		tabButtons[tab.Key] = button
		button.Activated:Connect(function()
			currentTab = tab
			selected = nil
			render()
		end)
	end

	local function setOpen(open: boolean)
		panel.Visible = open
		preview.SetTurntableActive(open)
		if open then
			openStroke.Color = Colors.Gold
			render()
		end
	end
	CodexView.SetOpen = setOpen -- carte de révélation ("Voir le Codex") et tests
	openButton.Activated:Connect(function()
		setOpen(not panel.Visible)
	end)
	close.Activated:Connect(function()
		setOpen(false)
	end)
	UserInputService.InputBegan:Connect(function(input, processed)
		if processed or UserInputService:GetFocusedTextBox() then
			return
		end
		if input.KeyCode == Enum.KeyCode.J then
			setOpen(not panel.Visible)
		elseif input.KeyCode == Enum.KeyCode.Escape and panel.Visible then
			setOpen(false)
		end
	end)

	-- ---------- Carte de métamorphose (révélation à l'âge adulte) ----------
	local card = Instance.new("Frame")
	card.Name = "Reveal"
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.45)
	card.Size = UDim2.fromOffset(440, 330)
	card.Visible = false
	card.Parent = screenGui
	local cardStroke = UiTheme.StylePanel(card, 18, Colors.Gold, 0)
	cardStroke.Thickness = 3
	UiTheme.Padding(card, 16, 12)
	UiTheme.BindScale(card, 760, 560, 0.55, 1.15)
	local cardHolder = Instance.new("Frame")
	cardHolder.Size = UDim2.new(1, 0, 0, 140)
	cardHolder.BackgroundTransparency = 1
	cardHolder.Parent = card
	local cardPreview = CreatureViewport.Create(cardHolder, false, 0.9)
	local cardText = UiTheme.Label(card, Enum.Font.GothamBold, 15, Colors.Text)
	cardText.Position = UDim2.fromOffset(0, 146)
	cardText.Size = UDim2.new(1, 0, 1, -190)
	cardText.RichText = true
	cardText.TextWrapped = true
	cardText.TextXAlignment = Enum.TextXAlignment.Center
	cardText.TextYAlignment = Enum.TextYAlignment.Top
	local cardButton = Instance.new("TextButton")
	cardButton.AnchorPoint = Vector2.new(0.5, 1)
	cardButton.Position = UDim2.fromScale(0.5, 1)
	cardButton.Size = UDim2.fromOffset(190, 34)
	cardButton.Font = Enum.Font.GothamBlack
	cardButton.TextSize = 14
	cardButton.TextColor3 = Colors.Text
	cardButton.Text = "📖 Voir le Codex"
	cardButton.AutoButtonColor = false
	cardButton.Parent = card
	UiTheme.StyleCard(cardButton, 10, Colors.Gold, 0.2)
	UiTheme.BindButtonFX(cardButton)
	local revealToken = 0
	local function hideReveal()
		revealToken += 1
		card.Visible = false
		cardPreview.SetTurntableActive(false)
	end
	cardButton.Activated:Connect(function()
		hideReveal()
		setOpen(true)
	end)

	local function hex(color: Color3): string
		return string.format("#%02X%02X%02X", math.floor(color.R * 255), math.floor(color.G * 255), math.floor(color.B * 255))
	end
	local function showReveal(payload: { [string]: any })
		local morph = Genetics.GetMorph(payload.Morph)
		if not morph then
			return
		end
		local isNew: { [string]: boolean } = {}
		for _, id in ipairs(if type(payload.New) == "table" then payload.New else {}) do
			isNew[id] = true
		end
		local function tag(id: string): string
			return if isNew[id] then '  <font color="#A2FA94">NOUVEAU !</font>' else ""
		end
		local lines = {
			'<font size="13" color="#9AAC9C">MÉTAMORPHOSE</font>',
			string.format('<font size="22" color="%s">%s</font>%s', hex(Genetics.Color(morph.Rarity)), morph.Name, tag(morph.Id)),
			string.format('<font size="12" color="%s">◆ %s</font>  %s', hex(Genetics.Color(morph.Rarity)), Genetics.RARITIES[morph.Rarity].Name, morph.Description),
		}
		local mutation = if type(payload.Mutation) == "string" then InsectBodyPlans.Mutations[payload.Mutation] else nil
		if mutation then
			table.insert(lines, string.format('🧬 <font color="%s">Mutation %s</font>%s  %s', hex(Genetics.Color(mutation.Rarity)), mutation.Name, tag(payload.Mutation), mutation.Description))
		end
		local combo = Genetics.GetCombo(payload.Combo)
		if combo then
			table.insert(lines, string.format('✨ <font color="%s">VARIANTE UNIQUE : %s</font>%s', hex(Genetics.Color("Unique")), combo.Name, tag(combo.Id)))
		end
		if type(payload.Points) == "number" and payload.Points > 0 then
			table.insert(lines, string.format('<font color="#F5C044">📖 Codex +%d PE</font>', payload.Points))
		end
		cardText.Text = table.concat(lines, "\n")
		cardStroke.Color = Genetics.Color(combo and "Unique" or morph.Rarity)
		local species = player:GetAttribute("Species")
		cardPreview.SetCreature(if type(species) == "string" and InsectData[species] then species else PREVIEW_SPECIES, "Adulte", if mutation then payload.Mutation else nil, false)
		cardPreview.SetTurntableActive(true)
		card.Visible = true
		UiTheme.Pop(cardHolder, 0.4, 0.6)
		SfxController.Play(if Genetics.RARITIES[morph.Rarity].Rank >= Genetics.RARITIES.Rare.Rank or combo then "Chest" else "Quest")
		revealToken += 1
		local token = revealToken
		task.delay(10, function()
			if token == revealToken then
				hideReveal()
			end
		end)
	end
	task.spawn(function()
		local ok, remote = pcall(function()
			return ReplicatedStorage:WaitForChild("Remotes"):WaitForChild("NotifyClient", 30) :: RemoteEvent
		end)
		if not ok or not remote then
			return
		end
		remote.OnClientEvent:Connect(function(message: unknown, kind: unknown)
			if kind ~= "reveal" or type(message) ~= "string" then
				return
			end
			local decoded, payload = pcall(HttpService.JSONDecode, HttpService, message)
			if decoded and type(payload) == "table" then
				showReveal(payload)
			end
		end)
	end)
	CodexView.ShowReveal = showReveal -- tests

	-- Nouvelle découverte : le bouton s'illumine (et la liste se met à jour si ouverte).
	local lastCount = countKnown()
	player:GetAttributeChangedSignal("Codex"):Connect(function()
		codex = readCodex()
		local n = countKnown()
		if n > lastCount then
			SfxController.Play("Quest")
			UiTheme.Pop(openButton, 1.5, 0.45)
			openStroke.Color = Colors.AccentBright
		end
		lastCount = n
		if panel.Visible then
			render()
		end
	end)
end

return CodexView
