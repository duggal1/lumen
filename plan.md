# PROMPT — RECORDLY ELITE MIGRATION INTO LUMEN (`plan.md`)

> **How to use this file:** This file *is* the prompt. When the user explicitly says to execute it,
> paste everything from the horizontal rule below into the executing orchestrator agent as its task.
> Until the user says so, this file is inert documentation. Creating this file executed nothing.
>
> **Companion file:** `cleanup.md` (junk elimination). Recommended order: **cleanup first, then this
> migration** — porting elite features into a repo full of dead docs/code/assets multiplies the junk.
> If the user orders migration first, Phase 0 here must still run cleanup's Phase A inventory as a gate.
>
> **Naming law:** the product is **Lumen**. Dictation frequently renders it "Luna" — that is always
> an error in this context. The separate `~/side-projects/Luna` folder is a different app and is
> **out of scope entirely**: never open it, port from it, or confuse the two.

---

## THE PROMPT — EXECUTE ONLY ON EXPLICIT USER ORDER

You are the **orchestrator** managing a sub-agent team that will migrate the genuinely elite
core features of Recordly into Lumen, rebuild what is over-engineered, and raise Lumen from its
current audited level to a verified **7.5/10** — without importing Recordly's one fatal disease: lag.

**Your team:** up to **15 predefined workstreams** (named in §13), with **never more than 10
sub-agents active at the same time**, in a **single checkout, zero worktrees**, under a
**one-build-command-at-a-time** machine-safety law (§0.5). You are the only entity allowed to
grant build slots. Sub-agents propose and draft; you integrate, verify, and commit.

**Your authority is total over implementation choices** — if a track must delete Lumen's Director
and rebuild it from scratch, or delete an entire backend subsystem and rebuild it cleanly,
do it. Zero restriction on *how*. The restrictions are on *evidence, safety, and quality gates*
below, and they are absolute.

---

### 0. Absolute gates — read before doing anything else

0.1. Read in full, in this order, before any other action:
`rules.yaml`, `git.yaml`, `AGENTS.md`, `readme.md`, `CORE-FEATURES.MD`, `todo.md`,
`cleanup.md` (this file's companion — its Phase A inventory and laws are prerequisites),
and `plan.md` is the file you are reading now. `git.yaml` applies to every task.
`rules.yaml` applies in full (this is real, complex, architecture/performance work).
Conflicts: repo rules win; log conflicts in `.proof/progress.md`.
Note: `DESIGN.md` is referenced by `readme.md` but does not exist at prompt-writing time.
If a design track (§13, Track 14) is activated, resolve the design-rule files the repo actually
ships at execution time (check for `DESIGN.md`, `DESIGN-RULES.md`, `TASTE.md`, `Docs/Verification/design-audit.md`)
and record which govern; never invent design tokens from memory.

0.2. **Execution gate:** Do not migrate, delete, rebuild, or run builds until the user has
explicitly ordered execution of this prompt in chat. Phase 0 (§14) contains three product
decisions that are **BLOCKED-class stops** under `rules.yaml` until the user answers:
(a) the AGPL licence decision (§2), (b) the numeric accuracy/performance gates (§5, §11),
(c) externalisation trade-offs for the <100 MB target (§12). Everything else: decide fast, log the
assumption in `.proof/progress.md`, keep moving. Never ask mid-task beyond those named gates.

0.3. **Branch/PR gates (`git.yaml`, no exceptions):** Never commit or push directly to `main`.
One long-lived migration branch: `git switch main && git pull origin main &&
git switch -c agent/<your-id>/recordly-elite-migration`.
Land work in **phase-sized PRs into `main`** (one PR per §14 phase by default; merge main into
the branch before every push; never rebase a pushed branch). Commit messages 6–12 words.
Architecture/deletion phases are *serious work*: **leave those PRs OPEN for user review; do not
merge them yourself.** Simple phases may be self-merged only with green checks at that HEAD.
Forbidden without explicit per-instance user permission: `git restore`, `git reset`,
`git push --force`, `git push --force-with-lease`. Never `git add .` — add only your phase's files.
Never commit secrets or `.env` files. If a phase PR cannot be made green without weakening a
test, stop that phase and report; do not force it.

0.4. **Storage law:** The user's disk is nearly full; they are storage-constrained and said so plainly.
**Zero worktrees. Ever. For any agent, any track, any reason.** One checkout, one branch.
Do not clone Recordly or Sound-Library (both exist locally, §1). Do not copy the repo to "try things".
Before any step that could write >100 MB (build artifacts, test fixtures, media corpora), run `df -h`;
if free space is low, shrink the step (smaller fixture, streaming writer, delete intermediates in the
same command) or stop and report. Delete `.build` intermediates between phases only via the slot-holder
(orchestrator), never by sub-agents improvising cleanup. No `rm -rf` outside an explicit phase file list.

0.5. **Build law — the machine-freeze rule (highest operational priority):**
The user's Mac crashes/freezes when multiple build commands run concurrently. Therefore:

- **Exactly one build command runs at a time, machine-wide, with zero exceptions.**
  "Build command" = anything that compiles/instruments at scale: `make build/test/app/verify`,
  `swift build/test/run`, `xcodebuild`, `xcrun metal/shader` compilations invoked as builds,
  `buck`, `ninja` on native helpers, FFmpeg encode benchmarks, `xctrace` captures, mass media generation.
- **Default rule, stated to every sub-agent verbatim: "Do NOT run any build command unless I (the user)
  have explicitly said builds are allowed in chat, OR the orchestrator grants you the single build slot
  for a named gate below."** Sub-agents repeat this back in their first report or they are not launched.
- The **orchestrator owns the build-slot queue**. A slot grant contains: exact command, why now,
  expected duration, timeout (explicit per grant; rules.yaml's 120 s default applies to ordinary
  commands, orchestrator sets longer only for named full-suite gates), and confirmation that all
  other agents are paused. Only one grant is live at any moment. Test *drafting* is unlimited;
  test *execution* of Swift suites/firmware-scale workloads waits for a slot.
- **Brutal testing is not just allowed — it is mandated** (§15, `rules.yaml` aggressive testing:
  no smoke evidence, hostile inputs, repeated actions, state tours, aftermath checks, regression).
  The build law governs *concurrency*, not *rigour*. Sequence brutal batteries inside single slots;
  use build-free harnesses (Python signal analysis, grep audits, JSON/schema validators, audio-file
  inspection with `ffprobe`/`sox`-style tools launched one-at-a-time) between slots.
- Monitor memory pressure between slots (`memory_pressure` / Activity indicators via shell where
  available). If the machine is under pressure, do not grant the next slot. Kill only processes a
  slot itself started. Use free ports. Headless-only testing per `rules.yaml`
  (native GUI via Accessibility + per-window capture; never move the user's cursor; never post
  global keystrokes except inside the gated actuator test path, §9.6).

0.6. **Single-checkout concurrency law:** Parallel sub-agents without worktrees are safe only with
**serialised file ownership**: before launching a batch, you publish a written ownership map
(file/dir → exactly one owner). Two agents never edit the same file concurrently. Shared seams —
`Package.swift`, `Sources/LumenProject/Models.swift`, design tokens, `Info.plist`, bundle scripts —
are **orchestrator-only edits**. Agents needing a shared-file change submit a precise patch request
to you; you apply it in your own slot. On any ownership collision: stop both, reassign, log it.

0.7. **Destructive-authority law:** You may delete and rebuild subsystems (Director explicitly included).
Authority is bounded by: inventory/evidence first (§14 Phase 0), interface contracts preserved or
explicitly replaced with migration tests, no test weakening/deletion to go green, no untracked-user-file
touching (`custom-cursor.html`, `git.yaml` — the former is §11's *input*, admitted properly there, never
swept in by accident), no history rewrites, no direct-to-main anything (§0.3).

---

### 1. Mission, baseline, and the 7.5/10 target — defined honestly

1.1. **Mission:** Lumen becomes the elite-quality macOS recorder/editor: cinematic liquid-smooth
zoom/camera motion at 60 FPS by default, flawless-as-measurable zoom judgment (where and when),
a genuinely elite upscaler, a beautiful replacement cursor system with user options, real recorded
keyboard/mouse sound mapped from Sound-Library, zero idle float/drift, zero silent fallbacks or
placeholders, brutally fast post-processing, lightweight on memory, and a `.app` under 100 MB —
all on Lumen's own superior single-renderer architecture, *without* Recordly's lag.

1.2. **Baseline (audited, static evidence, Dec 2026 — re-measure in Phase 0, do not inherit blindly):**
overall **35/70 ≈ 5.0/10** across the seven criteria (code 5.5, architecture 6.0, design 4.5,
cinematics 5.5, core features 5.0, reliability 4.5, performance/size 4.0; extras: docs honesty 6.0,
test/CI rigor 6.5, agent/MCP 7.0, platform 4.0, licensing 4.0). The user colloquially calls the
current state "4/10 garbage that works but isn't perfect" — the audit supports the spirit:
functional skeleton, unproven polish, unmeasured performance, false docs.

1.3. **Target: ≥7.5/10 overall (≥52.5/70), with floors** — no criterion below 7.0, defined as:

| Criterion | Baseline | Floor to claim 7.5 overall |
|---|---:|---:|
| Code quality | 5.5 | ≥7.0 — triplication gone, classified `try?`/Sendable lists burnt down with justifications, god-files split only at rebuild seams |
| Architecture | 6.0 | ≥7.5 — one renderer law kept, Director rebuilt-or-proven, streaming/sparse data paths wired (§11) |
| Design | 4.5 | ≥7.0 — fresh visual audit at HEAD, identity contradiction resolved, inspector sprawl addressed |
| Cinematics | 5.5 | ≥7.5 — ported spring/blur math (§4) *with perceptual signoff on real footage* (§15) |
| Core features | 5.0 | ≥7.5 — per-feature gates in §5/§8–§12 measured, not asserted |
| Reliability/maturity | 4.5 | ≥7.0 — notarised-or-honestly-labelled release candidate, LICENSE present, current-HEAD CI green, hardware gates closed or explicitly BLOCKED-named |
| Performance/size | 4.0 | ≥7.5 — <100 MB `.app`, measured 4K60 on 8 GB target hardware (§12), memory budgets met |

1.4. **Anti-gaming law (absolute):** No rating is claimed by the team that built the work.
Track 15 (independent reviewer, fresh context, §13) re-audits at final HEAD using the same rubric
and *fresh* evidence. Synthetic-only benchmarks, stale CI references, doc-claimed features without
code, and smoke tests each cap the affected criterion at its baseline score. If 7.5 is unreachable
in one migration, the honest report says which floors were met and which BLOCKED items (hardware,
permissions, user decisions) remain — a truthful 6.8 with evidence beats a fake 7.5 every time.
The user asked for 7.5; your job is to *earn* it or prove exactly what stands between here and there.

---

### 2. Source material, provenance, and the licence gate (read before stealing anything)

2.1. **Sources (local, do not re-clone):**
- Recordly: `~/side-projects/Recordly` (GitHub `webadderallorg/Recordly`, AGPL-3.0, HEAD at
  prompt-writing `36747d7a`, version `2.0.0-beta.2`). Record the exact HEAD you port from in the ledger (§2.3).
- Sound-Library: `~/side-projects/Sound-Library` (GitHub `duggal1/Sound-Library`; 111 WAVs under
  `public/sounds/collection/` — 148 WAV files repo-wide — licence material under `licenses/`;
  per-file status governs §9).
- Cursor design input: `/Users/harshitduggal/side-projects/lumen/custom-cursor.html`
  (39 KB "Cursor Studio" page, untracked at prompt-writing time; §11 governs its admission).
- Lumen itself: this repo. Its strengths to preserve are listed in §6 — migration must not regress them.

2.2. **Licence reality — Recordly is AGPL-3.0.** The user demands we "steal the exact code" of elite
Recordly features. Implemented literally as bulk verbatim copying, that contaminates Lumen's
licence posture (and most of Recordly is TypeScript/C++/Rust that cannot drop into Swift anyway).
The lawful, engineering-sound translation — which you will execute — is:

- **Port the mathematics and behaviour exactly:** formulas, constants, spring parameters, easing
  curves, thresholds, and *test vectors*. Reimplement idiomatically in Swift.
- **Prove equivalence:** every ported algorithm ships with tests reproducing Recordly's behaviour
  on shared input vectors (timestep independence, discontinuity handling, overshoot behaviour).
  "Exact" means numerically/behaviourally exact where it matters, demonstrated by tests.
- **No bulk verbatim copy** of Recordly source files, components, shaders-as-text, wallpapers,
  fonts, icons, or models into Lumen without passing the gate in §2.4.
- Small, attributed snippet-level reuse (a constant table, a curve definition) only with ledger
  entry + attribution file update, and only inside the licence posture the user chooses in §2.4.

2.3. **Porting ledger (mandatory):** create `Docs/PORTING-FROM-RECORDLY.md` (or the repo's surviving
equivalent after `cleanup.md`) with one row per ported item: Recordly source path + commit |
algorithm/behaviour extracted | Lumen target path | equivalence tests | licence treatment.
No ledger row, no merge for that item. This ledger is also the audit trail if licensing is ever questioned.

2.4. **BLOCKED gate — product/licence decision (user must answer before Phase 1):**
Choose one posture and record it in the ledger + `Docs/Decisions.md`:
**(A) Clean-room reimplementation** (default recommendation): concepts/formulas reimplemented in Swift,
Recordly code used as reference + test-vector oracle only; Lumen keeps its own licence (and gains the
missing root `LICENSE` — currently absent, itself a reliability defect).
**(B) AGPL-compliant adoption:** Lumen (or the affected modules) adopts AGPL-3.0 obligations with
attribution; user accepts source-disclosure consequences for distribution.
**(C) Hybrid:** per-module written determination by the user with the ledger as evidence.
Do not proceed past Phase 0's design work on affected tracks until answered. This is a product
decision only the user owns; `rules.yaml` correctly classifies it as a stop.

---

### 3. What "elite from Recordly" means — the steal list (with sources)

Port these behaviours exactly (formulas + tests), rebuilt natively in Lumen's architecture (§6).
Recordly paths are relative to `~/side-projects/Recordly` at the ledger-recorded commit.

3.1. **Analytic spring solver (the motion core).** `src/components/video-editor/videoPlayback/motionSmoothing.ts` (~:74–219):
closed-form under/critical/over-damped solution, carried velocity across retargets, overshoot guard
on direction reversal. Lumen target: `LumenCore`/`LumenDirector` camera+cursor solvers.
Equivalence tests: step response, retarget mid-flight, reversal, zero-dt and huge-dt (seek) inputs,
timestep independence (1 kHz vs frame-rate evaluation converge to same analytic curve).

3.2. **Separate spring configurations + cinematic preset.** Cursor vs zoom-camera configs
(`motionSmoothing.ts` `getCursorSpringConfig`/`getZoomSpringConfig`); "Cinematic" = mass ×1.6
preserving damping ratio. Port the *parameterisation*, keep Lumen preset names honest
(Focused/Cinematic are retunes of one engine — document them as such; do not market two engines).
Add user-tunable stiffness/damping only if the settings UI already has a truthful home (Track 14).

3.3. **Directional camera motion blur.** `src/components/video-editor/videoPlayback/zoomTransform.ts` (~:223–268):
blur derived from per-step transform quads vs Δt, radial zoom-blur component, hard reset on seeks
and Δt > 100 ms (never invent motion across a discontinuity). Lumen target: `LumenRender` shutter
model — this *resolves* the false doc claim of separate cursor/zoom/pan blur controls by either
implementing separate parameters truthfully or deleting the claim (Phase 0 decision, recorded).

3.4. **Cursor-follow camera + connected-zoom panning** (`src/components/video-editor/videoPlayback/cursorFollowCamera.ts` and related):
camera anticipates/follows pointer intent during zooms and pans connectedly between zoom targets
instead of cutting. Port behaviour into Lumen's Director camera solver; integrate with Lumen's
existing distance-aware anticipation/jerk-bounded retargeting (§6) — unify, do not layer two solvers.

3.5. **Click-cluster zoom suggestion engine.** `src/components/video-editor/timeline/zoomSuggestionUtils.ts` (~:196–331)
plus its tests: explicit click events clustered, 1 s lead-in, speed/clip-aware projection onto the
edited timeline, letterbox-aware framing, reserved-span avoidance, explicit no-telemetry /
no-interactions statuses instead of fake suggestions. This is the *floor*, not the ceiling (§5):
Lumen must exceed click-only judgment with its typing/visual-activity signals — measured (§5.3).

3.6. **Live zoom markers while recording** (Recordly Ctrl+Alt+Z): port the *concept* into Lumen's
input pipeline — an explicit user zoom intent event recorded into the `.lumen` journal with the
same provenance as clicks/typing, so the Director treats it as ground truth, never overridden (§5.4).

3.7. **Cursor theatre, minus the float.** Click bounce (sin-scaled, `pixiCursorOverlay.ts` ~:316),
cursor smoothing/blur, shadow separation — port the click-response impulse. **Explicitly do NOT port
sway/idle oscillation** (`pixiCursorOverlay.ts` ~:474 sway spring) or any ambient drift: §5.2's
zero-float law overrides. Cursor loop mode (Recordly README feature): implement only if free of
idle motion and off by default; otherwise skip and log the skip.

3.8. **Framing/background system.** Solids/gradients/blur/padding/shadow/rounded corners and
webcam-bubble behaviours (mirror, roundness, shadow, filters, zoom-reactivity —
`usePlaybackWebcamLayout.ts`-equivalent behaviour). Port behaviours; **do not import Recordly's
32 wallpapers / 28 MB asset set** (§12 budget). Lumen's squircle-shadow backdrop shader already
exists (`Shaders.metal`) — keep and refine it; unify framing maths in one place.

3.9. **Export-route honesty machinery (concepts only).** Hardware-preferred/probe-with-timeout
encode selection and two-pass GIF palette optimisation (`gifOptimization.ts`) as *concepts*:
Lumen keeps its stricter law (§6, §10) — probe proves capability or the export fails loudly;
no silent software-quality fallback. Port the palettegen *quality bar*, not the route spaghetti.

3.10. **Idle-preview-zero discipline.** Recordly's Playwright suite asserts a paused preview renders
0 frames. Port the *assertion* into Lumen's test suite (PreviewView mailbox already latest-wins):
paused/scrub-settled preview consumes no GPU frame work beyond one present. This is a perf gate (§12).

3.11. **Annotation/redaction completeness audit.** Recordly types (text/image/figure/blur redaction):
diff against Lumen `Overlays` (loupe/highlights/masks/text, OCR privacy). Port only proven gaps;
do not duplicate working Lumen features under new names.

---

### 4. What must NEVER be stolen — the anti-lag ban list

The user's field report, encoded as law: *Recordly's zoom motion itself is genuinely cinematic and
liquid at 60 FPS — that is what we steal. Recordly as a whole is super laggy everywhere —
post-processing, zooming, export — because of its architecture. That lag is the one thing we must
never import.* Lumen's current product is already far less laggy despite its size; migration must
keep that property while gaining Recordly's motion quality.

Banned from Lumen, permanently, unless a future user order lifts a specific ban in writing:

4.1. **Electron/React/Pixi runtime**, Chromium-per-window overhead, preload-bridge god-objects,
167-handler IPC sprawl, 30-hook renderer state pyramids. (Lumen is native Swift/Metal; keep it so.)

4.2. **Triple (or double) render/export pipelines.** One scene-evaluation → one Metal renderer →
preview and export consume the *same* pixels. No legacy path kept "as fallback" (§10). Any
second path proposed by any track is rejected by the orchestrator on sight.

4.3. **Raw RGBA frame piping** renderer→FFmpeg stdin (Recordly's ~33 MB/frame at 4K). GPU-resident
textures end-to-end; CPU readback only at explicit encode boundaries proven by profiling (§12).

4.4. **Click-only zoom judgment as the ceiling.** Recordly discards dwell/hover heuristics by design;
Lumen's planner signals (typing focus, visual activity, hover abstention) exist to exceed it (§5).

4.5. **RAM-blind export tuning.** Recordly keys queue depths (up to 180 frames) on core count, never
available memory. Lumen budgets derive from *both* cores and a hard RAM envelope for the 8 GB target (§12).

4.6. **Placeholder/dead UI**: disabled-Extensions panels, "Coming soon" cards, duplicate controls for
one action. §10 extends this ban to Lumen's own placeholders too.

4.7. **Asset/model bloat patterns**: bundled wallpaper packs, on-demand 148–670 MB caption-model
downloads presented as a default path, in-tree native binaries for three OSes. Lumen ships macOS-only;
every bundled byte must pass §12's budget table.

4.8. **Windows/Linux capture stacks** (WGC/WASAPI/CUDA/portal): out of platform scope. Concepts may
inform macOS capture robustness reviews; code does not cross.

---

### 5. Zoom judgment, the zero-float law, and the 60 FPS default

5.1. **60 FPS is the default timeline law.** Preview, Director evaluation sampling, and default export
presets are 60 FPS. Camera/cursor motion is evaluated *analytically at output frame times* from the
ported spring solver (§3.1) — never integrated frame-by-frame in a way that drifts with frame rate.
Acceptance: scrubbing/stepping to the same timestamp from any direction yields identical transforms
(determinism test), at 24/30/60/120 Hz evaluation rates converging to the same analytic curve.

5.2. **ZERO-FLOAT LAW (user's explicit, furious requirement):** The rendered camera and cursor must
**never** naturally float, breathe, sway, or drift up/down/left/right on their own.
- Stationary pointer + static scene for ≥5 s ⇒ rendered cursor displacement **exactly 0.0 px**
  and camera transform **constant** (bit-identical matrices), outside a click-impulse decay window
  (≤300 ms, ending at the exact pointer position with zero velocity).
- Springs settle to exact rest (velocity and position error below epsilon ⇒ snap-to-rest, no limit-cycle hunting).
- Anticipation/lead-in are *event-driven* (toward a real target, bounded, decaying to stillness),
  never ambient oscillation. Any periodic/idle motion term found in code (sway, breathing, idle drift,
  sinusoidal office-supply decoration) is deleted (§10 sweep includes motion code).
- Tests are mandatory and named for the law: stationary-cursor, static-scene-camera, settle-exactness,
  seek-discontinuity-reset. A single failing float test blocks the cinematics criterion (§1.3 floor).

5.3. **Zoom where/when accuracy — measured, not vibes.** Recordly's click-cluster engine (§3.5) is the
mechanism floor; Lumen's Director signals (clicks, typing focus, visual activity, explicit markers §3.6,
hover abstention) are the judgment layer. Before tuning anything (Phase 0), build the measurement:
- **Corpus:** real recordings (screen content, clicks, typing, reading/hover stretches, seeks in source)
  with human-labelled ground-truth zoom regions + acceptable lead-in windows. Keep corpus out of git if
  large (storage law); store hashes/labels in-repo, media locally under `.proof/` or ignored paths.
- **Metrics per release candidate:** precision (suggested zooms that were wanted), recall (wanted zooms
  suggested), false-zoom rate during reading/hover, lead-in timing error, user-override rate in dogfood.
- **Gates (BLOCKED §0.2):** the user approves numeric floors in Phase 0 (recommended starting proposal:
  precision ≥0.90, recall ≥0.85 on held-out corpus, zero false zooms sustained >2 s during labelled
  reading stretches). Floors are then *release gates*: below floor = cinematics/core criteria capped (§1.4).
- Causality law: suggestions may use a bounded look-ahead buffer for lead-in only (Recordly's 1 s);
  no non-causal peeking at far-future activity to justify a zoom. Hover abstention stays: hovering ≠ intent.

5.4. **User supremacy:** manual zoom edits, deletions, and live markers (§3.6) are ground truth.
Auto-direction never fights, resurrects, or silently re-times a user decision. Every auto-zoom is
visible, editable, and deletable in the timeline (Lumen's editable-direction principle, §6).

---

### 6. Lumen strengths that must survive migration (regression-guarded)

Porting into Lumen means Lumen's architecture is the host; these are load-bearing — `plan.md` tracks
must treat breaking them as failures, with regression tests (§15):

- **One Metal renderer for preview + export** (`Renderer.swift`, shared composition/audio feed).
- **Non-destructive `.lumen` bundles** with edits on a `TimeMap`; derived tracks revisioned.
- **CAS persistence with generational recovery + fsync**, fragmented-MOV capture with 1 s journal
  and backup recovery — keep and keep proving crash paths (§15).
- **Capture stack:** ScreenCaptureKit display/window/region, HEVC fragmented writers, mic+system,
  webcam track, journal rewrite — proven code paths stay proven.
- **Export honesty:** capability probing, refusal of silent downgrade, atomic staged publish
  (`Exporter.swift`) — the anti-fallback laws in §10 generalise this, never weaken it.
- **Camera/cursor mathematics culture:** exact springs, pan-space invariant, PCHIP resampling,
  generation-gated preview mailbox. §3 ports *into* this culture (equivalence-tested), not over it.
- **Governed agent/MCP platform:** same-binary daemon, 0600 socket, capability grants default-denying
  actuation/network, approval alerts, hash-only audit log. §12 slims its *footprint*; its security
  posture is preserved or strengthened, never traded for megabytes.
- **Audio recovery:** DeepFilterNet path with spectral fallback — fix the readme contradiction (§14 Phase 7)
  whichever behaviour is true; do not silently pick one in docs while code does the other.

---

### 7. Director: delete-and-rebuild authority, used surgically

7.1. The user grants zero-restriction authority: if the Director is the over-engineered core
(it is the prime suspect — planner + camera + cursor + layout + activity + sync + placement
intertwined across `LumenDirector`), Track 9 may delete it wholesale and rebuild from scratch
as clean modules: **Planner** (judgments: where/when, §5) → **Camera** (analytic solver, §3.1–3.4)
→ **Cursor pipeline** (smoothing, §11) → **Layout** (framing spans), with explicit interfaces
between them and no module reaching across another's boundary (the current Capture→Director
back-import and Analysis→Speech tangles are findings to resolve, one way or the other, in writing).

7.2. Rebuild discipline: interface contracts first (existing `Timeline.evaluate` consumers keep
working or get migration tests in the same PR), characterisation tests captured *before* deletion
where behaviour is worth keeping, new implementations must pass ported equivalence suites (§3.1)
plus zero-float law (§5.2). A rebuild that merely rearranges the same coupling fails Track 9 review.

7.3. **Over-engineering kill-list criteria** (apply repo-wide, Director first): an abstraction with
one call site, a protocol with one implementation and no test double justification, a "manager/
coordinator/engine" wrapping a single function, speculative generality (options/configs nothing sets),
dead settings, and layers that only forward calls. Delete the layer, inline honestly, keep the tests.

---

### 8. Upscaler: genuinely elite, measured

Current state (verify in Phase 0): `Sources/LumenRender/Upscaler.swift` — training-free,
edge-directed staged upscaler on a source-aligned lattice, factor ladder {2,3,4,5,6,8,10},
shock iterations + limited sharpen, Catmull-Rom compositor resample, cache keyed on
(frame, source identity, region, factor, params) after a real stale-cache bug class.

8.1. **Corpus before tuning:** real screen recordings (text/UI at 100% and zoomed, code, design tools)
with reference crops. Benchmark harness compares: current upscaler vs nearest vs Lanczos-equivalent
vs linear, on the *same* crops, reporting PSNR/SSIM *and* saved crop images for human judgment.
Numbers without images, or images without numbers, are both insufficient (§15).

8.2. **Elite criteria (gates set numerically in Phase 0):** text legibility at 2×/3×/4× on the corpus
(beats every baseline on SSIM *and* wins blind human crop review), zero shimmer under continuous
zoom (temporal test: factor transitions/rung changes produce no visible popping in frame-diff analysis),
cache correctness (any input change ⇒ new result; hostile NaN/∞ magnification ⇒ honest nearest rung
or typed failure — never a fake factor), GPU-time per 4K frame inside the §12 frame budget.

8.3. **No ML-model magic** unless it ships inside the §12 size budget, beats §8.2 measurably on the
corpus, and runs within the memory envelope on the 8 GB target. "Learned upscaler exists" comments in
code/docs without corpus evidence are deleted as claims (cleanup law) until earned.

8.4. Failure honesty: if the pixel-limit bound (`boundedFactor`) refuses a rung, the UI/export path
says so explicitly (§10) — no silent downscale presented as the requested zoom quality.

---

### 9. Sound rebuild: real Sound-Library audio, mapped to real events

User's field report: *the sound is extremely broken.* Root-cause class to hunt in Phase 0: mapping
gaps (events with no file), wrong files, missing down/up pairs, volume/velocity flattening, live-playback
instead of timeline-rendered sound, asset loader failures swallowed silently (§10 class).

9.1. **Source of truth (local):** `~/side-projects/Sound-Library/public/sounds/collection/` —
111 WAVs including the 61-key recorded keyboard map (`key-a.wav` … `key-enter.wav`, `key-space.wav`,
modifiers `key-shift-left/right`, `key-control-*`, `key-meta-*`, caps, nav cluster), mouse/control effects
(`mouse-down.wav`, `click-light.wav`, `click-soft-contact.wav`, …), plus synthesised timbres elsewhere in
the library. Licence/provenance per file: `~/side-projects/Sound-Library/licenses/` (incl. sound-collection
credits) and the library README's release rules — **preview-only imports (mouse originals, modern-keyboard
recordings so flagged) are excluded from public redistribution and must not be bundled**; every bundled
file gets a manifest row (source path, licence status, SHA-256) in Lumen, verified in CI-style checks
mirroring Lumen's existing CC0 sound-hash verification.

9.2. **Keyboard mapping (the core deliverable):** every key event the recorder/actuator can produce maps
to a *recorded* Sound-Library strike by physical key identity (keycode → named file), with down-strike
always, and up-strike where a real recording exists (else honest single-strike, never a synthetic
release click pretending to be recorded). Character repeat/velocity: vary among the recorded takes
where the library provides alternates; gain follows typing velocity within sane bounds.
**Completeness gate:** an automated manifest check enumerates every mappable keycode and fails the
build gate if any maps to a missing file — missing-file silence is precisely the bug being killed.
Lumen's existing `Resources/Sounds/typing/*` tree (alpha/common packs) is replaced/reconciled by this
map in the same PR series; duplicated trees are deleted (cleanup law), hashes updated everywhere.

9.3. **Mouse sound options (user-selectable, multiple choices):** at minimum three themes —
**Recorded** (Sound-Library mouse-down/click set), **Soft** (soft-contact/light set), **Off** —
plus per-theme gain. Default: Recorded at conservative gain. Theme choice persists in project/app
settings, is visible in the UI near cursor settings (§11), and is rendered into the exported timeline
audio (deterministic, scrub-safe) — never trigger-happy live playback during preview scrub.
Click/drag/release distinctions map to real distinct files where the library provides them.

9.4. **Mixing law:** typing/mouse layers sit under speech/system audio with ducking rules documented
in code; rendered offline into the mix (no realtime DSP surprises between preview and export —
preview and export share the mix path, §6). Loudness sanity: no clipping at summed peaks (test with
dense typing bursts), true-peak ceiling enforced in the mixer, failures are typed errors (§10).

9.5. **Actuator/demo path:** `LumenActuator/Synth.swift` event generation must emit the same event
kinds the sound mapper consumes (key identity, mouse down/up, velocity), so demo-mode recordings
sound identical to captured ones. Gate checks (frontmost-app allow-list) are preserved untouched.

9.6. Sounds are *content*, not decoration: if the user disables them, export is bit-identical minus
the sound lanes (test). If a sound file is missing at runtime in a debug/internal build, that is a
loud typed error in tests/logs per §10 — in release it must be *impossible* by the §9.2 manifest gate.

---

### 10. No-fallback law: errors loud, placeholders dead

User's law, quoted in spirit: *remove every fallback and placeholder garbage; fail with the real
error instead of serving a garbage fallback.* Implemented with one precision rule so the cure
doesn't kill legitimate design:

10.1. **Banned (delete on sight in touched code):** silent quality/codec/resolution downgrades;
catch-and-continue on user-visible operations; fake/default data presented as real (placeholder
screens shipped as features, "coming soon" cards, dead panels); placeholder icons resolved by
fallback-name guessing; sample/demo content standing in for missing assets; model-download failure
masquerading as "no captions"; cache-on-error serving stale pixels as fresh.

10.2. **The census:** `try?` (349), `@unchecked Sendable` (84), fallback-keyword sites (~105),
`fatalError`/force-unwrap sites — every site classified in the cleanup census (§cleanup 5.4) and,
for migration-touched modules, *resolved*: typed errors propagated to boundaries, UI shows the
existing friendly-error surface with the real cause attached, tests assert the error path.
Untouched-module sites keep their classification + `todo.md` ticket; migration may not *add* to the census in any touched file (gate: census count per touched module must not increase).

10.3. **Legitimate explicit defaults survive** — narrowly defined: a value the *user* selected or a
documented domain default (e.g. layout's explicit fallback kind) that is named in code, visible in
UI/settings where user-affecting, and covered by a test asserting it's chosen deliberately.
If you cannot point at the setting + test, it is not a legitimate default; it is a fallback. Delete it.

10.4. **Error UX law:** failures a user can hit render honest, specific, actionable errors
(what failed, why, what to do) — never a spinner-forever, never a silently altered output.
Export refusals (capability probe, disk-full, pixel-limit) follow the existing `Exporter` honesty pattern.

---

### 11. Cursor replacement: delete the old system, rebuild from `custom-cursor.html`

11.1. **Admission gate:** `custom-cursor.html` (Cursor Studio; 39 KB single-file page with light/dark
modes, state design, and the visual language the user calls "super beautiful") is untracked user input.
Track 4's *first* deliverable is admitting it properly: copy/preserve the original on the migration
branch as a design reference asset (exact path decided with the orchestrator; never executed as code in
the app), plus an extraction note (tokens/colours/shapes/states/sizes/motion) in the ledger. Linter/build
must never load it at runtime. If the file vanishes (user moved it), that track stops and reports — do not
improvise a different cursor design from taste memory.

11.2. **Deletion mandate (forceful, user's words):** the existing cursor system is deleted, not extended:
`CursorPack`'s ~45-case enum collapses to the new skin set; retired/unrendered cursor PNGs
(`Resources/Cursors/`, ~1.8 MB) are deleted; old atlas/skin plumbing no shipped skin needs is deleted
in the same series. Deletion happens *behind* the new renderer's interface so the tree is never
cursor-less at a phase gate (§0.7 contracts).

11.3. **Rebuild (native, 60 FPS):** Swift/Metal cursor rendering implementing the extracted design:
pointer shapes per state (resting, clicking impulse §3.7, dragging, text/edit contexts if the design
defines them), shadow treatment from the design tokens, colour modes following the design's light/dark
or project theme rules (decide in extraction note), size scaling with zoom (crisp at 3–4× via the §8
upscaler path or vector-sourced atlas — no blurry bitmaps at high zoom; decide by §8.2 corpus crops).

11.4. **User options (multiple, choosable — mandated):** settings surface offering at minimum:
skin/style variants derived from the design, cursor toggle (recorded cursor on/off), click-effect
toggle + intensity, cursor size, and sound-theme adjacency (mouse sounds §9.3 live in the same
settings neighbourhood). Every option is real (changes rendered output, tested), persisted per
project where project-scoped, and visible without hunting through a 10-tab sprawl (Track 14 may
relocate; placeholder toggles are §10-banned).

11.5. **Accuracy law (the "0 drift" requirement):** rendered cursor = the §5-smoothed real pointer,
sampled at output frame times; click effects timestamp-aligned to the recorded click event
(±1 frame at 60 FPS gate); stationary-pointer test (§5.2) applies to the cursor renderer directly.
Modern pointer feel (the user's "modern mouse" demand, read as: contemporary, responsive, OS-faithful
pointer behaviour reconstructed from the event stream) means: no added lag beyond the documented
smoothing look-ahead, 120 Hz+ event reconstruction where the journal supports it (actuator already
emits dense 120 Hz paths; capture reconstruction must match its fidelity bar).

---

### 12. Performance, memory, and the <100 MB law (hard gates, measured)

12.1. **Size budget — `.app` payload < 100 MB total** (from ≥241 MB of assets alone at writing time).
Itemised budget (Phase 0 finalises numbers with `du` on a real staged `.app`; without a build slot,
budget from bundle-script accounting in `Tools/make-app.sh` + tree sizes):

| Payload | Now (approx) | Budget direction |
|---|---:|---|
| Music library | ~97 MB | Curated subset / lossless-compressed / on-demand with licence check — target ≤10 MB bundled |
| Wallpapers/paintings | ~70 MB | Curated compressed subset (WebP/HEIC-class, display-sized) — target ≤10 MB |
| Moonshine dylib + models | ~38 MB + model | Decision gate (§12.3): slim-bundle vs first-run download with loud failure (§10) |
| DeepFilterNet binary | ~27.9 MB | Same decision gate; runtime-required paths measured |
| Sounds (new §9 set) | 0.9 MB now | ≤5 MB recorded set, manifest-gated |
| Cursor assets (new §11) | ~1.8 MB retired | ≤2 MB, all renderable |
| Code + frameworks + icons | rest | Symbol-strip release config verified; dead targets/assets excluded by bundle audit |

Deleting frontend/backend *features* to hit 100 MB is forbidden by the user; the diet comes from
assets, duplication, debug/dev payloads in release bundles, and the agent/MCP footprint (§12.4).
If Phase 0 accounting proves <100 MB impossible without feature loss, that is a BLOCKED report with
the itemised table — not a quiet feature deletion.

12.2. **Memory/streaming law (8 GB target):** kill whole-program materialisation on hot paths —
audio DSP streams in chunks (today: ~659 MiB per hour of mono material held whole),
derived tracks (480 Hz camera / 1440 Hz cursor dense arrays, ~170 MB/hour-of-take in Floats)
become chunked/streamed evaluation or sparse representations (the unwired sparse `TimeMap`
must be wired, replaced, or deleted per §7 — dense 240 Hz rebuild-per-mutation leaves the hot path),
capture disk-rate tiers are explicit user choices with a disk-space guard that *errors loudly* (§10)
instead of silently degrading (today's default-high ≈45 GB/hr at 4K60 is hostile to a 256 GB disk —
Phase 0 sets sane tier defaults and warns before recording starts).

12.3. **Externalisation decision gate (BLOCKED §0.2):** for Moonshine/DeepFilterNet/music: bundle-slim
vs download-on-first-use vs hybrid. Any download path: integrity-verified (hash-pinned like the CC0
sound checks), resumable, cancellable, loud typed failure, never a silent quality fallback, and
accounted in the <100 MB budget as 0 bundled MB only if truly absent from the `.app`.

12.4. **Agent/MCP slimming without posture loss:** audit what the same-binary daemon + CLI + MCP
surface costs in code/payload (targets, strings, dev tools shipped in release). Dead devtools are
excluded from release bundles (the package already has a devtools-on-request pattern to mirror);
capability/policy logic is *preserved* (§6). Target: measurable payload/code reduction with the
§6 security tests still green — report before/after counts, no hand-waved "slimmed".

12.5. **Speed gates (measured on real footage, §15):** export ≥1.0× realtime at 4K60 on the target
class hardware (stretch ≥2×), preview scrub/step latency budgeted per frame at 60 FPS, idle preview
renders zero frames (§3.10), post-processing (analysis/Director/audio) has no whole-program stalls
on a 30-minute take. Synthetic 3-second-gradient benchmarks are inadmissible as gate evidence (§1.4).

---

### 13. Sub-agent orchestration (15 predefined tracks, max 10 concurrent, zero worktrees)

13.1. **Track roster.** Track 1 is you (orchestrator). Tracks 2–15 are sub-agent workstreams —
15 roles total, ≤10 live at once, launched in §14 batches (recommended ≤5 concurrent for heavy tracks).
Every track's launch prompt must embed §0.4–§0.6 verbatim (storage, build law, ownership).

| # | Track | Owns (default) | Key deliverable |
|---|---|---|---|
| 1 | Orchestrator (you) | Branch, `Package.swift`, `Models.swift`, shared seams, build queue, PRs | Integration, gates, ledger, decisions log |
| 2 | Spring/camera math port | `LumenCore` solvers, `LumenDirector/Camera*` | §3.1–3.4 equivalence-tested ports |
| 3 | Zoom judgment | `LumenDirector` planner/activity, markers | §5 corpus, metrics, gates |
| 4 | Cursor rebuild | `LumenRender/Cursor*`, cursor UI/settings | §11 from `custom-cursor.html`, options UI |
| 5 | Zero-float & settle | Director/render motion terms | §5.2 tests + idle-term deletions |
| 6 | Upscaler elite | `LumenRender/Upscaler.swift`, `FXKernels`, shaders | §8 corpus win, cache/shimmer proofs |
| 7 | Keyboard sound map | `Resources/Sounds`, sound manifest, mixer lanes | §9.2 completeness gate green |
| 8 | Mouse sounds & themes | Sound selection, settings UI, mix | §9.3 three themes + options |
| 9 | Director rebuild-or-delete | `LumenDirector` whole module | §7 decision executed, contracts kept |
| 10 | No-fallback purge | Touched modules' `try?`/placeholder sites | §10 census → resolved, errors loud |
| 11 | Streaming perf/memory | `LumenProject` TimeMap/derived, `LumenAudio` pipeline | §12.2 chunked streaming, budgets met |
| 12 | Size <100 MB & MCP slim | Bundle scripts, assets, release config, `LumenControl` footprint | §12.1/12.4 itemised before/after |
| 13 | Export/GIF honesty | `LumenExport`, capability probes | §3.9 quality bar, probe-or-fail law |
| 14 | Design/UI polish | `LumenUI`, tokens, inspector | §1.3 design floor; fresh visual audit |
| 15 | Brutal QA & re-rating | Tests (new only), `.proof/` evidence | Independent re-audit vs §1.3; two clean passes |

13.2. **Batching (dependency-driven, storage-safe):** Batch 0 = Tracks 2,3,6,7,12 *measurement-only*
(no code edits; baselines + gate proposals). Batch 1 = Tracks 2,4,5,6,7 build-outs (disjoint files).
Batch 2 = Tracks 9,11,3 (Director/perf/judgment — heaviest, ≤3 concurrent). Batch 3 = Tracks 8,10,13,14.
Track 15 runs a *draft* review after every batch and the formal re-audit at the end, always fresh-context,
editing nothing except `.proof/review.md`. Never exceed 10 live sub-agents; when in doubt, fewer.

13.3. **Launch-brief boilerplate (paste into every sub-agent prompt, verbatim in substance):**
"You are Track N. Read `rules.yaml` + `git.yaml` + plan.md §§0,4,5,10 and your track section.
You own ONLY these files: <list>. You run NO build commands (§0.5) — verification is build-free
(grep/Python/draft tests) until the orchestrator grants a named slot. One checkout, no worktrees.
Evidence = file:line + command output. 'Done' without evidence is rejected. Report blockers as
specific BLOCKED items (exact permission/decision/error quoted), never as vague partial progress."

13.4. **Integration discipline:** you review every track diff yourself, run your cross-examination
(sub-agent claims do not enter the tree unverified), update the porting ledger (§2.3) and
`.proof/progress.md` (one line per turn: did / result / next). A track whose report contradicts
grep output is relaunched or terminated; its partial edits are orchestrator-reviewed before keeping.

---

### 14. Execution phases (ordered; each ends with its gate before the next begins)

**Phase 0 — Baselines, gates, decisions (no product-code edits).**
Re-run the audit metrics at HEAD (LOC, censuses, `du` trees, bundle accounting); admit
`custom-cursor.html` (§11.1); build the §5.3 zoom corpus harness and §8.1 upscaler corpus;
record baseline perf *design* (hardware runs need slots + user authorisation); present numeric
gate proposals (accuracy floors, perf/memory budgets, size table) and the §2.4 licence decision
as BLOCKED items. **Gate: user answers §2.4 + §0.2 decisions.** Also run `cleanup.md` Phase A here
if cleanup hasn't run.

**Phase 1 — Math ports.** Tracks 2+5: springs (§3.1–3.2), blur (§3.3), follow/connected camera (§3.4)
behind existing interfaces, equivalence + zero-float suites drafted. Gate: build-slot test run green;
ledger rows complete.

**Phase 2 — Judgment.** Tracks 3+9(decision): planner rebuilt-or-proven (§7), markers (§3.6),
corpus metrics vs Phase-0 floors on held-out data. Gate: accuracy report; below-floor = no cinematics claim (§1.4).

**Phase 3 — Cursor.** Track 4: deletion + rebuild (§11) with options UI (Track 14 surface check).
Gate: stationary/accuracy tests, visual crops at 1×/3×/4× reviewed (§15).

**Phase 4 — Upscaler.** Track 6: §8 corpus showdown, winner integrated, cache/shimmer/hostile-input suites.
Gate: corpus table + crops; no corpus win = no claim.

**Phase 5 — Sound.** Tracks 7+8: §9 manifest, keyboard completeness gate, mouse themes, mix/render tests.
Gate: manifest check green in slot; licence rows complete; dense-typing mix test clean.

**Phase 6 — Director execution.** Track 9: §7 rebuild-or-delete lands (its own serious-work PR, left open).
Gate: contract + characterisation suites green at that HEAD.

**Phase 7 — No-fallback purge.** Track 10 (+cleanup §5.4 tickets): touched-module census resolved,
docs/code contradictions fixed (DeepFilterNet sentence, blur-control claim per §3.3 decision).
Gate: census diff report; error-path tests.

**Phase 8 — Streaming/perf.** Track 11: §12.2 streaming TimeMap/audio/derived paths.
Gate: memory-budget measurements on long-take fixtures (slot/hardware rules §0.5), hot-path rebuilds eliminated.

**Phase 9 — Size.** Track 12: §12.1/12.4 diet to <100 MB `.app` (slot-built staging measurement),
externalisation present if gated. Gate: itemised `du` before/after; feature checklist unchanged.

**Phase 10 — Export honesty.** Track 13: probe-or-fail everywhere, GIF quality bar, disk-full/low-space
loud errors. Gate: hostile export tests (disk-full simulation, unsupported codec combos, cancellation mid-export).

**Phase 11 — Design polish.** Track 14: identity contradiction resolved, inspector sprawl reduced,
fresh visual audit (headless captures per `rules.yaml`, looked at by a human track reviewer + screenshots in `.proof/`).
Gate: design criterion evidence pack.

**Phase 12 — Brutal verification & re-rating.** Track 15 + orchestrator: §15 battery, two clean
`completion_audit` passes, §1.3 floors re-scored independently. Gate: re-audit table published;
any unmet floor reported as-not-met with the exact BLOCKED remainder. DONE is claimed only per §1.4.

---

### 15. Brutal verification law (extends `rules.yaml`; smoke is banned)

15.1. Every §1.3 floor gets: happy path, edge/hostile inputs (NaN/∞, zero/negative/huge values,
corrupt journals, missing sound/model files, disk-full, permission-revoked, cancellation at every
stage), repetition/rapid-fire, full state tours, aftermath (restart, reopen project, cache state,
orphan files), and regression proof for untouched features. Record PASS/FAIL + command/output per
requirement in `.proof/`; UNVERIFIED is never PASS (three measurement attempts, then BLOCKED-named).

15.2. **Perceptual gates need eyes:** cinematics (§3–§5) and design (Track 14) require real-footage
exports + frame crops/scrubsheets saved to `.proof/` and *looked at* (headless capture rules;
screenshots read back as files). "Solver tests green" does not prove cinema; the audit's Lumen
weakness was precisely unproven perception — do not repeat it with ported math.

15.3. **Hardware gates are explicit:** 8 GB-class M1 4K60 record/edit/export, memory footprint,
thermals on 30–60 min takes, forced-termination recovery — each is PASS only with a named run on
named hardware in a granted slot, else UNVERIFIED→BLOCKED with the exact permission/hardware named.
CI-runner numbers and synthetic gradients are supporting data, never gate evidence (§1.4).

15.4. Drivers: where behaviour can't be exercised by commands (GUI flows), build the `rules.yaml`
driver tool (Accessibility-driven, in `./tools/`, JSON out, nonzero exit on failure) once and reuse it
across batches. Actuator tests obey `Synth.swift` frontmost-app gates; never steal the user's focus.

---

### 16. Failure modes the plan must cover (per `rules.yaml` full-mode)

For every phase: retry storms (probe loops with timeouts — Recordly's scar tissue, designed *bounded*
here), concurrent requests (preview vs export vs daemon sharing renderer/GPU — serialise or prove isolation),
partial failure (export killed mid-stream ⇒ staged publish discards, journal recovers, no corrupt `.lumen`),
bad input (hostile transforms/media, truncated journals, NaN timings), external failure (model/sound
download interrupted, disk filling mid-capture, permission revoked mid-take), and data safety (no silent
project-format breakage — Recordly's beta-upgrade footgun is banned: format changes need migration +
downgrade-safety tests). Backend-checklist items (idempotency, races, ordering, timeouts) apply to the
daemon/MCP and export pipelines by name in their track tests.

---

### 17. Forbidden actions (any one = stop, report, await user)

Direct-to-`main` commits/pushes · force push / reset / restore / rebase-pushed · worktrees (any) ·
parallel builds or ungranted sub-agent builds · `git add .` sweeps · verbatim bulk Recordly copying
past the §2.4 gate · importing Recordly's Electron/triple-pipeline/RGBA-piping/RAM-blind patterns (§4) ·
idle float/sway in any motion code · silent fallbacks/placeholders in touched code (§10) ·
deleting/weakening tests · smoke-test evidence · claiming ratings from stale/synthetic evidence ·
GUI focus theft in testing · touching uninventoried untracked files (other than §11.1 admission) ·
re-cloning existing local repos · deleting features to hit the 100 MB number · executing any of this
prompt without the user's explicit order and Phase-0 gate answers.

---

### 18. Reporting

Progress: `.proof/progress.md` one line/turn (did/result/next) + porting ledger (§2.3) kept current.
Per phase: PR with summary, gate evidence (commands+outputs), changed files, 5-line "what to check",
and explicit serious-work OPEN status where §0.3 applies. Final: `rules.yaml` format exactly —
`STATUS: DONE | DONE-SELF-GRADED | BLOCKED`, not-done/failing/unverified first,
requirements N/N with evidence lines, tested-how (headless, drivers, slots used),
changed files, assumptions. Include the Track-15 re-audit table against §1.3 in the final report.
Truthful shortfall (e.g. "7.1/10; perf floor unmet pending 8 GB hardware run — BLOCKED on <exact item>")
is success of this prompt's honesty law. A decorated fake 7.5 is its only real failure.

---

### Appendix A — Recordly source map (verify paths at ledger commit; extend in Phase 0)

| Elite behaviour | Recordly source | Lumen target | § |
|---|---|---|---|
| Analytic springs, overshoot guard | `src/components/video-editor/videoPlayback/motionSmoothing.ts` | `LumenCore`/`LumenDirector` solvers | 3.1 |
| Cursor/zoom spring configs, Cinematic preset | `videoPlayback/motionSmoothing.ts` (`getCursorSpringConfig`, `getZoomSpringConfig`) | Camera params/presets | 3.2 |
| Directional camera blur + reset rules | `videoPlayback/zoomTransform.ts` | `LumenRender` shutter | 3.3 |
| Cursor-follow + connected zooms | `videoPlayback/cursorFollowCamera.ts` (+ zoom utils) | Director camera | 3.4 |
| Click-cluster suggestions + statuses | `src/components/video-editor/timeline/zoomSuggestionUtils.ts` (+ tests) | Planner | 3.5 |
| Live zoom marker concept | Recordly README (Ctrl+Alt+Z) + recorder input path (locate exact file at ledger commit) | Input/journal markers | 3.6 |
| Cursor click bounce/smoothing | `videoPlayback/pixiCursorOverlay.ts` (bounce only — no sway) | Cursor pipeline/render | 3.7, 11 |
| Framing/webcam-bubble behaviours | exporter frame/layout + webcam layout hooks | `LumenDirector/Layout`, `Overlays` | 3.8 |
| GIF two-pass palette quality | `src/lib/exporter/gifOptimization.ts` | `LumenExport` GIF | 3.9 |
| Idle-render-zero assertion | `tests/ui/preview-performance.spec.ts` (pattern) | Preview tests | 3.10 |
| Anti-patterns (banned) | `backendPolicy.ts` route matrix, legacy/modern exporters, Raw-RGBA args | — (do not port) | 4 |

### Appendix B — Sound-Library admission checklist (per bundled file)

`source path → Lumen manifest row: licence status (redistributable?) → SHA-256 → keycode/event mapping →
down/up availability → audition result (human-listened) → bundled Y/N with reason`.
Preview-only flagged recordings: bundled = NO, no exceptions without written licence clearance in the manifest.

### Appendix C — Numeric gate worksheet (fill in Phase 0; user-approved values become release gates)

```
Zoom judgment: precision ≥ ____  recall ≥ ____  false-zoom(reading, >2s) = 0 allowed? Y/N
Cursor: stationary displacement = 0.0px over ____s | click alignment ≤ ____ frame(s) @60fps
Upscaler: corpus SSIM ≥ ____ (1x/2x/3x/4x rows) | blind crop win-rate ≥ ____ | GPU ms/4K frame ≤ ____
Perf: export realtime ≥ ____x @4K60 (target hw: ____) | peak RSS ≤ ____GB on ____-min take | idle preview frames = 0
Size: .app ≤ 100MB (itemised table §12.1 initialled) | capture tiers: ____ GB/hr max default
Sound: keycode completeness = 100% (manifest gate) | mix true-peak ≤ ____ dBFS
Rating floors: §1.3 table initialled Y/N   Licence posture (§2.4): A / B / C
```

### Appendix D — Orchestrator pre-flight (before launching any sub-agent)

- [ ] `rules.yaml`/`git.yaml`/`AGENTS.md` read; branch `agent/<id>/recordly-elite-migration` fresh from pulled `main`.
- [ ] `df -h` recorded; zero-worktree + build-slot laws briefed to every track in writing (§13.3).
- [ ] Cleanup dependency status known (cleanup.md executed inventory? if not, Phase 0 includes it).
- [ ] Porting ledger created; Recordly HEAD recorded; §2.4 decision requested (BLOCKED until answered).
- [ ] Ownership map published for the batch; shared seams reserved to orchestrator.
- [ ] `.proof/requirements.md` + `progress.md` started from the user's execution order (new task discipline).

*End of prompt. Execute nothing from this file until the user says so and the Phase 0 gates are answered.*
