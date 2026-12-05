--!strict
-- Objectives.luau
-- Objectifs quotidiens (3, renouvelés chaque jour UTC) et hebdomadaire (1 défi difficile, renouvelé
-- le lundi UTC), sauvegardés avec le profil (ProgressionService). Ils se nourrissent des mêmes
-- actions que les défis et la maîtrise (ProgressionService.ActionHook -> QuestService.Record).
-- Tirage déterministe (joueur + période) : le même joueur voit les mêmes objectifs sur tous les
-- serveurs, et deux sauvegardes concurrentes se fusionnent proprement (Merge).
-- Pur (aucun service Roblox) : vérifié par tests/Objectives.selfcheck.luau.

export type Def = { Kind: string, Text: string, Goal: number }
-- Forme compacte sauvegardée : K = kind, G = objectif, P = progression, D = accompli (récompensé).
export type Quest = { K: string, G: number, P: number, D: boolean }
export type Period = { Id: number, Quests: { Quest } }

local Objectives = {}

Objectives.DAILY_COUNT = 3
Objectives.DAILY_POINTS = 150
Objectives.DAILY_BONUS = 300 -- les 3 du jour accomplies
Objectives.WEEKLY_POINTS = 1500

-- Kinds dont la valeur est un maximum atteint (et non une somme).
Objectives.MAX_KINDS = { Niveau = true }

Objectives.DAILY_POOL = {
	{ Kind = "Manger", Text = "Mangez %d fois", Goal = 40 },
	{ Kind = "Chasse", Text = "Chassez %d proies", Goal = 8 },
	{ Kind = "Ramasser", Text = "Ramassez %d matériaux", Goal = 25 },
	{ Kind = "Survie", Text = "Survivez %d minutes", Goal = 900 },
	{ Kind = "Defis", Text = "Réussissez %d défis", Goal = 6 },
	{ Kind = "Adulte", Text = "Devenez adulte %d fois", Goal = 1 },
	{ Kind = "Decouverte", Text = "Faites %d découverte au Codex", Goal = 1 },
	{ Kind = "Niveau", Text = "Atteignez le niveau %d", Goal = 12 },
	{ Kind = "Evenement", Text = "Survivez à %d événement du monde", Goal = 1 },
} :: { Def }

Objectives.WEEKLY_POOL = {
	{ Kind = "Adulte", Text = "Devenez adulte %d fois", Goal = 5 },
	{ Kind = "FormeRare", Text = "Obtenez %d formes adultes rares ou mieux", Goal = 2 },
	{ Kind = "Mutation", Text = "Obtenez %d mutations", Goal = 3 },
	{ Kind = "Chasse", Text = "Chassez %d proies", Goal = 70 },
	{ Kind = "Decouverte", Text = "Faites %d découvertes au Codex", Goal = 8 },
	{ Kind = "Survie", Text = "Survivez %d minutes (toutes vies)", Goal = 7200 },
	{ Kind = "RareFood", Text = "Mangez %d champignons luminescents (après un orage)", Goal = 3 },
	{ Kind = "Evenement", Text = "Survivez à %d événements du monde", Goal = 4 },
	{ Kind = "Boss", Text = "Vainquez %d boss (Codex : onglet Boss)", Goal = 1 },
} :: { Def }

function Objectives.DayId(t: number): number
	return t // 86400
end

-- Semaines commençant le lundi (le 1er janvier 1970 était un jeudi).
function Objectives.WeekId(t: number): number
	return (t // 86400 + 3) // 7
end

-- Petit générateur congruentiel : déterministe et identique partout (pas de Random Roblox).
local function lcg(seed: number): () -> number
	local state = seed % 2147483647
	if state <= 0 then
		state += 2147483646
	end
	return function()
		state = (state * 48271) % 2147483647
		return state
	end
end

-- `count` objectifs distincts tirés de `pool`, toujours les mêmes pour un même `seed`.
function Objectives.Generate(pool: { Def }, count: number, seed: number): { Quest }
	local nextValue = lcg(seed)
	local indices = {}
	for i = 1, #pool do
		indices[i] = i
	end
	local quests: { Quest } = {}
	for n = 1, math.min(count, #pool) do
		local pick = n + nextValue() % (#indices - n + 1)
		indices[n], indices[pick] = indices[pick], indices[n]
		local def = pool[indices[n]]
		table.insert(quests, { K = def.Kind, G = def.Goal, P = 0, D = false })
	end
	return quests
end

function Objectives.NewPeriod(pool: { Def }, count: number, id: number, userId: number): Period
	return { Id = id, Quests = Objectives.Generate(pool, count, id * 7919 + userId) }
end

-- Applique une action ; renvoie les indices des objectifs qui viennent d'être accomplis.
function Objectives.Record(period: Period, kind: string, amount: number): { number }
	local completed = {}
	for index, quest in ipairs(period.Quests) do
		if quest.K == kind and not quest.D then
			quest.P = if Objectives.MAX_KINDS[kind] then math.max(quest.P, amount) else quest.P + amount
			if quest.P >= quest.G then
				quest.P = quest.G
				quest.D = true
				table.insert(completed, index)
			end
		end
	end
	return completed
end

function Objectives.AllDone(period: Period): boolean
	for _, quest in ipairs(period.Quests) do
		if not quest.D then
			return false
		end
	end
	return #period.Quests > 0
end

-- Texte affiché (la survie est comptée en secondes, affichée en minutes) : (texte, progression, objectif).
function Objectives.Describe(pool: { Def }, quest: Quest): (string, number, number)
	local text = quest.K
	for _, def in ipairs(pool) do
		if def.Kind == quest.K then
			text = def.Text
		end
	end
	if quest.K == "Survie" then
		return string.format(text, quest.G // 60), quest.P // 60, quest.G // 60
	end
	return string.format(text, quest.G), quest.P, quest.G
end

-- Période sauvegardée -> Period valide, ou nil (données absentes / corrompues).
function Objectives.Sanitize(raw: unknown): Period?
	if type(raw) ~= "table" then
		return nil
	end
	local data = raw :: { [string]: any }
	if type(data.Id) ~= "number" or type(data.Quests) ~= "table" then
		return nil
	end
	local quests: { Quest } = {}
	for _, q: any in ipairs(data.Quests :: { any }) do
		if type(q) == "table" and type(q.K) == "string" and type(q.G) == "number" and type(q.P) == "number" and q.G > 0 then
			table.insert(quests, { K = q.K, G = math.floor(q.G), P = math.clamp(math.floor(q.P), 0, math.floor(q.G)), D = q.D == true })
		end
	end
	return { Id = math.floor(data.Id), Quests = quests }
end

-- Fusion de deux sauvegardes : la période la plus récente gagne ; même période = progression max.
function Objectives.Merge(a: Period?, b: Period?): Period?
	if not a or not b then
		return a or b
	end
	if a.Id ~= b.Id then
		return if a.Id > b.Id then a else b
	end
	local merged: Period = { Id = a.Id, Quests = {} }
	for index, qa in ipairs(a.Quests) do
		local qb = b.Quests[index]
		if qb and qb.K == qa.K then
			table.insert(merged.Quests, { K = qa.K, G = qa.G, P = math.max(qa.P, qb.P), D = qa.D or qb.D })
		else
			table.insert(merged.Quests, qa)
		end
	end
	return merged
end

return Objectives
