local WorldEvents = require("../src/shared/WorldEvents")
-- Chaque Id du catalogue est tiré, aucun n'est orphelin, et le tirage couvre tout [0, 1[.
local seen = {}
for i = 0, 999 do
	seen[WorldEvents.Pick(i / 1000).Id] = true
end
for _, id in ipairs(WorldEvents.Order) do
	local def = WorldEvents.Defs[id]
	assert(def and def.Id == id, "Id incohérent : " .. id)
	assert(seen[id], "jamais tiré : " .. id)
end
assert(WorldEvents.Pick(0.9999999).Id == WorldEvents.Order[#WorldEvents.Order])
assert(WorldEvents.Get("Inconnu") == nil and WorldEvents.Get(nil) == nil and WorldEvents.Get("Gel") ~= nil)
print("WorldEvents : OK")
