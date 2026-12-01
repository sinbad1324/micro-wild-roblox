--!strict
-- MasteryQuests.luau
-- Quêtes de maîtrise : une chaîne de grands objectifs CUMULÉS sur toutes les vies (sauvegardés), à
-- accomplir dans l'ordre. Chacune donne un BONUS PERMANENT (vie, dégâts, vitesse, armure, XP) qui
-- s'ajoute aux traits et à la caste (EvolutionTraits.Totals). Complète les défis courts (QuestService).
--   Compteurs : actions remontées par ProgressionService.ActionHook ("Manger", "Chasse", "Travail",
--   "Ramasser", "Batir", "Survie" en secondes, "Defis") ; "Niveau" = meilleur niveau atteint.
-- Rang de maîtrise = nombre de quêtes accomplies (attribut joueur "MasteryRank").

export type Bonus = { Damage: number?, Armor: number?, Speed: number?, Health: number?, Xp: number? }
export type Quest = { Kind: string, Goal: number, Text: string, Reward: string, Bonus: Bonus, Points: number }

local MasteryQuests = {}

MasteryQuests.LIST = {
	{ Kind = "Manger", Goal = 20, Text = "Mangez 20 fois", Reward = "+5 % de vie", Bonus = { Health = 0.05 }, Points = 50 },
	{ Kind = "Ramasser", Goal = 25, Text = "Ramassez 25 matériaux", Reward = "+5 % d'XP", Bonus = { Xp = 0.05 }, Points = 60 },
	{ Kind = "Chasse", Goal = 10, Text = "Chassez 10 proies", Reward = "+5 % de dégâts", Bonus = { Damage = 0.05 }, Points = 80 },
	{ Kind = "Niveau", Goal = 8, Text = "Atteignez le niveau 8", Reward = "+4 % de vitesse", Bonus = { Speed = 0.04 }, Points = 80 },
	{ Kind = "Travail", Goal = 20, Text = "Rapportez 20 chargements au nid", Reward = "+5 % de vie", Bonus = { Health = 0.05 }, Points = 100 },
	{ Kind = "Survie", Goal = 1800, Text = "Survivez 30 minutes (toutes vies)", Reward = "-3 % de dégâts reçus", Bonus = { Armor = 0.03 }, Points = 120 },
	{ Kind = "Defis", Goal = 15, Text = "Réussissez 15 défis", Reward = "+8 % d'XP", Bonus = { Xp = 0.08 }, Points = 150 },
	{ Kind = "Chasse", Goal = 40, Text = "Chassez 40 proies", Reward = "+6 % de dégâts", Bonus = { Damage = 0.06 }, Points = 200 },
	{ Kind = "Batir", Goal = 60, Text = "Posez 60 blocs ou pièces de nid", Reward = "+6 % de vie", Bonus = { Health = 0.06 }, Points = 200 },
	{ Kind = "Niveau", Goal = 15, Text = "Atteignez le niveau 15", Reward = "+5 % de vitesse", Bonus = { Speed = 0.05 }, Points = 250 },
	{ Kind = "Manger", Goal = 150, Text = "Mangez 150 fois", Reward = "+6 % de vie", Bonus = { Health = 0.06 }, Points = 300 },
	{ Kind = "Niveau", Goal = 20, Text = "Atteignez le niveau 20", Reward = "LÉGENDE : +5 % de dégâts, -5 % de dégâts reçus", Bonus = { Damage = 0.05, Armor = 0.05 }, Points = 500 },
} :: { Quest }

-- Kinds dont le compteur garde le maximum atteint (et non une somme).
MasteryQuests.MAX_KINDS = { Niveau = true }

-- Rang = nombre de quêtes accomplies dans l'ordre, d'après les compteurs.
function MasteryQuests.RankFor(counters: { [string]: number }): number
	for index, quest in ipairs(MasteryQuests.LIST) do
		if (counters[quest.Kind] or 0) < quest.Goal then
			return index - 1
		end
	end
	return #MasteryQuests.LIST
end

-- Affichage d'un compteur (la survie est comptée en secondes, affichée en minutes).
function MasteryQuests.Display(quest: Quest, value: number): (number, number)
	if quest.Kind == "Survie" then
		return value // 60, quest.Goal // 60
	end
	return math.min(value, quest.Goal), quest.Goal
end

return MasteryQuests
