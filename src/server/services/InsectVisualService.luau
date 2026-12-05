--!strict
-- InsectVisualService.luau
-- Habille un personnage joueur d'un corps d'insecte 3D procédural (30 espèces, GDD §5) à la place
-- de l'avatar Roblox. Toute la morphologie vient de shared/InsectBodyPlans : ce module ne contient
-- que des "constructeurs" génériques (corps, pattes, ailes, mâchoires, queue, larves...).
--
-- Repère local (relatif au HumanoidRootPart) : -Z = avant (tête), +X = droite, Y = haut.
-- Toutes les longueurs des constructeurs sont en "unités insecte" multipliées par ctx.s.
--
-- CONVENTION D'ANIMATION (pour le code d'animation, client ou serveur)
-- Chaque Part du conteneur "InsectVisual" porte un Weld nommé "Weld" (Part0 = HumanoidRootPart,
-- Part1 = la part). Les parts animables portent en plus les attributs :
--   Anim   (string) : "Leg" | "Wing" | "Elytron" | "Antenna" | "Abdomen" | "Tail" | "Jaw" | "Claw" | "Segment"
--   Side   (number) : -1 = gauche, 1 = droite, 0 = médian
--   Index  (number) : n° de paire (pattes, 1 = avant ; ailes, 1 = antérieure) ou n° de segment (1 = base)
--   RestC0 (CFrame) : C0 de repos du Weld = CFrame.new(pivot), SANS rotation (axes = ceux du root)
-- Le pivot est l'articulation : hanche (Leg), racine de l'aile (Wing), charnière d'épaule (Elytron),
-- base (Antenna/Jaw), épaule (Claw), jonction thorax-abdomen (Abdomen), base de la queue (Tail),
-- centre du segment (Segment : larves, scolopendre). Pour animer :
--   weld.C0 = RestC0 * CFrame.Angles(rx, ry, rz)      -- rotation autour de l'articulation
-- avec ry = balancement avant/arrière, rz = levée/battement (multiplier par Side), rx = tangage.
-- Toutes les parts d'un même membre (LegCoxa + LegFemur + LegTibia + LegTarsus d'une patte, aile + nervures,
-- tous les segments d'abdomen) partagent le même pivot : appliquer la même rotation à toutes les
-- parts de même (Anim, Side, Index) fait bouger le membre d'un bloc ; pour "Abdomen" et "Tail",
-- appliquer la même rotation quel que soit Index (Index sert à déphaser si on veut onduler).
-- Pattes (IK à 2 os) : LegCoxa + LegFemur portent LegSeg = "Upper" (tournent à la hanche), LegTibia +
-- LegTarsus (+ bague, corbeille à pollen) portent LegSeg = "Lower" (tournent autour du genou, calculé
-- par l'animateur). Le fémur porte IKKnee / IKToe (Vector3, genou et pointe du pied depuis la hanche,
-- repère du root, échelle AnimScale). Toute nouvelle pièce de patte DOIT porter LegSeg.
-- Homme-insecte : le pied (LegTarsus) porte LegSeg = "Foot" et le fémur IKAnkle (cheville depuis la
-- hanche, même repère / échelle) : l'IK vise la cheville, le pied pivote autour d'elle.
-- Homme-insecte : les avant-bras "Claw" portent Elbow (Vector3, coude depuis l'épaule, même repère /
-- échelle) : l'animateur les plie au coude après la rotation de l'épaule (RestC0 reste l'épaule).
-- La part "Pelvis" suit le bassin, le reste du corps hybride suit le buste (contre-rotation).
-- Pièces "Jaw" : mandibule + palpe ; pièces de tête non étiquetées (Head, Muzzle, Clypeus, Eye,
-- EyeShine, Ocellus...) : suivent la tête par leur NOM (HEAD_NAMES de InsectAnimationController).
-- Les parts non animables gardent C0 = offset complet et n'ont pas d'attribut Anim.
-- Style "blocs" : les détails de surface (yeux, taches, reflets, stries) sont posés SUR les faces
-- des blocs (voir headBox / shell / shellSpot), jamais d'après une surface d'ellipsoïde.
-- Le conteneur porte "AnimScale" (number) : échelle du personnage à la construction. Après un
-- ScaleTo, utiliser RestC0.Position * (character:GetScale() / AnimScale).

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local InsectBodyPlans = require(ReplicatedStorage.shared.InsectBodyPlans)
local InsectForms = require(ReplicatedStorage.shared.InsectForms)
local PlayableAnimals = require(ReplicatedStorage.shared.PlayableAnimals)

type BodyPlan = InsectBodyPlans.BodyPlan
type MutationInfo = InsectBodyPlans.MutationInfo
type Role = "Primary" | "Secondary" | "Accent" | "Eye" | "Wing" | "Dark" | "Larva" | "Raw" | "Shine"
type Shape = "Ellipsoid" | "Block" | "Cylinder" | "Ball"

type Ctx = {
	root: BasePart,
	container: Model,
	plan: BodyPlan,
	s: number,
	groundY: number,
	mutation: MutationInfo?,
	partIndex: number,
	pale: number, -- 0..1 : éclaircit tout (carapace molle juste après la mue)
	shade: number, -- 0..1 : assombrit les prochaines parts (anneaux alternés, relief) sans casser les mutations
	-- Étiquette d'animation posée sur les prochaines parts créées (voir setAnim).
	animKind: string?,
	animSide: number,
	animIndex: number,
	animPivot: Vector3,
	animElbow: Vector3?, -- avant-bras "Claw" : coude depuis l'épaule (attribut Elbow), nil = membre rigide
	-- Vrai = formes arrondies conservées (oeuf, cocon, bulle d'air) ; sinon tout est en blocs.
	rounded: boolean,
}

local InsectVisualService = {}

local CONTAINER_NAME = "InsectVisual"
local HOOKED_ATTRIBUTE = "InsectVisualHooked"
local BASE_TRANSPARENCY_ATTRIBUTE = "BaseTransparency"
local WHITE = Color3.new(1, 1, 1)
local DARK = Color3.fromRGB(20, 18, 16)
local SIDES = { -1, 1 }

-- ============================================================
-- Primitives
-- ============================================================

local function paint(ctx: Ctx, role: Role, raw: Color3?): (Color3, Enum.Material, number)
	if role == "Shine" then
		-- Reflets des yeux / fils de soie : toujours blancs (ni mutation ni mue).
		return WHITE, Enum.Material.SmoothPlastic, 0.2
	end
	local plan = ctx.plan
	local color: Color3 = raw or plan.Primary
	if role == "Primary" then
		color = plan.Primary
	elseif role == "Secondary" then
		color = plan.Secondary
	elseif role == "Accent" then
		color = plan.Accent
	elseif role == "Eye" then
		color = plan.EyeColor
	elseif role == "Wing" then
		color = plan.WingColor
	elseif role == "Dark" then
		color = DARK
	elseif role == "Larva" then
		color = plan.LarvaColor
	end

	local material = if plan.Fuzzy and (role == "Primary" or role == "Secondary" or role == "Larva")
		then Enum.Material.Fabric
		else Enum.Material.SmoothPlastic
	local reflectance = if role == "Eye"
		then 0.25
		elseif plan.Metallic and (role == "Primary" or role == "Secondary") then 0.2
		else 0

	local mutation = ctx.mutation
	if mutation and role ~= "Eye" then
		if mutation.Rainbow then
			color = Color3.fromHSV((ctx.partIndex * 0.07) % 1, 0.75, 1)
		elseif role == "Primary" or role == "Larva" then
			color = mutation.Primary or color
		elseif role == "Secondary" or role == "Dark" then
			color = mutation.Secondary or color
		elseif role == "Wing" and mutation.Primary then
			color = color:Lerp(mutation.Primary, 0.5)
		end
		if mutation.Material and role ~= "Wing" then
			material = mutation.Material
		end
	end

	if ctx.shade > 0 and role ~= "Eye" then
		color = color:Lerp(Color3.new(0, 0, 0), ctx.shade)
	end
	if ctx.pale > 0 and role ~= "Eye" then
		color = color:Lerp(WHITE, ctx.pale)
	end
	return color, material, reflectance
end

-- Les parts créées ensuite sont étiquetées (Anim/Side/Index/RestC0) et soudées autour de `pivot`
-- (point local en studs, déjà converti par at()). setAnim(ctx, nil) arrête l'étiquetage.
local function setAnim(ctx: Ctx, kind: string?, side: number?, index: number?, pivot: Vector3?)
	ctx.animKind = kind
	ctx.animSide = side or 0
	ctx.animIndex = index or 0
	ctx.animPivot = pivot or Vector3.zero
	ctx.animElbow = nil
end

local function addPart(ctx: Ctx, name: string, size: Vector3, localCf: CFrame, role: Role, shape: Shape, transparency: number?, raw: Color3?): Part
	ctx.partIndex += 1
	local part = Instance.new("Part")
	part.Name = name
	part.Size = Vector3.new(math.max(size.X, 0.05), math.max(size.Y, 0.05), math.max(size.Z, 0.05))
	-- Style "blocky" Roblox : les pièces sont des blocs (même taille qu'avant, attaches alignées),
	-- sauf là où une forme ronde a du sens (ctx.rounded : oeuf, cocon, bulle d'air).
	if ctx.rounded then
		if shape == "Cylinder" then
			part.Shape = Enum.PartType.Cylinder
		elseif shape == "Ball" then
			part.Shape = Enum.PartType.Ball
		elseif shape == "Ellipsoid" then
			local mesh = Instance.new("SpecialMesh")
			mesh.MeshType = Enum.MeshType.Sphere
			mesh.Parent = part
		end
	end
	local color, material, reflectance = paint(ctx, role, raw)
	part.Color = color
	part.Material = if role == "Wing" then Enum.Material.Glass else material
	part.Reflectance = reflectance
	part.Transparency = transparency or 0
	part:SetAttribute(BASE_TRANSPARENCY_ATTRIBUTE, part.Transparency)
	part.CanCollide = false
	part.CanQuery = false -- ne doit jamais perturber les raycasts d'escalade/visée
	part.CanTouch = false
	part.Massless = true
	part.CastShadow = size.Magnitude > 0.6
	part.CFrame = ctx.root.CFrame * localCf -- calculé AVANT le weld pour un offset correct
	part.Parent = ctx.container

	-- Weld avec offset explicite (C0) : indépendant de la position répliquée du root, qui peut
	-- différer côté serveur/client pendant que le joueur bouge.
	local weld = Instance.new("Weld")
	weld.Part0 = ctx.root
	weld.Part1 = part
	local kind = ctx.animKind
	if kind then
		-- Part animable : C0 = articulation (sans rotation), C1 = articulation vue depuis la part.
		-- part = root * C0 * C1^-1 = root * localCf au repos ; tourner C0 fait pivoter la part.
		local pivot = CFrame.new(ctx.animPivot)
		weld.C0 = pivot
		weld.C1 = localCf:Inverse() * pivot
		part:SetAttribute("Anim", kind)
		part:SetAttribute("Side", ctx.animSide)
		part:SetAttribute("Index", ctx.animIndex)
		part:SetAttribute("RestC0", pivot)
		if ctx.animElbow then
			part:SetAttribute("Elbow", ctx.animElbow)
		end
	else
		weld.C0 = localCf
		weld.C1 = CFrame.identity
	end
	weld.Parent = part
	return part
end

-- Point local (unités insecte -> studs) : y est mesuré depuis le sol sous le personnage.
local function at(ctx: Ctx, x: number, y: number, z: number): Vector3
	return Vector3.new(x * ctx.s, ctx.groundY + y * ctx.s, z * ctx.s)
end

local function ellipsoid(ctx: Ctx, name: string, center: Vector3, size: Vector3, role: Role, rotation: CFrame?, transparency: number?, raw: Color3?): Part
	local cf = CFrame.new(center) * (rotation or CFrame.identity)
	return addPart(ctx, name, size * ctx.s, cf, role, "Ellipsoid", transparency, raw)
end

-- Cylindre reliant deux points locaux déjà convertis (via at()). L'axe d'un cylindre Roblox est
-- son X local : lookAt aligne -Z sur la direction, puis 90° en Y ramène X sur cet axe.
local function limb(ctx: Ctx, name: string, a: Vector3, b: Vector3, diameter: number, role: Role, raw: Color3?): Part?
	local delta = b - a
	local length = delta.Magnitude
	if length < 0.01 then
		return nil
	end
	local up = if math.abs(delta.Unit.Y) > 0.98 then Vector3.xAxis else Vector3.yAxis
	local cf = CFrame.lookAt(a:Lerp(b, 0.5), b, up) * CFrame.Angles(0, math.rad(90), 0)
	local d = diameter * ctx.s
	return addPart(ctx, name, Vector3.new(length, d, d), cf, role, "Cylinder", nil, raw)
end

local function flatPanel(ctx: Ctx, name: string, center: Vector3, size: Vector3, rotation: CFrame, role: Role, transparency: number?, raw: Color3?): Part
	return addPart(ctx, name, size * ctx.s, CFrame.new(center) * rotation, role, "Ellipsoid", transparency, raw)
end

-- Panneau ovale plat tendu de la racine `a` à la pointe `b` (points locaux en studs) : ailes,
-- rames. `chord` = largeur, `normal` = direction approximative de la face (Y par défaut),
-- `veins` = nombre de nervures sombres rayonnant depuis la racine. Renvoie le CFrame du panneau.
local function wing(ctx: Ctx, name: string, a: Vector3, b: Vector3, chord: number, role: Role, transparency: number, veins: number, normal: Vector3?, thickness: number?, raw: Color3?): CFrame
	local thick = thickness or 0.03
	local cf = CFrame.lookAt(a:Lerp(b, 0.5), b, normal or Vector3.yAxis)
	addPart(ctx, name, Vector3.new(chord * ctx.s, thick * ctx.s, (b - a).Magnitude), cf, role, "Ellipsoid", transparency, raw)
	if veins > 0 then
		-- Un peu plus épaisses que le panneau pour dépasser des deux faces.
		local right = cf.RightVector * (chord * ctx.s)
		-- Nervure costale : longe le BORD D'ATTAQUE (côté tête, -Z), comme sur une vraie aile.
		-- Aile couchée le long du corps (repliée, en toit) : pas de bord "avant", on prend le bord externe.
		local lead: Vector3
		if math.abs(cf.RightVector.Z) < 0.3 then
			lead = if cf.RightVector.X * a.X >= 0 then right else -right
		else
			lead = if cf.RightVector.Z <= 0 then right else -right
		end
		limb(ctx, "WingVein", a + lead * 0.3, a:Lerp(b, 0.95) + lead * 0.42, thick + 0.025, "Dark")
		for k = 2, veins do
			local offset = if k % 2 == 0 then 0.3 else -0.3
			limb(ctx, "WingVein", a, a:Lerp(b, 0.7) + right * offset, thick + 0.02, "Dark")
		end
	end
	return cf
end

-- Carapace bombée en style blocs : bloc de base + "couronne" plus étroite posée dessus (dôme à
-- deux gradins). Coordonnées en unités insecte (y depuis le sol). `inward` décale la couronne vers
-- la ligne médiane (Side de l'élytre ; 0 = centrée). Les détails de surface (taches, reflets) se
-- posent ensuite SUR les faces via shellSpot/shellGloss, au lieu d'être enfouis dans le bloc.
type Shell = { top: number, crownTop: number, cx: number, z: number, chx: number, chz: number }

local function shell(ctx: Ctx, name: string, x: number, y: number, z: number, size: Vector3, role: Role, inward: number): Shell
	local hx, hy, hz = size.X / 2, size.Y / 2, size.Z / 2
	local ch = hy * 0.4
	local cx = x - inward * hx * 0.15
	local chx, chz = hx * 0.72, hz * 0.8
	local base = ellipsoid(ctx, name, at(ctx, x, y, z), size, role)
	-- La couronne s'enfonce de 0.02 dans la base : aucune fente visible entre les gradins.
	local crown = ellipsoid(ctx, name .. "Crown", at(ctx, cx, y + hy + ch / 2 - 0.01, z), Vector3.new(chx * 2, ch + 0.02, chz * 2), role)
	if ctx.plan.Metallic then
		-- Carapace vernie.
		base.Reflectance = 0.32
		crown.Reflectance = 0.32
	end
	return { top = y + hy, crownTop = y + hy + ch, cx = cx, z = z, chx = chx, chz = chz }
end

-- Tache posée à la surface d'une carapace : sur la couronne, elle descend jusqu'au gradin
-- inférieur (rien ne flotte au bord) ; sinon c'est une simple pastille sur le gradin bas.
local function shellSpot(ctx: Ctx, sh: Shell, name: string, px: number, pz: number, w: number, role: Role): Part
	local onCrown = math.abs(px - sh.cx) <= sh.chx and math.abs(pz - sh.z) <= sh.chz
	local bottom = sh.top - 0.02
	local topY = (if onCrown then sh.crownTop else sh.top) + 0.03
	return ellipsoid(ctx, name, at(ctx, px, (topY + bottom) / 2, pz), Vector3.new(w, topY - bottom, w), role)
end

-- Reflet spéculaire (bande blanche translucide) sur le dessus de la couronne : effet "laqué".
local function shellGloss(ctx: Ctx, sh: Shell, offset: number)
	ellipsoid(ctx, "Gloss", at(ctx, sh.cx + offset * sh.chx * 0.35, sh.crownTop + 0.005, sh.z - sh.chz * 0.25), Vector3.new(0.07, 0.03, sh.chz * 0.9), "Shine", nil, 0.5)
end

-- ============================================================
-- Squelette commun : positions clés du corps adulte
-- ============================================================

type Layout = {
	H: number, -- hauteur du centre du corps
	headZ: number,
	headR: number,
	thoraxZ: number,
	thoraxLen: number,
	thoraxW: number,
	thoraxH: number,
	abdZ: number,
	abdLen: number,
	abdW: number,
	abdH: number,
}

local function computeLayout(plan: BodyPlan): Layout
	local H = if plan.Shape == "Flat" then 0.32 elseif plan.Shape == "Stick" then 0.6 else 0.5
	if plan.LegStyle == "Long" or plan.LegStyle == "Strider" then
		H += 0.15
	end
	local headR = 0.4 * plan.HeadSize
	local thoraxLen = 0.8 * plan.ThoraxLength
	local thoraxW = if plan.Shape == "Flat" then 1.0 else 0.75
	local abdLen = 1.2 * plan.AbdomenLength
	local abdW = 0.85 * plan.AbdomenWidth * (if plan.Shape == "Flat" then 1.25 else 1)
	local abdH = abdW * (if plan.Shape == "Flat" then 0.45 else 0.75)
	if plan.Shape == "Stick" then
		abdW = 0.22 * plan.AbdomenWidth / 0.4
		abdH = abdW
		thoraxW = 0.22
	end

	local thoraxZ = 0
	local headZ = -(thoraxLen / 2 + headR * 0.85)
	local gap = if plan.Waist then 0.22 else 0.02
	local abdZ = thoraxLen / 2 + gap + abdLen / 2

	-- Recentre le corps sur le HumanoidRootPart (sinon l'insecte paraît décalé vers l'arrière).
	local front = headZ - headR
	local back = abdZ + abdLen / 2
	local shift = -(front + back) / 2
	return {
		H = H,
		headZ = headZ + shift,
		headR = headR,
		thoraxZ = thoraxZ + shift,
		thoraxLen = thoraxLen,
		thoraxW = thoraxW,
		thoraxH = thoraxW * (if plan.Shape == "Flat" then 0.5 else 0.9),
		abdZ = abdZ + shift,
		abdLen = abdLen,
		abdW = abdW,
		abdH = abdH,
	}
end

-- Variante d'un Layout avec une tête déplacée (araignée, coccinelle, scolopendre, phasme).
local function withHead(L: Layout, H: number, headZ: number, headR: number): Layout
	local copy = table.clone(L)
	copy.H = H
	copy.headZ = headZ
	copy.headR = headR
	return copy
end

-- Articulation thorax-abdomen : pivot commun de TOUTES les parts étiquetées "Abdomen".
local function abdomenPivot(ctx: Ctx, L: Layout): Vector3
	return at(ctx, 0, L.H, L.abdZ - L.abdLen / 2)
end

-- ============================================================
-- Constructeurs de parties
-- ============================================================

-- Boîte de la tête (unités insecte) : centre (y, z) + demi-tailles. Sert à poser yeux, ocelles et
-- clypéus SUR les faces du bloc (et non enfouis dedans).
type HeadBox = { y: number, z: number, hx: number, hy: number, hz: number }

local function headBox(plan: BodyPlan, L: Layout): HeadBox
	local r = L.headR
	if plan.HeadShape == "Triangle" then
		return { y = L.H + 0.12, z = L.headZ, hx = r * 1.25, hy = r * 0.65, hz = r * 0.65 }
	elseif plan.HeadShape == "Wide" then
		return { y = L.H + 0.05, z = L.headZ + r * 0.2, hx = r * 1.45, hy = r * 0.75, hz = r * 0.7 }
	end
	return { y = L.H + 0.05, z = L.headZ, hx = r, hy = r * 0.9, hz = r * 0.95 }
end

local function buildHead(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	local r = L.headR
	local hb = headBox(plan, L)
	local role = (plan.HeadColor :: any) :: Role
	ellipsoid(ctx, "Head", at(ctx, 0, hb.y, hb.z), Vector3.new(hb.hx * 2, hb.hy * 2, hb.hz * 2), role)
	if plan.HeadShape == "Triangle" then
		-- Mante : triangle en gradins (front large -> joues -> museau pointu vers le bas).
		ellipsoid(ctx, "Muzzle", at(ctx, 0, hb.y - hb.hy - r * 0.15, hb.z - r * 0.1), Vector3.new(r * 1.5, r * 0.4, r * 1.1), role)
		ellipsoid(ctx, "Muzzle", at(ctx, 0, hb.y - hb.hy - r * 0.4, hb.z - r * 0.25), Vector3.new(r * 0.8, r * 0.4, r * 0.9), role)
	elseif plan.HeadShape == "Wide" then
		-- Cigale : 3 ocelles rouges posés sur le front (dépassent du dessus du bloc).
		for i = -1, 1 do
			ellipsoid(ctx, "Ocellus", at(ctx, i * r * 0.28, hb.y + hb.hy + 0.01, hb.z - r * (0.3 - math.abs(i) * 0.15)), Vector3.one * 0.07, "Raw", nil, nil, Color3.fromRGB(200, 60, 40))
		end
	else
		-- Clypéus : plaque de la "bouche" qui dépasse du bas de la face (relief du visage).
		ellipsoid(ctx, "Clypeus", at(ctx, 0, hb.y - hb.hy * 0.45, hb.z - hb.hz - r * 0.1), Vector3.new(r * 1.1, r * 0.7, r * 0.4), "Secondary")
	end
end

local function buildEyes(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	local hb = headBox(plan, L)
	if plan.EyeStyle == "Simple" then
		-- Scorpion : 2 yeux médians sur le dessus du céphalothorax + 1 petit oeil latéral par côté.
		for _, side in ipairs(SIDES) do
			ellipsoid(ctx, "Eye", at(ctx, side * 0.07, hb.y + hb.hy + 0.02, hb.z - hb.hz * 0.2), Vector3.one * 0.1, "Eye")
			ellipsoid(ctx, "Eye", at(ctx, side * (hb.hx + 0.01), hb.y + hb.hy * 0.5, hb.z - hb.hz + 0.04), Vector3.one * 0.07, "Eye")
		end
		return
	end
	local re = 0.13 * plan.EyeSize * plan.HeadSize -- demi-hauteur de l'oeil
	local ew = re * 1.3
	local y, z = hb.y + hb.hy * 0.3, hb.z - hb.hz * 0.35
	if plan.HeadShape == "Triangle" then
		y, z = hb.y + hb.hy * 0.5, hb.z - hb.hz * 0.1 -- aux coins hauts du triangle
	elseif plan.HeadShape == "Wide" then
		y, z = hb.y + hb.hy * 0.1, hb.z
	end
	-- Oeil composé bombé : dépasse de 65 % de sa largeur hors du flanc de la tête.
	local x = hb.hx + ew * 0.15
	for _, side in ipairs(SIDES) do
		ellipsoid(ctx, "Eye", at(ctx, side * x, y, z), Vector3.new(ew, re * 2, re * 2), "Eye")
		-- Reflet blanc au coin haut-avant : visible de dessus (caméra) comme de face.
		ellipsoid(ctx, "EyeShine", at(ctx, side * (x + ew * 0.1), y + re * 0.92, z - re * 0.92), Vector3.one * re * 0.45, "Shine")
	end
end

local function buildAntennae(ctx: Ctx, L: Layout)
	local kind = ctx.plan.Antennae
	if kind == "None" then
		return
	end
	local s = ctx.s
	for _, side in ipairs(SIDES) do
		local base = at(ctx, side * L.headR * 0.35, L.H + L.headR * 0.7, L.headZ - L.headR * 0.6)
		setAnim(ctx, "Antenna", side, 1, base)
		if kind == "Elbowed" then
			-- Fourmi / abeille : scape dressé puis funicule coudé vers l'avant.
			local elbow = base + Vector3.new(side * 0.22, 0.4, -0.12) * s
			local tip = elbow + Vector3.new(side * 0.22, -0.05, -0.6) * s
			limb(ctx, "Antenna", base, elbow, 0.06, "Dark")
			limb(ctx, "Antenna", elbow, tip, 0.045, "Dark")
		elseif kind == "Short" then
			limb(ctx, "Antenna", base, base + Vector3.new(side * 0.12, 0.2, -0.28) * s, 0.045, "Dark")
		else
			local length = if kind == "Long" then 1.2 elseif kind == "Feathery" then 0.6 else 0.8
			local mid = base + Vector3.new(side * 0.2, 0.35, -0.3) * s * length
			local tip = mid + Vector3.new(side * 0.25, 0.25, -0.45) * s * length
			limb(ctx, "Antenna", base, mid, 0.05, "Dark")
			limb(ctx, "Antenna", mid, tip, 0.04, "Dark")
			if kind == "Clubbed" then
				ellipsoid(ctx, "AntennaClub", tip, Vector3.new(0.13, 0.13, 0.2), "Dark")
			elseif kind == "Feathery" then
				flatPanel(ctx, "AntennaPlume", mid:Lerp(tip, 0.4), Vector3.new(0.22, 0.04, 0.5), CFrame.Angles(0.5, side * 0.4, 0), "Secondary", 0.2)
			end
		end
	end
	setAnim(ctx, nil)
end

local function buildJaws(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	local s = ctx.s
	local r = L.headR
	local frontZ = L.headZ - r * 0.9
	local mouthY = L.H - r * 0.25
	if plan.Jaws == "Mandibles" then
		for _, side in ipairs(SIDES) do
			local base = at(ctx, side * r * 0.4, mouthY, frontZ + 0.05)
			local tip = at(ctx, side * r * 0.08, mouthY - 0.05, frontZ - 0.32)
			setAnim(ctx, "Jaw", side, 1, base)
			limb(ctx, "Mandible", base, tip, 0.09, "Dark")
			-- Palpe maxillaire : fin "doigt" qui pend sous la mandibule (bouge avec elle).
			limb(ctx, "Palp", at(ctx, side * r * 0.45, mouthY - 0.05, frontZ + 0.1), at(ctx, side * r * 0.55, mouthY - r * 0.2 - 0.04, frontZ - 0.12), 0.04, "Secondary")
		end
	elseif plan.Jaws == "Stag" then
		-- Lucane : immenses mandibules en bois de cerf (dent intérieure + pointe fourchue).
		for _, side in ipairs(SIDES) do
			local base = at(ctx, side * r * 0.55, mouthY + 0.05, frontZ + 0.05)
			local mid = at(ctx, side * r * 1.0, mouthY + 0.25, frontZ - 0.6)
			local tip = at(ctx, side * r * 0.25, mouthY + 0.3, frontZ - 1.15)
			setAnim(ctx, "Jaw", side, 1, base)
			limb(ctx, "StagJaw", base, mid, 0.16, "Secondary")
			limb(ctx, "StagJaw", mid, tip, 0.13, "Secondary")
			limb(ctx, "StagTooth", mid:Lerp(tip, 0.4), at(ctx, side * r * 0.35, mouthY + 0.2, frontZ - 0.75), 0.07, "Secondary")
			limb(ctx, "StagTooth", mid:Lerp(tip, 0.85), at(ctx, side * r * 0.75, mouthY + 0.38, frontZ - 1.3), 0.07, "Secondary")
		end
	elseif plan.Jaws == "Proboscis" then
		-- Trompe (longue et fine chez le moustique, courte chez l'abeille et le taon).
		local len = plan.ProboscisLength
		local base = at(ctx, 0, mouthY, frontZ + 0.05)
		local tip = at(ctx, 0, math.max(0.04, mouthY - 0.35 * len), frontZ - 0.55 * len)
		limb(ctx, "Proboscis", base, tip, if len < 0.75 then 0.08 else 0.05, "Dark")
	elseif plan.Jaws == "Fangs" then
		-- Chélicères + crochets ; raccourcis si la tête est basse (scolopendre) pour rester hors du sol.
		local reach = math.min(1, mouthY / 0.42)
		for _, side in ipairs(SIDES) do
			-- Base à fleur de la face avant (plus en retrait, les chélicères disparaissaient dans le bloc).
			local base = at(ctx, side * r * 0.3, mouthY + 0.05, frontZ + 0.02)
			local knuckle = base + Vector3.new(0, -0.2 * reach, -0.08) * s
			setAnim(ctx, "Jaw", side, 1, base)
			limb(ctx, "Chelicera", base, knuckle, 0.15, "Secondary")
			limb(ctx, "Fang", knuckle, knuckle + Vector3.new(-side * 0.06, -0.16 * reach, 0.02) * s, 0.06, "Dark")
			if plan.Shape == "Spider" then
				setAnim(ctx, nil)
				local palp = at(ctx, side * r * 0.62, mouthY + 0.08, frontZ + 0.15)
				limb(ctx, "Pedipalp", palp, palp + Vector3.new(side * 0.05, -0.1, -0.3) * s, 0.09, if plan.Fuzzy then "Accent" else "Primary")
			end
		end
	elseif plan.Jaws == "Rostrum" then
		limb(ctx, "Rostrum", at(ctx, 0, mouthY, frontZ + 0.1), at(ctx, 0, mouthY - 0.3, frontZ + 0.45), 0.06, "Dark")
	elseif plan.Jaws == "Nozzle" then
		-- Termite soldat : "canon frontal à glu".
		limb(ctx, "GlueNozzle", at(ctx, 0, L.H + 0.1, L.headZ - r * 0.4), at(ctx, 0, L.H + 0.05, frontZ - 0.45), 0.16, "Secondary")
		ellipsoid(ctx, "GlueDrop", at(ctx, 0, L.H + 0.05, frontZ - 0.47), Vector3.one * 0.12, "Raw", nil, 0.2, Color3.fromRGB(235, 225, 170))
	end
	setAnim(ctx, nil)
end

local function buildHorn(ctx: Ctx, L: Layout)
	if not ctx.plan.Horn then
		return
	end
	-- Scarabée Hercule : grande corne thoracique recourbée + corne céphalique sous elle (pince).
	local thoraxTop = at(ctx, 0, L.H + 0.35, L.thoraxZ - L.thoraxLen * 0.2)
	local mid = at(ctx, 0, L.H + 0.75, L.headZ - L.headR * 0.4)
	local tip = at(ctx, 0, L.H + 0.45, L.headZ - L.headR - 0.75)
	limb(ctx, "ThoraxHorn", thoraxTop, mid, 0.2, "Primary")
	limb(ctx, "ThoraxHorn", mid, tip, 0.15, "Primary")
	limb(ctx, "HornTooth", mid:Lerp(tip, 0.45), mid:Lerp(tip, 0.5) + Vector3.new(0, -0.16, 0) * ctx.s, 0.07, "Primary")
	local headBase = at(ctx, 0, L.H + 0.1, L.headZ - L.headR * 0.6)
	limb(ctx, "HeadHorn", headBase, at(ctx, 0, L.H + 0.3, L.headZ - L.headR - 0.55), 0.14, "Primary")
end

-- Une paire de pattes articulées : LegCoxa (rotule de hanche) -> LegFemur -> LegTibia -> LegTarsus.
-- Toutes les parts d'une patte partagent le pivot de la hanche (Anim = "Leg", Side, Index = n° de paire).
local function buildLegPair(ctx: Ctx, L: Layout, index: number, pairCount: number, z: number, hipY: number, halfWidth: number)
	local plan = ctx.plan
	local style = plan.LegStyle
	local span = 0.95 * plan.LegLength
	local kneeUp = 0.35
	local spreadZ = (index - (pairCount + 1) / 2) * 0.35 -- pattes avant vers l'avant, arrière vers l'arrière
	if plan.Shape == "Spider" then
		spreadZ *= 1.5 -- araignées : pattes en étoile (paires avant tendues devant, arrière derrière)
	end
	local d = if plan.Fuzzy then 0.12 else 0.09
	local isHind = index == pairCount
	local isFront = index == 1

	if style == "Long" then
		kneeUp = 0.65
		span *= 1.1
	elseif style == "Strider" then
		-- Gerris : pattes médianes/arrière démesurées, posées à plat sur l'eau.
		kneeUp = 0.25
		if not isFront then
			span *= 1.4
			spreadZ *= 2.2
		else
			span *= 0.45
		end
	end

	local femurRole: Role, tibiaRole: Role, tarsusRole: Role = "Primary", "Primary", "Dark"
	local tint = plan.LegTint
	local legColor = plan.LegColor
	if legColor == "Dark" then
		femurRole, tibiaRole = "Dark", "Dark"
	elseif legColor == "Tipped" then
		tibiaRole, tarsusRole = "Raw", "Raw" -- frelon "à pattes jaunes"
	elseif legColor == "Thighs" then
		if index > 1 then
			femurRole = "Raw" -- guêpe émeraude : fémurs rouges
		end
	elseif legColor == "Striped" then
		tibiaRole = "Raw" -- moustique tigre : pattes annelées
	end

	for _, side in ipairs(SIDES) do
		local hip = at(ctx, side * halfWidth, hipY, z)
		local knee: Vector3
		local ankle: Vector3
		local ikKnee: Vector3? = nil
		setAnim(ctx, "Leg", side, index, hip)
		local coxa: Part? = nil
		if plan.Shape ~= "Stick" then
			-- Coxa : rotule visible à l'insertion de la patte (cachée dans la brindille du phasme).
			coxa = ellipsoid(ctx, "LegCoxa", hip, Vector3.one * d * 1.7, femurRole, nil, nil, tint)
		end
		if style == "Jumper" and isHind then
			-- Sauterelle : fémur arrière massif replié vers le haut, tibia qui redescend, tarse au sol.
			knee = at(ctx, side * (halfWidth + 0.3), hipY + 0.7, z + 0.6)
			ankle = at(ctx, side * (halfWidth + 0.42), 0.1, z + 0.95)
			limb(ctx, "LegFemur", hip, knee, d * 2.6, femurRole, tint)
			limb(ctx, "LegTibia", knee, ankle, d * 0.9, "Secondary")
			limb(ctx, "LegTarsus", ankle, at(ctx, side * (halfWidth + 0.45), 0.03, z + 0.55), d * 0.6, tarsusRole, tint)
		elseif style == "Oars" and isHind then
			-- Dytique/Notonecte/Punaise : tibia en rame aplatie + frange de soies natatoires.
			local reach = plan.LegLength
			knee = at(ctx, side * (halfWidth + 0.4 * reach), hipY, z + 0.2)
			ankle = at(ctx, side * (halfWidth + 0.85 * reach), hipY - 0.05, z + 0.85 * reach)
			limb(ctx, "LegFemur", hip, knee, d * 1.2, femurRole, tint)
			wing(ctx, "LegTibia", knee, ankle, 0.2, "Secondary", 0, 0, nil, 0.06)
			wing(ctx, "LegTarsus", knee:Lerp(ankle, 0.35), ankle + (ankle - knee) * 0.25, 0.36, "Dark", 0.55, 0)
		else
			knee = at(ctx, side * (halfWidth + span * 0.45), hipY + kneeUp, z + spreadZ * 0.3)
			ankle = at(ctx, side * (halfWidth + span * 0.92), 0.12, z + spreadZ * 0.9)
			local toe = at(ctx, side * (halfWidth + span * 1.08), 0.03, z + spreadZ - 0.1)
			local femur = limb(ctx, "LegFemur", hip, knee, d * 1.15, femurRole, tint)
			local tibia = limb(ctx, "LegTibia", knee, ankle, d * 0.8, tibiaRole, tint)
			local tarsus = limb(ctx, "LegTarsus", ankle, toe, d * 0.55, tarsusRole, tint)
			-- Patte à cinématique inverse (InsectAnimationController) : "Upper" pivote à la hanche,
			-- "Lower" (tibia + tarse, rigides) pivote au genou. Géométrie de repos en offsets depuis
			-- la hanche (repère du root, échelle "AnimScale") : indépendante du recentrage du root.
			if femur and tibia and tarsus then
				femur:SetAttribute("IKKnee", knee - hip)
				femur:SetAttribute("IKToe", toe - hip)
				femur:SetAttribute("LegSeg", "Upper")
				tibia:SetAttribute("LegSeg", "Lower")
				tarsus:SetAttribute("LegSeg", "Lower")
				if coxa then
					coxa:SetAttribute("LegSeg", "Upper")
				end
				ikKnee = knee
			end
		end
		if legColor == "Striped" then
			local band = ellipsoid(ctx, "LegBand", hip:Lerp(knee, 0.55), Vector3.one * d * 1.9, "Raw", nil, nil, tint)
			if ikKnee then
				band:SetAttribute("LegSeg", "Upper")
			end
		end
		if plan.PollenBaskets and isHind then
			local basket = ellipsoid(ctx, "PollenBasket", knee:Lerp(ankle, 0.45), Vector3.new(0.2, 0.26, 0.2), "Raw", nil, nil, Color3.fromRGB(245, 200, 40))
			if ikKnee then
				basket:SetAttribute("LegSeg", "Lower")
			end
		end
	end
	setAnim(ctx, nil)
end

local function buildFrontLimbs(ctx: Ctx, L: Layout)
	local kind = ctx.plan.FrontLimbs
	if kind == "None" then
		return
	end
	local s = ctx.s
	local frontZ = L.thoraxZ - L.thoraxLen / 2
	for _, side in ipairs(SIDES) do
		local shoulder = at(ctx, side * L.thoraxW * 0.4, L.H + 0.05, frontZ + 0.1)
		setAnim(ctx, "Claw", side, 1, shoulder)
		if kind == "Raptorial" then
			-- Mante : pattes ravisseuses repliées "en prière", tibia garni d'épines.
			local elbow = at(ctx, side * L.thoraxW * 0.45, L.H + 0.45, frontZ - 0.55)
			local wrist = at(ctx, side * L.thoraxW * 0.35, L.H - 0.15, frontZ - 0.35)
			limb(ctx, "RaptorFemur", shoulder, elbow, 0.16, "Primary")
			limb(ctx, "RaptorTibia", elbow, wrist, 0.1, "Secondary")
			limb(ctx, "RaptorHook", wrist, wrist + Vector3.new(0, -0.05, 0.2) * s, 0.05, "Dark")
			for i = 1, 3 do
				local spikeBase = elbow:Lerp(wrist, i / 4)
				limb(ctx, "RaptorSpike", spikeBase, spikeBase + Vector3.new(0, -0.04, 0.12) * s, 0.03, "Dark")
			end
		elseif kind == "Pincers" then
			-- Scorpion : bras + grosse pince à deux doigts.
			local elbow = at(ctx, side * (L.thoraxW * 0.5 + 0.45), L.H + 0.05, frontZ - 0.35)
			local hand = at(ctx, side * (L.thoraxW * 0.5 + 0.35), L.H + 0.05, frontZ - 0.9)
			limb(ctx, "PincerArm", shoulder, elbow, 0.13, "Primary")
			limb(ctx, "PincerArm", elbow, hand, 0.13, "Primary")
			ellipsoid(ctx, "PincerHand", hand, Vector3.new(0.38, 0.26, 0.5), "Primary")
			local fingerBase = hand + Vector3.new(0, 0, -0.18) * s
			limb(ctx, "PincerFinger", fingerBase + Vector3.new(side * 0.08, 0, 0) * s, fingerBase + Vector3.new(side * 0.1, 0, -0.42) * s, 0.1, "Secondary")
			limb(ctx, "PincerFinger", fingerBase + Vector3.new(-side * 0.08, 0, 0) * s, fingerBase + Vector3.new(-side * 0.02, 0, -0.4) * s, 0.08, "Secondary")
		elseif kind == "WaterGrabbers" then
			-- Nèpe / Punaise d'eau : pattes avant épaisses en piège à loup.
			local elbow = at(ctx, side * (L.thoraxW * 0.5 + 0.25), L.H + 0.1, frontZ - 0.5)
			local claw = at(ctx, side * (L.thoraxW * 0.3), L.H - 0.05, frontZ - 0.85)
			limb(ctx, "GrabberFemur", shoulder, elbow, 0.18, "Primary")
			limb(ctx, "GrabberTibia", elbow, claw, 0.1, "Secondary")
			limb(ctx, "GrabberClaw", claw, claw + Vector3.new(-side * 0.12, -0.04, 0.12) * s, 0.05, "Dark")
		end
	end
	setAnim(ctx, nil)
end

local function buildTail(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	local kind = plan.Tail
	if kind == "None" then
		return
	end
	local tailZ = L.abdZ + L.abdLen / 2
	local tailY = L.H
	local len = plan.TailLength
	local base = at(ctx, 0, tailY, tailZ - 0.05)
	if kind == "Stinger" then
		-- Petites pièces solidaires de l'abdomen : même étiquette et même pivot que lui.
		setAnim(ctx, "Abdomen", 0, 8, abdomenPivot(ctx, L))
		limb(ctx, "Stinger", base, at(ctx, 0, tailY - 0.08, tailZ + 0.3), 0.06, "Dark")
	elseif kind == "Spinnerets" then
		setAnim(ctx, "Abdomen", 0, 8, abdomenPivot(ctx, L))
		for _, side in ipairs(SIDES) do
			limb(ctx, "Spinneret", at(ctx, side * 0.07, tailY - 0.05, tailZ - 0.06), at(ctx, side * 0.1, tailY - 0.12, tailZ + 0.1), 0.09, "Secondary")
		end
	elseif kind == "ScorpionTail" then
		-- Queue segmentée qui remonte en arc au-dessus du dos, terminée par le dard.
		local previous = at(ctx, 0, tailY, tailZ - 0.1)
		for i = 1, 5 do
			local angle = i / 5 * math.pi * 0.85
			local point = at(ctx, 0, tailY + math.sin(angle) * 1.1, tailZ + math.cos(angle) * 0.75 - 0.1)
			setAnim(ctx, "Tail", 0, i, base)
			limb(ctx, "TailSegment", previous, point, 0.26 - i * 0.02, "Primary")
			previous = point
		end
		setAnim(ctx, "Tail", 0, 6, base)
		ellipsoid(ctx, "Telson", previous, Vector3.new(0.28, 0.28, 0.36), "Secondary")
		limb(ctx, "Sting", previous, previous + Vector3.new(0, -0.18, -0.32) * ctx.s, 0.05, "Dark")
	elseif kind == "Siphon" then
		-- Tuba respiratoire : très long chez la nèpe, court chez la punaise d'eau géante.
		for _, side in ipairs(SIDES) do
			setAnim(ctx, "Tail", side, 1, base)
			limb(ctx, "Siphon", at(ctx, side * 0.05, tailY, tailZ - 0.05), at(ctx, side * 0.07, tailY + 0.12 * len, tailZ + 0.95 * len), 0.045, "Dark")
		end
	elseif kind == "Cerci" then
		-- Éphémère : 3 longs filaments.
		for i = -1, 1 do
			setAnim(ctx, "Tail", i, 1, base)
			limb(ctx, "Cercus", base, at(ctx, i * 0.35 * len, tailY + 0.35, tailZ + 1.3 * len), 0.03, "Accent")
		end
	end
	setAnim(ctx, nil)
end

local function buildWings(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	local kind = plan.Wings
	local s = ctx.s
	local topY = L.H + 0.05 + L.thoraxH * 0.45
	local rootZ = L.thoraxZ + L.thoraxLen * 0.1
	if kind == "Membrane" then
		-- Hyménoptères : 2 paires d'ailes nervurées, repliées en arrière au-dessus de l'abdomen.
		local span = 1.1 + L.abdLen * 0.45
		for _, side in ipairs(SIDES) do
			local a = at(ctx, side * 0.12, topY, rootZ)
			setAnim(ctx, "Wing", side, 1, a)
			wing(ctx, "Wing", a, at(ctx, side * (0.12 + span * 0.38), topY + 0.12, rootZ + span * 0.92), 0.5, "Wing", 0.45, 3)
			local a2 = at(ctx, side * 0.14, topY - 0.03, rootZ + 0.18)
			setAnim(ctx, "Wing", side, 2, a2)
			wing(ctx, "Wing", a2, at(ctx, side * (0.14 + span * 0.42), topY + 0.04, rootZ + 0.18 + span * 0.6), 0.36, "Wing", 0.5, 1)
		end
	elseif kind == "Mosquito" or kind == "Fly" then
		-- Diptères : une seule paire. Étroite et repliée (moustique) ou large en delta (taon).
		local fly = kind == "Fly"
		for _, side in ipairs(SIDES) do
			local a = at(ctx, side * 0.12, topY, rootZ)
			local b = if fly then at(ctx, side * 0.95, topY + 0.08, rootZ + 1.0) else at(ctx, side * 0.42, topY + 0.1, rootZ + 1.3)
			setAnim(ctx, "Wing", side, 1, a)
			wing(ctx, "Wing", a, b, if fly then 0.58 else 0.3, "Wing", 0.45, if fly then 3 else 1)
		end
	elseif kind == "Dragonfly" then
		-- 4 longues ailes horizontales : nervure costale + ptérostigma sombre près de la pointe.
		for pairIndex = 1, 2 do
			local z = rootZ - 0.15 + (pairIndex - 1) * 0.32
			local sweep = if pairIndex == 1 then -0.12 else 0.12
			for _, side in ipairs(SIDES) do
				local a = at(ctx, side * 0.1, topY, z)
				local b = at(ctx, side * 2.15, topY + 0.08, z + sweep)
				setAnim(ctx, "Wing", side, pairIndex, a)
				wing(ctx, "Wing", a, b, if pairIndex == 1 then 0.36 else 0.44, "Wing", 0.5, 1)
				ellipsoid(ctx, "Pterostigma", a:Lerp(b, 0.86) + Vector3.new(0, 0, -0.1) * s, Vector3.new(0.24, 0.05, 0.09), "Dark")
			end
		end
	elseif kind == "Butterfly" then
		-- Monarque : ailes en V, bordure noire, panneau orange, nervures noires, points blancs.
		local dihedral = math.rad(35)
		for pairIndex = 1, 2 do
			local fore = pairIndex == 1
			local span = if fore then 1.65 else 1.2
			local chord = if fore then 1.1 else 0.95
			local z = rootZ + (if fore then -0.1 else 0.5)
			local sweep = if fore then -0.3 else 0.35
			local dots = if fore then 3 else 2
			for _, side in ipairs(SIDES) do
				local a = at(ctx, side * 0.08, topY, z)
				local b = a + Vector3.new(side * math.cos(dihedral) * span, math.sin(dihedral) * span, sweep) * s
				setAnim(ctx, "Wing", side, pairIndex, a)
				local cf = wing(ctx, "WingBorder", a, b, chord * 1.1, "Dark", 0, 0, nil, 0.035)
				wing(ctx, "Wing", a:Lerp(b, 0.03), a:Lerp(b, 0.93), chord * 0.92, "Wing", 0, dots, nil, 0.05)
				for k = 1, dots do
					local u = (k - (dots + 1) / 2) * 0.3
					local along = 0.965 - math.abs(u) / 0.3 * 0.095
					ellipsoid(ctx, "WingDot", a:Lerp(b, along) + cf.RightVector * (u * chord * s), Vector3.one * 0.11, "Accent")
				end
			end
		end
	elseif kind == "Mayfly" then
		-- Éphémère : grandes ailes antérieures dressées à la verticale + minuscules postérieures.
		for _, side in ipairs(SIDES) do
			local normal = Vector3.new(side, 0, 0)
			local a = at(ctx, side * 0.06, topY, rootZ)
			setAnim(ctx, "Wing", side, 1, a)
			wing(ctx, "Wing", a, at(ctx, side * 0.24, topY + 1.45, rootZ + 0.55), 0.75, "Wing", 0.4, 3, normal)
			local a2 = at(ctx, side * 0.06, topY, rootZ + 0.3)
			setAnim(ctx, "Wing", side, 2, a2)
			wing(ctx, "Wing", a2, at(ctx, side * 0.2, topY + 0.6, rootZ + 0.72), 0.35, "Wing", 0.45, 0, normal)
		end
	elseif kind == "Elytra" then
		-- Coléoptères : deux demi-coques rigides et brillantes sur l'abdomen, strie + suture.
		local role = (plan.ElytraColor :: any) :: Role
		local frontZ = L.abdZ - L.abdLen / 2
		local cy = L.H + L.abdH * 0.18
		local cz = L.abdZ - 0.03
		local rx, ry, rz = L.abdW * 0.3, L.abdH * 0.45, L.abdLen * 0.54
		local seamShell: Shell? = nil
		for _, side in ipairs(SIDES) do
			local cx = side * L.abdW * 0.24
			setAnim(ctx, "Elytron", side, 1, at(ctx, side * L.abdW * 0.2, L.H + L.abdH * 0.35, frontZ))
			-- Demi-coque bombée (couronne décalée vers la suture) ; toutes ses pièces suivent l'élytre.
			local sh = shell(ctx, "Elytron", cx, cy, cz, Vector3.new(rx * 2, ry * 2, rz * 2), role, side)
			seamShell = sh
			-- Strie : rainure sombre sur le gradin bas, le long du bord externe.
			ellipsoid(ctx, "ElytronStria", at(ctx, cx + side * rx * 0.82, sh.top, cz), Vector3.new(0.04, 0.04, rz * 1.8), "Dark")
			if plan.Spots then
				for k = 1, 3 do
					local dx = if k == 2 then -0.05 else 0.1
					local dz = (k - 2) * 0.28
					shellSpot(ctx, sh, "Spot", cx + side * dx * L.abdW, cz + dz * L.abdLen, 0.16, "Accent")
				end
			end
			if plan.Metallic then
				shellGloss(ctx, sh, side)
			end
		end
		setAnim(ctx, "Abdomen", 0, 8, abdomenPivot(ctx, L))
		if seamShell then
			-- Suture entre les élytres : dépasse juste au-dessus des couronnes.
			local bottom = seamShell.top - 0.04
			local topY = seamShell.crownTop + 0.02
			ellipsoid(ctx, "ElytraSeam", at(ctx, 0, (bottom + topY) / 2, cz), Vector3.new(0.035, topY - bottom, seamShell.chz * 2 + 0.02), "Dark")
		end
		if plan.ElytraRim then
			-- Liseré clair qui dépasse sous le bord des élytres (dytique bordé, luciole).
			ellipsoid(ctx, "ElytraRim", at(ctx, 0, L.H + L.abdH * 0.05, cz), Vector3.new(L.abdW * 1.2, L.abdH * 0.3, L.abdLen * 1.14), "Accent")
		end
	elseif kind == "Folded" then
		-- Ailes repliées à plat sur le dos, l'une chevauchant l'autre (mante, sauterelle, punaises).
		local top = L.H + L.abdH * 0.5 + 0.02
		for _, side in ipairs(SIDES) do
			local a = at(ctx, side * L.abdW * 0.18, top + side * 0.012, L.abdZ - L.abdLen * 0.55)
			setAnim(ctx, "Wing", side, 1, a)
			wing(ctx, "Wing", a, at(ctx, side * L.abdW * 0.1, top + side * 0.012, L.abdZ + L.abdLen * 0.55), L.abdW * 0.66, "Wing", 0.15, 1, nil, 0.06)
		end
	elseif kind == "Tent" then
		-- Ailes en toit au-dessus de l'abdomen (cigale nervurée, phrygane velue et opaque).
		local ridgeY = L.H + L.abdH * 0.5 + 0.12
		for _, side in ipairs(SIDES) do
			local a = at(ctx, side * 0.05, ridgeY, L.thoraxZ)
			setAnim(ctx, "Wing", side, 1, a)
			wing(ctx, "Wing", a, at(ctx, side * L.abdW * 0.5, L.H + 0.02, L.abdZ + L.abdLen * 0.75), L.abdW * 0.85, "Wing", if plan.Fuzzy then 0.1 else 0.3, 3, Vector3.new(side * 0.62, 0.78, 0))
		end
	end
	setAnim(ctx, nil)
end

-- Nymphes d'espèces ailées : simples fourreaux alaires sur le thorax.
local function buildWingBuds(ctx: Ctx, L: Layout)
	if ctx.plan.Wings == "None" then
		return
	end
	for _, side in ipairs(SIDES) do
		-- Posés SUR l'arrière du thorax (dépassent du bloc, hors de la selle de la sauterelle).
		ellipsoid(ctx, "WingBud", at(ctx, side * L.thoraxW * 0.3, L.H + 0.05 + L.thoraxH * 0.5 + 0.03, L.thoraxZ + L.thoraxLen * 0.5), Vector3.new(0.24, 0.08, 0.42), "Secondary")
	end
end

local function buildThorax(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	local W = L.thoraxW
	ellipsoid(ctx, "Thorax", at(ctx, 0, L.H + 0.05, L.thoraxZ), Vector3.new(W, L.thoraxH, L.thoraxLen), "Primary")
	if plan.Pronotum == "Shield" then
		-- Coléoptères : large bouclier bombé qui recouvre le thorax.
		local width = math.max(W * 1.2, L.abdW * 0.92)
		local sh = shell(ctx, "Pronotum", 0, L.H + 0.1, L.thoraxZ - L.thoraxLen * 0.05, Vector3.new(width, L.thoraxH * 0.95, L.thoraxLen * 1.05), (plan.PronotumColor :: any) :: Role, 0)
		if plan.Metallic then
			shellGloss(ctx, sh, -1)
		end
		if plan.ElytraRim then
			ellipsoid(ctx, "PronotumRim", at(ctx, 0, L.H + 0.03, L.thoraxZ - L.thoraxLen * 0.05), Vector3.new(width * 1.08, L.thoraxH * 0.28, L.thoraxLen * 1.1), "Accent")
		end
	elseif plan.Pronotum == "Saddle" then
		-- Sauterelle : pronotum en selle, haut et étroit.
		ellipsoid(ctx, "Pronotum", at(ctx, 0, L.H + 0.14, L.thoraxZ - L.thoraxLen * 0.15), Vector3.new(W * 1.05, L.thoraxH * 1.2, L.thoraxLen * 0.75), "Secondary")
	end
	if plan.Waist then
		ellipsoid(ctx, "Petiole", at(ctx, 0, L.H, L.thoraxZ + L.thoraxLen / 2 + 0.11), Vector3.new(0.2, 0.2, 0.26), "Secondary")
		if plan.Wings == "None" then
			-- Fourmi : écaille dressée sur le pétiole.
			ellipsoid(ctx, "PetioleNode", at(ctx, 0, L.H + 0.12, L.thoraxZ + L.thoraxLen / 2 + 0.11), Vector3.new(0.16, 0.24, 0.1), "Primary")
		end
	end
	if plan.Fuzzy then
		-- Touffes de poils en éventail sur le dos du thorax.
		for i = 1, 5 do
			local a = (i - 3) * 0.6
			local z = L.thoraxZ + (if i % 2 == 0 then 0.14 else -0.1) * L.thoraxLen
			ellipsoid(ctx, "HairTuft", at(ctx, math.sin(a) * W * 0.42, L.H + 0.05 + math.cos(a) * L.thoraxH * 0.44, z), Vector3.new(0.3, 0.3, 0.38), "Primary")
		end
	end
end

-- Abdomen segmenté : tergites ovales qui se chevauchent (rayures = couleur alternée des segments).
-- `covered` = caché sous des élytres : un seul volume suffit.
local function buildAbdomen(ctx: Ctx, L: Layout, covered: boolean)
	local plan = ctx.plan
	local pivot = abdomenPivot(ctx, L)
	if covered then
		setAnim(ctx, "Abdomen", 0, 1, pivot)
		ellipsoid(ctx, "Abdomen", at(ctx, 0, L.H - 0.02, L.abdZ), Vector3.new(L.abdW * 0.95, L.abdH * 0.9, L.abdLen), "Primary")
		setAnim(ctx, nil)
		return
	end
	local slender = plan.AbdomenLength > 1.4 -- libellule, éphémère : baguette qui s'affine
	local count = if plan.AbdomenLength >= 2 then 7 else 5
	local alternate = plan.Stripes and plan.StripeStyle == "Alternate"
	local rearBand = plan.Stripes and plan.StripeStyle == "RearBand"
	local baseRole: Role = if alternate then "Primary" elseif plan.Waist then "Secondary" else "Primary"
	local frontZ = L.abdZ - L.abdLen / 2
	local step = L.abdLen / count
	for i = 1, count do
		local t = (i - 0.5) / count
		local f = if slender then 1 - 0.35 * t else math.sin(math.pi * (0.12 + 0.8 * t)) ^ 0.6
		local role = baseRole
		if (alternate and i % 2 == 0) or (rearBand and i == count - 1) then
			role = "Accent"
		end
		-- Tergites unis : un anneau sur deux légèrement plus sombre -> segmentation lisible.
		ctx.shade = if role ~= "Accent" and i % 2 == 0 then 0.16 else 0
		setAnim(ctx, "Abdomen", 0, i, pivot)
		ellipsoid(ctx, "AbdomenSegment", at(ctx, 0, L.H - (1 - f) * L.abdH * 0.15, frontZ + (i - 0.5) * step), Vector3.new(L.abdW * f, L.abdH * f, step * 1.45), role)
	end
	ctx.shade = 0
	setAnim(ctx, nil)
end

local function buildGlowAndBubble(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	if not plan.Glow and not plan.Bubble then
		return
	end
	setAnim(ctx, "Abdomen", 0, 8, abdomenPivot(ctx, L))
	if plan.Glow then
		-- Luciole : lanterne sous l'arrière de l'abdomen.
		local lantern = ellipsoid(ctx, "Lantern", at(ctx, 0, L.H - L.abdH * 0.22, L.abdZ + L.abdLen * 0.3), Vector3.new(L.abdW * 0.8, L.abdH * 0.75, L.abdLen * 0.48), "Accent")
		lantern.Material = Enum.Material.Neon
		local light = Instance.new("PointLight")
		light.Color = plan.Accent
		light.Range = 16
		light.Brightness = 1.6
		light.Shadows = false
		light.Parent = lantern
	end
	if plan.Bubble then
		local wasRounded = ctx.rounded
		ctx.rounded = true -- une bulle d'air reste une bulle
		local bubble: Part
		if plan.Shape == "Spider" then
			-- Argyronète : cloche d'air argentée qui enveloppe l'abdomen.
			bubble = ellipsoid(ctx, "AirBubble", at(ctx, 0, L.H + 0.05, L.abdZ + L.abdLen * 0.1), Vector3.new(L.abdW * 1.5, L.abdW * 1.3, L.abdLen * 1.25), "Raw", nil, 0.6, Color3.fromRGB(220, 235, 255))
		else
			-- Dytique : bulle d'air accrochée au bout de l'abdomen.
			bubble = ellipsoid(ctx, "AirBubble", at(ctx, 0, L.H, L.abdZ + L.abdLen * 0.52), Vector3.one * L.abdW * 0.6, "Raw", nil, 0.55, Color3.fromRGB(220, 235, 255))
		end
		bubble.Material = Enum.Material.Glass
		bubble.Reflectance = 0.3
		ctx.rounded = wasRounded
	end
	setAnim(ctx, nil)
end

-- ============================================================
-- Corps par forme
-- ============================================================

local function buildInsectBody(ctx: Ctx, L: Layout, withWings: boolean)
	local plan = ctx.plan
	buildHead(ctx, L)
	buildThorax(ctx, L)
	buildAbdomen(ctx, L, withWings and plan.Wings == "Elytra")

	local pairCount = math.max(1, math.floor(plan.Legs / 2))
	local firstPair = if plan.FrontLimbs ~= "None" and plan.Legs == 6 then 2 else 1
	for i = firstPair, pairCount do
		local t = if pairCount == 1 then 0.5 else (i - 1) / (pairCount - 1)
		local z = L.thoraxZ - L.thoraxLen * 0.35 + t * L.thoraxLen * 0.7
		buildLegPair(ctx, L, i, pairCount, z, L.H - 0.1, L.thoraxW * 0.4)
	end

	buildFrontLimbs(ctx, L)
	buildEyes(ctx, L)
	buildAntennae(ctx, L)
	buildJaws(ctx, L)
	buildHorn(ctx, L)
	buildTail(ctx, L)
	if withWings then
		buildWings(ctx, L)
	else
		buildWingBuds(ctx, L)
	end
	buildGlowAndBubble(ctx, L)
end

local function buildSpiderBody(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	local hs = plan.HeadSize
	-- Céphalothorax (porte les 8 pattes) + région des yeux surélevée + gros abdomen arrondi.
	local cephZ = L.headZ + L.headR * 0.4
	ellipsoid(ctx, "Cephalothorax", at(ctx, 0, L.H + 0.05, cephZ), Vector3.new(0.85, 0.6, 1.0) * hs, "Primary")
	ellipsoid(ctx, "Head", at(ctx, 0, L.H + 0.14, cephZ - 0.28 * hs), Vector3.new(0.62, 0.5, 0.5) * hs, "Primary")

	-- Layout de l'abdomen (un peu plus haut et plus court) : sert aussi de pivot commun.
	local LA = table.clone(L)
	LA.H = L.H + 0.1
	LA.abdLen = L.abdLen * 0.95
	local abdY = L.H + 0.15
	local rx, ry, rz = L.abdW * 0.575, L.abdW * 0.475, LA.abdLen / 2
	-- Pédicelle : relie le céphalothorax à l'abdomen (sinon un vide est visible entre les deux).
	local cephBack = cephZ + 0.5 * hs
	local abdFront = L.abdZ - rz
	ellipsoid(ctx, "Pedicel", at(ctx, 0, L.H + 0.08, (cephBack + abdFront) / 2), Vector3.new(0.3, 0.3, math.max(0.3, abdFront - cephBack + 0.3)), "Primary")

	setAnim(ctx, "Abdomen", 0, 1, abdomenPivot(ctx, LA))
	-- Abdomen bombé (couronne) ; veuve noire : laqué avec reflet.
	local sh = shell(ctx, "Abdomen", 0, abdY, L.abdZ, Vector3.new(rx * 2, ry * 2, rz * 2), "Secondary", 0)
	if plan.Metallic then
		shellGloss(ctx, sh, -1)
	end
	if plan.Spots then
		-- Veuve noire : sablier rouge (deux losanges pointe contre pointe) sur le dôme.
		for _, dz in ipairs({ -0.13, 0.13 }) do
			addPart(ctx, "Hourglass", Vector3.new(0.2, 0.06, 0.2) * ctx.s, CFrame.new(at(ctx, 0, sh.crownTop + 0.01, L.abdZ + dz)) * CFrame.Angles(0, math.rad(45), 0), "Accent", "Block")
		end
	end
	if plan.Stripes then
		-- Araignée sauteuse : bandes claires qui ceinturent l'abdomen (couronne comprise).
		local bottom = abdY - ry - 0.02
		local topY = sh.crownTop + 0.02
		for _, t in ipairs({ -0.4, 0.3 }) do
			ellipsoid(ctx, "Band", at(ctx, 0, (bottom + topY) / 2, L.abdZ + t * rz), Vector3.new(rx * 2 + 0.04, topY - bottom, 0.1), "Accent")
		end
	end
	if plan.Fuzzy then
		-- Touffes de poils à moitié sorties du dôme.
		for i = 1, 4 do
			local side = if i % 2 == 0 then 1 else -1
			local t = if i <= 2 then -0.35 else 0.45
			ellipsoid(ctx, "HairTuft", at(ctx, side * sh.chx * 0.6, sh.crownTop, L.abdZ + t * sh.chz), Vector3.new(0.28, 0.2, 0.34), "Secondary")
		end
	end
	setAnim(ctx, nil)

	for i = 1, 4 do
		local z = cephZ - 0.35 + (i - 1) * 0.23
		buildLegPair(ctx, L, i, 4, z, L.H, 0.3)
	end

	-- Yeux d'araignée posés sur la face avant de la tête : paire médiane (énorme chez la sauteuse)
	-- + paire latérale aux coins hauts + paire postérieure sur le dessus.
	local headY, headFront = L.H + 0.14, cephZ - 0.28 * hs - 0.25 * hs
	local hx, hy = 0.31 * hs, 0.25 * hs
	local m = 0.13 * plan.EyeSize * hs * 1.3
	local m2 = m * 0.5
	for _, side in ipairs(SIDES) do
		local mainY = headY - 0.05 * hs
		local mainZ = headFront - m * 0.1
		ellipsoid(ctx, "EyeMain", at(ctx, side * m * 0.5, mainY, mainZ), Vector3.one * m, "Eye")
		ellipsoid(ctx, "EyeShine", at(ctx, side * m * 0.6, mainY + m * 0.42, mainZ - m * 0.42), Vector3.one * m * 0.3, "Shine")
		ellipsoid(ctx, "EyeSide", at(ctx, side * (hx - m2 * 0.45), headY + hy - m2 * 0.45, headFront - m2 * 0.1), Vector3.one * m2, "Eye")
		ellipsoid(ctx, "EyeSide", at(ctx, side * hx * 0.7, headY + hy + m2 * 0.2, headFront + 0.2 * hs), Vector3.one * m2 * 0.8, "Eye")
	end
	-- Tête "virtuelle" reculée : bases des chélicères à fleur de l'avant du céphalothorax.
	buildJaws(ctx, withHead(L, L.H, cephZ - 0.05 * hs, 0.5 * hs))
	buildTail(ctx, LA)
	buildGlowAndBubble(ctx, LA)
end

local function buildDomeBody(ctx: Ctx, L: Layout, withWings: boolean)
	-- Coccinelle : petite tête sombre, pronotum à taches blanches, dôme de deux élytres à 7 points.
	local plan = ctx.plan
	local domeZ = L.thoraxZ + 0.2
	local baseY = L.H + 0.1
	ellipsoid(ctx, "Head", at(ctx, 0, L.H - 0.05, domeZ - 0.85), Vector3.new(0.5, 0.35, 0.4), "Dark")
	ellipsoid(ctx, "Pronotum", at(ctx, 0, L.H + 0.02, domeZ - 0.62), Vector3.new(0.75, 0.4, 0.4), "Dark")
	for _, side in ipairs(SIDES) do
		-- Taches blanches aux coins avant du pronotum, posées sur sa face supérieure.
		ellipsoid(ctx, "PronotumSpot", at(ctx, side * 0.24, L.H + 0.24, domeZ - 0.68), Vector3.new(0.18, 0.08, 0.16), "Raw", nil, nil, WHITE)
	end
	ellipsoid(ctx, "Abdomen", at(ctx, 0, L.H - 0.08, domeZ), Vector3.new(1.15, 0.5, 1.2), "Dark")

	local shellRole: Role = if withWings then "Primary" else "Larva"
	local rx, ry, rz = 0.45, 0.475, 0.675
	local spots = { { 0.42, -0.22 }, { 0.2, 0.08 }, { 0.38, 0.38 } }
	local seamShell: Shell? = nil
	for _, side in ipairs(SIDES) do
		setAnim(ctx, "Elytron", side, 1, at(ctx, side * 0.15, baseY + 0.3, domeZ - 0.6))
		-- Dôme en gradins : bloc + couronne décalée vers la suture.
		local sh = shell(ctx, "Elytron", side * 0.2, baseY, domeZ, Vector3.new(rx * 2, ry * 2, rz * 2), shellRole, side)
		seamShell = sh
		if plan.Spots then
			for _, offset in ipairs(spots) do
				shellSpot(ctx, sh, "Spot", side * offset[1], domeZ + offset[2], 0.2, "Accent")
			end
		end
		if plan.Metallic then
			shellGloss(ctx, sh, side)
		end
	end
	setAnim(ctx, nil)
	if seamShell then
		-- Suture entre les élytres + 7e point "scutellaire" à cheval sur la suture, à l'avant.
		local bottom = seamShell.top - 0.04
		local topY = seamShell.crownTop + 0.02
		ellipsoid(ctx, "Seam", at(ctx, 0, (bottom + topY) / 2, domeZ), Vector3.new(0.035, topY - bottom, seamShell.chz * 2 + 0.02), "Dark")
		if plan.Spots then
			shellSpot(ctx, seamShell, "Spot", 0, domeZ - 0.5, 0.24, "Accent")
		end
	end

	for i = 1, 3 do
		buildLegPair(ctx, L, i, 3, domeZ - 0.4 + (i - 1) * 0.3, L.H - 0.15, 0.35)
	end
	buildAntennae(ctx, withHead(L, L.H - 0.15, domeZ - 0.85, 0.25))
	for _, side in ipairs(SIDES) do
		ellipsoid(ctx, "Eye", at(ctx, side * 0.19, L.H, domeZ - 1.03), Vector3.one * 0.1, "Shine")
	end
end

local function buildCentipedeBody(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	local count = math.max(6, plan.Segments)
	local segmentLength = 0.32
	local totalLength = count * segmentLength
	local startZ = -totalLength / 2
	ellipsoid(ctx, "Head", at(ctx, 0, 0.3, startZ - 0.2), Vector3.new(0.6, 0.3, 0.45), "Primary")
	for _, side in ipairs(SIDES) do
		-- Ocelles sur les coins avant de la plaque céphalique (dépassent du bloc).
		ellipsoid(ctx, "Eye", at(ctx, side * 0.29, 0.42, startZ - 0.33), Vector3.one * 0.09, "Eye")
	end
	buildAntennae(ctx, withHead(L, 0.15, startZ - 0.2, 0.25))
	buildJaws(ctx, withHead(L, 0.3, startZ - 0.15, 0.3)) -- forcipules venimeuses
	for i = 1, count do
		local z = startZ + (i - 0.5) * segmentLength
		local wave = math.sin(i * 0.9) * 0.06 -- légère ondulation ("course sinueuse")
		local role: Role = if i % 2 == 0 then "Primary" else "Secondary"
		local center = at(ctx, wave, 0.3, z)
		-- Tergite : plaque dorsale aplatie qui chevauche la suivante.
		setAnim(ctx, "Segment", 0, i, center)
		ellipsoid(ctx, "Segment", center, Vector3.new(0.64, 0.26, segmentLength * 1.3), role)
		for _, side in ipairs(SIDES) do
			local hip = at(ctx, wave + side * 0.28, 0.28, z)
			local knee = at(ctx, wave + side * 0.6, 0.4, z + 0.05)
			local foot = at(ctx, wave + side * 0.88, 0.02, z + 0.12)
			setAnim(ctx, "Leg", side, i, hip)
			local femur = limb(ctx, "LegFemur", hip, knee, 0.06, "Accent")
			local tibia = limb(ctx, "LegTibia", knee, foot, 0.045, "Accent")
			-- Pattes à IK (InsectAnimationController), comme buildLegPair ; chaque paire suit son anneau.
			if femur and tibia then
				femur:SetAttribute("IKKnee", knee - hip)
				femur:SetAttribute("IKToe", foot - hip)
				femur:SetAttribute("LegSeg", "Upper")
				tibia:SetAttribute("LegSeg", "Lower")
			end
		end
	end
	-- Dernière paire de pattes, traînante, tournée vers l'arrière.
	local tailZ = startZ + totalLength
	for _, side in ipairs(SIDES) do
		local base = at(ctx, side * 0.15, 0.3, tailZ)
		setAnim(ctx, "Tail", side, 1, base)
		limb(ctx, "TailLeg", base, at(ctx, side * 0.38, 0.22, tailZ + 0.65), 0.07, "Accent")
	end
	setAnim(ctx, nil)
end

local function buildStickBody(ctx: Ctx, L: Layout)
	local plan = ctx.plan
	local frontZ = L.headZ
	local tipZ = L.abdZ + L.abdLen / 2
	local thoraxEnd = at(ctx, 0, L.H, L.thoraxZ + L.thoraxLen / 2)
	ellipsoid(ctx, "Head", at(ctx, 0, L.H, frontZ), Vector3.new(0.26, 0.24, 0.36), "Primary")
	limb(ctx, "Thorax", at(ctx, 0, L.H, frontZ + 0.15), thoraxEnd, 0.2, "Primary")
	setAnim(ctx, "Abdomen", 0, 1, thoraxEnd)
	limb(ctx, "Abdomen", thoraxEnd, at(ctx, 0, L.H + 0.08, tipZ), 0.17, "Secondary")
	-- Petites excroissances "bourgeons" qui complètent le mimétisme de brindille.
	for i = 1, 3 do
		local base = at(ctx, 0, L.H + 0.08, L.abdZ - L.abdLen * 0.3 + i * L.abdLen * 0.2)
		limb(ctx, "Twig", base, base + Vector3.new(if i % 2 == 0 then 0.12 else -0.12, 0.15, 0.05) * ctx.s, 0.05, "Secondary")
	end
	setAnim(ctx, nil)
	for i = 1, 3 do
		local z = L.thoraxZ - L.thoraxLen * 0.4 + (i - 1) * L.thoraxLen * 0.4
		-- Noeud de "brindille" à chaque insertion de pattes.
		ellipsoid(ctx, "Node", at(ctx, 0, L.H, z), Vector3.new(0.27, 0.27, 0.2), "Secondary")
		buildLegPair(ctx, L, i, 3, z, L.H, 0.08)
	end
	buildAntennae(ctx, withHead(L, L.H - 0.1, frontZ, 0.15))
	for _, side in ipairs(SIDES) do
		ellipsoid(ctx, "Eye", at(ctx, side * 0.14, L.H + 0.04, frontZ - 0.05), Vector3.one * 0.08, "Eye")
	end
	if plan.Tail ~= "None" then
		buildTail(ctx, L)
	end
end

local function buildAdult(ctx: Ctx, withWings: boolean)
	local plan = ctx.plan
	local L = computeLayout(plan)
	if plan.Shape == "Spider" then
		buildSpiderBody(ctx, L)
	elseif plan.Shape == "Centipede" then
		buildCentipedeBody(ctx, L)
	elseif plan.Shape == "Stick" then
		buildStickBody(ctx, L)
	elseif plan.Shape == "Dome" then
		buildDomeBody(ctx, L, withWings)
	else
		buildInsectBody(ctx, L, withWings)
	end
	setAnim(ctx, nil)
end

-- ============================================================
-- Homme-insecte (forme hybride bipède, voir TransformService)
-- ============================================================

-- Bipède en blocs aux couleurs de l'espèce : bassin + torse, abdomen dans le dos, tête de l'espèce
-- sur un cou, 2 pattes à IK (Anim "Leg", Index 1 : l'animateur les fait alterner gauche/droite) et
-- 2 bras "Claw" qui frappent à chaque morsure. Unités insecte (× ctx.s), y mesuré depuis le sol.
local HYBRID_WING_BACK: { [string]: boolean } = { Elytra = true, Folded = true, Tent = true }

local function buildHybrid(ctx: Ctx)
	local plan = ctx.plan
	local base = computeLayout(plan)
	local s = ctx.s
	local hipY = 1.0
	local torsoTop = 1.78

	-- Bassin et torse (plastron clair sur le devant).
	ellipsoid(ctx, "Pelvis", at(ctx, 0, hipY + 0.05, 0), Vector3.new(0.6, 0.26, 0.36), "Secondary")
	ellipsoid(ctx, "Torso", at(ctx, 0, 1.47, 0), Vector3.new(0.78, 0.62, 0.42), "Primary")
	ellipsoid(ctx, "ChestPlate", at(ctx, 0, 1.5, -0.22), Vector3.new(0.5, 0.42, 0.04), "Secondary")
	limb(ctx, "Neck", at(ctx, 0, torsoTop - 0.08, 0), at(ctx, 0, 1.98, -0.03), 0.18, "Secondary")

	-- Abdomen de l'espèce porté dans le dos (raccourci) : sert aussi de repère aux élytres et à la queue.
	local back = table.clone(base)
	back.H = hipY + 0.1
	back.abdLen = math.min(base.abdLen, 1.1) * 0.8
	back.abdW = math.min(base.abdW, 0.9) * 0.85
	back.abdH = math.min(base.abdH, 0.75) * 0.85
	back.abdZ = 0.16 + back.abdLen / 2
	back.thoraxZ = 0
	back.thoraxLen = 0.42
	back.thoraxW = 0.78
	back.thoraxH = 0.62
	buildAbdomen(ctx, back, plan.Wings == "Elytra")
	buildTail(ctx, back)
	buildGlowAndBubble(ctx, back)

	-- Ailes : membranes attachées derrière les épaules ; élytres / ailes repliées sur l'abdomen.
	local wingLayout = back
	if not HYBRID_WING_BACK[plan.Wings] then
		wingLayout = table.clone(back)
		wingLayout.thoraxZ = 0.2
		wingLayout.H = 1.6 - 0.05 - back.thoraxH * 0.45 -- racine des ailes à y = 1.6
	end
	buildWings(ctx, wingLayout)

	-- Tête de l'espèce posée sur le cou (la part "Head" sert de pivot de cou à l'animateur).
	local head = withHead(base, 2.0, -0.04, math.clamp(base.headR * 0.8, 0.24, 0.38))
	buildHead(ctx, head)
	buildEyes(ctx, head)
	buildAntennae(ctx, head)
	buildJaws(ctx, head)
	if plan.Horn then
		-- Hercule : corne thoracique qui monte derrière la tête puis passe au-dessus.
		local hornBase = at(ctx, 0, torsoTop - 0.02, 0.15)
		local hornMid = at(ctx, 0, 2.6, 0.08)
		limb(ctx, "ThoraxHorn", hornBase, hornMid, 0.2, "Primary")
		limb(ctx, "ThoraxHorn", hornMid, at(ctx, 0, 2.48, -0.78), 0.15, "Primary")
	end

	-- Bras : épaule -> coude -> poing (ou faux de mante, pince de scorpion). Les mains restent
	-- au-dessus du bas du bassin pour ne pas allonger la boîte du HumanoidRootPart.
	local frontLimbs = plan.FrontLimbs
	for _, side in ipairs(SIDES) do
		local shoulder = at(ctx, side * 0.47, 1.66, 0)
		local elbow = at(ctx, side * 0.52, 1.36, -0.06)
		setAnim(ctx, "Claw", side, 1, shoulder)
		ellipsoid(ctx, "ShoulderPad", shoulder, Vector3.one * 0.24, "Secondary")
		limb(ctx, "ArmUpper", shoulder, elbow, 0.17, "Primary")
		-- Avant-bras : plié au coude par l'animateur (offset relatif : survit au recentrage du root).
		ctx.animElbow = elbow - shoulder
		if frontLimbs == "Raptorial" then
			-- Mante : avant-bras en faux replié vers l'avant, garni d'épines.
			local blade = at(ctx, side * 0.46, 1.62, -0.62)
			limb(ctx, "RaptorTibia", elbow, blade, 0.12, "Secondary")
			for i = 1, 3 do
				local spikeBase = elbow:Lerp(blade, i / 4)
				limb(ctx, "RaptorSpike", spikeBase, spikeBase + Vector3.new(0, -0.1, 0.03) * s, 0.04, "Dark")
			end
		elseif frontLimbs == "Pincers" then
			local hand = at(ctx, side * 0.54, 1.2, -0.38)
			limb(ctx, "PincerArm", elbow, hand, 0.14, "Primary")
			ellipsoid(ctx, "PincerHand", hand, Vector3.new(0.26, 0.2, 0.34), "Primary")
			for _, finger in ipairs(SIDES) do
				local fingerBase = hand + Vector3.new(finger * 0.06, 0, -0.14) * s
				limb(ctx, "PincerFinger", fingerBase, fingerBase + Vector3.new(finger * 0.02, 0, -0.26) * s, 0.08, "Secondary")
			end
		else
			local wrist = at(ctx, side * 0.53, 1.12, -0.16)
			limb(ctx, "ArmFore", elbow, wrist, 0.15, "Secondary")
			ellipsoid(ctx, "Fist", wrist + Vector3.new(0, -0.05, -0.02) * s, Vector3.one * 0.2, "Dark")
		end
	end
	setAnim(ctx, nil)

	-- Jambes à IK (contrat de buildLegPair) : cuisse "Upper" + IKKnee/IKToe/IKAnkle, tibia "Lower", pied "Foot".
	-- Genou légèrement vers l'avant (-Z) : le pôle de l'IK plie la jambe dans le bon sens.
	for _, side in ipairs(SIDES) do
		local hip = at(ctx, side * 0.2, hipY, 0)
		local knee = at(ctx, side * 0.23, 0.55, -0.1)
		local ankle = at(ctx, side * 0.23, 0.1, 0.02)
		local toe = at(ctx, side * 0.23, 0.05, -0.22)
		setAnim(ctx, "Leg", side, 1, hip)
		local thigh = limb(ctx, "LegFemur", hip, knee, 0.22, "Primary")
		local shin = limb(ctx, "LegTibia", knee, ankle, 0.18, "Secondary")
		local foot = limb(ctx, "LegTarsus", ankle, toe, 0.14, "Dark")
		if thigh and shin and foot then
			thigh:SetAttribute("IKKnee", knee - hip)
			thigh:SetAttribute("IKToe", toe - hip)
			-- L'IK vise la cheville (genou de repos devant la corde hanche -> cheville : pli vers l'avant) ;
			-- le pied tourne autour d'elle (déroulé, pente).
			thigh:SetAttribute("IKAnkle", ankle - hip)
			thigh:SetAttribute("LegSeg", "Upper")
			shin:SetAttribute("LegSeg", "Lower")
			foot:SetAttribute("LegSeg", "Foot")
		end
	end
	setAnim(ctx, nil)
end

-- ============================================================
-- Oeuf, larves, cocon
-- ============================================================

-- Segment de larve : étiqueté "Segment" avec son propre centre pour pivot (ondulation).
local function segment(ctx: Ctx, name: string, index: number, center: Vector3, size: Vector3, role: Role, rotation: CFrame?, raw: Color3?): Part
	setAnim(ctx, "Segment", 0, index, center)
	return ellipsoid(ctx, name, center, size, role, rotation, nil, raw)
end

-- Paire de petites pattes de larve (2 segments), étiquetée "Leg".
local function larvaLegPair(ctx: Ctx, index: number, z: number, hipX: number, reach: number, role: Role)
	local sweep = (index - 2) * 0.15
	for _, side in ipairs(SIDES) do
		local hip = at(ctx, side * hipX, 0.24, z)
		local knee = at(ctx, side * (hipX + reach * 0.55), 0.34, z + sweep * 0.5)
		setAnim(ctx, "Leg", side, index, hip)
		limb(ctx, "LegFemur", hip, knee, 0.06, role)
		limb(ctx, "LegTibia", knee, at(ctx, side * (hipX + reach), 0.02, z + sweep), 0.045, "Dark")
	end
	setAnim(ctx, nil)
end

local function buildEgg(ctx: Ctx)
	local plan = ctx.plan
	if plan.Shape == "Spider" then
		-- Cocon ovigère : boule de soie retenue par quelques fils.
		local sac = ellipsoid(ctx, "Egg", at(ctx, 0, 0.6, 0), Vector3.one * 1.0, "Raw", nil, nil, Color3.fromRGB(240, 236, 225))
		sac.Material = Enum.Material.Fabric
		for i = 1, 4 do
			local angle = i * math.pi / 2 + 0.4
			limb(ctx, "SilkThread", at(ctx, math.cos(angle) * 0.4, 0.6, math.sin(angle) * 0.4), at(ctx, math.cos(angle) * 1.0, 0.02, math.sin(angle) * 1.0), 0.03, "Shine")
		end
		return
	end
	local color = plan.LarvaColor:Lerp(WHITE, 0.55)
	local center = at(ctx, 0, 0.55, 0)
	-- Coquille translucide : on devine l'embryon enroulé et ses deux points oculaires.
	ellipsoid(ctx, "Egg", center, Vector3.new(0.75, 1.05, 0.75), "Raw", nil, 0.3, color)
	ellipsoid(ctx, "EggShine", at(ctx, 0.15, 0.8, -0.2), Vector3.new(0.15, 0.25, 0.1), "Shine", nil, 0.4)
	ctx.shade = 0.2
	ellipsoid(ctx, "Embryo", at(ctx, 0, 0.74, -0.04), Vector3.new(0.3, 0.28, 0.3), "Larva")
	ellipsoid(ctx, "Embryo", at(ctx, 0.02, 0.54, 0.08), Vector3.new(0.34, 0.3, 0.32), "Larva")
	ellipsoid(ctx, "Embryo", at(ctx, 0, 0.36, -0.02), Vector3.new(0.26, 0.24, 0.26), "Larva")
	ctx.shade = 0
	for _, side in ipairs(SIDES) do
		ellipsoid(ctx, "EmbryoEye", at(ctx, side * 0.07, 0.78, -0.17), Vector3.one * 0.07, "Dark")
	end
	if plan.Larva == "AquaticNymph" or plan.Larva == "Wiggler" or plan.Larva == "CaseLarva" then
		-- Ponte aquatique : oeuf pris dans une gangue de gelée.
		local jelly = ellipsoid(ctx, "EggJelly", center, Vector3.new(1.15, 1.3, 1.15), "Raw", nil, 0.7, Color3.fromRGB(200, 230, 240))
		jelly.Material = Enum.Material.Glass
		return
	end
	if plan.Larva == "Caterpillar" then
		-- Oeuf de papillon : côtes verticales.
		for i = 1, 4 do
			ellipsoid(ctx, "EggRib", center, Vector3.new(0.78, 1.07, 0.05), "Raw", CFrame.Angles(0, i * math.pi / 4, 0), nil, color:Lerp(DARK, 0.2))
		end
	else
		-- Mouchetures.
		local speckle = plan.LarvaColor:Lerp(DARK, 0.4)
		for k = 1, 3 do
			local dy = (k - 2) * 0.2
			local ring = 0.375 * math.sqrt(1 - (dy / 0.525) ^ 2)
			ellipsoid(ctx, "EggSpeckle", at(ctx, math.cos(k * 2.1) * ring, 0.55 + dy, math.sin(k * 2.1) * ring), Vector3.one * 0.1, "Raw", nil, nil, speckle)
		end
	end
	-- Feuille sur laquelle l'oeuf est pondu.
	ellipsoid(ctx, "EggPad", at(ctx, 0, 0.04, 0), Vector3.new(1.3, 0.08, 1.5), "Raw", nil, nil, Color3.fromRGB(110, 150, 70))
end

local function buildCocoon(ctx: Ctx)
	local plan = ctx.plan
	if plan.Wings == "Butterfly" then
		-- Chrysalide verte du Monarque : couronne dorée, points dorés, crémaster noir.
		local gold = Color3.fromRGB(240, 200, 60)
		ellipsoid(ctx, "Chrysalis", at(ctx, 0, 0.75, 0), Vector3.new(0.75, 1.4, 0.75), "Raw", nil, nil, Color3.fromRGB(110, 190, 120))
		ellipsoid(ctx, "GoldBand", at(ctx, 0, 1.15, 0), Vector3.new(0.65, 0.05, 0.65), "Raw", nil, nil, gold)
		for i = 1, 4 do
			local angle = i * math.pi / 2
			ellipsoid(ctx, "GoldDot", at(ctx, math.cos(angle) * 0.36, 0.7, math.sin(angle) * 0.36), Vector3.one * 0.09, "Raw", nil, nil, gold)
		end
		limb(ctx, "Cremaster", at(ctx, 0, 1.42, 0), at(ctx, 0, 1.75, 0), 0.08, "Dark")
		return
	end
	if plan.Wings == "Elytra" or plan.Shape == "Dome" then
		-- Nymphe libre de coléoptère : corps pâle, tête repliée, fourreaux alaires, pattes collées.
		local pale = plan.LarvaColor:Lerp(Color3.fromRGB(240, 225, 190), 0.7)
		local pad = pale:Lerp(plan.Secondary, 0.3)
		ellipsoid(ctx, "PupaHead", at(ctx, 0, 0.36, -0.64), Vector3.new(0.45, 0.42, 0.4), "Raw", nil, nil, pale)
		ellipsoid(ctx, "PupaThorax", at(ctx, 0, 0.5, -0.3), Vector3.new(0.72, 0.62, 0.62), "Raw", nil, nil, pale)
		for i = 1, 4 do
			local width = 0.74 - i * 0.09
			segment(ctx, "PupaSegment", i, at(ctx, 0, 0.44 - i * 0.02, 0.02 + (i - 1) * 0.24), Vector3.new(width, width * 0.8, 0.34), "Raw", nil, pale)
		end
		setAnim(ctx, nil)
		for _, side in ipairs(SIDES) do
			ellipsoid(ctx, "PupaWingPad", at(ctx, side * 0.34, 0.36, -0.05), Vector3.new(0.14, 0.4, 0.62), "Raw", CFrame.Angles(0.35, 0, 0), nil, pad)
			limb(ctx, "PupaLeg", at(ctx, side * 0.2, 0.3, -0.48), at(ctx, side * 0.12, 0.2, -0.08), 0.07, "Raw", pad)
		end
		if plan.Horn or plan.Jaws == "Stag" then
			limb(ctx, "PupaHorn", at(ctx, 0, 0.42, -0.78), at(ctx, 0, 0.16, -1.15), 0.12, "Raw", pad)
		end
		return
	end
	-- Cocon de soie : bandes, calotte tissée plus dense, fils d'ancrage.
	local silk = plan.LarvaColor:Lerp(Color3.fromRGB(235, 225, 195), 0.65)
	local cocoon = ellipsoid(ctx, "Cocoon", at(ctx, 0, 0.5, 0), Vector3.new(0.95, 0.9, 1.7), "Raw", nil, nil, silk)
	cocoon.Material = Enum.Material.Fabric
	for i = 1, 4 do
		local t = (-0.6 + i * 0.25) / 0.85
		local f = math.sqrt(1 - t * t)
		ellipsoid(ctx, "SilkBand", at(ctx, 0, 0.5, -0.6 + i * 0.25), Vector3.new(0.95 * f + 0.04, 0.9 * f + 0.04, 0.07), "Shine", nil, 0.3)
	end
	ellipsoid(ctx, "CocoonCap", at(ctx, 0, 0.5, -0.72), Vector3.new(0.5, 0.48, 0.3), "Raw", nil, nil, silk:Lerp(DARK, 0.25))
	for i = 1, 4 do
		local side = if i % 2 == 0 then 1 else -1
		local z = if i <= 2 then -0.5 else 0.5
		limb(ctx, "SilkThread", at(ctx, side * 0.35, 0.5, z), at(ctx, side * 0.95, 0.02, z * 1.6), 0.03, "Shine")
	end
end

local function buildGrub(ctx: Ctx)
	-- Larve en "C" couchée sur le flanc (abeille, fourmi, mouche, lucane...) : segments dodus
	-- enroulés, capsule céphalique brune à mandibules, 3 petites pattes thoraciques.
	local count = 8
	local radius = 0.5
	for i = 1, count do
		local angle = math.rad(-115 + (i - 1) * 230 / (count - 1))
		local size = 0.4 + math.sin(i / (count + 1) * math.pi) * 0.16
		local center = at(ctx, -math.cos(angle) * radius, 0.05 + size * 0.45, math.sin(angle) * radius)
		segment(ctx, "GrubSegment", i, center, Vector3.new(size, size * 0.9, 0.36), "Larva", CFrame.Angles(0, angle, 0))
		if i % 2 == 0 then
			-- Stigmate respiratoire : point sombre sur la face externe du "C" (suit son anneau).
			local out = radius + size * 0.5
			ellipsoid(ctx, "Spiracle", at(ctx, -math.cos(angle) * out, 0.05 + size * 0.55, math.sin(angle) * out), Vector3.one * 0.07, "Dark")
		end
		if i <= 3 then
			-- Patte tournée vers l'intérieur du "C".
			limb(ctx, "GrubLeg", center, at(ctx, -math.cos(angle) * radius * 0.4, 0.03, math.sin(angle) * radius * 0.4), 0.05, "Raw", Color3.fromRGB(150, 100, 50))
		end
	end
	setAnim(ctx, nil)
	local headAngle = math.rad(-143)
	local hx, hz = -math.cos(headAngle) * radius, math.sin(headAngle) * radius
	local brown = Color3.fromRGB(150, 100, 50)
	ellipsoid(ctx, "GrubHead", at(ctx, hx, 0.22, hz), Vector3.new(0.34, 0.3, 0.3), "Raw", nil, nil, brown)
	for _, side in ipairs(SIDES) do
		limb(ctx, "Mandible", at(ctx, hx + 0.1, 0.18, hz + side * 0.07), at(ctx, hx + 0.26, 0.14, hz + side * 0.02), 0.05, "Dark")
	end
end

local function buildCrawler(ctx: Ctx)
	-- Larve coureuse aplatie (coccinelle, luciole, bombardier) : plaques dorsales, 6 pattes.
	local plan = ctx.plan
	ellipsoid(ctx, "LarvaHead", at(ctx, 0, 0.22, -0.84), Vector3.new(0.34, 0.2, 0.3), "Dark")
	for _, side in ipairs(SIDES) do
		limb(ctx, "Mandible", at(ctx, side * 0.1, 0.2, -0.95), at(ctx, side * 0.03, 0.18, -1.1), 0.04, "Dark")
	end
	local count = 8
	for i = 1, count do
		local z = -0.6 + (i - 1) * 0.2
		local width = 0.6 - math.abs(i - 3) * 0.055
		local glowing = plan.Glow and i == count
		local part = segment(ctx, "LarvaSegment", i, at(ctx, 0, 0.24, z), Vector3.new(width, 0.26, 0.28), if glowing then "Accent" else "Larva")
		if glowing then
			part.Material = Enum.Material.Neon -- la larve de luciole brille déjà
		end
		if i == 2 or i == 5 then
			-- Taches vives sur les flancs (orange chez la coccinelle).
			for _, side in ipairs(SIDES) do
				ellipsoid(ctx, "LarvaSpot", at(ctx, side * width * 0.36, 0.38, z), Vector3.new(0.14, 0.08, 0.14), "Primary")
			end
		end
	end
	for i = 1, 3 do
		larvaLegPair(ctx, i, -0.6 + (i - 1) * 0.2, 0.2, 0.42, "Dark")
	end
end

local function buildCaterpillar(ctx: Ctx)
	-- Chenille de Monarque : anneaux jaune / noir / blanc + filaments noirs aux deux bouts.
	local count = 9
	local bands = { ctx.plan.LarvaColor, DARK, WHITE }
	for i = 1, count do
		local z = -1.0 + (i - 1) * 0.25
		local size = if i == 1 then 0.38 else 0.42
		segment(ctx, "CaterpillarSegment", i, at(ctx, 0, 0.27, z), Vector3.new(size, size, 0.3), "Raw", nil, bands[(i % 3) + 1])
		for _, side in ipairs(SIDES) do
			if i <= 2 then
				ellipsoid(ctx, "TrueLeg", at(ctx, side * 0.12, 0.05, z), Vector3.new(0.07, 0.12, 0.07), "Dark")
			elseif i < count - 1 and i % 2 == 0 then
				ellipsoid(ctx, "Proleg", at(ctx, side * 0.15, 0.05, z), Vector3.one * 0.11, "Dark")
			end
		end
	end
	setAnim(ctx, nil)
	ellipsoid(ctx, "CaterpillarHead", at(ctx, 0, 0.24, -1.2), Vector3.new(0.32, 0.32, 0.26), "Dark")
	for _, z in ipairs({ -1.0, 1.0 }) do
		for _, side in ipairs(SIDES) do
			local base = at(ctx, side * 0.08, 0.45, z)
			setAnim(ctx, "Antenna", side, if z < 0 then 1 else 2, base)
			limb(ctx, "Filament", base, base + Vector3.new(side * 0.1, 0.3, z * 0.15) * ctx.s, 0.04, "Dark")
		end
	end
	setAnim(ctx, nil)
end

local function buildAquaticNymph(ctx: Ctx)
	-- Larve aquatique (libellule, éphémère, dytique) : corps plat allongé, 6 pattes, fourreaux
	-- alaires ; branchies + 3 filaments (éphémère), masque (libellule) ou crocs (dytique).
	local plan = ctx.plan
	ellipsoid(ctx, "NymphHead", at(ctx, 0, 0.3, -0.75), Vector3.new(0.55, 0.3, 0.45), "Larva")
	for _, side in ipairs(SIDES) do
		ellipsoid(ctx, "Eye", at(ctx, side * 0.24, 0.38, -0.82), Vector3.one * 0.14, "Eye")
		ellipsoid(ctx, "WingBud", at(ctx, side * 0.14, 0.45, -0.12), Vector3.new(0.18, 0.06, 0.34), "Dark")
	end
	ellipsoid(ctx, "NymphThorax", at(ctx, 0, 0.3, -0.3), Vector3.new(0.6, 0.32, 0.55), "Larva")
	local mayfly = plan.Tail == "Cerci"
	for i = 1, 5 do
		local z = 0.05 + (i - 1) * 0.22
		local width = 0.62 - i * 0.07
		segment(ctx, "NymphSegment", i, at(ctx, 0, 0.28, z), Vector3.new(width, 0.26, 0.3), "Larva")
		if mayfly and i <= 3 then
			-- Branchies en lamelles sur les flancs.
			for _, side in ipairs(SIDES) do
				flatPanel(ctx, "Gill", at(ctx, side * (width * 0.5 + 0.08), 0.3, z), Vector3.new(0.22, 0.03, 0.14), CFrame.Angles(0, 0, side * 0.4), "Larva", 0.3)
			end
		end
	end
	setAnim(ctx, nil)
	local tailBase = at(ctx, 0, 0.28, 1.0)
	if mayfly then
		for i = -1, 1 do
			setAnim(ctx, "Tail", i, 1, tailBase)
			limb(ctx, "Cercus", tailBase, at(ctx, i * 0.3, 0.3, 1.7), 0.03, "Larva")
		end
	elseif plan.Wings == "Elytra" then
		-- Larve de dytique ("tigre d'eau") : mandibules en faucille + 2 filaments respiratoires.
		for _, side in ipairs(SIDES) do
			setAnim(ctx, "Jaw", side, 1, at(ctx, side * 0.2, 0.28, -0.92))
			limb(ctx, "Mandible", at(ctx, side * 0.2, 0.28, -0.92), at(ctx, side * 0.05, 0.26, -1.25), 0.06, "Dark")
			setAnim(ctx, "Tail", side, 1, tailBase)
			limb(ctx, "Cercus", tailBase, at(ctx, side * 0.12, 0.34, 1.35), 0.04, "Larva")
		end
	else
		-- "Masque" préhensile replié sous la tête (larve de libellule) + pyramide anale.
		limb(ctx, "Mask", at(ctx, 0, 0.15, -0.55), at(ctx, 0, 0.12, -1.05), 0.1, "Dark")
		for i = -1, 1 do
			limb(ctx, "AnalSpine", tailBase, at(ctx, i * 0.1, 0.28, 1.25), 0.05, "Dark")
		end
	end
	setAnim(ctx, nil)
	for i = 1, 3 do
		larvaLegPair(ctx, i, -0.45 + (i - 1) * 0.2, 0.22, 0.55, "Larva")
	end
end

local function buildWiggler(ctx: Ctx)
	-- Larve de moustique : tête à brosses, thorax renflé, abdomen fin segmenté, siphon respiratoire.
	for i = 1, 8 do
		local z = -0.7 + (i - 1) * 0.18
		local size = if i == 1 then 0.3 elseif i == 2 then 0.42 else 0.22
		segment(ctx, "WigglerSegment", i, at(ctx, math.sin(i * 0.8) * 0.05, 0.35, z), Vector3.new(size, size, 0.2), "Larva")
	end
	setAnim(ctx, nil)
	for _, side in ipairs(SIDES) do
		ellipsoid(ctx, "Eye", at(ctx, side * 0.13, 0.38, -0.72), Vector3.one * 0.08, "Dark")
		limb(ctx, "MouthBrush", at(ctx, side * 0.06, 0.33, -0.82), at(ctx, side * 0.14, 0.3, -0.98), 0.05, "Dark")
		limb(ctx, "Bristle", at(ctx, side * 0.18, 0.37, -0.52), at(ctx, side * 0.42, 0.42, -0.5), 0.025, "Dark")
	end
	limb(ctx, "Siphon", at(ctx, 0, 0.35, 0.55), at(ctx, 0, 0.62, 0.82), 0.07, "Dark")
	limb(ctx, "AnalGill", at(ctx, 0, 0.33, 0.57), at(ctx, 0, 0.22, 0.78), 0.06, "Larva")
end

local function buildCaseLarva(ctx: Ctx)
	-- Larve de phrygane : fourreau-armure en petits cailloux / brindilles (GDD : +80% défense).
	local stones = { Color3.fromRGB(120, 115, 105), Color3.fromRGB(95, 85, 70), Color3.fromRGB(140, 130, 110), Color3.fromRGB(80, 100, 60) }
	local index = 0
	for ring = 1, 5 do
		local z = -0.3 + (ring - 1) * 0.28
		for k = 1, 5 do
			index += 1
			local angle = k / 5 * math.pi * 2 + ring * 0.6
			local radius = 0.33 - ring * 0.025
			local center = at(ctx, math.cos(angle) * radius, 0.4 + math.sin(angle) * radius, z)
			addPart(ctx, "CaseStone", Vector3.new(0.2, 0.17, 0.22) * ctx.s, CFrame.new(center) * CFrame.Angles(angle, angle * 0.5, 0), "Raw", "Block", nil, stones[(index % #stones) + 1])
		end
	end
	-- Brindilles plus longues prises dans le fourreau.
	local twig = Color3.fromRGB(105, 80, 50)
	limb(ctx, "CaseTwig", at(ctx, 0.3, 0.62, -0.25), at(ctx, 0.2, 0.7, 0.95), 0.08, "Raw", twig)
	limb(ctx, "CaseTwig", at(ctx, -0.32, 0.5, -0.1), at(ctx, -0.18, 0.42, 1.05), 0.07, "Raw", twig)
	local brown = Color3.fromRGB(110, 80, 40)
	ellipsoid(ctx, "LarvaThorax", at(ctx, 0, 0.36, -0.45), Vector3.new(0.3, 0.26, 0.3), "Larva")
	ellipsoid(ctx, "LarvaHead", at(ctx, 0, 0.34, -0.66), Vector3.new(0.28, 0.24, 0.28), "Raw", nil, nil, brown)
	for i = 1, 3 do
		larvaLegPair(ctx, i, -0.62 + (i - 1) * 0.1, 0.1, 0.32, "Dark")
	end
end

local function buildLarva(ctx: Ctx, molting: boolean)
	local plan = ctx.plan
	local kind = plan.Larva
	if kind == "Grub" then
		buildGrub(ctx)
	elseif kind == "Crawler" then
		buildCrawler(ctx)
	elseif kind == "Caterpillar" then
		buildCaterpillar(ctx)
	elseif kind == "AquaticNymph" then
		buildAquaticNymph(ctx)
	elseif kind == "Wiggler" then
		buildWiggler(ctx)
	elseif kind == "CaseLarva" then
		buildCaseLarva(ctx)
	else
		-- "Nymph" : réplique sans ailes de l'adulte (hémimétaboles, arachnides), teintée larve,
		-- avec des proportions juvéniles (grosse tête, abdomen court, fourreaux alaires).
		local nymphPlan = table.clone(plan) :: any
		nymphPlan.Primary = plan.Primary:Lerp(plan.LarvaColor, 0.5)
		nymphPlan.Secondary = plan.Secondary:Lerp(plan.LarvaColor, 0.5)
		nymphPlan.HeadSize = plan.HeadSize * 1.15
		nymphPlan.AbdomenLength = plan.AbdomenLength * 0.85
		local previousPlan = ctx.plan
		ctx.plan = nymphPlan :: BodyPlan
		buildAdult(ctx, false)
		ctx.plan = previousPlan
	end
	setAnim(ctx, nil)
	if molting then
		-- Exuvie (ancienne peau) abandonnée à côté : signal visuel de la carapace molle.
		ellipsoid(ctx, "Exuviae", at(ctx, 0.9, 0.2, 0.4), Vector3.new(0.5, 0.3, 0.9), "Raw", nil, 0.5, Color3.fromRGB(200, 180, 140))
	end
end

-- ============================================================
-- Avatar Roblox par défaut
-- ============================================================

local function isOwnVisualPart(descendant: Instance): boolean
	return descendant:FindFirstAncestor(CONTAINER_NAME) ~= nil
end

local function hideIfDefaultAvatarPiece(descendant: Instance, rootPart: BasePart)
	if descendant:GetAttribute("KeepVisible") == true then
		return -- ex: nourriture transportée (FoodService), effets de jeu
	end
	if descendant:IsA("BasePart") then
		if descendant ~= rootPart and not isOwnVisualPart(descendant) then
			descendant.Transparency = 1
			descendant.CanCollide = false
		end
	elseif descendant:IsA("Decal") then
		if not isOwnVisualPart(descendant) then
			descendant.Transparency = 1
		end
	end
end

local function hideDefaultAvatar(character: Model, rootPart: BasePart)
	for _, descendant in ipairs(character:GetDescendants()) do
		hideIfDefaultAvatarPiece(descendant, rootPart)
	end
end

-- Les accessoires peuvent se charger APRÈS le premier passage : interceptés au fil de l'eau,
-- une seule fois par personnage (attribut garde-fou).
local function hookLateAvatarPieces(character: Model, rootPart: BasePart)
	if character:GetAttribute(HOOKED_ATTRIBUTE) then
		return
	end
	character:SetAttribute(HOOKED_ATTRIBUTE, true)
	character.DescendantAdded:Connect(function(descendant)
		hideIfDefaultAvatarPiece(descendant, rootPart)
	end)
end

-- Parts qui ne comptent pas dans la "boîte" physique du corps (pattes écartées, ailes, antennes).
local NON_BODY_ANIM: { [string]: boolean } = {
	Leg = true, Wing = true, Antenna = true,
	-- Animaux jouables : bas des pattes, queue, plumes, oreilles, nageoires hors de la boîte du corps.
	Knee = true, Tail = true, WingTip = true, Ear = true, Fin = true,
}
local MIN_ROOT_SIZE = 0.25

-- Vrai sol sous le root (repère du root, vers son bas : sol, ou paroi pendant l'escalade).
local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Exclude
groundParams.IgnoreWater = true
groundParams.RespectCanCollide = true

-- Croissance : ScaleTo agrandit le personnage autour du CENTRE du root, donc le sol supposé
-- (HipHeight + Size.Y/2 mis à l'échelle) passe sous le vrai sol de (k-1)·hauteur : le root posé
-- là naissait enfoncé dans le terrain (un petit root le traversait et tombait dans le vide).
-- Renvoie de combien relever le corps pour qu'il repose sur le vrai sol (0 en saut, chute, nage).
local function realGroundLift(character: Model, root: BasePart, groundY: number): number
	groundParams.FilterDescendantsInstances = { character }
	local hit = workspace:Raycast(root.Position, root.CFrame.UpVector * (groundY - 0.5), groundParams)
	if not hit then
		return 0
	end
	return math.max(root.CFrame:PointToObjectSpace(hit.Position).Y - groundY, 0)
end

-- Adapte le HumanoidRootPart (collision, cible des attaques, caméra) au corps de l'insecte : sans
-- ça il garde la taille et la hauteur de hanche d'un avatar humain et flotte au-dessus de l'insecte.
-- Le root prend la boîte du corps (sans pattes/ailes/antennes), HipHeight = hauteur des pattes, et
-- les soudures sont décalées pour que le corps reste exactement où il a été construit.
local function fitRootToBody(character: Model, root: BasePart, container: Model, groundY: number)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or not Players:GetPlayerFromCharacter(character) then
		return -- mannequins (galerie, Mamans PNJ) : positionnés par leur propre service
	end
	local rootInverse = root.CFrame:Inverse()
	local minV = Vector3.new(math.huge, math.huge, math.huge)
	local maxV = -minV
	for _, part in ipairs(container:GetDescendants()) do
		if part:IsA("BasePart") and not NON_BODY_ANIM[(part:GetAttribute("Anim") :: string?) or ""] and part.Transparency < 0.9 then
			local half = part.Size * 0.5
			for _, sx in ipairs({ -1, 1 }) do
				for _, sy in ipairs({ -1, 1 }) do
					for _, sz in ipairs({ -1, 1 }) do
						local corner = rootInverse * (part.CFrame * Vector3.new(half.X * sx, half.Y * sy, half.Z * sz))
						minV = minV:Min(corner)
						maxV = maxV:Max(corner)
					end
				end
			end
		end
	end
	if minV.X == math.huge then
		return
	end
	local size = (maxV - minV):Max(Vector3.one * MIN_ROOT_SIZE)
	local center = (minV + maxV) * 0.5
	-- Le bas du root ne descend jamais sous le sol (oeuf, larve posés à plat).
	local bodyBottom = math.max(minV.Y, groundY)
	local hipHeight = math.max(bodyBottom - groundY, 0.05)
	center = Vector3.new(center.X, bodyBottom + size.Y / 2, center.Z)
	local lift = realGroundLift(character, root, groundY) -- AVANT de déplacer le root

	-- Décale toutes les soudures : le root va être recentré sur le corps (offset dans son repère).
	local shift = CFrame.new(-center)
	for _, weld in ipairs(container:GetDescendants()) do
		if weld:IsA("Weld") and weld.Part0 == root then
			weld.C0 = shift * weld.C0
			local part = weld.Part1
			local rest = part and part:GetAttribute("RestC0") :: CFrame?
			if part and rest then
				part:SetAttribute("RestC0", shift * rest)
			end
		end
	end

	-- Roblox ne doit pas recalculer HipHeight d'après les jambes (cachées) de l'avatar.
	humanoid.AutomaticScalingEnabled = false
	root.Size = size
	humanoid.HipHeight = hipHeight
	-- Le Humanoid maintient root.Y = sol + HipHeight + Size.Y/2 : on le place directement là
	-- (relevé jusqu'au vrai sol s'il est plus haut que le sol supposé : le corps monte avec lui).
	root.CFrame = root.CFrame * CFrame.new(center + Vector3.new(0, lift, 0))
end

-- Pièce d'avatar Roblox à SUPPRIMER (enfant direct du personnage) : membres R15/R6, vêtements,
-- accessoires, couleurs du corps, script d'animation humaine. On garde le HumanoidRootPart, le
-- Humanoid, les scripts/dossiers du jeu et les pièces marquées KeepVisible.
local function isAvatarPiece(child: Instance): boolean
	if child:GetAttribute("KeepVisible") == true or child.Name == CONTAINER_NAME then
		return false
	end
	if child:IsA("BasePart") then
		return child.Name ~= "HumanoidRootPart"
	end
	return child:IsA("Accessory")
		or child:IsA("Clothing")
		or child:IsA("ShirtGraphic")
		or child:IsA("BodyColors")
		or child:IsA("CharacterMesh")
		or (child:IsA("LocalScript") and child.Name == "Animate")
end

-- Transformation totale : le personnage Roblox est supprimé (pas seulement caché) dès
-- l'apparition. Il ne reste que HumanoidRootPart + Humanoid + le corps d'insecte.
function InsectVisualService.HideDefaultAvatar(character: Model)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		-- Sans ça, supprimer la tête tue le Humanoid.
		humanoid.RequiresNeck = false
	end
	for _, child in ipairs(character:GetChildren()) do
		if isAvatarPiece(child) then
			child:Destroy()
		end
	end
	-- Accessoires / pièces qui arrivent après coup (chargement d'apparence asynchrone).
	if not character:GetAttribute("AvatarStripHooked") then
		character:SetAttribute("AvatarStripHooked", true)
		character.ChildAdded:Connect(function(child)
			if isAvatarPiece(child) then
				task.defer(function()
					if child.Parent == character then
						child:Destroy()
					end
				end)
			end
		end)
	end
end

-- Décalage vertical (espace local du root) du point le plus bas du personnage = le sol.
local function computeGroundOffsetY(character: Model, root: BasePart): number
	-- R15 : le Humanoid maintient le root à HipHeight + demi-hauteur au-dessus du sol, quelle que
	-- soit la pose (saut, chute, nage) au moment du changement de stade.
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid.HipHeight > 0 then
		return -(humanoid.HipHeight + root.Size.Y / 2)
	end
	-- R6 (HipHeight = 0) : repli sur la boîte englobante de l'avatar.
	local boundingCFrame, boundingSize = character:GetBoundingBox()
	local groundWorldPosition = (boundingCFrame * CFrame.new(0, -boundingSize.Y / 2, 0)).Position
	return root.CFrame:PointToObjectSpace(groundWorldPosition).Y
end

-- ============================================================
-- API publique
-- ============================================================

-- Corps d'animal jouable : le modèle de l'IA (réduit) est gardé TEL QUEL (Root + AnimWelds + membres
-- articulés en chaînes) et sa Root est soudée au root du joueur. Tag "PlayerAnimal" : il est animé
-- par AnimalAnimationController comme les animaux de l'IA, sans être une cible "Animal".
-- Soude un modèle complet (PrimaryPart obligatoire) au root du joueur, pattes posées au sol, à
-- l'intérieur du conteneur (HideDefaultAvatar supprime toute part posée ailleurs).
local function mountModel(model: Model, root: BasePart, container: Model, groundY: number): boolean
	local modelRoot = model.PrimaryPart
	if not modelRoot then
		return false
	end
	-- Pattes au sol : le point le plus bas du modèle est posé à la hauteur du sol sous le root.
	local minY = math.huge
	for _, descendant in ipairs(model:GetDescendants()) do
		if descendant:IsA("BasePart") and descendant ~= modelRoot then
			local cf = modelRoot.CFrame:ToObjectSpace(descendant.CFrame)
			local half = descendant.Size * 0.5
			for _, sy in ipairs({ -1, 1 }) do
				for _, sx in ipairs({ -1, 1 }) do
					for _, sz in ipairs({ -1, 1 }) do
						minY = math.min(minY, (cf * Vector3.new(half.X * sx, half.Y * sy, half.Z * sz)).Y)
					end
				end
			end
			descendant:SetAttribute(BASE_TRANSPARENCY_ATTRIBUTE, descendant.Transparency)
			descendant.CanCollide = false
			descendant.CanQuery = false
			descendant.CanTouch = false
			descendant.Massless = true
			descendant.Anchored = false -- modèles importés de Studio souvent ancrés
		end
	end
	local shift = CFrame.new(0, groundY - minY, 0)
	model:PivotTo(root.CFrame * shift * modelRoot.CFrame:Inverse() * model:GetPivot())
	modelRoot.Anchored = false
	modelRoot.Massless = true
	modelRoot.CanCollide = false
	modelRoot.CanQuery = false
	modelRoot.CanTouch = false
	-- Soudure du modèle entier : fitRootToBody la décale avec le reste (Part0 = root du joueur).
	local mount = Instance.new("Weld")
	mount.Name = "AnimalMount"
	mount.Part0 = root
	mount.Part1 = modelRoot
	mount.C0 = shift
	mount.C1 = CFrame.identity
	mount.Parent = modelRoot
	model.Parent = container
	return true
end

local function buildAnimalBody(character: Model, root: BasePart, container: Model, speciesId: string, groundY: number): boolean
	local model = PlayableAnimals.BuildScaled(speciesId, character:GetScale())
	if not model then
		return false
	end
	CollectionService:AddTag(model, "PlayerAnimal")
	return mountModel(model, root, container, groundY)
end

-- Rig optionnel fourni dans Studio : ReplicatedStorage.Assets.HybridRigs.<nom>. Absent = nil, sans
-- avertissement (le corps procédural est alors construit).
local function findRig(name: string?): Model?
	if not name then
		return nil
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local rigs = assets and assets:FindFirstChild("HybridRigs")
	local rig = rigs and rigs:FindFirstChild(name)
	if rig and rig:IsA("Model") then
		return rig :: Model
	end
	return nil
end

-- Clone et soude un rig Studio à l'échelle du personnage ; faux si absent ou sans PrimaryPart.
local function mountRig(name: string?, character: Model, root: BasePart, container: Model, groundY: number): boolean
	local rig = findRig(name)
	if not rig or not rig.PrimaryPart then
		return false
	end
	local clone = rig:Clone() :: Model
	clone:ScaleTo(character:GetScale())
	return mountModel(clone, root, container, groundY)
end

-- Forme homme-insecte d'un personnage joueur (attribut Transformed posé par TransformService).
local function isHybridCharacter(character: Model, speciesId: string, stage: string): boolean
	local player = Players:GetPlayerFromCharacter(character)
	return player ~= nil
		and stage == "Adulte"
		and player:GetAttribute("Transformed") == true
		and InsectForms.CanTransformSpecies(speciesId)
end

-- `form` : "Hybride" = homme-insecte, "Insecte" = forme normale ; nil = déduit de l'attribut
-- Transformed du joueur (tout appelant existant, même une transition de stade en cours, garde la bonne forme).
function InsectVisualService.ApplyVisual(character: Model, speciesId: string, stage: string, mutationId: string?, form: string?)
	local rootPart = character:WaitForChild("HumanoidRootPart", 5)
	if not rootPart or not rootPart:IsA("BasePart") then
		return
	end
	local root = rootPart :: BasePart

	local existing = character:FindFirstChild(CONTAINER_NAME)
	if existing then
		existing:Destroy()
	end

	hideDefaultAvatar(character, root)
	hookLateAvatarPieces(character, root)

	local plan = InsectBodyPlans.Get(speciesId)
	local container = Instance.new("Model")
	container.Name = CONTAINER_NAME
	-- Échelle à laquelle les RestC0 sont exprimés (ScaleTo ne met pas les attributs à l'échelle).
	container:SetAttribute("AnimScale", character:GetScale())
	-- Stade du corps réellement affiché (le Stage du joueur change ~0,9 s avant le nouveau corps).
	container:SetAttribute("Stage", stage)

	local ctx: Ctx = {
		root = root,
		container = container,
		plan = plan,
		-- Suit l'échelle du personnage (ScaleTo par stade) : un oeuf/une larve reste petit.
		s = character:GetScale() * plan.Length,
		groundY = computeGroundOffsetY(character, root),
		mutation = if mutationId then InsectBodyPlans.Mutations[mutationId] else nil,
		partIndex = 0,
		pale = 0,
		shade = 0,
		animKind = nil,
		animSide = 0,
		animIndex = 0,
		animPivot = Vector3.zero,
		rounded = stage == "Oeuf" or stage == "Cocon",
	}

	if PlayableAnimals.Get(speciesId) and buildAnimalBody(character, root, container, speciesId, ctx.groundY) then
		-- Animal jouable : toujours son corps adulte (pas d'oeuf ni de larve).
		container:SetAttribute("Stage", "Adulte")
	elseif stage == "Oeuf" then
		ctx.s = character:GetScale() * 1.6
		buildEgg(ctx)
	elseif stage == "Cocon" then
		ctx.s = character:GetScale() * 1.3
		buildCocoon(ctx)
	elseif stage == "Adulte" and InsectForms.CanTransformSpecies(speciesId)
		and (if form ~= nil then form == "Hybride" else isHybridCharacter(character, speciesId, stage))
	then
		-- Homme-insecte : rig Studio s'il existe, sinon bipède procédural (taille bornée : une espèce
		-- minuscule ou géante donne quand même un combattant à hauteur des autres).
		local config = InsectForms.Get(speciesId)
		container:SetAttribute("Form", "Hybride")
		if not mountRig(config.HybridModel, character, root, container, ctx.groundY) then
			ctx.s = character:GetScale() * math.clamp(plan.Length, 0.85, 1.3) * config.HybridScale
			buildHybrid(ctx)
		end
	elseif stage == "Adulte" then
		local insectModel = if InsectForms.CanTransformSpecies(speciesId) then InsectForms.Get(speciesId).InsectModel else nil
		if not mountRig(insectModel, character, root, container, ctx.groundY) then
			local wingsUnlocked = plan.Wings ~= "None"
			buildAdult(ctx, wingsUnlocked)
		end
	elseif stage == "Mue" then
		ctx.pale = 0.45 -- carapace molle, encore claire
		ctx.s = character:GetScale() * plan.Length * 1.5
		buildLarva(ctx, true)
	else
		ctx.s = character:GetScale() * plan.Length * 1.5
		buildLarva(ctx, false)
	end
	-- Budget mobile (~90 parts par corps) : signale toute dérive d'un constructeur.
	if ctx.partIndex > 90 then
		warn(string.format("InsectVisualService: %s/%s = %d parts (budget ~90)", speciesId, stage, ctx.partIndex))
	end
	-- Parenté en une fois : un seul recalcul d'assemblage et une seule réplication du corps complet.
	fitRootToBody(character, root, container, ctx.groundY)
	container.Parent = character

	InsectVisualService.SetCamouflage(character, (character:GetAttribute("CamouflageLevel") :: number?) or 0)
end

-- level : 0 = visible, 1 = invisible. Appliqué par-dessus la transparence d'origine de chaque part.
function InsectVisualService.SetCamouflage(character: Model, level: number)
	character:SetAttribute("CamouflageLevel", if level > 0 then level else nil)
	-- Le nom/la barre de vie au-dessus de la tête trahiraient un insecte camouflé.
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.DisplayDistanceType = if level > 0.5 then Enum.HumanoidDisplayDistanceType.None else Enum.HumanoidDisplayDistanceType.Viewer
	end
	local container = character:FindFirstChild(CONTAINER_NAME)
	if not container then
		return
	end
	for _, descendant in ipairs(container:GetDescendants()) do
		if descendant:IsA("BasePart") then
			local base = (descendant:GetAttribute(BASE_TRANSPARENCY_ATTRIBUTE) :: number?) or 0
			descendant.Transparency = base + (1 - base) * math.clamp(level, 0, 1)
		elseif descendant:IsA("PointLight") then
			descendant.Enabled = level < 0.5
		end
	end
end

-- Copie figée du corps 3D (pour la carcasse) : ancrée, sans soudures, assombrie, pattes en l'air.
function InsectVisualService.BuildCarcassTemplate(character: Model): Model?
	local container = character:FindFirstChild(CONTAINER_NAME)
	if not container or not container:IsA("Model") then
		return nil
	end
	local copy = container:Clone()
	copy.Name = "InsectCarcass"
	local firstPart: BasePart? = nil
	for _, descendant in ipairs(copy:GetDescendants()) do
		if descendant:IsA("JointInstance") or descendant:IsA("WeldConstraint") or descendant:IsA("PointLight") then
			descendant:Destroy()
		elseif descendant:IsA("BasePart") then
			descendant.Anchored = true
			descendant.Transparency = (descendant:GetAttribute(BASE_TRANSPARENCY_ATTRIBUTE) :: number?) or 0
			descendant.Color = descendant.Color:Lerp(Color3.fromRGB(70, 55, 40), 0.35)
			descendant.CanQuery = true -- la carcasse doit être "trouvable" (proximité, abri)
			-- Membre d'origine (patte, antenne...) : FoodService arrache ces groupes au découpage.
			local anim = descendant:GetAttribute("Anim")
			if type(anim) == "string" then
				descendant:SetAttribute("Piece", anim .. "_" .. tostring(descendant:GetAttribute("Side")) .. "_" .. tostring(descendant:GetAttribute("Index")))
			end
			descendant:SetAttribute("Anim", nil) -- une carcasse ne s'anime plus
			if descendant.Material == Enum.Material.Neon then
				descendant.Material = Enum.Material.SmoothPlastic
			end
			if not firstPart then
				firstPart = descendant
			end
		end
	end
	if not firstPart then
		copy:Destroy()
		return nil
	end
	copy.PrimaryPart = (copy:FindFirstChild("Head") :: BasePart?) or firstPart
	-- Pattes en l'air : retournement autour du centre de la boîte englobante, selon l'axe du corps
	-- (orientation du HumanoidRootPart, pas celle d'une part quelconque).
	local rootPart = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local boxCenter = copy:GetBoundingBox().Position
	local boxCFrame = if rootPart then CFrame.new(boxCenter) * rootPart.CFrame.Rotation else CFrame.new(boxCenter)
	local flip = boxCFrame * CFrame.Angles(0, 0, math.pi) * boxCFrame:Inverse()
	for _, descendant in ipairs(copy:GetDescendants()) do
		if descendant:IsA("BasePart") then
			descendant.CFrame = flip * descendant.CFrame
		end
	end
	return copy
end

return InsectVisualService
