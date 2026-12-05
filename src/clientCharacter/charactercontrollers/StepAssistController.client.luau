--!strict
-- StepAssistController.client.luau
-- 1) Aide à franchir les petites marches au sol (StarterCharacterScripts.characterControllers).
-- 0) Arrêt net quand on relâche la marche au sol (STOP_BRAKE).
-- 1 bis) Aide à la montée des pentes (collines, talus, racines) : voir slopeAssist.
-- 2) Dérive et poussée du vent au sol et en l'air (saut / chute libre) :
--    * En l'air (saut, chute depuis une branche) : le vent courbe la trajectoire horizontale
--    * Au sol en marche : le vent dévie légèrement la trajectoire (vent de travers), pousse dans le
--      dos ou freine de face
--    * Au sol à l'arrêt sous une forte rafale : les insectes exposés glissent légèrement sous la
--      bourrasque (les pattes à IK font alors de petits pas de recalage)
-- Exécuté sur Stepped (après le calcul interne du Humanoid et juste avant le solveur physique) pour
-- que la dérive du vent soit intégrée par la physique en respectant toutes les collisions.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local player = Players.LocalPlayer
local character = script.Parent.Parent :: Model
local rootPart = character:WaitForChild("HumanoidRootPart") :: BasePart
local humanoid = character:WaitForChild("Humanoid") :: Humanoid
local CharacterState = require(character:WaitForChild("characterState"):WaitForChild("CharacterState"))

local HOP_MARGIN = 0.15
-- Arrêt net : touche relâchée au sol, le Humanoid seul glissait ~0,2 s (2 studs pour une fourmi, les
-- deux tiers de son corps). On freine la vitesse horizontale : 5 % restants en ~0,06 s.
local STOP_BRAKE = 50 -- 1/s
local HOP_COOLDOWN = 0.12

-- Coefficients de dérive au vent (le vecteur reçu de GetEffectiveWind inclut déjà l'abri et le poids de l'espèce).
local GROUND_WALK_WIND_FACTOR = 0.30 -- déviation en marchant
local GROUND_IDLE_GUST_THRESHOLD = 9.0 -- vitesse de vent ressenti au-delà de laquelle une rafale pousse à l'arrêt
local GROUND_IDLE_WIND_FACTOR = 0.25 -- glissement sous une forte rafale à l'arrêt
local AIR_WIND_ACCEL = 1.65 -- accélération horizontale du vent pendant un saut / une chute
local AIR_WIND_MAX_CARRY = 0.75 -- vitesse max ajoutée par le vent en l'air (fraction du vent)

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.FilterDescendantsInstances = { character }
rayParams.IgnoreWater = true
rayParams.RespectCanCollide = true

local GROUNDED: { [Enum.HumanoidStateType]: boolean } = {
	[Enum.HumanoidStateType.Running] = true,
	[Enum.HumanoidStateType.RunningNoPhysics] = true,
	[Enum.HumanoidStateType.Landed] = true,
}

local nextHopAt = 0

-- Un insecte ne "trébuche" pas : mesuré en Play, la fourmi rapide (WalkSpeed 24) passait jusqu'à
-- 1,7 s en FallingDown en montant une pente de 48° (l'arête avant de sa boîte accroche la pente).
humanoid:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)

-- Pentes : seul le root (boîte) touche le sol, tête/pinces/pattes ne collisionnent pas. Le Humanoid
-- soulève mal une petite boîte sur une pente raide : elle bute dans la pente au lieu de monter. On lit
-- la pente juste devant le corps et on donne la vitesse verticale qui la suit, jusqu'à SLOPE_MAX_DEG.
-- Au-delà : grimpeurs (WallClimb, dès ~46°) et volants. Les marches nettes restent au petit bond.
local SLOPE_MAX_DEG = 62 -- le pli voxel au pied d'une pente de 55° se lit ~61° sur la normale
local SLOPE_MAX_TAN = math.tan(math.rad(SLOPE_MAX_DEG))
local SLOPE_MIN_TAN = math.tan(math.rad(6)) -- en dessous, le Humanoid suit seul
local SLOPE_MIN_NORMAL_Y = math.cos(math.rad(SLOPE_MAX_DEG + 7)) -- une vraie pente, pas un mur
local SLOPE_LOOKAHEAD = 0.35 -- studs devant l'avant du corps
local SLOPE_GROUND_GAP = 0.6 -- décollé de moins que ça (par l'aide elle-même) : on continue
local SLOPE_SLOWDOWN = 0.35 -- vitesse perdue à la pente max (fraction de WalkSpeed)

local slopeRise = 0 -- vitesse verticale donnée par l'aide à la frame précédente (0 = pas sur une pente)

-- Renvoie la vitesse verticale de la pente devant (0 si aucune pente à aider).
local function slopeAssist(direction: Vector3, velocity: Vector3, isGrounded: boolean): number
	local flat = Vector3.new(direction.X, 0, direction.Z)
	if flat.Magnitude < 0.1 or humanoid.WalkSpeed <= 0 then
		return 0
	end
	flat = flat.Unit
	local size = rootPart.Size
	local center = rootPart.Position
	local feetY = center.Y - humanoid.HipHeight - size.Y * 0.5
	if not isGrounded then
		-- Pas pendant un vrai saut ou une chute : seulement juste au-dessus du sol.
		if velocity.Y > humanoid.WalkSpeed or not workspace:Raycast(center, Vector3.new(0, feetY - center.Y - SLOPE_GROUND_GAP, 0), rayParams) then
			return 0
		end
	end
	-- Avant du corps dans la direction de marche (boîte allongée), puis sol visé d'en haut.
	local l = rootPart.CFrame:VectorToObjectSpace(flat)
	local ahead = math.abs(l.X) * size.X * 0.5 + math.abs(l.Z) * size.Z * 0.5 + SLOPE_LOOKAHEAD
	local top = ahead * SLOPE_MAX_TAN + 0.3
	local probe = Vector3.new(center.X + flat.X * ahead, feetY + top, center.Z + flat.Z * ahead)
	local hit = workspace:Raycast(probe, Vector3.new(0, -(top + 0.6), 0), rayParams)
	-- Départ dans la matière (mur, falaise) ou face trop raide : rien à faire ici.
	if not hit or hit.Distance < 0.01 or hit.Normal.Y < SLOPE_MIN_NORMAL_Y then
		return 0
	end
	-- Pente lue sur la normale (lisse sur le terrain) : sur une pente la boîte repose sur son arête
	-- avant et "flotte", donc l'écart de hauteur avec feetY la sous-estimait de 5 à 8 fois.
	local slope = -hit.Normal:Dot(flat) / hit.Normal.Y
	if hit.Position.Y < feetY - SLOPE_GROUND_GAP or slope < SLOPE_MIN_TAN or slope > SLOPE_MAX_TAN then
		return 0
	end
	-- × amplitude du stick (tactile / manette à mi-course ; MoveDirection, lui, est toujours unitaire).
	-- Sans entrée stick (clic pour se déplacer, déplacement scripté) : pleine vitesse, comme le Humanoid.
	local amplitude = CharacterState.GetMoveVector(humanoid).Magnitude
	if amplitude < 0.05 or amplitude > 1 then
		amplitude = 1
	end
	local speed = humanoid.WalkSpeed * amplitude * (1 - SLOPE_SLOWDOWN * slope / SLOPE_MAX_TAN)
	local rise = speed * slope
	if velocity.Y < rise then
		rootPart.AssemblyLinearVelocity = Vector3.new(flat.X * speed, rise, flat.Z * speed)
	end
	return rise
end

local connection = RunService.Stepped:Connect(function(_time: number, dt: number)
	if
		humanoid.Health <= 0
		or humanoid.PlatformStand
		or CharacterState.IsClimbingWall
		or CharacterState.IsFlying
		or CharacterState.IsSwimming
		or CharacterState.IsSwinging
		or player:GetAttribute("IsGrabbed") == true
		or ((character:GetAttribute("ImpulseUntil") :: number?) or 0) > os.clock()
	then
		slopeRise = 0 -- grimpe, vol, nage, impulsion : leur vitesse verticale n'est pas celle de l'aide
		return
	end

	local state = humanoid:GetState()
	local isGrounded = GROUNDED[state] == true and humanoid.FloorMaterial ~= Enum.Material.Air
	local velocity = rootPart.AssemblyLinearVelocity
	local measured = velocity -- vitesse réelle (avant la dérive du vent) pour le test "bloqué"
	local direction = humanoid.MoveDirection
	local isMoving = direction.Magnitude >= 0.1

	-- ---------- 0) Arrêt net (avant le vent : une forte rafale peut encore pousser l'insecte arrêté) ----------
	if isGrounded and not isMoving and (velocity.X * velocity.X + velocity.Z * velocity.Z) > 0.01 then
		local keep = math.exp(-STOP_BRAKE * dt)
		velocity = Vector3.new(velocity.X * keep, velocity.Y, velocity.Z * keep)
		rootPart.AssemblyLinearVelocity = velocity
	end

	-- ---------- 1) Dérive & poussée du vent (en l'air et au sol) ----------
	local wind = CharacterState.GetEffectiveWind(rootPart, rayParams)
	local flatWind = Vector3.new(wind.X, 0, wind.Z)
	local windSpeed = flatWind.Magnitude
	if windSpeed > 0.4 then
		local windDir = flatWind / windSpeed
		if not isGrounded then
			-- En saut ou en chute libre : l'insecte n'a plus d'appui au sol et dérive dans le courant d'air.
			local horizVel = Vector3.new(velocity.X, 0, velocity.Z)
			local alongWind = horizVel:Dot(windDir)
			local maxAlong = humanoid.WalkSpeed + windSpeed * AIR_WIND_MAX_CARRY
			if alongWind < maxAlong then
				local push = flatWind * (AIR_WIND_ACCEL * math.min(dt, 1 / 20))
				velocity += push
				rootPart.AssemblyLinearVelocity = velocity
			end
		elseif humanoid.WalkSpeed > 0 then
			-- Au sol : déviation de la marche + léger recul/glissement à l'arrêt lors des fortes bourrasques.
			local baseWalkVel = Vector3.new(direction.X, 0, direction.Z) * humanoid.WalkSpeed
			local drift = Vector3.zero
			if isMoving then
				drift = flatWind * GROUND_WALK_WIND_FACTOR
			elseif windSpeed > GROUND_IDLE_GUST_THRESHOLD then
				drift = windDir * ((windSpeed - GROUND_IDLE_GUST_THRESHOLD) * GROUND_IDLE_WIND_FACTOR)
			end
			if drift.Magnitude > 0.15 then
				local targetHoriz = baseWalkVel + drift
				velocity = Vector3.new(targetHoriz.X, velocity.Y, targetHoriz.Z)
				rootPart.AssemblyLinearVelocity = velocity
			end
		end
	end

	-- ---------- 1 bis) Montée des pentes ----------
	local rise = if isMoving then slopeAssist(direction, velocity, isGrounded) else 0
	if rise == 0 and slopeRise > 0 and velocity.Y > 0 and velocity.Y <= slopeRise + 0.5 and state ~= Enum.HumanoidStateType.Jumping then
		-- Haut de pente (ou arrêt) : on rend la montée donnée par l'aide, sans quoi l'élan fait décoller
		-- l'insecte au sommet. Un vrai saut (état Jumping) garde sa vitesse.
		velocity = Vector3.new(velocity.X, 0, velocity.Z)
		rootPart.AssemblyLinearVelocity = velocity
	end
	slopeRise = rise

	-- ---------- 2) Franchissement automatique des petites marches ----------
	if not isGrounded or not isMoving or humanoid.WalkSpeed <= 0 then
		return
	end
	local now = os.clock()
	if now < nextHopAt then
		return
	end
	local flat = Vector3.new(direction.X, 0, direction.Z).Unit
	if Vector3.new(measured.X, 0, measured.Z):Dot(flat) > humanoid.WalkSpeed * 0.5 then
		return
	end
	local rise = CharacterState.StepHeight(rootPart, humanoid, direction, rayParams)
	if not rise then
		return
	end
	local needed = math.sqrt(2 * workspace.Gravity * (rise + HOP_MARGIN))
	if velocity.Y < needed then
		nextHopAt = now + HOP_COOLDOWN
		slopeRise = 0 -- le bond n'est pas une montée de pente : la frame suivante ne doit pas l'annuler
		CharacterState.WallJumpUntil = now + needed / workspace.Gravity
		humanoid:ChangeState(Enum.HumanoidStateType.Freefall)
		rootPart.AssemblyLinearVelocity = Vector3.new(velocity.X, needed, velocity.Z) + flat * 2
	end
end)

humanoid.Died:Connect(function()
	connection:Disconnect()
end)
script.Destroying:Connect(function()
	connection:Disconnect()
end)
