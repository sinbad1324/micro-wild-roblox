-- Auto-test de src/shared/Objectives.luau hors Roblox (non synchronisé par Rojo).
-- Lancer : luau tests/Objectives.selfcheck.luau

local O = require("../src/shared/Objectives")

-- Tirage déterministe, objectifs distincts.
local a = O.Generate(O.DAILY_POOL, 3, 12345)
local b = O.Generate(O.DAILY_POOL, 3, 12345)
assert(#a == 3)
local seen = {}
for i = 1, 3 do
	assert(a[i].K == b[i].K, "même graine => mêmes objectifs")
	assert(not seen[a[i].K], "pas deux fois le même objectif")
	seen[a[i].K] = true
end
-- Des graines différentes varient (sur plusieurs jours, au moins 2 tirages distincts).
local distinct = {}
for day = 1, 10 do
	distinct[O.NewPeriod(O.DAILY_POOL, 3, day, 42).Quests[1].K] = true
end
local n = 0
for _ in pairs(distinct) do n += 1 end
assert(n >= 2, "le tirage varie selon le jour")

-- Progression, plafond, accomplissement unique.
local period = { Id = 1, Quests = { { K = "Manger", G = 3, P = 0, D = false }, { K = "Niveau", G = 5, P = 0, D = false } } }
assert(#O.Record(period, "Manger", 2) == 0)
local done = O.Record(period, "Manger", 5)
assert(#done == 1 and done[1] == 1 and period.Quests[1].P == 3)
assert(#O.Record(period, "Manger", 1) == 0, "déjà accompli : pas de 2e récompense")
O.Record(period, "Niveau", 4)
O.Record(period, "Niveau", 2)
assert(period.Quests[2].P == 4, "Niveau garde le maximum")
assert(not O.AllDone(period))
O.Record(period, "Niveau", 5)
assert(O.AllDone(period))

-- Texte : survie affichée en minutes.
local text, p, g = O.Describe(O.DAILY_POOL, { K = "Survie", G = 900, P = 120, D = false })
assert(text == "Survivez 15 minutes" and p == 2 and g == 15)

-- Sanitize / Merge.
assert(O.Sanitize("x") == nil)
local s = O.Sanitize({ Id = 3, Quests = { { K = "Chasse", G = 8, P = 99, D = true }, { K = 1 } } }) :: any
assert(s.Id == 3 and #s.Quests == 1 and s.Quests[1].P == 8)
local old = { Id = 2, Quests = { { K = "Chasse", G = 8, P = 7, D = false } } }
local new = { Id = 3, Quests = { { K = "Manger", G = 40, P = 1, D = false } } }
assert((O.Merge(old, new) :: any).Id == 3, "la période la plus récente gagne")
local x = { Id = 3, Quests = { { K = "Manger", G = 40, P = 10, D = false } } }
local y = { Id = 3, Quests = { { K = "Manger", G = 40, P = 25, D = false } } }
assert((O.Merge(x, y) :: any).Quests[1].P == 25)
assert(O.Merge(nil, x) == x)

-- Semaine : lundi 2026-12-07 et dimanche 2026-12-13 dans la même semaine, lundi suivant non.
local monday = 1796601600 -- 2026-12-07 00:00 UTC
assert(O.WeekId(monday) == O.WeekId(monday + 6 * 86400 + 86399))
assert(O.WeekId(monday) + 1 == O.WeekId(monday + 7 * 86400))
assert(O.WeekId(monday - 1) + 1 == O.WeekId(monday))

print("Objectives : OK")
