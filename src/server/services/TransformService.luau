--!strict
-- TransformService.luau
-- Forme homme-insecte : dès le niveau TransformLevel de son espèce (shared/InsectForms), un adulte
-- peut se transformer (touche Y) pour une durée limitée, puis revient à sa forme insecte et attend
-- la fin d'un temps de recharge. Serveur autoritaire : le client n'envoie que RequestTransform,
-- toutes les conditions (niveau, stade, recharge, étourdissement, prise) sont vérifiées ici.
--
-- État répliqué par attributs du JOUEUR (lus par le hotbar et AbilityController) :
--   CanTransform (true | nil)          : conditions de niveau/stade/espèce remplies
--   Transformed (true | nil)           : forme homme-insecte active
--   TransformEndsAt (number | nil)     : fin de la forme, heure serveur (workspace:GetServerTimeNow())
--   TransformCooldownUntil (number|nil): fin de la recharge, heure serveur
-- Le personnage et son Humanoid ne sont jamais remplacés : seul le corps InsectVisual est
-- reconstruit (statuts, prises et crédit de kill conservés) ; l'animateur client se relie seul au
-- nouveau conteneur. Mort / nouvelle vie : ProgressionService.ResetExperience efface ces attributs ;
-- tout changement de stade (EvolutionDomain.SetStage) annule la forme.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Remotes = require(ReplicatedStorage.shared.Remotes)
local InsectForms = require(ReplicatedStorage.shared.InsectForms)
local InsectBodyPlans = require(ReplicatedStorage.shared.InsectBodyPlans)
local JumpProfiles = require(ReplicatedStorage.shared.JumpProfiles)
local GameConstants = require(ServerScriptService.constant.GameConstants)
local EvolutionDomain = require(ServerScriptService.domain.EvolutionDomain)
local InsectVisualService = require(ServerScriptService.services.InsectVisualService)
local MovementService = require(ServerScriptService.services.MovementService)
local StatusEffectService = require(ServerScriptService.services.StatusEffectService)
local CombatService = require(ServerScriptService.services.CombatService)

local TransformService = {}

local REQUESTS_PER_SECOND = 2
local SHAKE_INTENSITY = 0.5
local SHAKE_DURATION = 0.35
local WATCHED_ATTRIBUTES = { "Level", "Stage", "Species", "IsMother" }

-- Jeton par joueur : chaque transformation / retour l'incrémente, ce qui rend caduque la minuterie
-- de retour automatique d'une forme précédente.
local tokens: { [Player]: number } = {}

local function speciesOf(player: Player): string
	return (player:GetAttribute("Species") :: string?) or GameConstants.DEFAULT_SPECIES
end

local function bumpToken(player: Player): number
	local token = (tokens[player] or 0) + 1
	tokens[player] = token
	return token
end

local function aliveCharacter(player: Player): Model?
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not character or not humanoid or humanoid.Health <= 0 then
		return nil
	end
	return character
end

local function notify(player: Player, message: string)
	Remotes.Get("NotifyClient"):FireClient(player, message, "info")
end

local function refuse(player: Player, reason: string)
	Remotes.Get("AbilityFeedback"):FireClient(player, false, reason)
end

-- Conditions de forme recalculées côté serveur (l'attribut CanTransform n'est qu'un affichage).
local function isEligible(player: Player, speciesId: string): boolean
	return player:GetAttribute("Stage") == "Adulte"
		and player:GetAttribute("IsMother") ~= true
		and InsectForms.CanTransformSpecies(speciesId)
		and EvolutionDomain.GetLevel(player) >= InsectForms.Get(speciesId).TransformLevel
end

local function refresh(player: Player)
	local can = isEligible(player, speciesOf(player))
	if can == (player:GetAttribute("CanTransform") == true) then
		return
	end
	player:SetAttribute("CanTransform", if can then true else nil)
	if can then
		notify(player, "🦾 Transformation homme-insecte débloquée ! Appuyez sur Y.")
	end
end

-- Applique la forme courante (attribut Transformed déjà posé ou effacé) : vie max et vitesse
-- (même POURCENTAGE de vie), corps, saut, effets.
local function applyForm(player: Player, character: Model, speciesId: string, entering: boolean)
	EvolutionDomain.ApplyLevel(player, 0)
	InsectVisualService.ApplyVisual(character, speciesId, "Adulte", player:GetAttribute("Mutation") :: string?, if entering then "Hybride" else "Insecte")
	MovementService.SetBaseJumpPower(player, JumpProfiles.PowerFor(speciesId, "Adulte") * InsectForms.StatsFor(player).Jump)
	Remotes.Get("CombatFx"):FireAllClients("Transform", character, InsectBodyPlans.Get(speciesId).Primary, entering)
	Remotes.Get("CameraShake"):FireClient(player, SHAKE_INTENSITY, SHAKE_DURATION)
end

-- Retour à la forme insecte + recharge. `rebuild` = faux quand le corps est déjà reconstruit ailleurs.
local function revert(player: Player, rebuild: boolean)
	local speciesId = speciesOf(player)
	local cooldown = InsectForms.Get(speciesId).TransformCooldown
	player:SetAttribute("Transformed", nil)
	player:SetAttribute("TransformEndsAt", nil)
	player:SetAttribute("TransformCooldownUntil", workspace:GetServerTimeNow() + cooldown)
	bumpToken(player)
	local character = aliveCharacter(player)
	if rebuild and character and player:GetAttribute("Stage") == "Adulte" then
		local ok, err = pcall(applyForm, player, character, speciesId, false)
		if not ok then
			warn("[TransformService] retour à la forme insecte de " .. player.Name .. " : " .. tostring(err))
		end
		notify(player, string.format("Forme normale. Transformation rechargée dans %d s.", math.ceil(cooldown)))
	end
end

local function transform(player: Player, character: Model, speciesId: string)
	local duration = InsectForms.Get(speciesId).TransformDuration
	player:SetAttribute("Transformed", true)
	player:SetAttribute("TransformEndsAt", workspace:GetServerTimeNow() + duration)
	local token = bumpToken(player)
	local lifeToken = player:GetAttribute("LifeToken")
	-- Corps hybride jamais testé pour toutes les espèces / rig Studio fourni par l'utilisateur :
	-- un échec de construction ne doit pas laisser le joueur "transformé" sans corps ni minuterie.
	local ok, err = pcall(applyForm, player, character, speciesId, true)
	if not ok then
		warn("[TransformService] transformation de " .. player.Name .. " : " .. tostring(err))
		revert(player, true)
		return
	end
	notify(player, string.format("🦾 Forme homme-insecte ! (%d s, Y pour revenir)", math.ceil(duration)))
	task.delay(duration, function()
		-- Forme remplacée, annulée (stade, mort) ou joueur parti : ce rappel n'a plus d'objet.
		if tokens[player] ~= token
			or player:GetAttribute("LifeToken") ~= lifeToken
			or player:GetAttribute("Transformed") ~= true
			or character.Parent == nil
		then
			return
		end
		revert(player, true)
	end)
end

local function onRequestTransform(player: Player)
	if not CombatService.AllowRequest(player, "Transform", REQUESTS_PER_SECOND) then
		return
	end
	local character = aliveCharacter(player)
	if not character then
		return
	end
	-- Déjà transformé : retour anticipé, toujours permis (même étourdi ou agrippé).
	if player:GetAttribute("Transformed") == true then
		revert(player, true)
		return
	end
	local speciesId = speciesOf(player)
	if player:GetAttribute("Stage") ~= "Adulte" or not InsectForms.CanTransformSpecies(speciesId) then
		refuse(player, "Seul un insecte adulte peut se transformer.")
		return
	end
	if player:GetAttribute("IsMother") == true then
		refuse(player, "Une Maman ne peut pas se transformer.")
		return
	end
	local level = InsectForms.Get(speciesId).TransformLevel
	if EvolutionDomain.GetLevel(player) < level then
		refuse(player, string.format("Transformation : niveau %d requis.", level))
		return
	end
	local remaining = ((player:GetAttribute("TransformCooldownUntil") :: number?) or 0) - workspace:GetServerTimeNow()
	if remaining > 0 then
		refuse(player, string.format("Transformation en recharge (%d s).", math.ceil(remaining)))
		return
	end
	if StatusEffectService.Has(character, "Stun") then
		refuse(player, "Impossible de se transformer étourdi.")
		return
	end
	if player:GetAttribute("IsGrabbed") == true or CombatService.IsGrabbing(player) then
		refuse(player, "Impossible de se transformer pendant une prise.")
		return
	end
	transform(player, character, speciesId)
end

local function watch(player: Player)
	for _, name in ipairs(WATCHED_ATTRIBUTES) do
		player:GetAttributeChangedSignal(name):Connect(function()
			-- Devenue Maman (colonie fondée) pendant la forme : la Maman ne reste jamais hybride.
			if name == "IsMother" and player:GetAttribute("IsMother") == true and player:GetAttribute("Transformed") == true then
				revert(player, true)
			end
			refresh(player)
		end)
	end
	refresh(player)
end

-- Retour forcé à la forme insecte (admin, tests) ; sans effet si le joueur n'est pas transformé.
function TransformService.Revert(player: Player)
	if player:GetAttribute("Transformed") == true then
		revert(player, true)
	end
end

function TransformService.Start()
	Remotes.Get("RequestTransform").OnServerEvent:Connect(onRequestTransform)
	Players.PlayerAdded:Connect(watch)
	for _, player in ipairs(Players:GetPlayers()) do
		watch(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		tokens[player] = nil
	end)
end

return TransformService
