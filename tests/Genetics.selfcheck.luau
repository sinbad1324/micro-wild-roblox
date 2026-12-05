-- Auto-test de src/shared/Genetics.luau hors Roblox (non synchronisé par Rojo).
-- Lancer : luau tests/Genetics.selfcheck.luau   (CLI officiel luau-lang/luau)

local Genetics = require("../src/shared/Genetics")

local function ctx(over: { [string]: any }?): any
	local c = { Chasse = 0, Manger = 0, Travail = 0, Minutes = 30, Zone = "Printemps", Night = false, Rain = false, Diet = "Omnivore", RareFood = 0, Eclipse = false, Luck = 1, Heritage = nil }
	for k, v in pairs(over or {}) do
		c[k] = v
	end
	return c
end

-- Formes adultes : la plus rare remplie l'emporte, "Sauvage" par défaut.
assert(Genetics.ResolveMorph(ctx()) == "Sauvage")
assert(Genetics.ResolveMorph(ctx({ Rain = true, Zone = "Automne" })) == "Sauvage", "le secret ne tombe pas juste parce qu'il pleut")
assert(Genetics.ResolveMorph(ctx({ Chasse = 5 })) == "Predatrice")
assert(Genetics.ResolveMorph(ctx({ Manger = 30 })) == "Robuste")
assert(Genetics.ResolveMorph(ctx({ Chasse = 8, Minutes = 9 })) == "Fulgurante")
assert(Genetics.ResolveMorph(ctx({ Chasse = 3, Manger = 20, Travail = 6 })) == "Ancestrale")
assert(Genetics.ResolveMorph(ctx({ Rain = true, Zone = "Automne", Minutes = 12, Chasse = 99, Manger = 25 })) == "Primordiale")
for _, m in ipairs(Genetics.MORPHS) do
	assert(Genetics.RARITIES[m.Rarity], "rareté inconnue : " .. m.Id)
	assert(Genetics.GetMorph(m.Id) == m)
end

-- Combinaisons.
assert(Genetics.ResolveCombo("Robuste", "Geant") == "Titan")
assert(Genetics.ResolveCombo("Robuste", nil) == nil)
for _, c in ipairs(Genetics.COMBOS) do
	assert(Genetics.GetMorph(c.Morph), "combo vers une forme inconnue : " .. c.Id)
end

-- Mutations : la plus rare d'abord, condition respectée, tirage indépendant.
local defs = {
	Commune = { Chance = 0.5, Rarity = "Rare" },
	Rare = { Chance = 0.5, Rarity = "Mythique" },
	Meritee = { Chance = 1, Rarity = "Secret", Check = function(c) return c.Night end },
}
local order = { "Commune", "Rare", "Meritee" }
local always = function() return 0 end
local never = function() return 0.999 end
assert(Genetics.RollMutation(ctx(), defs, order, always) == "Rare", "la plus rare passe avant")
assert(Genetics.RollMutation(ctx({ Night = true }), defs, order, always) == "Meritee", "condition remplie => tentée en premier")
assert(Genetics.RollMutation(ctx(), defs, order, never) == nil)
local sorted = Genetics.SortByRarity(order, defs)
assert(sorted[1] == "Meritee" and sorted[2] == "Rare" and sorted[3] == "Commune")

print("Genetics : OK")
