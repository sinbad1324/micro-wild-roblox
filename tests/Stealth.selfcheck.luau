local Stealth = require("../src/shared/Stealth")
local function near(a, b) return math.abs(a - b) < 1e-6 end
assert(near(Stealth.Base({ CarryingFood = false, Camouflaged = false }), 1))
assert(near(Stealth.Base({ CarryingFood = true, Camouflaged = false }), 1.4))
-- Voyant + nourriture : plafonné.
assert(near(Stealth.Base({ CarryingFood = true, Camouflaged = false, MutationStealth = 1.3 }), Stealth.MAX))
-- Spectre + camouflage : plancher, jamais invisible.
assert(near(Stealth.Base({ CarryingFood = false, Camouflaged = true, MutationStealth = 0.6 }), Stealth.MIN))
-- La nuit aide contre un diurne, pas contre un nocturne.
assert(near(Stealth.Effective(1, true, false, false), 0.75))
assert(near(Stealth.Effective(1, true, true, false), 1))
assert(near(Stealth.Effective(1, false, false, true), 0.5))
assert(near(Stealth.Effective(0.6, true, false, true), Stealth.MIN))
assert(Stealth.Label(0.5) == "Très discret" and Stealth.Label(1) == "Normal" and Stealth.Label(1.4) == "Repérable")
print("Stealth : OK")
