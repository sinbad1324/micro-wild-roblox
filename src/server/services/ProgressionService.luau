--!strict
-- ProgressionService.luau
-- Points d'Évolution (PE), classement PvP (leaderstats) et Mutations rares / skins (GDD §2 étape 4,
-- §9 étape 4). Persisté via DataStore ; toute erreur DataStore est absorbée (Studio sans accès API,
-- quota...) : on joue alors sans sauvegarde plutôt que de bloquer le serveur.

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local DataStoreService = game:GetService("DataStoreService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local InsectBodyPlans = require(ReplicatedStorage.shared.InsectBodyPlans)
local InsectData = require(ReplicatedStorage.shared.InsectData)
local Genetics = require(ReplicatedStorage.shared.Genetics)
local Objectives = require(ReplicatedStorage.shared.Objectives)
local SeasonZones = require(ReplicatedStorage.shared.SeasonZones)
local EvolutionTraits = require(ReplicatedStorage.shared.EvolutionTraits)
local MasteryQuests = require(ReplicatedStorage.shared.MasteryQuests)
local Remotes = require(ReplicatedStorage.shared.Remotes)
local Bosses = require(ReplicatedStorage.shared.Bosses)
local Difficulty = require(ReplicatedStorage.shared.Difficulty)
local AccountRank = require(ReplicatedStorage.shared.AccountRank)
local GrowthAndNestService = require(ServerScriptService.services.GrowthAndNestService)
local EvolutionDomain = require(ServerScriptService.domain.EvolutionDomain)

local ProgressionService = {}

type Profile = {
	EvolutionPoints: number,
	Kills: number,
	Deaths: number,
	Mutations: { [string]: boolean },
	ReachedAdult: boolean, -- a atteint l'âge adulte au moins une fois (débloque "Être une Maman")
	-- Récompense quotidienne : série de jours consécutifs (jour = os.time() // 86400, UTC).
	DailyStreak: number,
	LastDailyDay: number,
	-- Records de vie (à battre) : affichés sur l'écran de mort.
	BestLevel: number,
	BestLifeSeconds: number,
	BestLifeKills: number,
	-- Quêtes de maîtrise (MasteryQuests) : compteurs cumulés sur toutes les vies.
	Mastery: { [string]: number },
	-- Nid de rattachement (id stable d'un nid PNJ permanent, négatif) et dernier rôle ("Maman" / "Bebe").
	HomeNestId: number?,
	LastRole: string?,
	Difficulty: string?, -- dernier mode choisi (shared/Difficulty), proposé par défaut au spawn
	-- Codex (en plus de Mutations) : formes adultes obtenues, combinaisons, espèces menées à l'âge adulte.
	Morphs: { [string]: boolean },
	Combos: { [string]: boolean },
	Species: { [string]: boolean },
	Bosses: { [string]: boolean }, -- boss vaincus (shared/Bosses)
	Collections: { [string]: boolean }, -- onglets du Codex complétés (fin de jeu)
	-- Objectifs quotidiens / hebdomadaires (Objectives) : période en cours.
	Daily: Objectives.Period?,
	Weekly: Objectives.Period?,
}

-- Fin de jeu : compléter un onglet entier du Codex débloque une collection (récompense unique).
-- Clé = champ du Codex, valeur = (nom affiché, ids à découvrir).
local function speciesIds(): { string }
	local ids = {}
	for id, info in pairs(InsectData) do
		if info.Category ~= "Animal" then
			table.insert(ids, id)
		end
	end
	return ids
end
local function idsOf(list: { any }): { string }
	local ids = {}
	for _, entry in ipairs(list) do
		table.insert(ids, entry.Id)
	end
	return ids
end
local COLLECTIONS: { [string]: { Name: string, Ids: { string } } } = {
	Species = { Name = "Naturaliste (toutes les espèces adultes)", Ids = speciesIds() },
	Morphs = { Name = "Métamorphoses (toutes les formes adultes)", Ids = idsOf(Genetics.MORPHS) },
	Mutations = { Name = "Généticien (toutes les mutations)", Ids = InsectBodyPlans.MutationOrder },
	Combos = { Name = "Alchimiste (toutes les variantes)", Ids = idsOf(Genetics.COMBOS) },
	Bosses = { Name = "Tueur de légendes (tous les boss)", Ids = Bosses.Order },
}

-- Ensembles du Codex : nom du champ -> id valide ?
local CODEX_SETS: { [string]: (string) -> boolean } = {
	Mutations = function(id) return InsectBodyPlans.Mutations[id] ~= nil end,
	Morphs = function(id) return Genetics.GetMorph(id) ~= nil end,
	Combos = function(id) return Genetics.GetCombo(id) ~= nil end,
	Species = function(id) return InsectData[id] ~= nil end,
	Bosses = function(id) return Bosses.Defs[id] ~= nil end,
	Collections = function(id) return COLLECTIONS[id] ~= nil end,
}

local DAILY_BASE_POINTS = 50 -- x jour de série (plafonné à 7)
local DAILY_STREAK_CAP = 7

local STORE_NAME = "MicroWild_Profile_v1"
-- Déblocage du spawn "Être une Maman" : adulte une fois OU ce nombre de PE.
local MOTHER_SPAWN_MIN_POINTS = 500
local AUTOSAVE_SECONDS = 120
local STAGE_POINTS = 20
local MOTHER_POINTS_PER_CHILD_STAGE = 15

local store: DataStore? = nil
local profiles: { [Player]: Profile } = {}
-- Vrai si le chargement a échoué : on ne sauvegarde JAMAIS par-dessus des données qu'on n'a pas lues.
local loadFailed: { [Player]: boolean } = {}
-- Choix de nid/rôle faits avant la fin du chargement du profil : appliqués au profil une fois chargé.
local pendingNestPref: { [Player]: { HomeNestId: number?, LastRole: string? } } = {}

local function newProfile(): Profile
	return {
		EvolutionPoints = 0, Kills = 0, Deaths = 0, Mutations = {}, ReachedAdult = false,
		DailyStreak = 0, LastDailyDay = 0, BestLevel = 0, BestLifeSeconds = 0, BestLifeKills = 0,
		Mastery = {}, Morphs = {}, Combos = {}, Species = {}, Bosses = {}, Collections = {},
	}
end

-- Id de nid sauvegardable : entier fini négatif (ids des nids PNJ), sinon nil.
local function validHomeNestId(value: unknown): number?
	if typeof(value) == "number" and value < 0 and value > -math.huge and math.floor(value) == value then
		return value
	end
	return nil
end

local function validRole(value: unknown): string?
	return if value == "Maman" or value == "Bebe" then value :: string else nil
end

local function sanitize(raw: unknown): Profile
	local profile = newProfile()
	if typeof(raw) ~= "table" then
		return profile
	end
	local data = raw :: { [string]: any }
	profile.HomeNestId = validHomeNestId(data.HomeNestId)
	profile.LastRole = validRole(data.LastRole)
	profile.Difficulty = if Difficulty.IsValid(data.Difficulty) then data.Difficulty :: string else nil
	if typeof(data.EvolutionPoints) == "number" then
		profile.EvolutionPoints = math.max(0, math.floor(data.EvolutionPoints))
	end
	if typeof(data.Kills) == "number" then
		profile.Kills = math.max(0, math.floor(data.Kills))
	end
	if typeof(data.Deaths) == "number" then
		profile.Deaths = math.max(0, math.floor(data.Deaths))
	end
	profile.ReachedAdult = data.ReachedAdult == true
	for _, field in ipairs({ "DailyStreak", "LastDailyDay", "BestLevel", "BestLifeSeconds", "BestLifeKills" }) do
		if typeof(data[field]) == "number" then
			(profile :: any)[field] = math.max(0, math.floor(data[field]))
		end
	end
	if typeof(data.Mastery) == "table" then
		for kind, value in pairs(data.Mastery :: { [any]: any }) do
			if typeof(kind) == "string" and typeof(value) == "number" and value == value then
				profile.Mastery[kind] = math.max(0, math.floor(value))
			end
		end
	end
	profile.Daily = Objectives.Sanitize(data.Daily)
	profile.Weekly = Objectives.Sanitize(data.Weekly)
	for field, isValid in pairs(CODEX_SETS) do
		if typeof(data[field]) == "table" then
			for id, unlocked in pairs(data[field] :: { [any]: any }) do
				if typeof(id) == "string" and unlocked == true and isValid(id) then
					(profile :: any)[field][id] = true
				end
			end
		end
	end
	return profile
end

local function keyFor(player: Player): string
	return "u_" .. tostring(player.UserId)
end

local function loadProfile(player: Player): Profile
	if not store then
		return newProfile()
	end
	for attempt = 1, 3 do
		local ok, result = pcall(function()
			return (store :: DataStore):GetAsync(keyFor(player))
		end)
		if ok then
			return sanitize(result)
		end
		if attempt < 3 then
			task.wait(attempt)
		end
	end
	if player.Parent then
		loadFailed[player] = true
	end
	warn("[ProgressionService] Chargement du profil impossible pour " .. player.Name .. " : pas de sauvegarde cette session.")
	return newProfile()
end

local function saveProfile(player: Player)
	local profile = profiles[player]
	if not store or not profile or loadFailed[player] then
		return
	end
	for attempt = 1, 3 do
		-- UpdateAsync + fusion : tous les compteurs ne font que croître, donc on garde le max de
		-- chaque champ et l'union des mutations. Un serveur qui a lu une version périmée (joueur
		-- passé vite d'un serveur à l'autre) ne peut pas effacer la progression de l'autre.
		local ok = pcall(function()
			(store :: DataStore):UpdateAsync(keyFor(player), function(old: unknown)
				local stored = sanitize(old)
				local merged: { [string]: any } = {
					Version = 1,
					EvolutionPoints = math.max(stored.EvolutionPoints, profile.EvolutionPoints),
					Kills = math.max(stored.Kills, profile.Kills),
					Deaths = math.max(stored.Deaths, profile.Deaths),
					ReachedAdult = stored.ReachedAdult or profile.ReachedAdult, -- OU : ne se perd jamais
					BestLevel = math.max(stored.BestLevel, profile.BestLevel),
					BestLifeSeconds = math.max(stored.BestLifeSeconds, profile.BestLifeSeconds),
					BestLifeKills = math.max(stored.BestLifeKills, profile.BestLifeKills),
					-- La série peut retomber à 1 : on garde la version du jour le plus récent.
					DailyStreak = if profile.LastDailyDay >= stored.LastDailyDay then profile.DailyStreak else stored.DailyStreak,
					LastDailyDay = math.max(stored.LastDailyDay, profile.LastDailyDay),
					-- Préférences (pas des compteurs) : la valeur de la session gagne (dernière écriture).
					HomeNestId = profile.HomeNestId,
					LastRole = profile.LastRole,
					Difficulty = profile.Difficulty,
				}
				merged.Daily = Objectives.Merge(stored.Daily, profile.Daily)
				merged.Weekly = Objectives.Merge(stored.Weekly, profile.Weekly)
				-- Ensembles du Codex (mutations, formes, combinaisons, espèces) : union, rien ne se perd.
				for field in pairs(CODEX_SETS) do
					local union = table.clone((stored :: any)[field])
					for id in pairs((profile :: any)[field]) do
						union[id] = true
					end
					merged[field] = union
				end
				-- Compteurs de maîtrise : ne font que croître, on garde le max de chaque compteur.
				local mastery = table.clone(stored.Mastery)
				for kind, value in pairs(profile.Mastery) do
					mastery[kind] = math.max(mastery[kind] or 0, value)
				end
				merged.Mastery = mastery
				return merged
			end)
		end)
		if ok then
			return
		end
		if attempt < 3 then
			task.wait(attempt)
		end
	end
	warn("[ProgressionService] Sauvegarde échouée pour " .. player.Name)
end

local function refreshLeaderstats(player: Player)
	local profile = profiles[player]
	local leaderstats = player:FindFirstChild("leaderstats")
	if not profile or not leaderstats then
		return
	end
	local kills = leaderstats:FindFirstChild("Kills") :: IntValue?
	local points = leaderstats:FindFirstChild("PE") :: IntValue?
	if kills then
		kills.Value = profile.Kills
	end
	if points then
		points.Value = profile.EvolutionPoints
	end
	player:SetAttribute("EvolutionPoints", profile.EvolutionPoints)
	player:SetAttribute("Kills", profile.Kills)
	-- Niveau de compte (shared/AccountRank) : toast à chaque palier franchi pendant la session.
	local level = AccountRank.Level(profile.EvolutionPoints)
	local previous = player:GetAttribute("AccountLevel")
	player:SetAttribute("AccountLevel", level)
	if type(previous) == "number" and level > previous then
		local title, oldTitle = AccountRank.Title(level), AccountRank.Title(previous)
		Remotes.Get("NotifyClient"):FireClient(player, string.format("🏅 Niveau de compte %d !%s  (XP +%.1f %%)", level,
			if title ~= oldTitle then " Nouveau titre : " .. title .. "." else "", AccountRank.XpBonus(level) * 100), "success")
	end
	-- Lu par le menu de spawn (option "Être une Maman" verrouillée/déverrouillée).
	player:SetAttribute("MotherSpawnUnlocked", profile.ReachedAdult or profile.EvolutionPoints >= MOTHER_SPAWN_MIN_POINTS)
	player:SetAttribute("MotherSpawnMinPoints", MOTHER_SPAWN_MIN_POINTS)
end

local function createLeaderstats(player: Player)
	local leaderstats = Instance.new("Folder")
	leaderstats.Name = "leaderstats"

	local kills = Instance.new("IntValue")
	kills.Name = "Kills"
	kills.Parent = leaderstats

	local points = Instance.new("IntValue")
	points.Name = "PE"
	points.Parent = leaderstats

	local stage = Instance.new("StringValue")
	stage.Name = "Stade"
	stage.Value = (player:GetAttribute("Stage") :: string?) or "Oeuf"
	stage.Parent = leaderstats
	player:GetAttributeChangedSignal("Stage"):Connect(function()
		stage.Value = (player:GetAttribute("Stage") :: string?) or "Oeuf"
	end)

	leaderstats.Parent = player
end

-- Renvoie les PE réellement crédités (après le multiplicateur du mode de difficulté).
function ProgressionService.AddEvolutionPoints(player: Player, amount: number): number
	local profile = profiles[player]
	if not profile or amount <= 0 then
		return 0
	end
	-- Plus le mode est dur, plus ça rapporte (shared/Difficulty).
	local gained = math.floor(amount * Difficulty.Get(player:GetAttribute("Difficulty")).Points)
	profile.EvolutionPoints += gained
	refreshLeaderstats(player)
	return gained
end

-- ============================================================
-- Expérience et niveaux (par vie) : chasser et manger font monter de niveau
-- ============================================================

-- XP nécessaire pour passer du niveau `level` au suivant : ~470 XP jusqu'au niveau 10 (plafond de
-- croissance >= COCON, voir EvolutionDomain.LARVA_TARGET_LEVEL), ~1750 XP jusqu'au niveau 20.
-- Rythme visé pour une larve tenue en laisse : ~25-30 XP/min de croissance passive (bien nourrie,
-- voir GROWING_XP_PER_SECOND) + bouchées (~2-8 XP) + défis (35 % d'un niveau) => niveau 10 en
-- ~11-13 min, puis cocon/mues jusqu'à l'âge adulte en ~1-2 min.
local function xpToNext(level: number): number
	return 20 + 8 * (level - 1)
end

-- Croissance "passive" d'un bébé éclos bien nourri (Faim et Soif >= 20) : la larve progresse même si
-- peu de nourriture pousse dans le rayon de sa laisse. XP de récompense (ne compte pas comme action).
-- Versée par paquets (l'attribut XP est entier et chaque gain affiche un "+N XP" côté client).
local GROWING_XP_TICK_SECONDS = 1
local GROWING_XP_PER_SECOND = 0.35
local GROWING_XP_GRANT = 5 -- ~1 paquet toutes les 15 s
local GROWING_MIN_STAT = 20
local growingXp: { [Player]: number } = {}

local function publishExperience(player: Player, level: number, xp: number)
	player:SetAttribute("Level", level)
	player:SetAttribute("XP", xp)
	player:SetAttribute("XPNext", if level >= EvolutionDomain.MAX_LEVEL then 0 else xpToNext(level))
end

-- Nombre d'ACTIONS par source pendant la vie (un kill = un dépôt = 1) : décide de la caste.
local xpBySource: { [Player]: { [string]: number } } = {}
-- os.time() de la naissance confirmée (choix d'espèce validé) : durée de vie pour Genetics.
local bornAt: { [Player]: number } = {}
-- Ressources rares mangées pendant la vie (champignons luminescents, WorldEventService).
local rareFood: { [Player]: number } = {}

-- `source` : chasse / manger / travail, pondéré par le mode de vie de l'espèce (EvolutionDomain)
-- et par les traits / la caste (EvolutionTraits).
-- `reward` = XP de récompense (défi...) : ne compte pas comme une action (caste, défis).
function ProgressionService.AddExperience(player: Player, amount: number, source: EvolutionDomain.XpSource, reward: boolean?)
	if amount <= 0 or player.Parent == nil then
		return
	end
	if not reward then
		local tally = xpBySource[player] or {}
		xpBySource[player] = tally
		tally[source] = (tally[source] or 0) + 1
		ProgressionService.ActionHook(player, source, 1)
	end
	amount *= EvolutionDomain.XpMultiplier((player:GetAttribute("Species") :: string?) or "", source)
	amount *= 1 + EvolutionTraits.Totals(player).Xp
	local level = EvolutionDomain.GetLevel(player)
	if level >= EvolutionDomain.MAX_LEVEL then
		return
	end
	local xp = ((player:GetAttribute("XP") :: number?) or 0) + amount
	local gained = 0
	while level < EvolutionDomain.MAX_LEVEL and xp >= xpToNext(level) do
		xp -= xpToNext(level)
		level += 1
		gained += 1
		-- Paliers de branche : un trait à choisir (EvolutionChoiceController côté client).
		if table.find(EvolutionTraits.BRANCH_LEVELS, level) then
			player:SetAttribute("PendingTraitChoices", ((player:GetAttribute("PendingTraitChoices") :: number?) or 0) + 1)
			Remotes.Get("NotifyClient"):FireClient(player, "🧬 Nouvelle évolution disponible : choisissez un trait !", "info")
		end
	end
	if level >= EvolutionDomain.MAX_LEVEL then
		xp = 0
	end
	publishExperience(player, level, math.floor(xp))
	if gained > 0 then
		ProgressionService.ActionHook(player, "Niveau", level)
		EvolutionDomain.ApplyLevel(player)
		Remotes.Get("NotifyClient"):FireClient(
			player,
			if level >= EvolutionDomain.MAX_LEVEL
				then string.format("⭐ Niveau %d (max) ! Vous êtes au sommet de votre espèce.", level)
				else string.format("⭐ Niveau %d ! Plus grand, plus fort, plus rapide.", level),
			"info"
		)
	end
end

-- Nouvelle vie : retour au niveau 1.
-- Fin de vie : bilan + records battus (attribut "LastLife", JSON lu par l'écran de mort).
local function closeLife(player: Player)
	local startedAt = player:GetAttribute("LifeStartedAt")
	local profile = profiles[player]
	if type(startedAt) ~= "number" or not profile then
		return
	end
	local summary = {
		Level = EvolutionDomain.GetLevel(player),
		Seconds = math.floor(os.time() - startedAt),
		Kills = (xpBySource[player] or {}).Chasse or 0,
		Records = {} :: { string },
		BestLevel = 0,
		BestSeconds = 0,
		BestKills = 0,
	}
	local function beat(field: string, value: number, label: string)
		if value > (profile :: any)[field] then
			if (profile :: any)[field] > 0 then
				table.insert(summary.Records, label)
			end
			(profile :: any)[field] = value
		end
	end
	beat("BestLevel", summary.Level, "Niveau")
	beat("BestLifeSeconds", summary.Seconds, "Survie")
	beat("BestLifeKills", summary.Kills, "Chasse")
	summary.BestLevel, summary.BestSeconds, summary.BestKills = profile.BestLevel, profile.BestLifeSeconds, profile.BestLifeKills
	player:SetAttribute("LastLife", HttpService:JSONEncode(summary))
end

-- Remplacé au démarrage (QuestService) : action de jeu ("Chasse"/"Manger"/"Travail"/"Niveau"...).
function ProgressionService.ActionHook(_player: Player, _kind: string, _amount: number) end

-- ============================================================
-- Quêtes de maîtrise : bonus permanents (MasteryQuests, appliqués par EvolutionTraits.Totals)
-- ============================================================

-- Attributs lus par le HUD (quête en cours) et par EvolutionTraits (bonus des quêtes accomplies).
local function publishMastery(player: Player, profile: Profile)
	local rank = MasteryQuests.RankFor(profile.Mastery)
	player:SetAttribute("MasteryRank", rank)
	local current = MasteryQuests.LIST[rank + 1]
	player:SetAttribute("MasteryProgress", if current then profile.Mastery[current.Kind] or 0 else nil)
	return rank
end

-- ============================================================
-- Objectifs quotidiens (3) et hebdomadaire (1) : sauvegardés, renouvelés à minuit / lundi UTC
-- ============================================================

-- Période à jour (nouvelle si le jour / la semaine a changé). Renvoie vrai si renouvelée.
local function ensureObjectives(player: Player, profile: Profile): boolean
	local now = os.time()
	local renewed = false
	local day, week = Objectives.DayId(now), Objectives.WeekId(now)
	if not profile.Daily or profile.Daily.Id ~= day then
		profile.Daily = Objectives.NewPeriod(Objectives.DAILY_POOL, Objectives.DAILY_COUNT, day, player.UserId)
		renewed = true
	end
	if not profile.Weekly or profile.Weekly.Id ~= week then
		profile.Weekly = Objectives.NewPeriod(Objectives.WEEKLY_POOL, 1, week, player.UserId)
		renewed = true
	end
	return renewed
end

-- Attribut "Objectives" (JSON { D = {{T, P, G, Done}}, W = {...}, DayEnds, WeekEnds }) lu par QuestTrackerView.
local function publishObjectives(player: Player, profile: Profile)
	local function rows(period: Objectives.Period?, pool: { Objectives.Def })
		local list = {}
		for _, quest in ipairs(if period then period.Quests else {}) do
			local text, progress, goal = Objectives.Describe(pool, quest)
			table.insert(list, { T = text, P = progress, G = goal, Done = quest.D })
		end
		return list
	end
	local now = os.time()
	player:SetAttribute("Objectives", HttpService:JSONEncode({
		D = rows(profile.Daily, Objectives.DAILY_POOL),
		W = rows(profile.Weekly, Objectives.WEEKLY_POOL),
		DayEnds = (Objectives.DayId(now) + 1) * 86400,
		WeekEnds = ((Objectives.WeekId(now) + 1) * 7 - 3) * 86400,
	}))
end

local function recordObjectives(player: Player, profile: Profile, kind: string, amount: number)
	local renewed = ensureObjectives(player, profile)
	local daily, weekly = profile.Daily :: Objectives.Period, profile.Weekly :: Objectives.Period
	local wasAllDone = Objectives.AllDone(daily)
	local doneDaily = Objectives.Record(daily, kind, amount)
	local doneWeekly = Objectives.Record(weekly, kind, amount)
	local notifyRemote = Remotes.Get("NotifyClient")
	for _, index in ipairs(doneDaily) do
		ProgressionService.AddEvolutionPoints(player, Objectives.DAILY_POINTS)
		notifyRemote:FireClient(player, string.format("📅 Objectif du jour : %s  +%d PE", (Objectives.Describe(Objectives.DAILY_POOL, daily.Quests[index])), Objectives.DAILY_POINTS), "info")
	end
	if not wasAllDone and Objectives.AllDone(daily) then
		ProgressionService.AddEvolutionPoints(player, Objectives.DAILY_BONUS)
		notifyRemote:FireClient(player, string.format("🌟 Tous les objectifs du jour ! +%d PE bonus. Revenez demain !", Objectives.DAILY_BONUS), "info")
	end
	for _, index in ipairs(doneWeekly) do
		ProgressionService.AddEvolutionPoints(player, Objectives.WEEKLY_POINTS)
		notifyRemote:FireClient(player, string.format("🏆 DÉFI DE LA SEMAINE : %s  +%d PE !", (Objectives.Describe(Objectives.WEEKLY_POOL, weekly.Quests[index])), Objectives.WEEKLY_POINTS), "info")
	end
	-- Republie seulement si quelque chose a bougé (la survie arrive toutes les 5 s).
	local touched = renewed or #doneDaily > 0 or #doneWeekly > 0
	for _, quest in ipairs(daily.Quests) do
		touched = touched or quest.K == kind
	end
	for _, quest in ipairs(weekly.Quests) do
		touched = touched or quest.K == kind
	end
	if touched then
		publishObjectives(player, profile)
	end
end

function ProgressionService.RecordMastery(player: Player, kind: string, amount: number)
	local profile = profiles[player]
	if not profile or amount <= 0 then
		return
	end
	recordObjectives(player, profile, kind, amount)
	local before = MasteryQuests.RankFor(profile.Mastery)
	local value = profile.Mastery[kind] or 0
	profile.Mastery[kind] = if MasteryQuests.MAX_KINDS[kind] then math.max(value, math.floor(amount)) else value + math.floor(amount)
	local after = publishMastery(player, profile)
	for rank = before + 1, after do
		local quest = MasteryQuests.LIST[rank]
		ProgressionService.AddEvolutionPoints(player, quest.Points)
		Remotes.Get("NotifyClient"):FireClient(
			player,
			string.format("🏅 Maîtrise %d accomplie : %s → %s (permanent) +%d PE", rank, quest.Text, quest.Reward, quest.Points),
			"info"
		)
	end
	if after > before then
		EvolutionDomain.ApplyLevel(player) -- vie / vitesse recalculées avec le nouveau bonus
	end
end

-- Récompense quotidienne : série de jours consécutifs, plafonnée à 7 jours.
local function claimDaily(player: Player, profile: Profile)
	local today = os.time() // 86400
	if profile.LastDailyDay >= today then
		player:SetAttribute("DailyStreak", profile.DailyStreak)
		return
	end
	profile.DailyStreak = if profile.LastDailyDay == today - 1 then profile.DailyStreak + 1 else 1
	profile.LastDailyDay = today
	local points = DAILY_BASE_POINTS * math.min(profile.DailyStreak, DAILY_STREAK_CAP)
	-- Sans le multiplicateur de difficulté : le mode se change librement dans le menu de spawn, où
	-- cette récompense tombe (sinon : choisir Ultime, encaisser, repasser en Facile).
	profile.EvolutionPoints += points
	refreshLeaderstats(player)
	player:SetAttribute("DailyStreak", profile.DailyStreak)
	Remotes.Get("NotifyClient"):FireClient(
		player,
		string.format("🔥 Série de %d jour(s) ! +%d PE. Revenez demain pour plus%s", profile.DailyStreak, points,
			if profile.DailyStreak < DAILY_STREAK_CAP then string.format(" (+%d PE)", DAILY_BASE_POINTS * (profile.DailyStreak + 1)) else " !"),
		"info"
	)
end

function ProgressionService.ResetExperience(player: Player)
	closeLife(player)
	publishExperience(player, 1, 0)
	player:SetAttribute("LifeStartedAt", os.time()) -- après le niveau 1 : QuestService retire alors ses défis de niveau
	player:SetAttribute("GrowthBlocked", nil)
	-- Branches et caste sont propres à une vie.
	for id in pairs(EvolutionTraits.All()) do
		player:SetAttribute("Trait_" .. id, nil)
	end
	player:SetAttribute("PendingTraitChoices", nil)
	player:SetAttribute("Caste", nil)
	player:SetAttribute("RoyalJelly", nil)
	player:SetAttribute("Morph", nil)
	player:SetAttribute("Combo", nil)
	player:SetAttribute("HeritageMutation", nil) -- reposé à la naissance (SpawnMenuNetworkService)
	-- Forme homme-insecte propre à une vie : effacée AVANT ApplyLevel (bonus de vie/vitesse retirés) ;
	-- la minuterie de retour de TransformService devient sans effet (jeton invalidé).
	player:SetAttribute("CanTransform", nil)
	player:SetAttribute("Transformed", nil)
	player:SetAttribute("TransformEndsAt", nil)
	player:SetAttribute("TransformCooldownUntil", nil)
	xpBySource[player] = nil
	rareFood[player] = nil
	EvolutionDomain.ApplyLevel(player)
end

-- Champignon luminescent mangé (FoodService) : condition de la mutation Mycélienne + objectifs.
function ProgressionService.RecordRareFood(player: Player)
	rareFood[player] = (rareFood[player] or 0) + 1
	ProgressionService.ActionHook(player, "RareFood", 1)
end

-- Choix d'un trait de branche : validé (choix en attente, trait de SA branche).
local function onEvolutionChoice(player: Player, traitId: unknown)
	local pending = (player:GetAttribute("PendingTraitChoices") :: number?) or 0
	if type(traitId) ~= "string" or pending <= 0 then
		return
	end
	local speciesId = (player:GetAttribute("Species") :: string?) or ""
	local chosen: EvolutionTraits.Trait? = nil
	for _, t in ipairs(EvolutionTraits.BranchFor(speciesId)) do
		if t.Id == traitId then
			chosen = t
		end
	end
	if not chosen then
		return
	end
	local key = "Trait_" .. chosen.Id
	player:SetAttribute(key, ((player:GetAttribute(key) :: number?) or 0) + 1)
	player:SetAttribute("PendingTraitChoices", if pending > 1 then pending - 1 else nil)
	EvolutionDomain.ApplyLevel(player)
	Remotes.Get("NotifyClient"):FireClient(player, string.format("%s Évolution : %s (%s)", chosen.Icon, chosen.Name, chosen.Description), "info")
end

-- Caste d'un insecte social, décidée par sa vie de larve (gelée royale) et ce qu'il a fait.
local function assignCaste(player: Player)
	local speciesId = (player:GetAttribute("Species") :: string?) or ""
	if not EvolutionTraits.IsSocial(speciesId) or player:GetAttribute("Caste") ~= nil then
		return
	end
	local tally = xpBySource[player] or {}
	-- Gelée royale : larve bien nourrie au nid, et une seule héritière Reine vivante par colonie.
	local familyId = player:GetAttribute("FamilyId")
	local heirExists = false
	for _, other in ipairs(Players:GetPlayers()) do
		if other ~= player and other:GetAttribute("FamilyId") == familyId and other:GetAttribute("Caste") == "Reine" and other:GetAttribute("IsMother") ~= true then
			heirExists = true
		end
	end
	local royal = not heirExists and ((player:GetAttribute("RoyalJelly") :: number?) or 0) >= EvolutionTraits.ROYAL_JELLY_FEEDINGS
	-- Sans colonie, on est une fondatrice solitaire (sinon personne ne pourrait jamais fonder).
	local caste = if royal or familyId == nil then "Reine"
		elseif (tally.Chasse or 0) > (tally.Travail or 0) then "Soldat"
		else "Ouvriere"
	player:SetAttribute("Caste", caste)
	EvolutionDomain.ApplyLevel(player)
	local info = EvolutionTraits.CASTES[caste]
	Remotes.Get("NotifyClient"):FireClient(player, string.format("%s Vous êtes devenu %s ! %s", info.Icon, info.Name, info.Description), "info")
end

function ProgressionService.RecordKill(attackerUserId: number?, victimName: string, victimIsGiant: boolean)
	if not attackerUserId then
		return
	end
	local attacker = Players:GetPlayerByUserId(attackerUserId)
	local profile = if attacker then profiles[attacker] else nil
	if not attacker or not profile then
		return
	end
	profile.Kills += 1
	ProgressionService.AddEvolutionPoints(attacker, if victimIsGiant then 400 else 40)
	ProgressionService.AddExperience(attacker, if victimIsGiant then 250 else 60, "Chasse")
	Remotes.Get("NotifyClient"):FireClient(attacker, "Vous avez tué " .. victimName .. " !", "info")
end

-- Validation serveur du spawn "Être une Maman" : (autorisé, raison du refus).
function ProgressionService.CanSpawnAsMother(player: Player): (boolean, string?)
	local profile = profiles[player]
	if not profile then
		return false, "Profil en cours de chargement, réessayez."
	end
	if profile.ReachedAdult or profile.EvolutionPoints >= MOTHER_SPAWN_MIN_POINTS then
		return true, nil
	end
	return false, string.format("Devenez adulte une fois ou atteignez %d PE pour naître Maman.", MOTHER_SPAWN_MIN_POINTS)
end

-- Nid de rattachement + dernier rôle (sauvegardés avec le profil). Profil pas encore chargé :
-- gardé en attente et appliqué au chargement (sinon le choix de cette session serait perdu).
function ProgressionService.SetNestPreference(player: Player, homeNestId: number?, role: string?)
	local pref = { HomeNestId = validHomeNestId(homeNestId), LastRole = validRole(role) }
	local profile = profiles[player]
	if profile then
		profile.HomeNestId = pref.HomeNestId
		profile.LastRole = pref.LastRole
	else
		pendingNestPref[player] = pref
	end
	player:SetAttribute("HomeNestId", pref.HomeNestId)
	player:SetAttribute("LastRole", pref.LastRole)
end

function ProgressionService.RecordDeath(player: Player)
	local profile = profiles[player]
	if profile then
		profile.Deaths += 1
	end
end

-- ============================================================
-- Codex : découvertes persistantes (silhouettes + indices côté client, CodexView)
-- ============================================================

-- Attribut "Codex" (JSON { Mutations = {ids}, Morphs = {ids}, Combos = {ids}, Species = {ids} }).
local function publishCodex(player: Player, profile: Profile)
	local data = {}
	for field in pairs(CODEX_SETS) do
		local ids = {}
		for id in pairs((profile :: any)[field]) do
			table.insert(ids, id)
		end
		data[field] = ids
	end
	player:SetAttribute("Codex", HttpService:JSONEncode(data))
end

-- Première découverte : enregistrée, récompensée selon la rareté. Renvoie les PE gagnés (0 = déjà
-- connue). `quiet` : pas de toast (la carte de métamorphose l'affiche déjà).
local function discover(player: Player, field: string, id: string, name: string, rarity: Genetics.Rarity, quiet: boolean?): number
	local profile = profiles[player]
	local set = profile and (profile :: any)[field] :: { [string]: boolean }
	if not profile or not set or set[id] then
		return 0
	end
	set[id] = true
	local info = Genetics.RARITIES[rarity]
	local gained = ProgressionService.AddEvolutionPoints(player, info.Points)
	-- Onglet complet : collection débloquée (une seule fois, sauvegardée comme le reste du Codex).
	local collection = COLLECTIONS[field]
	if collection and not profile.Collections[field] then
		local complete = true
		for _, needed in ipairs(collection.Ids) do
			if not set[needed] then
				complete = false
				break
			end
		end
		if complete then
			profile.Collections[field] = true
			local bonus = ProgressionService.AddEvolutionPoints(player, Genetics.RARITIES.Mythique.Points * 2)
			Remotes.Get("NotifyClient"):FireAllClients(
				string.format("🏆 %s a complété la collection %s ! (+%d PE)", player.DisplayName, collection.Name, bonus), "success")
		end
	end
	publishCodex(player, profile)
	ProgressionService.ActionHook(player, "Decouverte", 1)
	if not quiet then
		Remotes.Get("NotifyClient"):FireClient(
			player,
			string.format("📖 Codex : nouvelle découverte ! %s [%s] +%d PE  (touche J)", name, info.Name, gained),
			"info"
		)
	end
	return gained
end

-- Boss vaincu (WildInsectService) : entrée Légendaire du Codex à la première victoire.
function ProgressionService.DiscoverBoss(player: Player, bossId: string, name: string)
	discover(player, "Bosses", bossId, name, "Legendaire")
end

-- Ce qu'a été la vie jusqu'ici : décide de la forme adulte et des mutations méritées.
local function lifeContext(player: Player): Genetics.LifeContext
	local tally = xpBySource[player] or {}
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local position = root and root.Position
	-- Depuis la naissance confirmée (le temps passé dans le menu de spawn ne compte pas).
	local startedAt = bornAt[player] or player:GetAttribute("LifeStartedAt")
	local species = InsectData[(player:GetAttribute("Species") :: string?) or ""]
	local clock = Lighting.ClockTime
	return {
		Chasse = tally.Chasse or 0,
		Manger = tally.Manger or 0,
		Travail = tally.Travail or 0,
		Minutes = if type(startedAt) == "number" then (os.time() - startedAt) / 60 else math.huge,
		Zone = if position then SeasonZones.At(position) else "Printemps",
		Night = clock < 6 or clock > 19 or workspace:GetAttribute("WorldEvent") == "Eclipse", -- seuil de SurvivalService
		Rain = position ~= nil and SeasonZones.RainAt(position) > 0.15,
		Diet = if species then species.Diet else "Omnivore",
		RareFood = rareFood[player] or 0,
		Luck = Difficulty.Get(player:GetAttribute("Difficulty")).Luck,
		Heritage = player:GetAttribute("HeritageMutation") :: string?,
		Eclipse = workspace:GetAttribute("WorldEvent") == "Eclipse",
	}
end

-- Tirée à l'âge adulte. Une mutation obtenue est débloquée pour toujours (Codex, sauvegardée)
-- mais ne s'applique qu'à la vie en cours ; une nouvelle vie retire au sort.
function ProgressionService.RollMutation(player: Player, ctx: Genetics.LifeContext?): string?
	local chosen = Genetics.RollMutation(ctx or lifeContext(player), InsectBodyPlans.Mutations :: any, InsectBodyPlans.MutationOrder, math.random)
	player:SetAttribute("Mutation", chosen)
	return chosen
end

-- Forme adulte (irréversible pour cette vie) + mutation + combinaison, révélées d'un coup par la
-- carte de métamorphose du client (NotifyClient kind "reveal", JSON) au lieu d'une pluie de toasts.
local function resolveGenetics(player: Player)
	if player:GetAttribute("Morph") ~= nil then
		return -- irréversible : une seule forme (et une seule mutation) par vie
	end
	local ctx = lifeContext(player)
	local morphId = Genetics.ResolveMorph(ctx)
	local morph = Genetics.GetMorph(morphId) :: Genetics.Morph
	player:SetAttribute("Morph", morphId)
	local reveal: { [string]: any } = { Morph = morphId, New = {}, Points = 0 }
	local function found(field: string, id: string, name: string, rarity: Genetics.Rarity)
		local points = discover(player, field, id, name, rarity, true)
		if points > 0 then
			table.insert(reveal.New, id)
			reveal.Points += points
		end
	end
	found("Morphs", morphId, morph.Name, morph.Rarity)
	local speciesId = (player:GetAttribute("Species") :: string?) or ""
	local species = InsectData[speciesId]
	if species then
		found("Species", speciesId, species.Name, "Commun")
	end
	local mutationId = ProgressionService.RollMutation(player, ctx)
	if mutationId then
		local info = InsectBodyPlans.Mutations[mutationId]
		found("Mutations", mutationId, info.Name, info.Rarity)
		ProgressionService.ActionHook(player, "Mutation", 1)
	end
	local comboId = Genetics.ResolveCombo(morphId, mutationId)
	player:SetAttribute("Combo", comboId)
	local combo = Genetics.GetCombo(comboId)
	if combo then
		found("Combos", combo.Id, combo.Name, "Unique")
	end
	reveal.Mutation = mutationId
	reveal.Combo = comboId
	Remotes.Get("NotifyClient"):FireClient(player, HttpService:JSONEncode(reveal), "reveal")
	-- Objectifs (quotidiens / hebdo) : devenir adulte, obtenir une forme rare ou mieux.
	ProgressionService.ActionHook(player, "Adulte", 1)
	if Genetics.RARITIES[morph.Rarity].Rank >= Genetics.RARITIES.Rare.Rank then
		ProgressionService.ActionHook(player, "FormeRare", 1)
	end
end

-- Remplacé au démarrage pour reconstruire le corps 3D avec la mutation (évite un require).
function ProgressionService.MutationRolledHook(_player: Player) end

function ProgressionService.GetUnlockedMutationCount(player: Player): number
	local profile = profiles[player]
	if not profile then
		return 0
	end
	local count = 0
	for _ in pairs(profile.Mutations) do
		count += 1
	end
	return count
end

-- Choix du mode de difficulté : seulement dans le menu de spawn (verrouillé pendant une vie).
local lastDifficultyRequest: { [Player]: number } = {}
local function onSetDifficulty(player: Player, id: unknown)
	local now = os.clock()
	if now - (lastDifficultyRequest[player] or 0) < 0.3 then
		return
	end
	lastDifficultyRequest[player] = now
	if not Difficulty.IsValid(id) or player:GetAttribute("HasConfirmedSpawn") == true then
		return
	end
	player:SetAttribute("Difficulty", id)
	local profile = profiles[player]
	if profile then
		profile.Difficulty = id :: string
	end
end

local function onPlayerAdded(player: Player)
	player:GetAttributeChangedSignal("HasConfirmedSpawn"):Connect(function()
		bornAt[player] = if player:GetAttribute("HasConfirmedSpawn") == true then os.time() else nil
	end)
	publishExperience(player, 1, 0)
	player:SetAttribute("LifeStartedAt", os.time()) -- 1re vie : sinon aucun bilan à la 1re mort
	createLeaderstats(player)
	local profile = loadProfile(player)
	if not player.Parent then
		return -- parti pendant le chargement
	end
	profiles[player] = profile
	local pending = pendingNestPref[player]
	if pending then
		pendingNestPref[player] = nil
		profile.HomeNestId = pending.HomeNestId
		profile.LastRole = pending.LastRole
	end
	refreshLeaderstats(player)
	publishMastery(player, profile)
	publishCodex(player, profile)
	ensureObjectives(player, profile)
	publishObjectives(player, profile)
	-- Lus par SpawnMenuNetworkService (nid préféré) et le menu client (onglet Maman par défaut).
	player:SetAttribute("HomeNestId", profile.HomeNestId)
	player:SetAttribute("LastRole", profile.LastRole)
	if player:GetAttribute("Difficulty") == nil then -- pas déjà choisi pendant le chargement
		player:SetAttribute("Difficulty", profile.Difficulty or Difficulty.DEFAULT)
	end
	task.delay(6, function() -- après l'écran de chargement, pour qu'on voie la récompense
		if profiles[player] == profile then
			claimDaily(player, profile)
		end
	end)
end

function ProgressionService.Start()
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(STORE_NAME)
	end)
	if ok then
		store = result
	else
		warn("[ProgressionService] DataStore indisponible (accès API désactivé ?) : progression non sauvegardée.")
	end

	Players.PlayerAdded:Connect(onPlayerAdded)
	Remotes.Get("RequestEvolutionChoice").OnServerEvent:Connect(onEvolutionChoice)
	Remotes.Get("RequestSetDifficulty").OnServerEvent:Connect(onSetDifficulty)
	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(onPlayerAdded, player)
	end

	Players.PlayerRemoving:Connect(function(player)
		saveProfile(player)
		profiles[player] = nil
		loadFailed[player] = nil
		pendingNestPref[player] = nil
		xpBySource[player] = nil
		growingXp[player] = nil
		bornAt[player] = nil
		rareFood[player] = nil
		lastDifficultyRequest[player] = nil
	end)

	game:BindToClose(function()
		local pending = 0
		for player in pairs(profiles) do
			pending += 1
			task.spawn(function()
				saveProfile(player)
				pending -= 1
			end)
		end
		local deadline = os.clock() + 25
		while pending > 0 and os.clock() < deadline do
			task.wait(0.2)
		end
	end)

	task.spawn(function()
		while true do
			task.wait(GROWING_XP_TICK_SECONDS)
			for _, player in ipairs(Players:GetPlayers()) do
				local stage = player:GetAttribute("Stage")
				local hunger = (player:GetAttribute("Hunger") :: number?) or 0
				local thirst = (player:GetAttribute("Thirst") :: number?) or 0
				if (stage == "Larve" or stage == "Mue") and player:GetAttribute("HasConfirmedSpawn") == true
					and hunger >= GROWING_MIN_STAT and thirst >= GROWING_MIN_STAT then
					local pending = (growingXp[player] or 0) + GROWING_XP_PER_SECOND * GROWING_XP_TICK_SECONDS
					if pending >= GROWING_XP_GRANT then
						pending = 0
						local source = EvolutionDomain.MainXpSource((player:GetAttribute("Species") :: string?) or "") or "Manger"
						local ok, err = pcall(ProgressionService.AddExperience, player, GROWING_XP_GRANT, source, true)
						if not ok then
							warn("[ProgressionService] XP de croissance de " .. player.Name .. " : " .. tostring(err))
						end
					end
					growingXp[player] = pending
				end
			end
		end
	end)

	task.spawn(function()
		while true do
			task.wait(AUTOSAVE_SECONDS)
			for player in pairs(profiles) do
				task.spawn(saveProfile, player)
			end
		end
	end)

	-- Chaque nouveau stade rapporte des PE ; la Maman gagne aussi des PE quand ses enfants grandissent.
	GrowthAndNestService.StageChanged.Event:Connect(function(player: Player, newStage: string)
		-- Pas de PE pour l'éclosion (20 s après la naissance) : sinon reset = farm.
		if newStage ~= "Larve" then
			ProgressionService.AddEvolutionPoints(player, STAGE_POINTS)
		end
		-- La mutation rare se tire à l'âge adulte : il faut survivre pour la débloquer.
		if newStage == "Adulte" then
			assignCaste(player)
			local profile = profiles[player]
			if profile and not profile.ReachedAdult then
				profile.ReachedAdult = true
				refreshLeaderstats(player)
			end
			-- Forme adulte, mutation (méritée ou hasard), combinaison et Codex.
			resolveGenetics(player)
			EvolutionDomain.ApplyLevel(player) -- vie / vitesse avec les bonus génétiques
			local character = player.Character
			if player:GetAttribute("Mutation") ~= nil and character then
				ProgressionService.MutationRolledHook(player)
			end
		end
		local motherUserId = player:GetAttribute("OwnerNestUserId") :: number?
		local mother = if motherUserId then Players:GetPlayerByUserId(motherUserId) else nil
		-- Pas de prime à la Maman pour l'éclosion non plus : sinon rejoindre/mourir en boucle = farm.
		if mother and newStage ~= "Larve" then
			ProgressionService.AddEvolutionPoints(mother, MOTHER_POINTS_PER_CHILD_STAGE)
		end
	end)
end

return ProgressionService
