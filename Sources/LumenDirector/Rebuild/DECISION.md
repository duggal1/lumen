# Director rebuild-or-delete — DECISION (Track 9 blueprint slice, Agent A09)

> **Status:** blueprint + interface skeleton only. Nothing in existing
> Director code is rebuilt by this slice; integration is the
> orchestrator's sequenced step (plan.md §14 Phase 6). A02 (camera) and
> A03 (planner) are concurrently editing Director-adjacent files on
> their own branches — this slice deliberately adds **new files only**
> (`Sources/LumenDirector/Rebuild/`, one new test file) so it cannot
> collide with them.
>
> **Licence (supervisor decision):** clean-room reimplementation for all
> Recordly-derived Director concepts (plan.md §2.4 posture A). The
> Rebuild interfaces name behaviours and contracts only; no Recordly
> source text, constants tables, or assets are copied in this slice.
>
> **Gates approved (supervisor decision):** precision/recall (§5.3),
> <100 MB (§12.1), 1.0× realtime 4K60 export (§12.5), 0.0 px stationary
> (§5.2). Per-interface compliance is noted in §4 below.
>
> **Audit basis:** working tree of branch `agent/a00/unbreak-build`
> (HEAD `f6e0c35` plus other agents' uncommitted changes, notably
> `LumenDirector/Cursor.swift` modified by A02 at audit time). All
> counts below are grep/python over that tree; line numbers are that
> tree's. Re-verify at integration time.

---

## 1. Evidence summary

- **27 Swift files, 5,584 LOC** in `Sources/LumenDirector/` (incl.
  `Activity/` ×3, `Crop/` ×3).
- **Zero protocols** declared in the module. Every stage is an
  internal `enum` namespace of static functions (`CameraSolver`
  Camera.swift:6, `CursorPipeline` Cursor.swift:5, `ZoomPlanner`
  Planner.swift:52, `LayoutSolver` Layout.swift:105, …) reached only
  through the god-composition `Director.deriveCancellable`
  (Director.swift:204–488) or directly by `@testable` tests.
- Module imports are clean at the edge (only `LumenCore` ×25 files,
  `LumenProject` ×21; Package.swift:22) — the tangle is **inside**:
  `Director.deriveCancellable` alone calls Activity, Crop, SpeedRamps,
  ZoomPlanner, CursorPipeline, CameraSolver, WebcamPlacement,
  LayoutSolver, MaskTracks, CaptionPlanner, ShortcutDetector,
  WebcamFraming and then hand-rolls SFX cues + duck envelope inline
  (Director.swift:343–435) and env-gated stderr debug prints
  (Director.swift:448–487).
- `Timeline.evaluate(at:)` (Director.swift:617–728) is the one contract
  that demonstrably works as a boundary: 145 grep hits for
  `.evaluate(at:` across Sources+Tests; production consumers
  Renderer.swift:741, Renderer.swift:1025, ZoomTransform.swift:52.
  **Preserved verbatim by this blueprint** (§7.2).
- 183 test files; 100 import LumenDirector (55 `@testable`). The test
  suite is the de-facto spec for Camera/Planner/Cursor behaviour and
  must be captured as characterisation tests before any deletion (§7.2).

### Package.swift membership — verified, no patch needed

`lib("LumenDirector", ["LumenCore", "LumenProject"])` (Package.swift:22)
uses `.target(name:dependencies:)` with **no `path:` and no explicit
source list**, so SPM's default convention (`Sources/LumenDirector/**`,
recursive) already includes the existing `Activity/` and `Crop/`
subdirectories — and will include `Rebuild/*.swift` automatically.
**No Package.swift patch is requested for this slice.** (A future
split of Rebuild into its own target would be an orchestrator
`Package.swift` edit per plan.md §0.6; patch sketch in §6.)

---

## 2. Dependency tangles found (file:line)

### 2.1 Capture → Director back-import (plan.md §7.1 finding, confirmed)

| Site | Evidence |
|---|---|
| `Sources/LumenCapture/Capture.swift:10` | `import LumenDirector` |
| `Sources/LumenCapture/Session.swift:9` | `import LumenDirector` |
| Package edge | Package.swift:24 `lib("LumenCapture", […, "LumenDirector"])` |

What Capture actually needs from Director is exactly three things:

1. **Live browser-chrome crop at capture stop** —
   `ChromeDetector.Settings/contentRect/edgeGrid`
   (Capture.swift:32, :34, :808), defined in
   `Sources/LumenDirector/Crop/ChromeDetector.swift:17`.
2. **`CropPlanner.contentRect(fromEdges:…)`** (Capture.swift:36),
   which is a `public extension SmartCropPlanner` appended inside
   CropPlanner.swift:389–433 — a vision-fallback helper living in the
   offline planner file.
3. **Stop-time zoom seed** — `Director.planRecordingZoom(...)` +
   `Director.directorMarkers(...)` (Session.swift:672–674; also
   Control/Engine.swift:876).

Resolution (target graph §5): (1)+(2) move out of LumenDirector into
the capture/crop side; (3) becomes a call through the
`ZoomPlanProvider` interface + a marker-conversion value function, so
Capture depends on the *interface* (in LumenCore or a slim
LumenDirector-interface target), never on the planner implementation.

### 2.2 Analysis → Speech tangle (plan.md §7.1 finding, confirmed)

| Site | Evidence |
|---|---|
| `Sources/LumenAnalysis/Speech.swift:3` | `import LumenSpeech` (only non-Core/Project import in LumenAnalysis: 1 of 12 files) |
| Package edge | Package.swift:23 `lib("LumenAnalysis", […, "LumenSpeech"])`;

resulting chain: `LumenAnalysis → LumenSpeech → LumenAudio →
LumenDirector → LumenProject → LumenCore`
(Package.swift:23,32,26,22,21). No cycle, but the layering is inverted:
an *analysis* module depends on a *speech engine* module which depends
on the *mixer* which depends on the *director*.

`Speech.swift` (18 lines) is a textbook §7.3 forwarding layer:
`TranscriptionEngine` protocol (Speech.swift:5) with **one**
implementation `MoonshineSpeechEngine` (Speech.swift:9), **one**
call site (`LumenAnalysis/Service.swift:273`), forwarding 1:1 to
`FileTranscriber.run` — which every other caller (CLI:359,
Control/Engine.swift:908, UI/EditorModel.swift:789) already calls
directly. **Verdict: delete the protocol+adapter, call
`FileTranscriber` directly or move the protocol into LumenSpeech.**
Orchestrator-owned (outside Track 9 file ownership); listed here
because §7.1 names it.

### 2.3 Director ↔ LiveCamera / FrameState

- `LiveCamera` (LiveCamera.swift:13) returns `FrameState`
  (defined Director.swift:561) and constructs `CursorSample`/
  `ClickRing` (Director.swift:555–560); it also reads
  `TypingFocus.Field` (LiveCamera.swift:32, from TypingFocus.swift:44).
  One production caller: `LumenUI/LivePreview.swift:15,22`.
- So the *live* path and the *offline* path share the evaluation
  output type but nothing else — two camera implementations
  (`CameraSolver` baked vs `LiveCamera` causal) with no common
  interface. The Rebuild `CameraTrackProvider` is the seam that lets
  the causal variant become a second implementation later; this slice
  does not merge them (A02 territory).

### 2.4 Director-internal coupling (the core problem)

Measured by type-reference scan over the 27 files:

- `Director.swift` references 22 other Director types — it is a
  god-composition, not a stage.
- `Planner.swift` depends on `CropSpace`, `DirectorMarker`,
  `TypingFocus`, `ViewportCropTrack`, `VisualShot` — i.e. the planner
  reaches into crop geometry and activity types instead of receiving
  a finished crop track as input (it does receive one, Planner.swift:228,
  and *also* recomputes `baseView` via CropSpace at :237 — acceptable,
  but the `VisualShot` parameter is dead, §3).
- `Camera.swift` depends on `CropSpace`, `IntentKind`,
  `SafeZoneTarget`, `ZoomPlanner` internals — the solver reads planner
  intent kinds directly, hence `kinds`/`protectedVisual` plumbing
  (Camera.swift:45–46, :377, :428).
- `Crop/CropPlanner.swift` contains a stray
  `public extension SmartCropPlanner` (:389) — **two modules' code in
  one file**, plus it references `ChromeDetector` (:427) for its vision
  fallback.

---

## 3. Per-file verdicts (every current Director file)

`KEEP` = stays, algorithm untouched · `MOVE` = relocates (module/file)
· `REWRITE` = reimplemented behind a Rebuild interface ·
`DELETE` = removed outright. LOC = lines at audit time.

| File | LOC | Verdict | Evidence (callers / coupling) |
|---|---:|---|---|
| `Accuracy.swift` | 67 | **KEEP** | `AccuracyReport.measure` prod callers: LumenCLI.swift:158, Control/Engine.swift:604. Pure measurement over `Timeline.evaluate`; not a pipeline stage. Stays as the Director measurement slice. |
| `Activity/ActivityGrid.swift` | 20 | **KEEP** | `ActivityGrid` is evidence data (`DirectorInput.activityGrids`, used CLI:81, Export/ProjectSession). Value type; target home is `DirectorEvidence`. |
| `Activity/ActivityShotBuilder.swift` | 314 | **REWRITE (split)** | Prod: Director.swift:218 (build) but only `.mergedBusy` is consumed (Director.swift:246, feeds SpeedRamps). `.shots` has **zero prod consumers** (CLI debug print LumenCLI.swift:84 only). → Keep the busy-interval half as the ramp stage's activity provider; the shots half is DELETE-or-REWIRE per §3.1 decision D1. |
| `Activity/ActivityTypes.swift` | 214 | **REWRITE (split)** | `ActivityInputs`/`CellBox`/`ActivityResult.busy` are live (Director, Builder, SpeedRamps). `VisualShot`/`Waypoint` exist only to feed the dead visual path (§3.1). Split with ActivityShotBuilder. |
| `Camera.swift` | 979 | **REWRITE** | Behind `CameraTrackProvider` (adapter: `LegacyCameraSolver`). 3 forwarding overloads (:26,:33,:42) collapse to one entry. `protectedVisual` plumbing (:377,:428) is prod-dead with the visual path — deleted or rewired with D1. `centredPlay` (:10) is test-locked, keep. Maths culture preserved per §6. |
| `Captions.swift` | 147 | **MOVE** | Single prod caller Director.swift:339. Caption chunking is a post-derive sibling stage, not Planner/Camera/Cursor/Layout. Target: captions stage beside the pipeline core (orchestrator places it; not in `DerivedCore`). |
| `Crop/ChromeDetector.swift` | 121 | **MOVE out of LumenDirector** | Prod callers are in **LumenCapture** (Capture.swift:32,34,808) — this file is the Capture→Director back-import (§2.1). Pure pixels→rect, depends only on LumenCore. Target: LumenCapture (with the CropPlanner.swift:389 extension). |
| `Crop/CropPlanner.swift` | 434 | **MOVE + REWRITE** | Viewport-crop stage: feeds planner (`crop:` param) and camera (`DenseCropTrack`). Producer callers: Director.swift:178,225; planRecordingZoom path. Becomes a crop *provider* stage feeding `ZoomPlanInput.crop`/`CameraSolveInput.viewportCrop`. The stray `extension SmartCropPlanner` (:389) moves to the SmartCrop file. Name collides conceptually with `SmartCropPlanner` — rename during move. |
| `Crop/CropSpace.swift` | 72 | **MOVE to LumenCore** | Pure geometry shared by Director (Camera:310,334,341,513,782; Director:655; Layout:40,64,124; Placement:51; Planner:237) **and LumenRender** (Renderer.swift:76,79,106,133,1096,1268; ZoomTransform.swift:61). Both already depend on LumenCore. Orchestrator Package/import patch. |
| `Cursor.swift` | 225 | **REWRITE** | Behind `CursorTrackProvider` (adapter: `LegacyCursorPipeline`). Single prod caller Director.swift:292. PCHIP/glides/pins/zero-float freeze (:100–105,:171,:199–211) are the §5.2 reference behaviour — kept, ported behind the interface. **A02 is editing this file now** (49-line uncommitted diff at audit): integrate after A02 lands; adapter signature risk noted in §6. |
| `Director.swift` | 730 | **DELETE as god-file; contents redistributed** | (a) `DirectorInput`→`DirectorEvidence` (Rebuild). (b) `DeriveCache` (:54–116): 4 stage caches + `CropKey` caching an **always-empty `CropTrack`** (:297–308) — dead cache, delete that key now; keep other keys only with perf evidence (§12.5 slots). (c) `directorMarkers` (:143) + `planRecordingZoom` (:171): **KEEP** as functions, move behind `ZoomPlanProvider` + evidence conversion (Capture-stop API). (d) `deriveCancellable` (:204–488): **DELETE**, replaced by `DirectorRebuildPipeline` + sibling stages (ramps/crop/cues/duck/face/masks/captions/shortcuts). (e) inline SFX/duck (:343–435): MOVE to audio stage. (f) env debug prints (:448–487): **DELETE**. (g) `FrameState`/`CursorSample`/`ClickRing` (:555–590) + `Timeline.evaluate` (:617–728): **KEEP contract, MOVE** with `Emphasis` evaluation toward LumenProject/Derived (see Emphasis row) — Renderer/ZoomTransform/LiveCamera consumers are orchestrator-sequenced. |
| `Emphasis.swift` | 149 | **MOVE** | `Emphasis.evaluate` callers: Director.swift:639,705 only (+tests). Types (`MaskFrame`…`EmphasisFrame` :5–46) are consumed by Renderer/TextOverlay. Moves with `FrameState`/`evaluate` (same patch). |
| `Layout.swift` | 191 | **REWRITE** | Behind `LayoutTrackProvider` (adapter: `LegacyLayoutSolver`). `LayoutResolver` (:5) pure target maths + `LayoutSolver` (:105) spring both keep. `LayoutSolveInput.timeline` is the transitional god-input — narrowing is migration step 4 (§5). |
| `LiveCamera.swift` | 216 | **KEEP (separate)** | Causal live camera; 1 prod caller (LivePreview.swift:15,22), 4 test files. Not part of offline derive (its own docstring :7). Becomes a future second `CameraTrackProvider` implementation; do not merge now (A02). |
| `MaskTracks.swift` | 166 | **MOVE** | Callers: Director.swift:335,337 only (+MaskOCRTests). Privacy-mask building is a post-derive sibling stage. Not in `DerivedCore`. |
| `Placement.swift` | 136 | **MOVE into Layout module; REWRITE seam** | Single caller Director.swift:325, between Camera and Layout. Target: placement sub-stage *inside* the layout provider, consuming camera+cursor; `LayoutSolveInput.placement` is the transitional hand-off. |
| `Planner.swift` | 576 | **REWRITE** | Behind `ZoomPlanProvider`. `SpeedRamps` (:5) splits out as its own stage (feeds from activity busy spans). **Delete dead parameters**: `typing`, `activity`, `activityShots` (:225–227) are never read in the body (grep: zero reads); Director passes `[]` (Director.swift:268); `TypingFocus.intents(... traces: [])` hardcodes empty at :312. `planSegments` (:217) is a 1-caller forwarding overload (Director.swift:181) — inline/delete. `.visual` intent branch (:363,:430,:452,:498,:533) is prod-dead with D1. |
| `SafeZoneTarget.swift` | 13 | **KEEP** | Pure policy, 1 prod caller (Camera.swift:540) + dedicated tests. §7.3 exception with justification: it is a *tested policy extraction* (dead-zone containment), not a forwarding layer. Inlining it into Camera is equally acceptable — orchestrator's choice at integration, not worth a fight either way. |
| `ShortcutPlanner.swift` | 49 | **DELETE outright** | **Zero callers anywhere** (grep: definition only, total=1). Superseded by `ShortcutDetector` (LumenProject/ShortcutOverlay.swift:47), which Director actually uses (Director.swift:439). |
| `SmartCropPlanner.swift` | 50 | **REWRITE (merge into Crop)** | `aspectFit` prod callers: LiveCamera.swift:46,89; CropPlanner.swift:429. `fitInside` (:32): **test-only** (BrutalSmartCropTests, TypingFocusBrowserCropTests, Agent1BrutalZoomTests). `revealRect` (:44): LiveCamera only (:90). Merge into the Crop module as geometry helpers; delete `fitInside` with its tests only if the crop rewrite re-proves those fixtures. Distinct from `CropSpace.fit` per its own docstring (:11–13) — do not blindly dedupe. |
| `SyncHarness.swift` | 130 | **DELETE from Sources (MOVE to Tests)** | Zero prod callers; 3 test files (Agent3Tests, BackendFixTests, CoreReleaseContractTests). It is a test harness shipped in a prod module. Move the file to `Tests/LumenTests/` support when the module is restructured. |
| `TranscriptOps.swift` | 95 | **MOVE to LumenProject** | Zero prod callers (tests only: Agent2Tests, CoreReleaseContractTests, Part23Tests). `pauseCuts` (:33) is a pure forwarding wrapper over `TranscriptEdits.pauseCuts` (LumenProject/TranscriptEdits.swift:11) — delete the wrapper during the move. |
| `TypingFocus.swift` | 237 | **KEEP as Planner sub-stage** | Single prod caller Planner.swift:312. Field/caret logic is live and test-locked. The `traces:` parameter is always `[]` in prod (:312) — wire real traces or delete the parameter (A03 decision D2). |
| `VisualAutofocus.swift` | 105 | **DELETE (prod) unless D1 rewires** | **Zero prod callers** (9 test call sites). Sole producer of `.visual` intents in the shots-based path; Planner policy comment (:348–352) states visual changes “cannot … launch a camera shot”. If A03 rewires visual zoom, it returns as an explicit sub-provider chosen by that policy decision + §5.3 corpus gates — not by inertia. |
| `VisualZoom.swift` | 65 | **DELETE (prod) unless D1 rewires** | Only prod caller is VisualAutofocus.swift:64 (itself prod-dead) + 2 test calls. Legacy point-stream variant of the same dead path. |
| `WebcamFraming.swift` | 48 | **MOVE into Layout module** | Single prod caller Director.swift:444. Face-grid smoothing belongs with placement/layout. Algorithm kept. |
| `ZeroPhase.swift` | 35 | **SPLIT: keep one func, DELETE the other** | `zeroPhaseSmooth` (:7): keep — real caller Planner.swift:199–200 (`smoothFollow`); move beside `springStep` in LumenCore or inline into Planner. `scaledSpring` (:26): **DELETE — zero callers** (grep total=1); its docstring claim “live zoom/pan still does [use it]” (ZeroPhase.swift:24–25) is false: LiveCamera uses `Spring3` (LumenCore/Core.swift:36). |

Counts: KEEP 5 · MOVE 7 · REWRITE 8 · DELETE-as-god-file/rows 4 ·
SPLIT rows counted under REWRITE. (Files with split verdicts appear
once; see notes.)

### 3.1 The two decisions the orchestrator must record (not this slice)

- **D1 — visual-autofocus path.** Evidence: the whole chain
  ActivityShotBuilder.shots → VisualAutofocus → `.visual` intents →
  Planner `.visual` branch → Camera `protectedVisual` currently has
  **no prod effect**: `ZoomPlanner.plan` never reads `activityShots`
  (Planner.swift:227), Director never passes it (Director.swift:268
  passes neither shots nor activity), and Planner.swift:348–352
  documents the policy that visual changes must not launch shots.
  Two tests (`DirectorSubjectLifetimeTests.swift:49,134` expecting
  `.kinds[…] == .visual`) therefore assert behaviour the current body
  cannot produce via that parameter — they are either failing at HEAD
  or passing for an unrelated reason; **re-run before touching**.
  Options: (i) DELETE the chain (tests rewritten to the documented
  policy, with the rewrite itself reviewed — never silently weakened,
  §0.3); or (ii) A03 rewires it deliberately behind
  `ZoomPlanProvider`, gated by the §5.3 corpus precision/recall floors.
  Default recommendation: (i) until (ii) has corpus evidence.
- **D2 — typing traces.** `DirectorInput.typing` is populated, hashed
  (Director.swift:513), then discarded (`traces: []`,
  Planner.swift:312; `typing: []`, Director.swift:268). Either wire
  `TypingTrace`s into `TypingFocus` or delete the plumbing. A03 owns
  this with the §5.3 corpus.

---

## 4. Over-engineering kill-list applied (plan.md §7.3, grep evidence)

| # | Smell | Evidence | Disposition |
|---|---|---|---|
| K1 | Dead code, zero callers | `ShortcutPlanner` — grep total 1 (definition ShortcutPlanner.swift:7); superseded by ShortcutDetector (ShortcutOverlay.swift:47) | DELETE (§3) |
| K2 | Dead code, zero callers | `scaledSpring` ZeroPhase.swift:26 — grep total 1; docstring claim false (`Spring3` Core.swift:36 is what LiveCamera uses) | DELETE (§3) |
| K3 | Single-implementation protocol forwarding | `TranscriptionEngine`+`MoonshineSpeechEngine` (Analysis/Speech.swift:5,9): 1 impl, 1 call site (Service.swift:273), forwards to `FileTranscriber.run` which all other callers use directly | DELETE layer (§2.2) |
| K4 | Forwarding wrapper function | `TranscriptOps.pauseCuts` (TranscriptOps.swift:33) → `TranscriptEdits.pauseCuts` (LumenProject/TranscriptEdits.swift:11) | DELETE wrapper in MOVE |
| K5 | Forwarding overloads | `CameraSolver.solve` ×3 (Camera.swift:26,33,42) — 2 pure forwards; `ZoomPlanner.planSegments` (Planner.swift:217) → `plan` (:225), 1 prod caller | Collapse to one entry each |
| K6 | Speculative/dead parameters | `ZoomPlanner.plan(typing:activity:activityShots:)` (Planner.swift:225–227): zero reads in body; `activityShots` only ever passed by tests | DELETE params (with D1/D2) |
| K7 | Dead cache | `DeriveCache.CropKey` caches `CropTrack()` unconditionally (Director.swift:297–308) — the “offline browser-chrome planner was removed” comment :304 admits it | DELETE key now; other keys need §12.5 perf evidence to survive |
| K8 | Layer that only forwards (whole visual chain in prod) | VisualAutofocus 0 prod callers; VisualZoom sole prod caller = VisualAutofocus:64; `.visual` kinds/protectedVisual plumbing in Planner+Camera unreachable in prod | DELETE or rewire-with-evidence (D1) |
| K9 | Test harness in prod module | SyncHarness: 0 prod callers, 3 test files | MOVE to Tests |
| K10 | Env-gated debug I/O in hot path | Director.swift:448–487 `LUMEN_ZOOM_DEBUG` stderr block inside derive | DELETE (use tests/logging) |
| K11 | God-function composition | `deriveCancellable` 285 lines mixing 12 concerns (Director.swift:204–488) | DELETE; replaced by pipeline + sibling stages |
| K12 | Stray cross-module code in wrong file | `extension SmartCropPlanner` inside CropPlanner.swift:389 | MOVE to SmartCrop file |

**Justified survivors (kill-list exceptions, stated so they aren't
re-litigated):** `SafeZoneTarget` (tested pure policy, §3);
`centredPlay` (Camera.swift:10, test-locked behaviour);
the four Rebuild protocols — justified by (a) §7.1's explicit-interface
requirement, (b) the legacy adapters as impl #1 and contract-test stubs
as impl #2, (c) two real drivers per seam over time (offline derive,
Capture-stop `planRecordingZoom`, causal `LiveCamera`). If a protocol
ends migration with one impl and one caller, §7.3 says delete it then —
the adapters are explicitly temporary (§6, migration step 6).

### Gate compliance per interface (supervisor-approved gates)

| Interface | Precision/recall (§5.3) | <100 MB (§12.1) | 1.0× realtime 4K60 (§12.5) | 0.0 px stationary (§5.2) |
|---|---|---|---|---|
| `ZoomPlanProvider` | Output carries per-segment `kinds` + follow paths so precision/recall/lead-in can be scored offline; the interface fixes *evidence in*, not floors | No assets/deps | Pure value→value; cancellation checked between stages by pipeline | N/A (judgments, not motion) |
| `CursorTrackProvider` | — | No assets/deps | Baked once per derive (today 1440 Hz); streaming is Track 11's seam, interface does not forbid chunking `events` | Contract: stationary ⇒ bit-constant track (Cursor.swift:199–224 behaviour); `SettlePolicy` states the law |
| `CameraTrackProvider` | `kinds`/`protectedVisualIDs` preserved for measurement | No assets/deps | Analytic solve, `cancelled` callback retained (Director.swift:318–324 pattern) | Solver snap-to-rest is stage-internal; contract forbids ambient/idle terms (§5.2) — any periodic term found in rewrite is a deletion, per §5.2 |
| `LayoutTrackProvider` | — | No assets/deps | 120 Hz spring bake, unchanged | Same settle law via `springStep` + snap policy |
| `DirectorRebuildPipeline` | Composition exposes `DerivedCore.zooms` (post-suppression) for override-rate dogfood metric (§5.3) | No new code paths shipped beyond adapters+policies (~350 LOC) | No I/O, no env reads, no allocation beyond stage outputs; `DeriveCache` deliberately outside until profiled | Enforces §5.4 supremacy once, centrally |

---

## 5. Target module graph

```
LumenCore ──────────────┐  (springStep, Spring3, PCHIP, PxRect,
                          │   CropSpace MOVE here, zeroPhaseSmooth MOVE here?)
LumenProject ───────────┤  (Timeline/TimeMap/SourceInfo, DerivedTracks,
                          │   FrameState+evaluate MOVE here with Emphasis)
                          ▼
        ┌───────────────────────────────────────────────┐
        │            LumenDirector (rebuilt)            │
        │                                               │
        │  Rebuild/                                     │
        │    DirectorInterfaces  (evidence, inputs,     │
        │      PlannedZooms, 4 protocols)               │
        │    RebuildPolicies     (§5.2 settle, §5.4     │
        │      user-override merge)                     │
        │    DirectorPipeline    (Planner→Cursor→       │
        │      Camera→Layout composition, DerivedCore)  │
        │    LegacyAdapters      (TEMPORARY migration   │
        │      seam, deleted step 6)                    │
        │                                               │
        │  Planner/  ZoomPlanner (rewritten, dead      │
        │            params deleted) + TypingFocus      │
        │  Camera/   CameraSolver (rewritten, 1 entry)  │
        │  Cursor/   CursorPipeline (rewritten; A02)    │
        │  Layout/   LayoutSolver+Resolver, Placement,  │
        │            WebcamFraming                      │
        │  Crop/     CropPlanner (viewport provider),   │
        │            SmartCrop geometry                 │
        │  Stages/   sibling post-stages: SpeedRamps,   │
        │            Activity busy, Captions, Masks,    │
        │            SFX cues/duck, ShortcutPills       │
        │  Live/     LiveCamera (causal, separate)      │
        │  Measure/  Accuracy (kept)                    │
        └───────────────────────────────────────────────┘
              ▲                          ▲
   LumenCapture (STOP: ChromeDetector   LumenRender
     MOVES here; stop-time seed via      (CropSpace reads now
     ZoomPlanProvider, no back-import)    from LumenCore)
```

Data flow (offline derive), matching today's Director.swift order
where it matters:

```
DirectorEvidence ─┬─► CropPlanner ─► ViewportCropTrack ─┐
                  ├─► Activity busy ─► SpeedRamps ─► TimeMap (ramps)
                  ├─► ZoomPlanner ─► PlannedZooms ─► merge(manual, suppressed)   [§5.4]
                  ├─► CursorPipeline ─► CursorTrack + clicks
                  ├─► CameraSolver(zooms, cursor, follow, kinds) ─► CameraTrack
                  ├─► WebcamPlacement(camera, cursor) ─► PlacementTrack
                  └─► LayoutSolver(placement) ─► LayoutTrack
        sibling stages: MaskTracks, CaptionPlanner, WebcamFraming,
        SFX cues/duck, ShortcutDetector ─► DerivedTracks assembly
        Timeline.evaluate(at:)  ←  UNCHANGED contract (Renderer/Export)
```

Clean-room note: where Recordly behaviours are ported (§3.1–3.5 of
plan.md — analytic spring, blur, follow, click-cluster floor), they
land *inside* the Camera/Planner stages above as reimplementations
with equivalence tests (A02/A03 slices), never as new modules copied
from Recordly architecture (§4 bans).

---

## 6. Migration order (orchestrator sequenced; each step ends at a gate)

0. **Characterisation first (§7.2).** Run the existing
   Camera/Planner/Cursor suites at HEAD in a granted slot; record
   which are red (esp. `DirectorSubjectLifetimeTests:49,134` per D1).
   Capture golden `Timeline.evaluate` traces for 2–3 fixtures
   (empty, click-zoom, typing+viewport) as regression oracles.
   *Gate: baseline report written; no test weakened.*
1. **Land this slice's interfaces + contract tests** (this PR).
   *Gate: `swift build -j 4` + `swift test --filter
   DirectorRebuildContract -j 4` green in one slot.*
2. **Adopt adapters in `Director.derive`** — replace the stage calls
   at Director.swift:218–339 with `DirectorRebuildPipeline` +
   sibling-stage composition, keeping `Timeline.evaluate` and
   `DerivedTracks` assembly byte-identical. Delete the
   `LUMEN_ZOOM_DEBUG` block and the dead `CropKey` cache in the same
   step. *Gate: golden traces identical; full suite green.*
3. **Resolve D1/D2** (A03/orchestrator): delete or rewire the visual
   chain and typing-traces plumbing; delete dead params
   (`typing/activity/activityShots`, `planSegments`, 2 of 3 Camera
   overloads) and the rows marked DELETE in §3
   (ShortcutPlanner, scaledSpring, SyncHarness→Tests). Tests rewritten
   only where the *documented policy* changed, with review.
   *Gate: accuracy corpus (§5.3) report if rewired; grep shows zero
   remaining dead-param reads.*
4. **Move files**: ChromeDetector (+CropPlanner:389 extension) →
   LumenCapture; CropSpace → LumenCore; FrameState/evaluate/Emphasis
   → LumenProject; Captions/MaskTracks/WebcamFraming/Placement →
   Director sibling stages. Each move is its own commit/PR-sized;
   Package.swift touched only by orchestrator (§0.6).
   *Gate: Capture no longer imports LumenDirector for chrome;
   Renderer builds unchanged.*
5. **Rewrite stages behind interfaces** (A02 camera/cursor, A03
   planner): each stage swaps adapter→native implementation one at a
   time, equivalence + zero-float suites green per stage.
   *Gate: per-stage slot runs; §5.2 tests named in plan pass.*
6. **Delete the seam**: remove `LegacyAdapters.swift` when the last
   stage is native; re-audit protocols against §7.3 (any protocol
   left with 1 impl/1 caller is inlined). Narrow
   `LayoutSolveInput.timeline` to the fields Layout reads.
   *Gate: Track 15 re-audit (§1.4) input.*

**Package.swift patch requests (orchestrator-only, for steps 4–5 —
none needed for this slice):**

```swift
// Step 4a: CropSpace → LumenCore: no Package change (same module dep).
// Step 4b: ChromeDetector → LumenCapture: no Package change IF it lands
//   in Sources/LumenCapture/. If instead a new LumenCrop target is
//   wanted: lib("LumenCrop", ["LumenCore", "LumenProject"]) + add to
//   LumenCapture/LumenDirector deps — orchestrator decides.
// Step 4c: FrameState/evaluate → LumenProject: no Package change
//   (Director already depends on Project; Render too).
// Step 6 (optional): split Rebuild interfaces into their own target
//   lib("LumenDirectorInterfaces", ["LumenCore","LumenProject"]) and
//   move Rebuild/DirectorInterfaces.swift + RebuildPolicies.swift
//   there, so Capture can depend on interfaces without the impl.
```

## 7. What gets deleted outright (summary)

`ShortcutPlanner.swift` · `scaledSpring` · dead `CropKey` cache ·
`LUMEN_ZOOM_DEBUG` block · `TranscriptionEngine` forwarding layer
(Analysis/Speech.swift, orchestrator) · `TranscriptOps.pauseCuts`
wrapper · 2 forwarding `CameraSolver.solve` overloads ·
`ZoomPlanner.planSegments` · dead planner params + (pending D1)
VisualAutofocus/VisualZoom prod code + `.visual` plumbing ·
`Director.deriveCancellable` as a god-function (behaviour preserved,
form deleted) · `SyncHarness` from Sources (moved to Tests).

## 8. Risks / blockers for integration

- **A02 concurrently editing Cursor.swift** (uncommitted diff at audit)
  and Camera-adjacent code: `LegacyCursorPipeline` wraps
  `CursorPipeline.run(events:taps:st:tm:src:)` (Cursor.swift:6). If A02
  changes that signature, the adapter + one smoke test need a
  one-line fix at integration. Orchestrator sequences this.
- **D1/D2 are product-policy decisions** needing A03 + corpus evidence
  (§5.3 floors are approved; the *measurements* are not in this slice).
- **Red-at-HEAD tests**: `DirectorSubjectLifetimeTests` visual
  expectations (§3.1) must be run before step 3 so the rewrite/delete
  decision is evidence-based, not assumed.
- This slice was **not** build-verified by the author beyond the
  supervisor slot protocol (see report for the requested slot
  commands); syntax was written conservatively against the audited
  signatures.

---

*End of DECISION. Companion files (this slice, new only):
`DirectorInterfaces.swift`, `RebuildPolicies.swift`,
`LegacyAdapters.swift`, `DirectorPipeline.swift`,
`Tests/LumenTests/DirectorRebuildContractTests.swift`.*
