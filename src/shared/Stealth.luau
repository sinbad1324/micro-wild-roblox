--!strict
-- Stealth.luau
-- Discrétion d'un joueur face aux prédateurs PNJ (docs/REFONTE_EVOLUTION.md, phase 4).
-- "Détectabilité" = multiplicateur de la distance à laquelle un prédateur vous repère (1 = normal,
-- 0.5 = il faut être deux fois plus près). SurvivalService publie la valeur DE BASE (attribut joueur
-- "Detectability") ; chaque IA y ajoute ce qui dépend d'elle :
--   * la nuit (sauf pour les prédateurs nocturnes, qui y voient très bien) ;
--   * l'abri : WildInsectService seulement (AnimalService ignore déjà les joueurs abrités).
-- Pur (aucun service Roblox) : vérifié par tests/Stealth.selfcheck.luau.

local Stealth = {}

Stealth.MIN = 0.35 -- jamais invisible : même le plus discret finit par être vu de près
Stealth.MAX = 1.6
Stealth.CARRY_FOOD = 1.4 -- l'odeur de la nourriture transportée trahit
Stealth.CAMOUFLAGE = 0.4 -- capacité Camouflage active
Stealth.NIGHT = 0.75 -- pour les prédateurs diurnes
Stealth.SHELTER = 0.5 -- à l'abri (herbes, terrier, colonie)

export type Context = {
	CarryingFood: boolean,
	Camouflaged: boolean,
	MutationStealth: number?, -- InsectBodyPlans.Mutations[x].Stealth
}

local function clamp(value: number): number
	return math.clamp(value, Stealth.MIN, Stealth.MAX)
end

-- Valeur de base publiée par SurvivalService (ni nuit ni abri).
function Stealth.Base(ctx: Context): number
	local value = ctx.MutationStealth or 1
	if ctx.CarryingFood then
		value *= Stealth.CARRY_FOOD
	end
	if ctx.Camouflaged then
		value *= Stealth.CAMOUFLAGE
	end
	return clamp(value)
end

-- Valeur vue par un prédateur donné.
function Stealth.Effective(base: number, night: boolean, nocturnalPredator: boolean, sheltered: boolean): number
	local value = base
	if night and not nocturnalPredator then
		value *= Stealth.NIGHT
	end
	if sheltered then
		value *= Stealth.SHELTER
	end
	return clamp(value)
end

-- Libellé pour le HUD.
function Stealth.Label(value: number): string
	if value <= 0.6 then
		return "Très discret"
	elseif value <= 0.9 then
		return "Discret"
	elseif value < 1.15 then
		return "Normal"
	end
	return "Repérable"
end

return Stealth
