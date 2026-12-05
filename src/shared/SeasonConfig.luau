--!strict
-- SeasonConfig.luau
-- Configuration partagée des 4 saisons (Printemps, Été, Automne, Hiver). Les saisons ne tournent
-- plus : chacune règne en permanence sur un quadrant de la carte (voir SeasonZones).

export type SeasonName = "Printemps" | "Ete" | "Automne" | "Hiver"

-- Apparence d'une zone : sol (matériau du Terrain propre à la zone), feuillage, étalonnage et
-- atmosphère (appliqués côté client selon la position de la caméra).
export type SeasonLook = {
	GroundMaterial: Enum.Material,
	Grass: Color3,
	Leaves: Color3,
	LeafTransparency: number,
	Tint: Color3,
	Saturation: number,
	Contrast: number,
	AtmosphereColor: Color3,
	AtmosphereDecay: Color3,
	Density: number,
	Haze: number,
	Glare: number,
}

export type SeasonInfo = {
	Name: SeasonName,
	DisplayName: string,
	DayAmbientTemp: number,
	NightAmbientTemp: number,
	GrowthSpeedMultiplier: number,
	ThirstDrainMultiplier: number,
	PondFrozen: boolean,
	Description: string,
	Look: SeasonLook,
	RainFactor: number, -- part de la pluie globale (RainIntensity) qui tombe dans la zone
	Precipitation: "Rain" | "Snow" | "None",
	AmbientFx: string, -- particules d'ambiance (WorldFxController)
	FlightBonus: number, -- multiplicateur de vol dans la zone
	-- À régler dans Studio : id de la boucle d'ambiance ("rbxassetid://..."), "" = silence.
	AmbientSoundId: string,
}

local SeasonConfig = {
	Order = { "Printemps", "Ete", "Automne", "Hiver" } :: { SeasonName },
	-- Marcher dans la neige / sur la glace ralentit (raycast au sol, SurvivalService).
	SNOW_WALK_MULTIPLIER = 0.8,

	Seasons = {
		Printemps = {
			Name = "Printemps",
			DisplayName = "🌸 Printemps",
			DayAmbientTemp = 22,
			NightAmbientTemp = 12,
			GrowthSpeedMultiplier = 1.25,
			ThirstDrainMultiplier = 0.8,
			PondFrozen = false,
			Description = "Fleurs et gouttes de rosée abondantes. Croissance des larves accélérée (+25%).",
			Look = {
				GroundMaterial = Enum.Material.Grass,
				Grass = Color3.fromRGB(110, 175, 75),
				Leaves = Color3.fromRGB(95, 165, 70),
				LeafTransparency = 0,
				Tint = Color3.fromRGB(255, 255, 255),
				Saturation = 0.1,
				Contrast = 0.02,
				AtmosphereColor = Color3.fromRGB(200, 220, 240),
				AtmosphereDecay = Color3.fromRGB(170, 195, 225),
				Density = 0.3,
				Haze = 1,
				Glare = 0,
			},
			RainFactor = 1,
			Precipitation = "Rain",
			AmbientFx = "SpringPollen",
			FlightBonus = 1,
			AmbientSoundId = "",
		},
		Ete = {
			Name = "Ete",
			DisplayName = "☀️ Été",
			DayAmbientTemp = 34,
			NightAmbientTemp = 22,
			GrowthSpeedMultiplier = 1.0,
			ThirstDrainMultiplier = 1.6,
			PondFrozen = false,
			Description = "Fortes chaleurs. Les petites flaques sèchent, obligeant à boire à la mare.",
			Look = {
				GroundMaterial = Enum.Material.LeafyGrass,
				Grass = Color3.fromRGB(150, 165, 70),
				Leaves = Color3.fromRGB(70, 130, 50),
				LeafTransparency = 0,
				Tint = Color3.fromRGB(255, 245, 225),
				Saturation = 0.15,
				Contrast = 0.06,
				AtmosphereColor = Color3.fromRGB(240, 225, 190),
				AtmosphereDecay = Color3.fromRGB(225, 190, 140),
				Density = 0.28,
				Haze = 1.5,
				Glare = 0.4,
			},
			RainFactor = 0.15,
			Precipitation = "Rain",
			AmbientFx = "SummerFireflies",
			FlightBonus = 1.15,
			AmbientSoundId = "",
		},
		Automne = {
			Name = "Automne",
			DisplayName = "🍁 Automne",
			DayAmbientTemp = 16,
			NightAmbientTemp = 8,
			GrowthSpeedMultiplier = 1.0,
			ThirstDrainMultiplier = 1.0,
			PondFrozen = false,
			Description = "Chute de fruits mûrs et de feuilles mortes, brume et champignons.",
			Look = {
				GroundMaterial = Enum.Material.Ground,
				Grass = Color3.fromRGB(150, 130, 70),
				Leaves = Color3.fromRGB(210, 120, 40),
				LeafTransparency = 0,
				Tint = Color3.fromRGB(255, 235, 210),
				Saturation = 0.05,
				Contrast = 0.04,
				AtmosphereColor = Color3.fromRGB(220, 190, 160),
				AtmosphereDecay = Color3.fromRGB(180, 140, 110),
				Density = 0.4,
				Haze = 2,
				Glare = 0,
			},
			RainFactor = 0.6,
			Precipitation = "Rain",
			AmbientFx = "AutumnLeaves",
			FlightBonus = 1,
			AmbientSoundId = "",
		},
		Hiver = {
			Name = "Hiver",
			DisplayName = "❄️ Hiver",
			DayAmbientTemp = 0,
			NightAmbientTemp = -8,
			GrowthSpeedMultiplier = 0.75,
			ThirstDrainMultiplier = 0.7,
			-- Les petits cours d'eau gèlent ; la Mare ne garde qu'un anneau de glace (centre ouvert).
			PondFrozen = true,
			Description = "Froid glacial, neige et ruisseaux gelés. Abritez-vous sous terre ou dans une colonie !",
			Look = {
				GroundMaterial = Enum.Material.Snow,
				Grass = Color3.fromRGB(235, 240, 245),
				Leaves = Color3.fromRGB(120, 105, 90),
				LeafTransparency = 0.65,
				Tint = Color3.fromRGB(225, 235, 255),
				Saturation = -0.2,
				Contrast = 0.03,
				AtmosphereColor = Color3.fromRGB(215, 225, 240),
				AtmosphereDecay = Color3.fromRGB(175, 190, 215),
				Density = 0.45,
				Haze = 2.5,
				Glare = 0,
			},
			RainFactor = 0,
			Precipitation = "Snow",
			AmbientFx = "WinterFrost",
			FlightBonus = 1,
			AmbientSoundId = "",
		},
	} :: { [string]: SeasonInfo },
}

return SeasonConfig
