--!strict
-- AccountRank.luau
-- Niveau de compte (docs/REFONTE_EVOLUTION.md, phase 5) : dérivé des PE cumulés. Les PE ne sont
-- jamais dépensés et la sauvegarde garde leur maximum, ils mesurent donc toute la carrière du joueur.
-- Chaque niveau donne +0,2 % d'XP permanent (plafonné à +10 %, EvolutionTraits.Totals), et des
-- titres jalonnent la progression (barre de pouvoirs, toasts de ProgressionService).
-- Pur (aucun service Roblox) : vérifié par tests/AccountRank.selfcheck.luau.

local AccountRank = {}

AccountRank.XP_PER_LEVEL = 0.002
AccountRank.XP_CAP = 0.10

AccountRank.TITLES = {
	{ Level = 1, Name = "Œuf curieux" },
	{ Level = 5, Name = "Larve aventurière" },
	{ Level = 10, Name = "Chasseur" },
	{ Level = 20, Name = "Survivant" },
	{ Level = 30, Name = "Naturaliste" },
	{ Level = 45, Name = "Légende" },
	{ Level = 60, Name = "Mythe vivant" },
}

-- 0 PE -> 1, 1 000 -> 6, 10 000 -> 16, 40 000 -> 32, 100 000 -> 51.
function AccountRank.Level(points: number): number
	return math.floor(math.sqrt(math.max(points, 0) / 40)) + 1
end

-- PE nécessaires pour atteindre `level`.
function AccountRank.PointsFor(level: number): number
	return (math.max(level, 1) - 1) ^ 2 * 40
end

function AccountRank.Title(level: number): string
	local name = AccountRank.TITLES[1].Name
	for _, title in ipairs(AccountRank.TITLES) do
		if level >= title.Level then
			name = title.Name
		end
	end
	return name
end

function AccountRank.XpBonus(level: number): number
	return math.min((level - 1) * AccountRank.XP_PER_LEVEL, AccountRank.XP_CAP)
end

return AccountRank
