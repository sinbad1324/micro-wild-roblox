--!strict
-- Bosses.luau
-- Les 3 boss (docs/REFONTE_EVOLUTION.md, phase 4) : des insectes sauvages géants (WildInsectService)
-- avec un territoire fixe dans une zone de saison, une légende, UNE faiblesse liée au monde, et une
-- récompense exclusive (entrée Légendaire du Codex + gros PE, pour tous les participants).
-- La faiblesse est appliquée par WildInsectService (attribut "DamageTakenMult" du corps, lu par
-- DamageService) ; le Codex montre la légende et un indice, puis la faiblesse une fois le boss vaincu.
-- Pur (aucun service Roblox) : vérifié par tests/Bosses.selfcheck.luau.

export type Weakness = "Jour" | "Dos" | "Intemperies"

export type Def = {
	Id: string,
	SpeciesId: string, -- corps et IA de base (InsectData)
	Name: string,
	Zone: string, -- zone de saison du territoire (SeasonZones)
	Scale: number,
	HealthMult: number, -- × vie max de l'espèce
	DamageMult: number, -- × dégâts de morsure
	Points: number, -- PE pour chaque participant
	RespawnSeconds: number,
	Weakness: Weakness,
	Legend: string,
	Hint: string, -- indice sur la faiblesse (Codex, avant la victoire)
	WeaknessText: string, -- révélé après la victoire
}

local Bosses = {}

Bosses.TERRITORY = 70 -- rayon du territoire (laisse de poursuite, alerte d'entrée)
Bosses.REWARD_RADIUS = 90 -- joueurs vivants récompensés autour du boss à sa mort
Bosses.STRONG = 2.0 -- multiplicateur de dégâts reçus quand la faiblesse est active
Bosses.RESIST = 0.6 -- ... et sinon

Bosses.Order = { "ReineScolopendre", "ManteFantome", "FrelonTitan" }

Bosses.Defs = {
	ReineScolopendre = {
		Id = "ReineScolopendre", SpeciesId = "ScolopendreGeante", Name = "Reine Scolopendre", Zone = "Automne",
		Scale = 2.6, HealthMult = 14, DamageMult = 2.2, Points = 600, RespawnSeconds = 15 * 60, Weakness = "Jour",
		Legend = "Cent pattes, mille victimes. Elle règne sous les feuilles mortes de l'Automne.",
		Hint = "Elle ne chasse que la nuit... et la lumière l'aveugle.",
		WeaknessText = "Vulnérable le jour (dégâts x2), coriace la nuit.",
	},
	ManteFantome = {
		Id = "ManteFantome", SpeciesId = "ManteReligieuse", Name = "Mante Fantôme", Zone = "Printemps",
		Scale = 2.4, HealthMult = 16, DamageMult = 2.0, Points = 600, RespawnSeconds = 15 * 60, Weakness = "Dos",
		Legend = "Immobile parmi les fleurs du Printemps, elle frappe avant qu'on la voie.",
		Hint = "Ses yeux voient tout... devant elle.",
		WeaknessText = "Vulnérable de dos (dégâts x2), presque intouchable de face.",
	},
	FrelonTitan = {
		Id = "FrelonTitan", SpeciesId = "FrelonAsiatique", Name = "Frelon Titan", Zone = "Ete",
		Scale = 2.2, HealthMult = 14, DamageMult = 2.0, Points = 800, RespawnSeconds = 15 * 60, Weakness = "Intemperies",
		Legend = "Le tyran du ciel brûlant de l'Été. Aucune abeille n'en est revenue.",
		Hint = "Quand le ciel gronde ou gèle, ses ailes le trahissent.",
		WeaknessText = "Vulnérable pendant un orage ou un gel (dégâts x2).",
	},
} :: { [string]: Def }

export type Conditions = { Night: boolean, FromBehind: boolean, WorldEvent: string? }

-- La faiblesse est-elle active ? (FromBehind ne compte que pour "Dos", évalué au coup par coup)
function Bosses.IsWeak(def: Def, c: Conditions): boolean
	if def.Weakness == "Jour" then
		return not c.Night
	elseif def.Weakness == "Dos" then
		return c.FromBehind
	end
	return c.WorldEvent == "Orage" or c.WorldEvent == "Gel"
end

function Bosses.Get(id: unknown): Def?
	return if type(id) == "string" then Bosses.Defs[id] else nil
end

return Bosses
