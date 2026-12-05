--!strict
-- WorldEvents.luau
-- Catalogue partagé des événements du monde (docs/REFONTE_EVOLUTION.md, phase 3) :
--   * WorldEventService les déclenche (attribut workspace "WorldEvent" = Id, "WorldEventEndsAt").
--   * SurvivalService applique leurs effets aux joueurs À DÉCOUVERT (un abri les protège de tout).
--   * QuestTrackerView affiche le bandeau (icône, nom, conseil, compte à rebours).
-- Pur (aucun service Roblox).

export type Def = {
	Id: string,
	Icon: string,
	Name: string,
	Seconds: number,
	Weight: number, -- poids du tirage aléatoire
	Start: string, -- annonce de début
	End: string, -- annonce de fin
	Tip: string, -- conseil affiché dans le bandeau
	Rain: string?, -- forçage météo (SeasonVisualService.SetRainOverride)
	OutdoorTemp: number?, -- décalage de température à découvert (°C)
	ThirstMult: number?, -- multiplicateur de soif à découvert
	OutdoorSpeed: number?, -- multiplicateur de vitesse à découvert (tous)
	FlyerSpeed: number?, -- multiplicateur supplémentaire pour les espèces volantes
}

local WorldEvents = {}

WorldEvents.SURVIVOR_POINTS = 40 -- PE pour chaque joueur vivant à la fin d'un événement

WorldEvents.Order = { "Orage", "Secheresse", "Gel", "Vent", "Eclipse" }

WorldEvents.Defs = {
	Orage = {
		Id = "Orage", Icon = "⛈️", Name = "Orage", Seconds = 120, Weight = 35, Rain = "Deluge",
		Start = "Un ORAGE éclate ! Défendez votre nid : un nid laissé seul perd des pièces.",
		End = "L'orage s'éloigne.",
		Tip = "Restez au nid pour le protéger",
	},
	Secheresse = {
		Id = "Secheresse", Icon = "☀️", Name = "Sécheresse", Seconds = 180, Weight = 20, Rain = "Sec",
		OutdoorTemp = 7, ThirstMult = 1.8,
		Start = "SÉCHERESSE ! La chaleur écrase la prairie : la soif monte vite à découvert.",
		End = "La sécheresse prend fin.",
		Tip = "Soif x1,8 dehors : restez près de l'eau ou à l'abri",
	},
	Gel = {
		Id = "Gel", Icon = "❄️", Name = "Gel", Seconds = 150, Weight = 15, Rain = "Sec",
		OutdoorTemp = -9,
		Start = "GEL SOUDAIN ! Le froid tombe sur toutes les zones : abritez-vous ou réchauffez-vous.",
		End = "Le gel se dissipe.",
		Tip = "-9 °C dehors : abri, feu ou nid chaud",
	},
	Vent = {
		Id = "Vent", Icon = "🌪️", Name = "Vent violent", Seconds = 120, Weight = 15,
		OutdoorTemp = -2, OutdoorSpeed = 0.85, FlyerSpeed = 0.7,
		Start = "VENT VIOLENT ! Les rafales plaquent les petits insectes : les volants peinent à avancer.",
		End = "Le vent retombe.",
		Tip = "Vitesse réduite dehors (volants : encore plus)",
	},
	Eclipse = {
		Id = "Eclipse", Icon = "🌑", Name = "Éclipse", Seconds = 90, Weight = 15,
		Start = "ÉCLIPSE ! Le ciel s'assombrit... on raconte que ceux qui se métamorphosent maintenant ne sont plus jamais les mêmes.",
		End = "L'éclipse se termine.",
		Tip = "Devenez adulte maintenant...",
	},
} :: { [string]: Def }

function WorldEvents.Get(id: unknown): Def?
	return if type(id) == "string" then WorldEvents.Defs[id] else nil
end

-- Tirage pondéré ; `roll` dans [0, 1[.
function WorldEvents.Pick(roll: number): Def
	local total = 0
	for _, id in ipairs(WorldEvents.Order) do
		total += WorldEvents.Defs[id].Weight
	end
	local target = roll * total
	for _, id in ipairs(WorldEvents.Order) do
		local def = WorldEvents.Defs[id]
		target -= def.Weight
		if target < 0 then
			return def
		end
	end
	return WorldEvents.Defs[WorldEvents.Order[#WorldEvents.Order]]
end

return WorldEvents
