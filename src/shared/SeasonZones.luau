--!strict
-- SeasonZones.luau
-- Les 4 saisons existent EN MÊME TEMPS : une par quadrant de la carte (+Z = sud dans ce projet),
-- le Grand Chêne (0, 0) à la jonction des quatre.
--   x < 0, z >= 0 : Printemps (Prairie)      x >= 0, z >= 0 : Ete (Rochers Arides)
--   x < 0, z < 0  : Automne (Souche)         x >= 0, z < 0  : Hiver (Mare)
-- At() donne la saison "gameplay" d'un point (nette) ; Weights() donne un mélange doux sur une
-- bande de BLEND_WIDTH de part et d'autre des axes (éclairage, ambiances, particules).

local SeasonConfig = require(script.Parent.SeasonConfig)
local WorldLayout = require(script.Parent.WorldLayout)

type SeasonName = SeasonConfig.SeasonName

local SeasonZones = {}

SeasonZones.BLEND_WIDTH = WorldLayout.Scale(160)

local DEFAULT_MARGIN = 60

function SeasonZones.At(position: Vector3): SeasonName
	if position.X >= 0 then
		return if position.Z < 0 then "Hiver" else "Ete"
	end
	return if position.Z >= 0 then "Printemps" else "Automne"
end

local function smoothstep(edge0: number, edge1: number, x: number): number
	local t = math.clamp((x - edge0) / (edge1 - edge0), 0, 1)
	return t * t * (3 - 2 * t)
end

-- Poids de chaque saison en un point (somme = 1).
function SeasonZones.Weights(position: Vector3): { [SeasonName]: number }
	local blend = SeasonZones.BLEND_WIDTH
	local wx = smoothstep(-blend, blend, position.X)
	local wz = smoothstep(-blend, blend, position.Z)
	return {
		Ete = wx * wz,
		Hiver = wx * (1 - wz),
		Printemps = (1 - wx) * wz,
		Automne = (1 - wx) * (1 - wz),
	}
end

function SeasonZones.Info(position: Vector3): SeasonConfig.SeasonInfo
	return SeasonConfig.Seasons[SeasonZones.At(position)]
end

-- Pluie qui tombe VRAIMENT en un point : pluie globale (RainIntensity) x RainFactor de la zone, 0 où il
-- neige. Precipitation = ce qui PEUT tomber dans la zone, pas ce qui tombe (même règle que SurvivalService).
function SeasonZones.RainAt(position: Vector3): number
	local info = SeasonZones.Info(position)
	local globalRain = workspace:GetAttribute("RainIntensity")
	if info.Precipitation ~= "Rain" or typeof(globalRain) ~= "number" then
		return 0
	end
	return math.clamp(globalRain * info.RainFactor, 0, 1)
end

-- Signe (X, Z) du quadrant d'une saison.
local function quadrantSigns(season: SeasonName): (number, number)
	if season == "Hiver" then
		return 1, -1
	elseif season == "Ete" then
		return 1, 1
	elseif season == "Printemps" then
		return -1, 1
	end
	return -1, -1
end

-- Centre du quadrant d'une saison, au niveau du sol.
function SeasonZones.Center(season: SeasonName): Vector3
	local sx, sz = quadrantSigns(season)
	local quarter = WorldLayout.MAP_HALF / 2
	return Vector3.new(sx * quarter, WorldLayout.GROUND_TOP_Y, sz * quarter)
end

-- Point X, Z tiré au hasard dans le quadrant d'une saison, hors bande de transition et loin du bord.
function SeasonZones.RandomPoint(season: SeasonName, rng: Random, margin: number?): (number, number)
	local sx, sz = quadrantSigns(season)
	local edge = WorldLayout.MAP_HALF - (margin or DEFAULT_MARGIN)
	local inner = SeasonZones.BLEND_WIDTH
	return sx * rng:NextNumber(inner, edge), sz * rng:NextNumber(inner, edge)
end

-- Auto-vérification au chargement.
do
	local far = WorldLayout.MAP_HALF - 1
	assert(SeasonZones.At(Vector3.new(-far, 0, far)) == "Printemps", "SeasonZones : coin Printemps")
	assert(SeasonZones.At(Vector3.new(far, 0, far)) == "Ete", "SeasonZones : coin Ete")
	assert(SeasonZones.At(Vector3.new(-far, 0, -far)) == "Automne", "SeasonZones : coin Automne")
	assert(SeasonZones.At(Vector3.new(far, 0, -far)) == "Hiver", "SeasonZones : coin Hiver")
	for _, point in ipairs({ Vector3.zero, Vector3.new(far, 0, -far) }) do
		local total = 0
		for _, weight in pairs(SeasonZones.Weights(point)) do
			total += weight
		end
		assert(math.abs(total - 1) <= 1e-6, "SeasonZones : la somme des poids doit valoir 1")
	end
	for _, season in ipairs(SeasonConfig.Order) do
		assert(SeasonZones.At(SeasonZones.Center(season)) == season, "SeasonZones : centre de " .. season)
	end
end

return SeasonZones
