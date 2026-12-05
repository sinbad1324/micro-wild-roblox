--!strict
-- Difficulty.luau
-- Modes de difficulté (docs/REFONTE_EVOLUTION.md, phase 5), choisis dans le menu de spawn et
-- verrouillés pendant la vie (ProgressionService, remote RequestSetDifficulty). Plus c'est dur,
-- plus ça rapporte : PE et chances des mutations rares augmentent avec la difficulté.
-- Appliqué par : SurvivalService (faim/soif, discrétion), DamageService (dégâts des PNJ et du monde,
-- jamais le PvP), ProgressionService (PE, chance de mutation), NestBuildingService (soins au nid).
-- Pur (aucun service Roblox) : vérifié par tests/Difficulty.selfcheck.luau.

export type Mode = {
	Id: string,
	Name: string,
	Drain: number, -- × faim et soif
	DamageTaken: number, -- × dégâts reçus des PNJ et de l'environnement
	Points: number, -- × PE gagnés
	Luck: number, -- × chance des mutations
	Detect: number, -- × détectabilité par les prédateurs
	NestHeal: boolean, -- soins passifs au nid
	Summary: string,
}

local Difficulty = {}

Difficulty.DEFAULT = "Normal"
Difficulty.Order = { "Facile", "Normal", "Difficile", "Extreme", "SurvieUltime" }

Difficulty.Modes = {
	Facile = { Id = "Facile", Name = "Facile", Drain = 0.7, DamageTaken = 0.7, Points = 0.75, Luck = 0.8, Detect = 0.85, NestHeal = true,
		Summary = "Faim x0,7, dégâts subis x0,7. PE x0,75." },
	Normal = { Id = "Normal", Name = "Normal", Drain = 1, DamageTaken = 1, Points = 1, Luck = 1, Detect = 1, NestHeal = true,
		Summary = "L'équilibre voulu." },
	Difficile = { Id = "Difficile", Name = "Difficile", Drain = 1.3, DamageTaken = 1.3, Points = 1.3, Luck = 1.5, Detect = 1.1, NestHeal = true,
		Summary = "Faim x1,3, dégâts subis x1,3. PE x1,3, mutations x1,5." },
	Extreme = { Id = "Extreme", Name = "Extrême", Drain = 1.6, DamageTaken = 1.6, Points = 1.7, Luck = 2.2, Detect = 1.2, NestHeal = true,
		Summary = "Faim x1,6, dégâts x1,6, prédateurs plus vigilants. PE x1,7, mutations x2,2." },
	SurvieUltime = { Id = "SurvieUltime", Name = "Ultime", Drain = 1.8, DamageTaken = 1.9, Points = 2.2, Luck = 3, Detect = 1.3, NestHeal = false,
		Summary = "Survie ultime : faim x1,8, dégâts x1,9, AUCUN soin au nid. PE x2,2, mutations x3." },
} :: { [string]: Mode }

-- Mode d'un id (attribut joueur "Difficulty") ; Normal si absent ou inconnu.
function Difficulty.Get(id: unknown): Mode
	return (if type(id) == "string" then Difficulty.Modes[id] else nil) or Difficulty.Modes[Difficulty.DEFAULT]
end

function Difficulty.IsValid(id: unknown): boolean
	return type(id) == "string" and Difficulty.Modes[id] ~= nil
end

return Difficulty
