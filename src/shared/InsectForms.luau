--!strict
-- InsectForms.luau
-- Forme insecte et forme homme-insecte (« Hybride ») de chaque espèce jouable :
--   * un RÔLE par espèce (Tank, Assassin, Rapide, Volant, Tisseur, Aquatique) qui ajoute aux stats
--     d'InsectData les stats de combat : défense, vitesse d'attaque, portée, endurance, saut ;
--   * la transformation : niveau requis, durée, recharge, bonus de la forme hybride, échelle ;
--   * les 4 attaques de chaque forme sur les touches existantes (LeftClick / E / R / F).
-- Les PV, la vitesse et les dégâts de base restent dans InsectData, le saut de base dans JumpProfiles.
-- Ajouter une espèce : une ligne dans ROLE_BY_SPECIES (+ une entrée SPECIES facultative).
-- Ne PAS requérir EvolutionTraits ici : EvolutionTraits requiert ce module.
-- Les tables renvoyées sont partagées et gelées (lues à chaque coup / chaque frame) : ne pas les modifier.

local AbilityCatalog = require(script.Parent.AbilityCatalog)
local InsectData = require(script.Parent.InsectData)

export type Role = "Tank" | "Assassin" | "Rapide" | "Volant" | "Tisseur" | "Aquatique"
-- Defense = réduction de dégâts additive (0..0.3) ajoutée à EvolutionTraits.Totals.Armor ;
-- les autres sont des multiplicateurs (1 = inchangé).
export type FormStats = { Defense: number, AttackSpeed: number, Reach: number, Stamina: number, Jump: number }
-- Bonus de la forme hybride : fractions additives (0.3 = +30 %).
export type HybridBonus = { Health: number, Damage: number, Speed: number, Armor: number, Jump: number, AttackSpeed: number, Reach: number }
export type FormConfig = {
	Role: Role,
	TransformLevel: number,
	TransformDuration: number, -- secondes
	TransformCooldown: number, -- secondes
	Stats: FormStats,
	InsectAttacks: { string },
	HybridAttacks: { string },
	Hybrid: HybridBonus,
	HybridScale: number, -- taille du corps hybride (× échelle de l'insecte)
	-- Noms d'assets optionnels (ReplicatedStorage.Assets.HybridRigs). HybridModel vaut par défaut
	-- "Hybride_<Espece>" : si ce modèle n'existe pas dans Studio, le corps procédural est utilisé.
	InsectModel: string?,
	HybridModel: string?,
}
-- Bonus de transformation lu par EvolutionTraits.Totals (l'armure hybride passe par StatsFor().Defense).
export type TransformBonus = { Damage: number, Armor: number, Speed: number, Health: number }

type StatsOverride = { Defense: number?, AttackSpeed: number?, Reach: number?, Stamina: number?, Jump: number? }
type HybridOverride = { Health: number?, Damage: number?, Speed: number?, Armor: number?, Jump: number?, AttackSpeed: number?, Reach: number? }
type RoleDefaults = {
	TransformLevel: number,
	TransformDuration: number,
	TransformCooldown: number,
	Stats: FormStats,
	Hybrid: HybridBonus,
	HybridScale: number,
	InsectFillers: { string }, -- LeftClick, E, R, F : comblent les touches libres de la forme insecte
	HybridFillers: { string }, -- idem pour la forme hybride
}
type SpeciesOverride = {
	TransformLevel: number?,
	TransformDuration: number?,
	TransformCooldown: number?,
	Stats: StatsOverride?,
	Hybrid: HybridOverride?,
	HybridScale: number?,
	InsectAttacks: { string }?,
	HybridAttacks: { string }?,
	InsectModel: string?,
	HybridModel: string?,
}

local InsectForms = {}

InsectForms.SLOTS = { "LeftClick", "E", "R", "F" }
local DEFAULT_SPECIES = "FourmiRousse" -- miroir de GameConstants.DEFAULT_SPECIES (serveur, non requérable ici)

-- Valeurs complètes par rôle : chaque rôle a une vraie identité de jeu.
local ROLES: { [Role]: RoleDefaults } = {
	-- Lent, encaisse et repousse : grosse défense et allonge, frappe lentement.
	Tank = {
		TransformLevel = 14, TransformDuration = 35, TransformCooldown = 90,
		Stats = { Defense = 0.08, AttackSpeed = 0.85, Reach = 1.2, Stamina = 0.8, Jump = 0.9 },
		Hybrid = { Health = 0.5, Damage = 0.25, Speed = -0.05, Armor = 0.08, Jump = 0.1, AttackSpeed = 0.1, Reach = 0.25 },
		HybridScale = 1.35,
		InsectFillers = { "IF_Tank_Ecrasement", "IF_Tank_CoupDeBouclier", "IF_Tank_Bousculade", "IF_Tank_Pietinement" },
		HybridFillers = { "HI_Tank_Marteau", "HI_Tank_Seisme", "HI_Tank_Belier", "HI_Tank_Etau" },
	},
	-- Frappe vite et fort, saignements, aucune défense.
	Assassin = {
		TransformLevel = 13, TransformDuration = 25, TransformCooldown = 80,
		Stats = { Defense = 0, AttackSpeed = 1.25, Reach = 1.0, Stamina = 1.0, Jump = 1.1 },
		Hybrid = { Health = 0.2, Damage = 0.45, Speed = 0.12, Armor = 0.03, Jump = 0.15, AttackSpeed = 0.2, Reach = 0.2 },
		HybridScale = 1.25,
		InsectFillers = { "IF_Assassin_Entaille", "IF_Assassin_FrappeEclair", "IF_Assassin_Embuscade", "IF_Assassin_CoupBas" },
		HybridFillers = { "HI_Assassin_Lacerer", "HI_Assassin_Execution", "HI_Assassin_Ombre", "HI_Assassin_Eventail" },
	},
	-- Rapide mais fragile : grosse endurance (boost), portée courte.
	Rapide = {
		TransformLevel = 12, TransformDuration = 30, TransformCooldown = 75,
		Stats = { Defense = 0, AttackSpeed = 1.1, Reach = 0.9, Stamina = 1.5, Jump = 1.0 },
		Hybrid = { Health = 0.25, Damage = 0.3, Speed = 0.2, Armor = 0.03, Jump = 0.15, AttackSpeed = 0.2, Reach = 0.2 },
		HybridScale = 1.2,
		InsectFillers = { "IF_Rapide_Morsure", "IF_Rapide_Ruee", "IF_Rapide_Bond", "IF_Rapide_Harcelement" },
		HybridFillers = { "HI_Rapide_Rafale", "HI_Rapide_Eclair", "HI_Rapide_Tourbillon", "HI_Rapide_BondFurieux" },
	},
	-- Mobile : saute haut, piqués et bourrasques.
	Volant = {
		TransformLevel = 13, TransformDuration = 30, TransformCooldown = 80,
		Stats = { Defense = 0.02, AttackSpeed = 1.05, Reach = 1.0, Stamina = 1.2, Jump = 1.3 },
		Hybrid = { Health = 0.3, Damage = 0.3, Speed = 0.12, Armor = 0.04, Jump = 0.3, AttackSpeed = 0.15, Reach = 0.2 },
		HybridScale = 1.25,
		InsectFillers = { "IF_Volant_Piqure", "IF_Volant_Pique", "IF_Volant_Bourrasque", "IF_Volant_Plongeon" },
		HybridFillers = { "HI_Volant_Aiguillon", "HI_Volant_PiqueFoudroyant", "HI_Volant_Cyclone", "HI_Volant_ChuteLibre" },
	},
	-- Longue portée et contrôle (soie, venin, prises).
	Tisseur = {
		TransformLevel = 14, TransformDuration = 35, TransformCooldown = 85,
		Stats = { Defense = 0.04, AttackSpeed = 0.95, Reach = 1.3, Stamina = 1.0, Jump = 1.0 },
		Hybrid = { Health = 0.3, Damage = 0.3, Speed = 0.08, Armor = 0.06, Jump = 0.1, AttackSpeed = 0.1, Reach = 0.35 },
		HybridScale = 1.25,
		InsectFillers = { "IF_Tisseur_Crochets", "IF_Tisseur_JetDeSoie", "IF_Tisseur_Filet", "IF_Tisseur_Ligoter" },
		HybridFillers = { "HI_Tisseur_Venin", "HI_Tisseur_SalveDeSoie", "HI_Tisseur_Cocon", "HI_Tisseur_Etreinte" },
	},
	-- Chasseur de mare : endurant, jets d'eau et prises.
	Aquatique = {
		TransformLevel = 13, TransformDuration = 30, TransformCooldown = 80,
		Stats = { Defense = 0.05, AttackSpeed = 1.0, Reach = 1.1, Stamina = 1.3, Jump = 1.0 },
		Hybrid = { Health = 0.35, Damage = 0.3, Speed = 0.1, Armor = 0.06, Jump = 0.15, AttackSpeed = 0.15, Reach = 0.25 },
		HybridScale = 1.25,
		InsectFillers = { "IF_Aquatique_Happer", "IF_Aquatique_JetDEau", "IF_Aquatique_Remous", "IF_Aquatique_Saisie" },
		HybridFillers = { "HI_Aquatique_Broyeur", "HI_Aquatique_Torrent", "HI_Aquatique_Maelstrom", "HI_Aquatique_Etau" },
	},
}

-- Rôle de chaque espèce non-animale d'InsectData (vérifié au chargement, voir plus bas).
local ROLE_BY_SPECIES: { [string]: Role } = {
	-- Terrestres
	FourmiRousse = "Rapide", ManteReligieuse = "Assassin", LucaneCerfVolant = "Tank", ScarabeeHercule = "Tank",
	VeuveNoire = "Tisseur", AraigneeSauteuse = "Assassin", ScorpionEmpereur = "Tank", Sauterelle = "Rapide",
	Coccinelle = "Tank", TermiteSoldat = "Tisseur", ScolopendreGeante = "Assassin", PhasmeBaton = "Assassin",
	Bousier = "Tank",
	-- Volants
	AbeilleMellifere = "Volant", FrelonAsiatique = "Volant", LibelluleEmpereur = "Volant", PapillonMonarque = "Volant",
	MoustiqueTigre = "Rapide", Luciole = "Volant", MoucheTaon = "Rapide", ScarabeeBombardier = "Tank",
	Cigale = "Volant", GuepeEmeraude = "Assassin",
	-- Aquatiques
	Gerris = "Aquatique", DytiqueBorde = "Aquatique", Nepe = "Aquatique", Notonecte = "Aquatique",
	LarvePhrygane = "Tank", Argyronete = "Tisseur", Ephemere = "Aquatique", PunaiseEauGeante = "Aquatique",
}

-- Surcharges par espèce (partielles). InsectAttacks ne comble que les touches que l'espèce n'a pas
-- déjà (ses pouvoirs d'InsectData restent prioritaires) ; HybridAttacks couvre les 4 touches.
local SPECIES: { [string]: SpeciesOverride } = {
	FourmiRousse = {
		TransformLevel = 12,
		InsectAttacks = { "IF_FourmiRousse_MorsureAcide", "IF_FourmiRousse_Mandibules" },
		HybridAttacks = { "HI_FourmiRousse_PoingsAcides", "HI_FourmiRousse_Geyser", "HI_FourmiRousse_Legion", "HI_FourmiRousse_Broyeuses" },
	},
	ScarabeeHercule = {
		Stats = { Defense = 0.1, AttackSpeed = 0.8 },
		Hybrid = { Health = 0.6 },
		InsectAttacks = { "IF_ScarabeeHercule_CoupDeCorne", "IF_ScarabeeHercule_Soulevement", "IF_ScarabeeHercule_Etau" },
		HybridAttacks = { "HI_ScarabeeHercule_PoingsTitan", "HI_ScarabeeHercule_ChargeTitan", "HI_ScarabeeHercule_Seisme", "HI_ScarabeeHercule_Projection" },
	},
	ManteReligieuse = {
		TransformDuration = 25,
		Stats = { AttackSpeed = 1.3, Reach = 1.15 },
		InsectAttacks = { "IF_ManteReligieuse_Fauchage", "IF_ManteReligieuse_Frappe" },
		HybridAttacks = { "HI_ManteReligieuse_Faux", "HI_ManteReligieuse_Guillotine", "HI_ManteReligieuse_DanseDesLames", "HI_ManteReligieuse_Etreinte" },
	},
	GuepeEmeraude = {
		Stats = { Jump = 1.35, Stamina = 1.2 },
		Hybrid = { Jump = 0.3 },
		InsectAttacks = { "IF_GuepeEmeraude_DardRapide", "IF_GuepeEmeraude_Essaim", "IF_GuepeEmeraude_DashPique" },
		HybridAttacks = { "HI_GuepeEmeraude_LamesDards", "HI_GuepeEmeraude_TempeteDAiles", "HI_GuepeEmeraude_Plongeon", "HI_GuepeEmeraude_DardNeuro" },
	},
	VeuveNoire = {
		HybridAttacks = { "HI_VeuveNoire_CrochetsMortels", "HI_VeuveNoire_SalveVenin", "HI_VeuveNoire_FiletGeant", "HI_VeuveNoire_BaiserMortel" },
	},
	-- Fragile : aucune défense, mais très endurant et aérien.
	PapillonMonarque = {
		Stats = { Defense = 0, AttackSpeed = 1.0, Stamina = 1.6, Jump = 1.4 },
		Hybrid = { Health = 0.2, Damage = 0.25 },
		InsectAttacks = { "IF_PapillonMonarque_Trompe", "IF_PapillonMonarque_Ecailles", "IF_PapillonMonarque_Battement" },
		HybridAttacks = { "HI_PapillonMonarque_PaumesToxiques", "HI_PapillonMonarque_Tornade", "HI_PapillonMonarque_Envol", "HI_PapillonMonarque_NuageToxique" },
	},
	-- Le plus rapide du jeu.
	LibelluleEmpereur = {
		TransformLevel = 14,
		Stats = { AttackSpeed = 1.2, Stamina = 1.7, Jump = 1.4 },
		Hybrid = { Speed = 0.25 },
		InsectAttacks = { "IF_LibelluleEmpereur_Machoires", "IF_LibelluleEmpereur_Interception", "IF_LibelluleEmpereur_Vrille" },
		HybridAttacks = { "HI_LibelluleEmpereur_Serres", "HI_LibelluleEmpereur_Supersonique", "HI_LibelluleEmpereur_AilesLames", "HI_LibelluleEmpereur_Rapt" },
	},
	-- Bagarreur trapu (E/R/Passive dans InsectData).
	Bousier = {
		Stats = { Defense = 0.1, AttackSpeed = 0.9, Reach = 1.15 },
		HybridScale = 1.3,
		InsectAttacks = { "IF_Bousier_CoupDePelle", "IF_Bousier_Pelletee" },
		HybridAttacks = { "HI_Bousier_Poings", "HI_Bousier_BouleGeante", "HI_Bousier_RouleauCompresseur", "HI_Bousier_Eruption" },
	},
}

local NEUTRAL_STATS: FormStats = table.freeze({ Defense = 0, AttackSpeed = 1, Reach = 1, Stamina = 1, Jump = 1 })
local ZERO_BONUS: TransformBonus = table.freeze({ Damage = 0, Armor = 0, Speed = 0, Health = 0 })
local EMPTY: { string } = table.freeze({})

local configCache: { [string]: FormConfig } = {}
local hybridStatsCache: { [string]: FormStats } = {}
local bonusCache: { [string]: TransformBonus } = {}
local insectIdsCache: { [string]: { string } } = {}
local hybridIdsCache: { [string]: { string } } = {}

local function roleFor(speciesId: string): Role
	local role = ROLE_BY_SPECIES[speciesId]
	if role then
		return role
	end
	local species = InsectData[speciesId]
	local category = species and species.Category
	return if category == "Volant" then "Volant" elseif category == "Aquatique" then "Aquatique" else "Rapide"
end

local function speciesOf(player: Player): string
	return (player:GetAttribute("Species") :: string?) or DEFAULT_SPECIES
end

-- Config complète d'une espèce : valeurs du rôle + surcharges de l'espèce (mise en cache).
function InsectForms.Get(speciesId: string): FormConfig
	local cached = configCache[speciesId]
	if cached then
		return cached
	end
	local role = roleFor(speciesId)
	local defaults = ROLES[role]
	local override: SpeciesOverride = SPECIES[speciesId] or {}
	local so: StatsOverride = override.Stats or {}
	local ho: HybridOverride = override.Hybrid or {}
	local ds, dh = defaults.Stats, defaults.Hybrid
	local config: FormConfig = {
		Role = role,
		TransformLevel = override.TransformLevel or defaults.TransformLevel,
		TransformDuration = override.TransformDuration or defaults.TransformDuration,
		TransformCooldown = override.TransformCooldown or defaults.TransformCooldown,
		Stats = table.freeze({
			Defense = so.Defense or ds.Defense,
			AttackSpeed = so.AttackSpeed or ds.AttackSpeed,
			Reach = so.Reach or ds.Reach,
			Stamina = so.Stamina or ds.Stamina,
			Jump = so.Jump or ds.Jump,
		}),
		InsectAttacks = override.InsectAttacks or EMPTY,
		HybridAttacks = override.HybridAttacks or EMPTY,
		Hybrid = table.freeze({
			Health = ho.Health or dh.Health,
			Damage = ho.Damage or dh.Damage,
			Speed = ho.Speed or dh.Speed,
			Armor = ho.Armor or dh.Armor,
			Jump = ho.Jump or dh.Jump,
			AttackSpeed = ho.AttackSpeed or dh.AttackSpeed,
			Reach = ho.Reach or dh.Reach,
		}),
		HybridScale = override.HybridScale or defaults.HybridScale,
		InsectModel = override.InsectModel,
		-- Nom par défaut : il suffit de créer ReplicatedStorage.Assets.HybridRigs.Hybride_<Espece>.
		HybridModel = override.HybridModel or ("Hybride_" .. speciesId),
	}
	table.freeze(config)
	configCache[speciesId] = config
	return config
end

-- Faux pour les animaux jouables et les espèces inconnues.
function InsectForms.CanTransformSpecies(speciesId: string): boolean
	local species = InsectData[speciesId]
	return species ~= nil and species.Category ~= "Animal"
end

local function append(list: { string }, ids: { string })
	for _, id in ipairs(ids) do
		table.insert(list, id)
	end
end

-- Attaques d'une forme, par ordre de priorité (la recherche par touche prend la première) :
--   insecte = pouvoirs de l'espèce, puis InsectAttacks, puis les attaques du rôle ;
--   hybride = passifs de l'espèce, puis HybridAttacks, puis les attaques hybrides du rôle.
-- Animaux jouables : leurs pouvoirs inchangés.
function InsectForms.AbilityIds(speciesId: string, transformed: boolean): { string }
	local cache = if transformed then hybridIdsCache else insectIdsCache
	local cached = cache[speciesId]
	if cached then
		return cached
	end
	local species = InsectData[speciesId]
	if not species then
		return EMPTY
	end
	if species.Category == "Animal" then
		cache[speciesId] = species.Abilities
		return species.Abilities
	end
	local config = InsectForms.Get(speciesId)
	local defaults = ROLES[config.Role]
	local ids: { string } = {}
	if transformed then
		for _, id in ipairs(species.Abilities) do
			local definition = AbilityCatalog[id]
			if definition and definition.Slot == "Passive" then
				table.insert(ids, id)
			end
		end
		append(ids, config.HybridAttacks)
		append(ids, defaults.HybridFillers)
	else
		append(ids, species.Abilities)
		append(ids, config.InsectAttacks)
		append(ids, defaults.InsectFillers)
	end
	table.freeze(ids)
	cache[speciesId] = ids
	return ids
end

-- Forme homme-insecte active (posée par TransformService ; seul l'adulte peut l'être).
function InsectForms.IsTransformed(player: Player): boolean
	return player:GetAttribute("Transformed") == true and player:GetAttribute("Stage") == "Adulte"
end

function InsectForms.ActiveAbilities(player: Player): { string }
	return InsectForms.AbilityIds(speciesOf(player), InsectForms.IsTransformed(player))
end

-- Premier pouvoir de la liste sur cette touche.
function InsectForms.FindForSlot(ids: { string }, slot: string): (string?, AbilityCatalog.AbilityDefinition?)
	for _, id in ipairs(ids) do
		local definition = AbilityCatalog[id]
		if definition and definition.Slot == slot then
			return id, definition
		end
	end
	return nil, nil
end

-- Stats de combat d'une espèce ; en forme hybride : Defense + Armor, les autres × (1 + bonus).
function InsectForms.StatsForSpecies(speciesId: string, transformed: boolean): FormStats
	if not InsectForms.CanTransformSpecies(speciesId) then
		return NEUTRAL_STATS -- animaux jouables : inchangés
	end
	local config = InsectForms.Get(speciesId)
	if not transformed then
		return config.Stats
	end
	local cached = hybridStatsCache[speciesId]
	if cached then
		return cached
	end
	local base, bonus = config.Stats, config.Hybrid
	local stats: FormStats = table.freeze({
		Defense = base.Defense + bonus.Armor,
		AttackSpeed = base.AttackSpeed * (1 + bonus.AttackSpeed),
		Reach = base.Reach * (1 + bonus.Reach),
		Stamina = base.Stamina,
		Jump = base.Jump * (1 + bonus.Jump),
	})
	hybridStatsCache[speciesId] = stats
	return stats
end

function InsectForms.StatsFor(player: Player): FormStats
	return InsectForms.StatsForSpecies(speciesOf(player), InsectForms.IsTransformed(player))
end

-- Bonus de vie / dégâts / vitesse de la forme hybride (zéros sinon). Armor = 0 : l'armure hybride
-- est déjà comptée dans StatsFor().Defense.
function InsectForms.TransformBonus(player: Player): TransformBonus
	if not InsectForms.IsTransformed(player) then
		return ZERO_BONUS
	end
	local speciesId = speciesOf(player)
	if not InsectForms.CanTransformSpecies(speciesId) then
		return ZERO_BONUS
	end
	local cached = bonusCache[speciesId]
	if cached then
		return cached
	end
	local hybrid = InsectForms.Get(speciesId).Hybrid
	local bonus: TransformBonus = table.freeze({ Damage = hybrid.Damage, Armor = 0, Speed = hybrid.Speed, Health = hybrid.Health })
	bonusCache[speciesId] = bonus
	return bonus
end

-- Auto-vérification au chargement (aucun type-checker dans le projet) : une donnée cassée
-- doit échouer tout de suite, pas en plein combat.
do
	local function check(ids: { string }, label: string, fullKit: boolean)
		local seen: { [string]: boolean } = {}
		for _, id in ipairs(ids) do
			local definition = AbilityCatalog[id]
			if not definition then
				error("InsectForms : attaque inconnue " .. id .. " (" .. label .. ")")
			end
			seen[definition.Slot] = true
		end
		if fullKit then
			for _, slot in ipairs(InsectForms.SLOTS) do
				if not seen[slot] then
					error("InsectForms : touche " .. slot .. " manquante (" .. label .. ")")
				end
			end
		end
	end
	for id, species in pairs(InsectData) do
		if species.Category ~= "Animal" and ROLE_BY_SPECIES[id] == nil then
			error("InsectForms : rôle manquant pour " .. id)
		end
	end
	for role, defaults in pairs(ROLES) do
		check(defaults.InsectFillers, role .. " insecte", true)
		check(defaults.HybridFillers, role .. " hybride", true)
	end
	for id, override in pairs(SPECIES) do
		if not InsectData[id] then
			error("InsectForms : espèce inconnue " .. id)
		end
		check(override.InsectAttacks or EMPTY, id .. " insecte", false)
		check(override.HybridAttacks or EMPTY, id .. " hybride", override.HybridAttacks ~= nil)
	end
end

return InsectForms
