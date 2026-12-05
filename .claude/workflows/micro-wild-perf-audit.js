export const meta = {
  name: 'micro-wild-perf-audit',
  description: 'Audit de performance par zone (10 zones disjointes) puis double vérification adversariale de chaque constat',
  phases: [
    { title: 'Audit', detail: 'un auditeur par zone : chemins chauds, coût fréquence x N x op' },
    { title: 'Vérification', detail: 'deux sceptiques par zone : contrat/comportement et coût réel' },
  ],
}

const ROOT = 'C:\\Users\\moham\\Documents\\RobloxProjects\\micro-wild-roblox'
const COMMON = `
Project: Roblox game "Micro Wild: Survival" (Luau, Rojo) at ${ROOT}. Rojo mapping: src/shared -> ReplicatedStorage.shared; src/server/<dir> -> ServerScriptService.<dir>; src/client/<dir> -> StarterPlayer.StarterPlayerScripts.<dir>; src/clientCharacter/charactercontrollers -> StarterCharacterScripts.characterControllers; src/clientCharacter/characterstate -> StarterCharacterScripts.characterState; src/starterFirst -> ReplicatedFirst. Everything (a 4000x4000-stud map, 30 insect species bodies, 5 giant animals, nests) is built procedurally from Parts at runtime, no assets. Populations: players, ~300 simulated wild insects (at most 90 with a 3D body), ~10 NPC mothers, 5 giant animals + goldfish fry. Target hardware includes mobile.
GOAL OF THIS RUN: performance optimization (server CPU, client FPS, network replication, memory, load time). Nobody can run Roblox Studio or a profiler here, so every claim must come from reading code: state frequency x entity count x per-operation cost.
GRAPH RULE (from AGENTS.md, mandatory): graphify-out/graph.json exists. Before your first grep/search/source read, run from the repo root: graphify query "<your question>" (use graphify path "<A>" "<B>" and graphify explain "<concept>" for relationships). Then read your assigned files completely (they are your audit target); for other files read only the lines the graph or a grep located.
The working tree contains the user's uncommitted work. READ-ONLY in this phase: do not edit, create, format, or git-touch any file.

Fix classes (be strict):
A = pure performance: identical gameplay results, identical visuals (or a difference no player could perceive), and NO cross-file contract change. Examples: hoisting/caching RaycastParams/OverlapParams; not re-assigning FilterDescendantsInstances every call; caching GetTagged/GetPlayers lists maintained by signals; skipping SetAttribute/property writes when the value did not change (or when it would round to the same displayed value - only after checking every reader); skipping work whose result nobody can observe (no player near, entity off-screen or beyond the existing animation distance); avoiding per-frame table/closure/string allocations; disconnecting leaked connections; clearing tables keyed by removed players/instances; replacing an O(N^2) scan by an existing spatial structure; reusing instances (pooling) with an identical look.
B = a change a player could see or feel (update rate visibly lower, fewer particles/parts/details, shadows off, different timing or balance).
C = a cross-file contract change (attribute/tag/remote names or meanings, joint types such as Weld.C0 -> Motor6D.Transform, removing Humanoids or parts that other code reads, StreamingEnabled, public module APIs/signatures, new modules).
`

const CHECKLIST = `
Checklist:
- Server per tick: work x entities that could be skipped or cached; O(N^2) or O(players x nodes) scans; CollectionService:GetTagged / GetChildren / GetDescendants / Players:GetPlayers inside hot loops (each call allocates a new array); RaycastParams.new / OverlapParams.new per call; FilterDescendantsInstances assigned per call (copies the array); string.format/concatenation, closures and tables created per tick; repeated FindFirstChild/WaitForChild in hot paths.
- Replication: SetAttribute or property writes (CFrame, Transparency, Color, Size, Text...) every tick even when unchanged or changing by tiny float amounts (each one replicates to every client and fires Changed/AttributeChanged handlers there); server-side TweenService on parts (replicates every step); moving many separate anchored parts server-side each tick instead of one root with welds; FireAllClients/FireClient frequency and payload size; parts created/destroyed at a high rate on the server (each creation replicates the whole instance).
- Instances/physics: needless CanCollide/CanTouch/CanQuery on decor or welded cosmetic parts (CanTouch lets moving characters generate touch work; CanQuery makes every raycast/overlap test them), unanchored parts that should be anchored, network ownership churn on server-driven NPC assemblies (no SetNetworkOwner(nil)), Humanoids on bodies, parts over the stated budgets.
- Client per frame: work while the related UI/menu is hidden or the entity is far/off-screen; property writes with unchanged values (each can trigger layout/render invalidation); Weld.C0 writes for imperceptible deltas; TweenService:Create per frame; Instance.new per frame; many raycasts per frame; ViewportFrames re-rendering every frame (rotating models) while not visible; ParticleEmitter/PointLight/Highlight/BillboardGui counts (Highlights are expensive, at most 31 render).
- Leaks: connections per player/character/entity never disconnected; tables keyed by Player/Instance never cleared on removal; task.spawn/while loops that outlive their entity; caches that only grow.
`

const AREAS = [
  { key: 'world', files: ['src/server/services/WorldGenerationService.luau', 'src/server/services/SeasonVisualService.luau', 'src/server/services/SeasonService.luau', 'src/server/services/ShowcaseService.luau', 'src/server/services/DigService.luau', 'src/shared/WorldLayout.luau', 'src/shared/SeasonConfig.luau', 'src/server/constant/GameConstants.luau'],
    focus: 'WorldGenerationService runs once at server start: estimate the total part count per biome and check per-part properties (Anchored, CanCollide/CanTouch/CanQuery on unreachable or cosmetic decor, CastShadow), Terrain vs Parts, and yielding. SeasonVisualService runs for the whole session over the 4000x4000 map (seasonal scatter, falling fruit, rain/water bombs, dew, puddles, leaves, snow, frozen pond): check spawn/destroy churn, per-tick loops, server tweens, attribute writes. DigService: terrain carving frequency and cost per player. SeasonService ticks.' },
  { key: 'insects', files: ['src/server/services/InsectVisualService.luau', 'src/shared/InsectBodyPlans.luau', 'src/client/controllers/InsectAnimationController.luau', 'src/server/domain/EvolutionDomain.luau'],
    focus: 'InsectVisualService builds up to ~90 parts per body for every player, NPC mother and up to 90 wild insects (thousands of parts): check per-part properties (CanTouch/CanQuery/CastShadow/Massless/Anchored), weld types, rebuild frequency (stage change, camouflage, mutations, molting "pale" paint loops), and anything recomputed per call that could be cached (body plans). InsectAnimationController animates every visible insect client-side each frame (procedural leg IK with ground raycasts, wings, antennae, abdomen): check that the distance/visibility throttling really skips the expensive parts, raycast count per insect per frame, RaycastParams/filter refreshes, allocations, Weld.C0 writes when nothing moves, cache rebuilds.' },
  { key: 'animals', files: ['src/server/services/AnimalService.luau', 'src/shared/AnimalModels.luau', 'src/client/controllers/AnimalAnimationController.luau', 'src/server/services/CarcassService.luau', 'src/shared/AnimalData.luau', 'src/shared/PlayableAnimals.luau'],
    focus: 'AnimalService: server AI on Heartbeat for 5 giants + fry (CFrame/PivotTo writes per frame, raycasts, player scans, attribute writes); AnimalModels: ~140 parts per giant (per-part properties); AnimalAnimationController: client per-frame animation and root smoothing (throttling, allocations, writes); CarcassService: decomposition stages (part churn, per-tick loops, tweens).' },
  { key: 'npc', files: ['src/server/services/WildInsectService.luau', 'src/server/services/NpcMotherService.luau', 'src/server/services/GrowthAndNestService.luau', 'src/server/services/NestBuildingService.luau', 'src/shared/NestPieces.luau'],
    focus: 'WildInsectService: 300 simulated insects, 90 bodies, per-step raycasts, spatial grid, body spawn/despawn churn (each body is a full InsectVisualService build of up to ~90 parts) and how bodies are moved (per-tick CFrame writes replicate). NpcMotherService: ~10 mothers with sleep/LOD - verify the LOD really skips raycasts/body moves. GrowthAndNestService: growth ticks, 3D nests, leash checks, AI nests. NestBuildingService: depositTick/secreteTick/healTick loops, node scatter, publishStock frequency.' },
  { key: 'combat', files: ['src/server/services/CombatService.luau', 'src/server/services/DamageService.luau', 'src/server/services/StatusEffectService.luau', 'src/client/controllers/CombatFxController.luau', 'src/client/controllers/AbilityController.luau', 'src/client/controllers/StatusEffectController.luau', 'src/client/controllers/MarkerController.luau', 'src/client/controllers/SfxController.luau', 'src/shared/AbilityCatalog.luau', 'src/shared/Remotes.luau', 'src/shared/AimUtil.luau'],
    focus: 'CombatService Heartbeat (what exactly runs per frame?), findTargets scans (over players + NPCs + wild insects + animals?), ability hitboxes/projectiles, grab hold updates; DamageService; StatusEffectService ticks (per-status timers, attribute writes); CombatFxController client VFX churn (Instance.new/Destroy per hit vs pooling), damage numbers (BillboardGuis), Highlights; AbilityController input and soft-target highlight per frame; MarkerController markers (BillboardGuis per entity, per-frame updates); SfxController sound creation.' },
  { key: 'client-fx', files: ['src/client/controllers/WorldFxController.luau', 'src/client/controllers/CameraController.luau', 'src/client/controllers/BuildModeController.luau', 'src/client/controllers/EvolutionChoiceController.luau', 'src/client/bootstrap/ClientBootstrap.client.luau', 'src/client/managers/UIManager.luau', 'src/client/state/ClientState.luau', 'src/starterFirst/LoadingScreen.client.luau'],
    focus: 'WorldFxController: day/night per frame (Lighting writes), rain/snow particles, falling fruit and water bombs animated locally, leash visuals, other per-frame work and scans over tagged parts; CameraController per frame; BuildModeController (ghost preview, raycasts, only active in build mode?); LoadingScreen loops; bootstrap order.' },
  { key: 'menus', files: ['src/client/views/SpawnMenuView.luau', 'src/client/views/CreatureViewport.luau', 'src/client/views/DeathScreenView.luau', 'src/client/views/ControlsHelpView.luau', 'src/client/views/AdminPanelView.luau'],
    focus: 'SpawnMenuView + CreatureViewport: ViewportFrames rendering procedural 3D insect models - how many viewports exist at once, do they keep rotating/rendering (RenderStepped) when the menu is closed or the card is scrolled out of view, are models rebuilt needlessly, are connections cleaned up. Death screen, help, admin panel: per-frame loops while hidden.' },
  { key: 'hud', files: ['src/client/views/SurvivalHudView.luau', 'src/client/views/AbilityHotbarView.luau', 'src/client/views/NotificationToastView.luau', 'src/client/views/GrabPromptView.luau', 'src/client/views/QuestTrackerView.luau', 'src/client/views/ProgressFxView.luau', 'src/client/views/UiTheme.luau'],
    focus: 'SurvivalHudView (attribute listeners, per-frame updates, tween creation per attribute change), AbilityHotbarView (tickCooldowns per frame even with no cooldown running?), toasts, grab prompt, quest tracker, progress FX, UiTheme.Tween helper (creates a new tween per call? cancels previous ones?). Property writes with unchanged values, text writes per frame.' },
  { key: 'character', files: ['src/clientCharacter/charactercontrollers/WallClimbController.client.luau', 'src/clientCharacter/charactercontrollers/FlightController.client.luau', 'src/clientCharacter/charactercontrollers/SwimController.client.luau', 'src/clientCharacter/charactercontrollers/WebSwingController.client.luau', 'src/clientCharacter/charactercontrollers/StepAssistController.client.luau', 'src/clientCharacter/charactercontrollers/JumpController.client.luau', 'src/clientCharacter/characterstate/CharacterState.luau', 'src/client/RbxCharacterSounds.client.luau', 'src/shared/JumpProfiles.luau', 'src/shared/SwimProfiles.luau', 'src/shared/Breathing.luau', 'src/server/services/MovementService.luau'],
    focus: 'Each local character runs several controllers with their own RenderStepped/Heartbeat (wall climb multi-ray probing, flight, swim, web swing, step assist, jump): check that inactive controllers early-out cheaply (not climbing/flying/swimming), raycasts per frame, RaycastParams reuse and filter refreshes, CharacterState polling, allocations; RbxCharacterSounds; server MovementService (per-frame speed smoothing for all players? attribute/property writes that replicate).' },
  { key: 'player-loop', files: ['src/server/services/SurvivalService.luau', 'src/server/services/FoodService.luau', 'src/server/services/ProgressionService.luau', 'src/server/services/QuestService.luau', 'src/server/services/PlayerLifecycleService.luau', 'src/server/services/SpawnMenuNetworkService.luau', 'src/server/services/AdminService.luau', 'src/server/data/PlayerDataRepository.luau', 'src/server/bootstrap/ServerBootstrap.server.luau', 'src/server/types/ServerTypes.luau', 'src/server/utils/MathUtils.luau', 'src/shared/FoodData.luau', 'src/shared/InsectData.luau', 'src/shared/EvolutionTraits.luau', 'src/shared/MasteryQuests.luau'],
    focus: 'SurvivalService ticks per player (shelter/warm-spot checks over tagged parts, temperature, oxygen, attribute writes), FoodService (nearest-node searches over many food nodes, carry, node respawn timers), ProgressionService (DataStore save frequency, leaderstats and XP attribute writes), QuestService, SpawnMenuNetworkService (nest list broadcasts frequency/payload), PlayerLifecycleService, PlayerDataRepository. Shared data modules are read-only lookups: only report if something is recomputed in a hot path.' },
]

const FINDINGS = {
  type: 'object',
  properties: {
    areaSummary: { type: 'string', description: 'Hot paths found in this area with their frequency and entity counts' },
    findings: { type: 'array', items: { type: 'object', properties: {
      id: { type: 'string', description: 'unique id like world-1' },
      file: { type: 'string' }, line: { type: 'number' },
      side: { type: 'string', enum: ['server', 'client', 'shared'] },
      category: { type: 'string', enum: ['cpu-per-frame', 'allocation', 'replication', 'instances', 'rendering', 'physics', 'leak', 'startup', 'algorithmic'] },
      title: { type: 'string' }, problem: { type: 'string' },
      costModel: { type: 'string', description: 'frequency x entity count x per-op cost, from the code' },
      impact: { type: 'string', enum: ['high', 'medium', 'low'] },
      fix: { type: 'string', description: 'smallest concrete code-level fix' },
      fixClass: { type: 'string', enum: ['A', 'B', 'C'] },
      risk: { type: 'string' },
    }, required: ['id', 'file', 'line', 'side', 'category', 'title', 'problem', 'costModel', 'impact', 'fix', 'fixClass', 'risk'] } },
  },
  required: ['areaSummary', 'findings'],
}

const VERDICTS = {
  type: 'object',
  properties: { verdicts: { type: 'array', items: { type: 'object', properties: {
    id: { type: 'string' },
    keep: { type: 'boolean' },
    fixClass: { type: 'string', enum: ['A', 'B', 'C'] },
    materiality: { type: 'string', enum: ['high', 'medium', 'low', 'none'] },
    reason: { type: 'string' },
    fixAdjustment: { type: 'string', description: 'what the fix must add or change to be safe and complete; empty if nothing' },
  }, required: ['id', 'keep', 'fixClass', 'materiality', 'reason', 'fixAdjustment'] } } },
  required: ['verdicts'],
}

const auditPrompt = a => `${COMMON}
ROLE: performance auditor for area "${a.key}".
YOUR FILES (read each one completely): ${a.files.join(', ')}.
AREA HINTS: ${a.focus}
Method: 1) Map the hot paths: every Heartbeat/RenderStepped/Stepped/BindToRenderStep callback, every while/task.wait loop, every handler that can fire many times per second, and who calls the functions they call (graphify query, then grep callers). For each hot path write down its frequency and the entity count it iterates. 2) Inside hot paths, apply the checklist. 3) Also check one-off costs that matter (large constructions: instance counts and their properties) and memory/connection leaks across the player/character/entity life cycle (spawn, stage change, death, respawn, leave).
${CHECKLIST}
Report at most 15 findings, ranked by real impact. Each needs a concrete cost model from the code (e.g. "Heartbeat 60 Hz x 90 bodies x (1 raycast + RaycastParams.new) = 5400 allocations/s"). Skip micro-optimizations with a small N x M, one-off startup code unless it is large (thousands of instances or seconds of work), and issues already mitigated (a prior pass added distance/LOD throttling in the animation controllers, NPC mother sleep beyond 250 studs at 1 Hz, a spatial grid in WildInsectService, cached tag lists in places) - but DO check that existing mitigations really work (throttle variables actually used, sleep really skipping the expensive part).
For each finding propose the smallest concrete fix (what to hoist/cache/skip, where) and classify it A/B/C honestly. Prefer A fixes; if the only good fix is B or C, still report it with that class. Use ids "${a.key}-1", "${a.key}-2", ...`

const verifyPrompt = (a, audit, lens) => `${COMMON}
${lens === 'contract'
  ? `ROLE: adversarial verifier, CONTRACT & BEHAVIOUR lens, area "${a.key}". For EACH finding below, try to prove that (a) the problem is not real in this code (misread, already handled, dead code, wrong line), or (b) the proposed fix is really class B (something a player could see or feel, or different gameplay results/timing) or class C (a cross-file contract change: grep the WHOLE src/ for every attribute, tag, remote, part name and function the fix touches, and read every reader and writer). When unsure, choose the stricter class. If the fix is right but incomplete (a missed reader, a missing invalidation or cleanup, an edge case such as death, respawn, stage change, a player leaving, an entity destroyed mid-loop), write exactly what to add in fixAdjustment. keep=false if the problem is not real.`
  : `ROLE: adversarial verifier, COST lens, area "${a.key}". For EACH finding below, check the cost model against the code: is the path really hot (trace the callers and the real frequency and throttling), is N realistic for this game's populations, and would the proposed fix really be cheaper in the Roblox engine? Remember: Vector3 is a native value type in Luau and does not heap-allocate, CFrame does; writing a property with an identical value is cheap for most properties, but SetAttribute with a new float value always replicates and fires AttributeChanged on every client. Set materiality=none and keep=false for negligible items. Also flag fixes that could introduce bugs (stale caches, missed invalidation, ordering) in fixAdjustment.`}
Area files: ${a.files.join(', ')}.
Findings to verify (JSON):
${JSON.stringify(audit.findings, null, 1)}
Return one verdict per finding id.`

const results = await pipeline(
  AREAS,
  a => agent(auditPrompt(a), { label: 'audit:' + a.key, phase: 'Audit', schema: FINDINGS }),
  (audit, a) => {
    if (!audit || !audit.findings || !audit.findings.length) return { area: a.key, audit, verdicts: [] }
    log(`${a.key}: ${audit.findings.length} constats -> vérification`)
    return parallel([
      () => agent(verifyPrompt(a, audit, 'contract'), { label: 'verify-contract:' + a.key, phase: 'Vérification', schema: VERDICTS }),
      () => agent(verifyPrompt(a, audit, 'cost'), { label: 'verify-cost:' + a.key, phase: 'Vérification', schema: VERDICTS }),
    ]).then(vs => ({ area: a.key, audit, verdicts: vs }))
  },
)

const rank = { A: 0, B: 1, C: 2 }
const byId = v => Object.fromEntries(((v && v.verdicts) || []).map(x => [x.id, x]))
const out = results.filter(Boolean).map(r => {
  const C = byId(r.verdicts && r.verdicts[0])
  const M = byId(r.verdicts && r.verdicts[1])
  const findings = ((r.audit && r.audit.findings) || []).map(f => {
    const c = C[f.id], m = M[f.id]
    const cls = [f.fixClass, c && c.fixClass, m && m.fixClass].filter(Boolean).sort((x, y) => rank[y] - rank[x])[0]
    return {
      id: f.id, file: f.file, line: f.line, side: f.side, category: f.category, title: f.title,
      problem: f.problem, costModel: f.costModel, impact: f.impact, fix: f.fix, risk: f.risk,
      fixClass: cls,
      keep: !!(c && c.keep && m && m.keep),
      verifiedBy: [c ? 'contract' : null, m ? 'cost' : null].filter(Boolean),
      materiality: m ? m.materiality : '?',
      contractReason: c ? c.reason : '(no verdict)',
      costReason: m ? m.reason : '(no verdict)',
      adjust: [c && c.fixAdjustment, m && m.fixAdjustment].filter(Boolean).join(' | '),
    }
  })
  return { area: r.area, summary: r.audit ? r.audit.areaSummary : '(audit failed)', findings }
})
const all = out.flatMap(o => o.findings)
log(`Total ${all.length} constats, ${all.filter(f => f.keep).length} confirmés, dont ${all.filter(f => f.keep && f.fixClass === 'A').length} de classe A`)
return out
