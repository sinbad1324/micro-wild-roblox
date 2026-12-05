--!strict
-- QuestTrackerView.luau
-- Panneau "Défis" (QuestService) sous la carte de stats : 3 défis avec barre de progression,
-- compteur de défis réussis (coffre tous les 5) et série quotidienne. Clignote à chaque défi
-- réussi ; masqué en mode construction (le panneau de construction prend la place).

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

local UiTheme = require(script.Parent.UiTheme)
local SfxController = require(script.Parent.Parent.controllers.SfxController)
local MasteryQuests = require(game:GetService("ReplicatedStorage").shared.MasteryQuests)
local WorldEvents = require(game:GetService("ReplicatedStorage").shared.WorldEvents)

local QuestTrackerView = {}

local player = Players.LocalPlayer
local Colors = UiTheme.Colors
local CHEST_EVERY = 5 -- QuestService.CHEST_EVERY

type Row = { Box: Frame, Label: TextLabel, Fill: Frame }

function QuestTrackerView.Mount()
	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "QuestTrackerGui"
	screenGui.ResetOnSpawn = false
	screenGui.Parent = player:WaitForChild("PlayerGui")

	local panel = Instance.new("Frame")
	panel.Name = "Quests"
	panel.AnchorPoint = Vector2.new(1, 0)
	panel.Position = UDim2.new(1, -12, 0, 116)
	panel.Size = UDim2.fromOffset(258, 0)
	panel.AutomaticSize = Enum.AutomaticSize.Y
	panel.BackgroundTransparency = 0.15
	panel.Visible = false
	panel.Parent = screenGui
	local stroke = UiTheme.StylePanel(panel, 12, Colors.Border, 0.5)
	UiTheme.Padding(panel, 12, 8)
	UiTheme.BindScale(panel, 760, 560, 0.6, 1.1)
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 6)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = panel

	local header = UiTheme.Label(panel, Enum.Font.GothamBlack, 14, Colors.Gold)
	header.Size = UDim2.new(1, 0, 0, 18)
	header.LayoutOrder = 0

	local rows: { Row } = {}
	local function row(index: number): Row
		local existing = rows[index]
		if existing then
			return existing
		end
		local box = Instance.new("Frame")
		box.Size = UDim2.new(1, 0, 0, 30)
		box.BackgroundTransparency = 1
		box.LayoutOrder = index
		box.Parent = panel
		local label = UiTheme.Label(box, Enum.Font.GothamBold, 12, Colors.Text)
		label.Size = UDim2.new(1, 0, 0, 16)
		label.TextTruncate = Enum.TextTruncate.AtEnd
		local track = Instance.new("Frame")
		track.Position = UDim2.fromOffset(0, 19)
		track.Size = UDim2.new(1, 0, 0, 7)
		track.BackgroundColor3 = Colors.Track
		track.BorderSizePixel = 0
		track.Parent = box
		UiTheme.Corner(track, 4)
		local fill = Instance.new("Frame")
		fill.Size = UDim2.fromScale(0, 1)
		fill.BackgroundColor3 = Colors.Accent
		fill.BorderSizePixel = 0
		fill.Parent = track
		UiTheme.Corner(fill, 4)
		local created = { Box = box, Label = label, Fill = fill }
		rows[index] = created
		return created
	end

	local function refreshHeader()
		local done = player:GetAttribute("QuestsDone")
		local count = if type(done) == "number" then done else 0
		local streak = player:GetAttribute("DailyStreak")
		header.Text = string.format(
			"🎯 Défis  ·  🎁 %d/%d%s",
			count % CHEST_EVERY,
			CHEST_EVERY,
			if type(streak) == "number" and streak > 0 then string.format("  ·  🔥 %dj", streak) else ""
		)
	end

	local function refresh()
		local raw = player:GetAttribute("Quests")
		local ok, list = pcall(function()
			return if type(raw) == "string" then HttpService:JSONDecode(raw) else nil
		end)
		if not ok or type(list) ~= "table" then
			panel.Visible = false
			return
		end
		panel.Visible = #list > 0 and player:GetAttribute("BuildMode") ~= true
		for i, quest in ipairs(list :: { any }) do
			local r = row(i)
			r.Label.Text = string.format("%s  (%d/%d)", tostring(quest.T), quest.P or 0, quest.G or 1)
			local ratio = math.clamp((quest.P or 0) / math.max(quest.G or 1, 1), 0, 1)
			UiTheme.Tween(r.Fill, 0.35, { Size = UDim2.fromScale(ratio, 1) })
			r.Fill.BackgroundColor3 = if ratio >= 0.75 then Colors.Gold else Colors.Accent
			r.Box.Visible = true
		end
		for i = #list + 1, #rows do
			rows[i].Box.Visible = false
		end
		refreshHeader()
	end

	-- Défi réussi : éclair doré sur le panneau.
	local lastDone = player:GetAttribute("QuestsDone")
	player:GetAttributeChangedSignal("QuestsDone"):Connect(function()
		local done = player:GetAttribute("QuestsDone")
		if type(done) == "number" and (type(lastDone) ~= "number" or done > lastDone) then
			SfxController.Play(if done % CHEST_EVERY == 0 then "Chest" else "Quest")
			stroke.Color = Colors.Gold
			stroke.Transparency = 0
			UiTheme.Pop(header, 1.35, 0.35) -- pas le panneau : son UIScale sert à BindScale
			UiTheme.Tween(stroke, 1.2, { Transparency = 0.5 })
			task.delay(1.2, function()
				stroke.Color = Colors.Border
			end)
		end
		lastDone = done
		refreshHeader()
	end)
	for _, attribute in ipairs({ "Quests", "BuildMode" }) do
		player:GetAttributeChangedSignal(attribute):Connect(refresh)
	end
	player:GetAttributeChangedSignal("DailyStreak"):Connect(refreshHeader)

	-- Événement du monde en cours (WorldEventService) : bandeau en tête du panneau, compte à rebours.
	local eventLabel = UiTheme.Label(panel, Enum.Font.GothamBold, 12, Colors.Text)
	eventLabel.Size = UDim2.new(1, 0, 0, 0)
	eventLabel.AutomaticSize = Enum.AutomaticSize.Y
	eventLabel.TextWrapped = true
	eventLabel.RichText = true
	eventLabel.LayoutOrder = -1
	eventLabel.Visible = false
	local eventToken = 0
	local function refreshEvent()
		eventToken += 1
		local token = eventToken
		local def = WorldEvents.Get(workspace:GetAttribute("WorldEvent"))
		eventLabel.Visible = def ~= nil
		if not def then
			return
		end
		UiTheme.Pop(eventLabel, 1.25, 0.3)
		task.spawn(function()
			while token == eventToken do
				local endsAt = workspace:GetAttribute("WorldEventEndsAt")
				local left = math.max(0, math.floor((if type(endsAt) == "number" then endsAt else 0) - workspace:GetServerTimeNow()))
				eventLabel.Text = string.format('<font color="#FFB347"><b>%s %s</b></font>  ⏳ %d:%02d\n<font size="11">%s</font>', def.Icon, def.Name, left // 60, left % 60, def.Tip)
				task.wait(1)
			end
		end)
	end
	workspace:GetAttributeChangedSignal("WorldEvent"):Connect(refreshEvent)
	refreshEvent()

	-- Quête de maîtrise en cours (permanente, ProgressionService) sous les défis.
	local mastery = UiTheme.Label(panel, Enum.Font.GothamBold, 12, Colors.Gold)
	mastery.LayoutOrder = 100
	mastery.Size = UDim2.new(1, 0, 0, 0)
	mastery.AutomaticSize = Enum.AutomaticSize.Y
	mastery.TextWrapped = true
	local lastRank = player:GetAttribute("MasteryRank")
	local function refreshMastery()
		local rank = player:GetAttribute("MasteryRank")
		if type(rank) ~= "number" then
			mastery.Text = ""
			return
		end
		local quest = MasteryQuests.LIST[rank + 1]
		if not quest then
			mastery.Text = string.format("🏅 Maîtrise %d/%d : LÉGENDE accomplie !", rank, #MasteryQuests.LIST)
		else
			local raw = player:GetAttribute("MasteryProgress")
			local value, goal = MasteryQuests.Display(quest, if type(raw) == "number" then raw else 0)
			mastery.Text = string.format("🏅 Maîtrise %d/%d : %s (%d/%d)\n   → %s", rank, #MasteryQuests.LIST, quest.Text, value, goal, quest.Reward)
		end
		if type(lastRank) == "number" and rank > lastRank then
			SfxController.Play("Chest")
			UiTheme.Pop(mastery, 1.3, 0.35)
		end
		lastRank = rank
	end
	for _, attribute in ipairs({ "MasteryRank", "MasteryProgress" }) do
		player:GetAttributeChangedSignal(attribute):Connect(refreshMastery)
	end
	refreshMastery()

	-- Objectifs quotidiens / hebdomadaire (ProgressionService, sauvegardés) + compte à rebours.
	local objectives = UiTheme.Label(panel, Enum.Font.GothamBold, 12, Colors.Text)
	objectives.LayoutOrder = 200
	objectives.Size = UDim2.new(1, 0, 0, 0)
	objectives.AutomaticSize = Enum.AutomaticSize.Y
	objectives.TextWrapped = true
	objectives.RichText = true
	local function countdown(endsAt: unknown): string
		local left = if type(endsAt) == "number" then math.max(0, endsAt - os.time()) else 0
		return if left >= 86400 then string.format("%d j", left // 86400) else string.format("%d h %02d", left // 3600, left % 3600 // 60)
	end
	local function refreshObjectives()
		local raw = player:GetAttribute("Objectives")
		local ok, data = pcall(function()
			return if type(raw) == "string" then HttpService:JSONDecode(raw) else nil
		end)
		if not ok or type(data) ~= "table" then
			objectives.Text = ""
			return
		end
		local daily = if type(data.D) == "table" then data.D else {}
		local done = 0
		for _, q in ipairs(daily) do
			done += if q.Done then 1 else 0
		end
		local lines = { string.format('<font color="#F5C044">📅 Aujourd\'hui %d/%d</font>  <font color="#9AAC9C">⏳ %s</font>', done, #daily, countdown(data.DayEnds)) }
		local function line(icon: string, q: any)
			table.insert(lines, if q.Done
				then string.format('<font color="#9AAC9C">✅ %s</font>', tostring(q.T))
				else string.format("%s %s (%d/%d)", icon, tostring(q.T), tonumber(q.P) or 0, tonumber(q.G) or 1))
		end
		for _, q in ipairs(daily) do
			line("▫", q)
		end
		for _, q in ipairs(if type(data.W) == "table" then data.W else {}) do
			table.insert(lines, string.format('<font color="#F5C044">🏆 Semaine</font>  <font color="#9AAC9C">⏳ %s</font>', countdown(data.WeekEnds)))
			line("▫", q)
		end
		objectives.Text = table.concat(lines, "\n")
	end
	player:GetAttributeChangedSignal("Objectives"):Connect(refreshObjectives)
	refreshObjectives()
	task.spawn(function() -- compte à rebours (1 mise à jour par minute)
		while true do
			task.wait(60)
			refreshObjectives()
		end
	end)
	refresh()
end

return QuestTrackerView
