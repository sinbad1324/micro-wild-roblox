local Difficulty = require("../src/shared/Difficulty")
local AccountRank = require("../src/shared/AccountRank")
local Genetics = require("../src/shared/Genetics")

-- Difficulté : ordre complet, plus dur = plus exigeant ET plus généreux, défaut Normal.
local previous
for _, id in ipairs(Difficulty.Order) do
	local m = Difficulty.Modes[id]
	assert(m and m.Id == id and Difficulty.IsValid(id), id)
	if previous then
		assert(m.Drain >= previous.Drain and m.DamageTaken >= previous.DamageTaken, "plus dur : " .. id)
		assert(m.Points >= previous.Points and m.Luck >= previous.Luck, "plus généreux : " .. id)
	end
	previous = m
end
assert(Difficulty.Get(nil).Id == "Normal" and Difficulty.Get("Triche").Id == "Normal" and not Difficulty.IsValid(42))
assert(Difficulty.Modes.SurvieUltime.NestHeal == false and Difficulty.Modes.Normal.NestHeal == true)

-- Niveau de compte.
assert(AccountRank.Level(0) == 1 and AccountRank.Level(1000) == 6 and AccountRank.Level(10000) == 16)
for level = 1, 80 do
	assert(AccountRank.Level(AccountRank.PointsFor(level)) == level, "PointsFor " .. level)
end
assert(AccountRank.Title(1) == "Œuf curieux" and AccountRank.Title(10) == "Chasseur" and AccountRank.Title(99) == "Mythe vivant")
assert(AccountRank.XpBonus(1) == 0 and AccountRank.XpBonus(500) == AccountRank.XP_CAP)

-- Chance et hérédité dans le tirage des mutations.
local defs = { A = { Chance = 0.1, Rarity = "Rare" }, B = { Chance = 0.1, Rarity = "Commun", Check = function(c) return c.Night end } }
local order = { "A", "B" }
local ctx = { Chasse = 0, Manger = 0, Travail = 0, Minutes = 30, Zone = "Printemps", Night = false, Rain = false,
	Diet = "Omnivore", RareFood = 0, Eclipse = false, Luck = 1, Heritage = nil }
local function fixed(v) return function() return v end end
assert(Genetics.RollMutation(ctx, defs, order, fixed(0.15)) == nil)
ctx.Luck = 2 -- 0.1 x 2 = 0.2 > 0.15
assert(Genetics.RollMutation(ctx, defs, order, fixed(0.15)) == "A")
ctx.Luck, ctx.Heritage = 1, "A" -- 0.1 x 4
assert(Genetics.RollMutation(ctx, defs, order, fixed(0.35)) == "A")
ctx.Heritage = "B" -- l'hérédité ne contourne pas la condition (nuit)
assert(Genetics.RollMutation(ctx, defs, order, fixed(0.35)) == nil)
ctx.Luck = 100 -- plafond : jamais une mutation garantie
assert(Genetics.RollMutation(ctx, defs, order, fixed(0.95)) == nil)
print("Difficulty / AccountRank / hérédité : OK")
