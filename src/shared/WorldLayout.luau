--!strict
-- WorldLayout.luau
-- Source unique de vérité pour la géométrie de la Grande Map (GDD section 4) : données pures,
-- aucun service, aucun require. WorldGenerationService construit la carte à partir de ces
-- valeurs ; AnimalService, SeasonVisualService, ShowcaseService, DigService, GrowthAndNestService
-- et GameConstants les lisent au lieu de dupliquer des nombres.
--
-- Toutes les coordonnées liées au Terrain sont des multiples de 4 (taille d'un voxel) : les
-- berges, l'eau et les galeries tombent alors exactement sur la grille, sans demi-voxel.

export type Box = { MinX: number, MaxX: number, MinZ: number, MaxZ: number }

-- Taille de la carte : SEUL réglage à toucher. 1 = 4000x4000, 1.5 = 6000x6000, 2 = 8000x8000.
-- Scale() s'applique à toutes les coordonnées horizontales de la carte et à l'emprise horizontale
-- des zones d'eau/biomes (les ruisseaux restent connectés) ; JAMAIS à la taille des objets
-- (arbres, troncs, props), aux hauteurs, profondeurs ni largeurs de berge.
-- Les coordonnées posées à la main dans WorldGenerationService passent aussi par Scale().
local MAP_SCALE = 1.5
-- Graine de la génération procédurale (même graine = même carte).
local WORLD_SEED = 1992417

-- Arrondi à 4 studs : reste sur la grille des voxels du Terrain.
local function Scale(n: number): number
	return math.round(n * MAP_SCALE / 4) * 4
end

local GROUND_TOP_Y = 48 -- au-dessus de tout contenu Workspace préexistant (Baseplate inclus)
local GROUND_BOTTOM_Y = 8
local MAP_SIZE = Scale(4000) -- immense carte polyvalente (4000 x MAP_SCALE)
local MAP_HALF = MAP_SIZE / 2

-- Un biome (et une saison permanente, voir SeasonZones) par quadrant, le Grand Chêne au centre.
local BIOME_OFFSET = Scale(1200)

local TREE_POSITION = Vector3.new(0, GROUND_TOP_Y, 0)
local TRUNK_RADIUS = 14
local TRUNK_HEIGHT = 220

local POND_CENTER = Vector3.new(BIOME_OFFSET, GROUND_TOP_Y, -BIOME_OFFSET)
local POND_WATER_LEVEL = GROUND_TOP_Y - 8 -- en contrebas du sol : berges visibles tout autour
local POND_DEPTH = 16

local STUMP_CENTER = Vector3.new(-BIOME_OFFSET, GROUND_TOP_Y, -BIOME_OFFSET)

local WorldLayout = {
	MAP_SCALE = MAP_SCALE,
	WORLD_SEED = WORLD_SEED,
	Scale = Scale,

	GROUND_TOP_Y = GROUND_TOP_Y,
	GROUND_BOTTOM_Y = GROUND_BOTTOM_Y,
	MAP_SIZE = MAP_SIZE,
	MAP_HALF = MAP_HALF,

	-- "Le Grand Chêne"
	TREE_POSITION = TREE_POSITION,
	TRUNK_RADIUS = TRUNK_RADIUS,
	TRUNK_HEIGHT = TRUNK_HEIGHT,
	CANOPY_RADIUS = 100, -- emprise horizontale maximale des branches + feuillage
	OAK_CENTER = TREE_POSITION,
	OAK_RADIUS = Scale(180), -- zone du biome (racines, fruits tombés, litière)
	-- Corniche "EmplacementRuche" sur le tronc (côté -X), réservée à une future ruche.
	HIVE_POSITION = TREE_POSITION + Vector3.new(-(TRUNK_RADIUS + 4), TRUNK_HEIGHT * 0.55 + 1, 0),

	-- "La Mare" : boîte d'eau alignée sur les axes, centrée sur POND_CENTER.
	POND_CENTER = POND_CENTER,
	POND_RADIUS = Scale(200),
	POND_WATER_SIZE = Vector3.new(Scale(280), POND_DEPTH, Scale(208)), -- X, profondeur, Z
	POND_BANK_WIDTH = 8, -- berge de sable au niveau de l'eau, tout autour
	POND_WATER_LEVEL = POND_WATER_LEVEL, -- = attribut workspace "PondWaterLevel"
	POND_DEPTH = POND_DEPTH, -- fond à POND_WATER_LEVEL - POND_DEPTH

	-- "Le Ruisseau" : suite de boîtes d'eau (jamais tournées) qui serpente de la mare vers le
	-- Chêne. Même niveau d'eau que la mare ; chaque boîte devient une zone "PondZone".
	STREAM_CENTER = Vector3.new(Scale(440), GROUND_TOP_Y, Scale(-720)),
	STREAM_RADIUS = Scale(560),
	STREAM_DEPTH = 8,
	STREAM_BANK_WIDTH = 8,
	STREAM_SEGMENTS = {
		{ MinX = Scale(620), MaxX = Scale(1064), MinZ = Scale(-1212), MaxZ = Scale(-1188) }, -- sort de la mare vers l'ouest
		{ MinX = Scale(620), MaxX = Scale(644), MinZ = Scale(-1212), MaxZ = Scale(-680) }, -- descend vers le sud
		{ MinX = Scale(200), MaxX = Scale(644), MinZ = Scale(-704), MaxZ = Scale(-680) }, -- ouest
		{ MinX = Scale(200), MaxX = Scale(224), MinZ = Scale(-704), MaxZ = Scale(-220) }, -- sud
		{ MinX = Scale(-120), MaxX = Scale(224), MinZ = Scale(-244), MaxZ = Scale(-220) }, -- ouest, finit au sud du Chêne
	} :: { Box },

	-- "L'Étang de la Prairie" & son ruisseau : point d'eau en lisière est de la Prairie Fleurie.
	PRAIRIE_POND_CENTER = Vector3.new(Scale(-720), GROUND_TOP_Y, Scale(760)),
	PRAIRIE_POND_SIZE = Vector3.new(Scale(160), 12, Scale(120)),
	PRAIRIE_POND_DEPTH = 12,
	PRAIRIE_STREAM_SEGMENTS = {
		{ MinX = Scale(-644), MaxX = Scale(-380), MinZ = Scale(748), MaxZ = Scale(772) },
		{ MinX = Scale(-404), MaxX = Scale(-380), MinZ = Scale(340), MaxZ = Scale(772) },
		{ MinX = Scale(-404), MaxX = Scale(-180), MinZ = Scale(340), MaxZ = Scale(364) },
	} :: { Box },

	-- "Bassin de la Cascade" & "Rivière de l'Est" : au pied du massif montagneux Est, rejoint la Mare.
	WATERFALL_POOL_CENTER = Vector3.new(Scale(1320), GROUND_TOP_Y, Scale(-260)),
	WATERFALL_POOL_SIZE = Vector3.new(Scale(144), 12, Scale(128)),
	WATERFALL_POOL_DEPTH = 12,
	WATERFALL_ORIGIN = Vector3.new(Scale(1460), GROUND_TOP_Y + 96, Scale(-260)),
	EAST_RIVER_SEGMENTS = {
		{ MinX = Scale(1308), MaxX = Scale(1332), MinZ = Scale(-640), MaxZ = Scale(-320) },
		{ MinX = Scale(1188), MaxX = Scale(1332), MinZ = Scale(-640), MaxZ = Scale(-616) },
		{ MinX = Scale(1188), MaxX = Scale(1212), MinZ = Scale(-1100), MaxZ = Scale(-616) },
	} :: { Box },

	-- "Oasis du Sud" : point d'eau stratégique entre la Prairie et les Rochers Arides.
	SOUTH_OASIS_CENTER = Vector3.new(Scale(240), GROUND_TOP_Y, Scale(1240)),
	SOUTH_OASIS_SIZE = Vector3.new(Scale(168), 12, Scale(128)),
	SOUTH_OASIS_DEPTH = 12,

	-- "Bassin de l'Ouest" : point d'eau calme côté Souche / Bois mort.
	WEST_POND_CENTER = Vector3.new(Scale(-1240), GROUND_TOP_Y, Scale(-180)),
	WEST_POND_SIZE = Vector3.new(Scale(144), 12, Scale(112)),
	WEST_POND_DEPTH = 12,

	-- "La Prairie Fleurie"
	PRAIRIE_CENTER = Vector3.new(-BIOME_OFFSET, GROUND_TOP_Y, BIOME_OFFSET),
	PRAIRIE_RADIUS = Scale(420),

	-- "La Souche Pourrie & Les Galeries Souterraines"
	STUMP_CENTER = STUMP_CENTER,
	STUMP_RADIUS = Scale(240),

	-- "Le Coin des Rochers Arides"
	ROCKS_CENTER = Vector3.new(BIOME_OFFSET, GROUND_TOP_Y, BIOME_OFFSET),
	ROCKS_RADIUS = Scale(360),

	-- SpawnLocation "OeufSpawn" (centre de la dalle), près de l'entrée des galeries de la Souche.
	SPAWN_POSITION = STUMP_CENTER + Vector3.new(90, 0.5, 60),

	-- Galerie des modèles 3D (ShowcaseService) : juste au-delà du bord ouest, côté Souche.
	SHOWCASE_ORIGIN = Vector3.new(-MAP_HALF - 12, GROUND_TOP_Y, Scale(-640)),

	-- Arbres colossaux : un par zone de saison (clé = SeasonConfig.SeasonName), construits par
	-- WorldGenerationService. Le rayon dégagé et la clairière du nid ne dépendent pas de l'échelle.
	COLOSSAL_TREES = {
		Printemps = Vector3.new(Scale(-1500), GROUND_TOP_Y, Scale(400)),
		Ete = Vector3.new(Scale(760), GROUND_TOP_Y, Scale(760)),
		Automne = Vector3.new(Scale(-500), GROUND_TOP_Y, Scale(-1300)),
		Hiver = Vector3.new(Scale(700), GROUND_TOP_Y, Scale(-1560)),
	} :: { [string]: Vector3 },
	COLOSSAL_TREE_CLEAR_RADIUS = 160, -- ni colline, ni forêt, ni flore dans ce rayon
	COLOSSAL_NEST_OFFSET = Vector3.new(150, 0, 0), -- clairière plate du nid, à côté de chaque arbre

	-- Ruines : un point d'intérêt par zone de saison.
	RUINS = {
		Printemps = Vector3.new(Scale(-400), GROUND_TOP_Y, Scale(1500)),
		Ete = Vector3.new(Scale(1500), GROUND_TOP_Y, Scale(400)),
		Automne = Vector3.new(Scale(-1600), GROUND_TOP_Y, Scale(-500)),
		Hiver = Vector3.new(Scale(300), GROUND_TOP_Y, Scale(-1700)),
	} :: { [string]: Vector3 },
}

-- ============================================================
-- Auto-vérification au chargement : la mise à l'échelle ne doit jamais déconnecter l'eau.
-- ============================================================

-- Chevauchement (ou contact) de deux boîtes sur X et Z.
local function boxesTouch(a: Box, b: Box): boolean
	return a.MaxX >= b.MinX and b.MaxX >= a.MinX and a.MaxZ >= b.MinZ and b.MaxZ >= a.MinZ
end

local function waterBox(center: Vector3, size: Vector3): Box
	return { MinX = center.X - size.X / 2, MaxX = center.X + size.X / 2, MinZ = center.Z - size.Z / 2, MaxZ = center.Z + size.Z / 2 }
end

local SEGMENT_LISTS: { [string]: { Box } } = {
	STREAM_SEGMENTS = WorldLayout.STREAM_SEGMENTS,
	PRAIRIE_STREAM_SEGMENTS = WorldLayout.PRAIRIE_STREAM_SEGMENTS,
	EAST_RIVER_SEGMENTS = WorldLayout.EAST_RIVER_SEGMENTS,
}
for name, segments in pairs(SEGMENT_LISTS) do
	for i = 2, #segments do
		assert(boxesTouch(segments[i - 1], segments[i]), string.format("WorldLayout : %s[%d] et [%d] ne se touchent plus après mise à l'échelle", name, i - 1, i))
	end
end
local mareBox = waterBox(WorldLayout.POND_CENTER, WorldLayout.POND_WATER_SIZE)
assert(boxesTouch(WorldLayout.STREAM_SEGMENTS[1], mareBox), "WorldLayout : le Ruisseau ne sort plus de la Mare")
assert(boxesTouch(WorldLayout.PRAIRIE_STREAM_SEGMENTS[1], waterBox(WorldLayout.PRAIRIE_POND_CENTER, WorldLayout.PRAIRIE_POND_SIZE)), "WorldLayout : le ruisseau de la Prairie ne sort plus de l'étang")
assert(boxesTouch(WorldLayout.EAST_RIVER_SEGMENTS[1], waterBox(WorldLayout.WATERFALL_POOL_CENTER, WorldLayout.WATERFALL_POOL_SIZE)), "WorldLayout : la Rivière de l'Est ne sort plus du bassin de la cascade")
assert(boxesTouch(WorldLayout.EAST_RIVER_SEGMENTS[#WorldLayout.EAST_RIVER_SEGMENTS], mareBox), "WorldLayout : la Rivière de l'Est ne rejoint plus la Mare")
-- Même règle de quadrant que SeasonZones.At (module sans require : règle recopiée ici).
for season, position in pairs(WorldLayout.COLOSSAL_TREES) do
	local expected = if position.X >= 0 then (if position.Z < 0 then "Hiver" else "Ete") else (if position.Z >= 0 then "Printemps" else "Automne")
	assert(expected == season, "WorldLayout : l'arbre colossal " .. season .. " est dans la zone " .. expected)
end

return WorldLayout
