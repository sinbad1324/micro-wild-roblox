--!strict
-- Breathing.luau
-- Respiration réaliste par espèce (SurvivalService : jauge "Oxygen" ; SwimController : le poisson
-- hors de l'eau se débat sur place) :
--   * Air       : trachées / poumons (insectes terrestres, volants, gerris, oiseau, écureuil...) :
--                 se noient sous l'eau (quelques secondes d'air), respirent hors de l'eau.
--   * Reserve   : respirent l'air mais emportent une réserve sous l'eau (bulle du dytique et de la
--                 notonecte, cloche de soie de l'argyronète) : longue plongée, remontent la refaire.
--   * Tuba      : nèpe : un siphon respiratoire au bout de l'abdomen, respire tant qu'elle reste
--                 juste sous la surface ; plus profond, elle vit sur sa petite réserve.
--   * Branchies : poisson, larves aquatiques : respirent l'eau, ASPHYXIE hors de l'eau.
--   * Amphibie  : crabe (branchies humides), éphémère : branchies mais tiennent longtemps à l'air.

export type Kind = "Air" | "Reserve" | "Tuba" | "Branchies" | "Amphibie"
export type Profile = {
	Kind: Kind,
	Drain: number, -- oxygène perdu par seconde dans le "mauvais" milieu (/100)
	Regen: number, -- oxygène regagné par seconde dans le bon milieu
}

local Breathing = {}

Breathing.SNORKEL_DEPTH = 2.5 -- nèpe : siphon jusqu'à cette profondeur
Breathing.AIR_SUBMERGED_DEPTH = 0.8 -- un respirant d'air flotte : il ne se noie que tête sous l'eau

local KIND_BY_SPECIES: { [string]: Kind } = {
	PoissonRouge = "Branchies",
	LarvePhrygane = "Branchies", -- larve dans son fourreau : branchies
	Crabe = "Amphibie",
	Ephemere = "Amphibie",
	DytiqueBorde = "Reserve",
	Notonecte = "Reserve",
	PunaiseEauGeante = "Reserve",
	Argyronete = "Reserve",
	Nepe = "Tuba",
}

local PROFILES: { [Kind]: Profile } = {
	Air = { Kind = "Air", Drain = 7, Regen = 25 }, -- ~14 s sous l'eau
	Reserve = { Kind = "Reserve", Drain = 1.6, Regen = 15 }, -- ~60 s de plongée
	Tuba = { Kind = "Tuba", Drain = 1.6, Regen = 15 },
	Branchies = { Kind = "Branchies", Drain = 5, Regen = 25 }, -- ~20 s hors de l'eau
	Amphibie = { Kind = "Amphibie", Drain = 0.8, Regen = 25 }, -- ~2 min hors de l'eau
}

-- Plongée plus longue que la moyenne (cloche de plongée en soie de l'argyronète).
local DRAIN_FACTOR: { [string]: number } = { Argyronete = 0.4 }

-- `aquaticYoung` : oeuf / larve / nymphe d'une espèce à larve aquatique (branchies).
function Breathing.For(speciesId: string, aquaticYoung: boolean): Profile
	if aquaticYoung then
		return PROFILES.Branchies
	end
	local kind = KIND_BY_SPECIES[speciesId] or "Air"
	local base = PROFILES[kind]
	local factor = DRAIN_FACTOR[speciesId]
	if factor then
		return { Kind = base.Kind, Drain = base.Drain * factor, Regen = base.Regen }
	end
	return base
end

-- Respire-t-il l'eau ? (branchies : souffre HORS de l'eau)
function Breathing.BreathesWater(profile: Profile): boolean
	return profile.Kind == "Branchies" or profile.Kind == "Amphibie"
end

return Breathing
