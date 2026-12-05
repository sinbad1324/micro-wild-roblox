local Bosses = require("../src/shared/Bosses")
for i, id in ipairs(Bosses.Order) do
	local b = Bosses.Defs[id]
	assert(b and b.Id == id, "Id incohérent : " .. id)
	assert(b.Scale > 1 and b.HealthMult > 1 and b.Points > 0 and b.RespawnSeconds >= 300)
	assert(#b.Hint > 0 and #b.Legend > 0 and #b.WeaknessText > 0)
end
local function c(night, behind, event) return { Night = night, FromBehind = behind, WorldEvent = event } end
local reine, mante, frelon = Bosses.Defs.ReineScolopendre, Bosses.Defs.ManteFantome, Bosses.Defs.FrelonTitan
assert(Bosses.IsWeak(reine, c(false, false, nil)) and not Bosses.IsWeak(reine, c(true, true, "Orage")))
assert(Bosses.IsWeak(mante, c(true, true, nil)) and not Bosses.IsWeak(mante, c(false, false, "Orage")))
-- Le frelon (Été, presque jamais de pluie) dépend des événements du monde, pas de la pluie locale.
assert(Bosses.IsWeak(frelon, c(false, false, "Orage")) and Bosses.IsWeak(frelon, c(true, false, "Gel")))
assert(not Bosses.IsWeak(frelon, c(false, true, "Vent")) and not Bosses.IsWeak(frelon, c(false, false, nil)))
assert(Bosses.Get("x") == nil and Bosses.Get(nil) == nil)
print("Bosses : OK")
