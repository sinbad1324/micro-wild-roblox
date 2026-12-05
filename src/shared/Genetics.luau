--!strict
-- Genetics.luau
-- Génétique et découverte (docs/REFONTE_EVOLUTION.md, phase 1) :
--   * RARETÉS : 8 paliers communs aux mutations, formes adultes, combinaisons et entrées du Codex.
--   * FORMES ADULTES : décidées UNE fois à l'âge adulte par la vie de larve menée (régime, chasse,
--     travail, vitesse de croissance, zone de saison, nuit, pluie). Irréversibles pour la vie.
--   * COMBINAISONS : forme adulte + mutation précises => variante unique (bonus en plus).
--   * Les mutations elles-mêmes sont définies dans InsectBodyPlans.Mutations (visuel + effets) et
--     tirées par Genetics.RollMutation.
-- Pur (aucun service Roblox) : vérifié par tests/Genetics.selfcheck.luau.

export type Bonus = { Damage: number?, Armor: number?, Speed: number?, Health: number?, Xp: number? }

-- Ce qu'a été la vie jusqu'à l'âge adulte (construit par ProgressionService).
export type LifeContext = {
	Chasse: number, -- proies tuées
	Manger: number, -- bouchées
	Travail: number, -- chargements / blocs pour le nid
	Minutes: number, -- durée de la vie (naissance -> adulte)
	Zone: string, -- zone de saison de la métamorphose : "Printemps" | "Ete" | "Automne" | "Hiver"
	Night: boolean,
	Rain: boolean,
	Diet: string, -- "Herbivore" | "Carnivore" | "Omnivore"
	RareFood: number, -- champignons luminescents mangés (après un orage)
	Eclipse: boolean, -- métamorphose pendant une éclipse (WorldEventService)
	Luck: number, -- × chance des mutations (mode de difficulté, shared/Difficulty)
	Heritage: string?, -- mutation de la mère joueuse (hérédité) : chance x HERITAGE_MULT
}

export type Rarity = "Commun" | "PeuCommun" | "Rare" | "Epique" | "Legendaire" | "Mythique" | "Secret" | "Unique"
export type RarityInfo = { Rank: number, Name: string, Rgb: { number }, Points: number }

export type Morph = {
	Id: string,
	Name: string,
	Rarity: Rarity,
	Description: string,
	Hint: string, -- affiché dans le Codex tant que la forme est inconnue
	Bonus: Bonus,
	Check: (LifeContext) -> boolean,
}

export type Combo = { Id: string, Name: string, Morph: string, Mutation: string, Description: string, Hint: string, Bonus: Bonus }

-- Ce que RollMutation lit d'une mutation (InsectBodyPlans.MutationInfo en a davantage).
export type MutationRoll = { Chance: number, Rarity: Rarity, Check: ((LifeContext) -> boolean)? }

local Genetics = {}

-- Points = PE gagnés à la première découverte (Codex).
Genetics.RARITIES = {
	Commun = { Rank = 1, Name = "Commun", Rgb = { 176, 182, 172 }, Points = 25 },
	PeuCommun = { Rank = 2, Name = "Peu commun", Rgb = { 108, 224, 118 }, Points = 50 },
	Rare = { Rank = 3, Name = "Rare", Rgb = { 78, 160, 255 }, Points = 100 },
	Epique = { Rank = 4, Name = "Épique", Rgb = { 178, 102, 255 }, Points = 200 },
	Legendaire = { Rank = 5, Name = "Légendaire", Rgb = { 255, 160, 40 }, Points = 400 },
	Mythique = { Rank = 6, Name = "Mythique", Rgb = { 255, 80, 140 }, Points = 800 },
	Secret = { Rank = 7, Name = "Secret", Rgb = { 60, 240, 210 }, Points = 1000 },
	Unique = { Rank = 8, Name = "Unique", Rgb = { 255, 236, 150 }, Points = 1500 },
} :: { [Rarity]: RarityInfo }

-- Couleur d'une rareté (construite à la demande : le module reste testable hors Roblox).
function Genetics.Color(rarity: Rarity): Color3
	local rgb = Genetics.RARITIES[rarity].Rgb
	return Color3.fromRGB(rgb[1], rgb[2], rgb[3])
end

local function morph(id: string, name: string, rarity: Rarity, description: string, hint: string, bonus: Bonus, check: (LifeContext) -> boolean): Morph
	return { Id = id, Name = name, Rarity = rarity, Description = description, Hint = hint, Bonus = bonus, Check = check }
end

-- Ordre de résolution : la plus rare dont la condition est remplie l'emporte. "Sauvage" ferme la liste.
Genetics.MORPHS = {
	morph("Primordiale", "Forme primordiale", "Secret",
		"Une lignée oubliée ressurgit. +10 % dégâts, +10 % vie, +6 % vitesse, -4 % dégâts reçus.",
		"On dit qu'elle naît sous la pluie des feuilles mortes, chez une larve qui a chassé et beaucoup mangé.",
		{ Damage = 0.10, Health = 0.10, Speed = 0.06, Armor = 0.04 },
		function(c) return c.Rain and c.Zone == "Automne" and c.Chasse >= 3 and c.Manger >= 25 end),
	morph("Ancestrale", "Forme ancestrale", "Legendaire",
		"L'équilibre parfait. +7 % dégâts, +7 % vie, +4 % vitesse, +10 % XP.",
		"Réservée à ceux qui ont tout fait : chasser, se nourrir et bâtir.",
		{ Damage = 0.07, Health = 0.07, Speed = 0.04, Xp = 0.10 },
		function(c) return c.Chasse >= 3 and c.Manger >= 20 and c.Travail >= 6 end),
	morph("Fulgurante", "Forme fulgurante", "Rare",
		"Grandie à toute allure. +10 % vitesse, +3 % dégâts reçus.",
		"Le temps presse... certaines larves n'attendent pas.",
		{ Speed = 0.10, Armor = -0.03 },
		function(c) return c.Minutes <= 10 end),
	morph("Nocturne", "Forme nocturne", "Rare",
		"Chasseuse de l'ombre. +8 % dégâts, +10 % XP.",
		"Une métamorphose à la lueur de la lune, après avoir goûté au sang.",
		{ Damage = 0.08, Xp = 0.10 },
		function(c) return c.Night and c.Chasse >= 3 end),
	morph("Predatrice", "Forme prédatrice", "PeuCommun",
		"Mâchoires aiguisées par la chasse. +10 % dégâts, +3 % vitesse, -4 % vie.",
		"Les proies façonnent le chasseur.",
		{ Damage = 0.10, Speed = 0.03, Health = -0.04 },
		function(c) return c.Chasse >= 5 end),
	morph("Robuste", "Forme robuste", "PeuCommun",
		"Corps massif et réserves pleines. +12 % vie, -4 % vitesse.",
		"Une larve qui ne cesse jamais de manger.",
		{ Health = 0.12, Speed = -0.04 },
		function(c) return c.Manger >= 30 end),
	morph("Batisseuse", "Forme bâtisseuse", "PeuCommun",
		"Endurcie par le travail. -6 % dégâts reçus, +10 % XP.",
		"Le nid forge ceux qui le servent.",
		{ Armor = 0.06, Xp = 0.10 },
		function(c) return c.Travail >= 12 end),
	morph("Sauvage", "Forme sauvage", "Commun",
		"La forme ordinaire de l'espèce.",
		"Simplement devenir adulte.",
		{},
		function(_c) return true end),
} :: { Morph }

local morphById: { [string]: Morph } = {}
for _, m in ipairs(Genetics.MORPHS) do
	morphById[m.Id] = m
end

Genetics.COMBOS = {
	{ Id = "Lanterne", Name = "Lanterne des ténèbres", Morph = "Nocturne", Mutation = "Bioluminescent",
		Description = "+15 % XP, +5 % dégâts.", Hint = "Une chasseuse nocturne qui brille dans le noir.", Bonus = { Xp = 0.15, Damage = 0.05 } },
	{ Id = "Titan", Name = "Titan", Morph = "Robuste", Mutation = "Geant",
		Description = "+15 % vie.", Hint = "Le plus gros mangeur, devenu géant.", Bonus = { Health = 0.15 } },
	{ Id = "Fleau", Name = "Fléau", Morph = "Predatrice", Mutation = "Venimeux",
		Description = "+10 % dégâts.", Hint = "Une prédatrice au venin mortel.", Bonus = { Damage = 0.10 } },
	{ Id = "Eclair", Name = "Éclair vivant", Morph = "Fulgurante", Mutation = "Rapide",
		Description = "+8 % vitesse.", Hint = "Deux fois plus vite que le vent.", Bonus = { Speed = 0.08 } },
} :: { Combo }

local comboById: { [string]: Combo } = {}
for _, c in ipairs(Genetics.COMBOS) do
	comboById[c.Id] = c
end

function Genetics.GetMorph(id: string?): Morph?
	return if id then morphById[id] else nil
end

function Genetics.GetCombo(id: string?): Combo?
	return if id then comboById[id] else nil
end

function Genetics.ResolveMorph(ctx: LifeContext): string
	for _, m in ipairs(Genetics.MORPHS) do
		if m.Check(ctx) then
			return m.Id
		end
	end
	return "Sauvage"
end

function Genetics.ResolveCombo(morphId: string?, mutationId: string?): string?
	for _, c in ipairs(Genetics.COMBOS) do
		if c.Morph == morphId and c.Mutation == mutationId then
			return c.Id
		end
	end
	return nil
end

-- Ids triés de la plus rare à la plus commune (ordre de `order` gardé à rareté égale).
function Genetics.SortByRarity(order: { string }, defs: { [string]: { Rarity: Rarity } }): { string }
	local sorted = table.clone(order)
	local position: { [string]: number } = {}
	for i, id in ipairs(order) do
		position[id] = i
	end
	table.sort(sorted, function(a, b)
		local ra, rb = Genetics.RARITIES[defs[a].Rarity].Rank, Genetics.RARITIES[defs[b].Rarity].Rank
		if ra ~= rb then
			return ra > rb
		end
		return position[a] < position[b]
	end)
	return sorted
end

-- Tirages indépendants, de la plus rare à la plus commune : la première réussie l'emporte.
-- Une mutation à condition (Check) n'est tentée que si la vie menée la remplit.
Genetics.HERITAGE_MULT = 4
Genetics.MAX_CHANCE = 0.9

function Genetics.RollMutation(ctx: LifeContext, defs: { [string]: MutationRoll }, order: { string }, roll: () -> number): string?
	for _, id in ipairs(Genetics.SortByRarity(order, defs :: any)) do
		local def = defs[id]
		local chance = math.min(def.Chance * (ctx.Luck or 1) * (if ctx.Heritage == id then Genetics.HERITAGE_MULT else 1), Genetics.MAX_CHANCE)
		if (def.Check == nil or (def.Check :: (LifeContext) -> boolean)(ctx)) and roll() < chance then
			return id
		end
	end
	return nil
end

return Genetics
