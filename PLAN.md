# Lumen — Core recovery, plan first

**Status: owner requested implementation continuation after the local Codex session ran out of usage.** The actual local .proof/plan.md was not committed; use merged PR #79, its supplied execution transcript, and this plan together. Owner requested no build/test runs for this continuation. Native acceptance remains open. This section supersedes the earlier execution priorities below, which remain as historical context. Baseline: main `0089e18b41e47b3becd2e613c85ca9943e156138`. Recordly reference: `webadderallorg/Recordly@e17a6f7021eee9f9144737ce12b1cd2a1e6da58b`. Draft #77 is an unmerged, pre-approval experiment, not an accepted implementation. Do not continue it until approval.

## 0. Product contract and non-negotiable scope

Lumen must first produce accurate, intentional, naturally moving screen recordings. Prioritize correctness over additional controls, effects, agent features or architecture. The approved normal capture UI and floating recording bar remain unchanged except the status-item behavior. No Studio redesign; only requested timeline styling and functional roundness control. Preserve raw recordings, existing manual edits, project compatibility, timeline interaction, privacy, capture, shared preview/export and MCP contracts. No Electron migration.

The proposed rewrite removes competing automatic focus planners and camera-target heuristics, not indiscriminately the complete LumenDirector module: layouts, captions, cursor tracks, speed mapping, SFX and other independent derivations must survive. Keep the observed smooth zoom motion as a baseline; retain its implementation only where it passes comparative proof. Do not interpret smoothness as evidence of correct target selection.

## 1. Freeze evidence before changing anything

- [ ] Pin current main and reference commits. Inventory every first-party Recordly and Lumen source/test file, read relevant contents with path and line-range coverage ledger; distinguish retrieved from inspected. Review the latest 20 Lumen PRs #57–76, then trace older audio changes and relevant regressions with git history. Do not claim exhaustive review unless evidenced.
- [ ] Obtain the fourteen original screenshots listed by the owner and original `.lumen` projects with source video, event/AX/viewport sidecars and mic/system tracks. The remote environment cannot read /Users/harshitduggal/capture paths. Use uploaded files or a local Mac runner; redact private screen content from shared proof.
- [ ] Record matched before/after sessions on M1 8 GB: typing left/right, search, Chrome tabs/address bar, click/drag, hover, silent page, notification, media playback, two opposite-side actions, dropdown, scrolling, multiple displays, window and region capture. Record source timestamps and human labels for intended zoom/abstain, subject rectangle and first/last action.
- [ ] Freeze approved motion curves, raw cursor trajectory, preview/export frame hashes or visual clips, and actual display presentation cadence. Establish baselines and hold out footage that cannot be used to tune.
- [ ] Re-run main CI: latest main run 46164804647 was cancelled, as were its six predecessors; last successful run 46134650273 predates #70–76. No claim of a verified green current main.
- [ ] Reference audit: Recordly zoomSuggestionUtils.ts, cursorInteractionCandidates.ts, cursorPress.ts, zoomRegionUtils.ts, zoomTransition.ts, focusUtils.ts, cursorFollowCamera.ts, cameraTransform.ts, zoomTransform.ts, cursorViewport.ts, native cursor and ScreenCaptureKit capture, crop geometry and associated tests. Determine whether claimed Chrome toolbar cropping is actually automatic in the relevant Recordly path, not just manual crop or window capture. Recordly is AGPL-3.0: no copying code/assets into Lumen absent compatible licensing decision. Independently implement verified behavioral contracts in Swift/Metal. Reference does not establish actual product validation by itself.

## 2. Fix source geometry and inverted cursor first

A camera cannot be accurate if coordinates are wrong. Trace ScreenCaptureKit frame metadata, event tap, AX focused element/caret, window origin, viewport log, source dimensions, Retina scaling, project coordinates, cursor atlas, Metal UV, preview and export. One contract: source pixels, top-left origin, x right, y down, monotonic source seconds. Convert only at API boundaries; store explicit units and transforms; no unlabelled Y flips.

- [ ] Isolate whether inversion is pointer artwork, pointer position, focus target, transform, or multiple failures. CursorAtlas.swift already uses a flipped Quartz CTM and shader quadVS emits top-down coordinates; this alone does not prove which boundary is wrong.
- [ ] Asymmetric numbered four-corner fixture and non-symmetric cursor glyph with marked hotspot; map points and rectangles through every boundary and reverse mapping. Test stock arrow, hand, text beam, all three exposed packs, captured custom artwork; 1x/2x, negative monitor origins, display/window/region, crop, all aspect ratios and zoom depths.
- [ ] Correct the first faulty boundary; keep texture orientation and hotspot consistent. Never patch the planner to compensate for a renderer inversion. Exact source-to-canvas and inverse agreement; cursor tip and click effect within one output pixel of independently known target. Preview and export must agree.
- [ ] Measure static vertical drift and target error on both left/right and top/bottom. Stop here if the coordinate tests fail.

## 3. Delete the legacy automatic targeting system and replace it

### Evidence and intent

Recordly's retrieved auto-suggestion path explicitly filters to explicit interaction candidates, discarding dwell-only heuristics. Lumen Planner.swift currently admits passive visual intents and can replace clicks with visual candidates; Director derives again after background analysis. These are concrete divergence points, not proof of every observed bug. Recordly is an interaction-based deterministic planner, not an AI intent oracle. Determinism is desirable; selecting the wrong target is not.

- [ ] Trace every caller and test of ZoomPlanner, TypingFocus, VisualAutofocus, camera follow paths, activity grids, plan cache and recording-stop seed. Keep activity analysis only for unrelated features such as pause/speed editing. Remove legacy automatic target selection after replacement parity, not before.
- [ ] One authoritative input stream: source-time mouse down/up, confirmed drag, explicit marker, verified focused editable element and keystroke timestamps. No audio/VAD/notification/hover/wandering pointer/pixel change alone may create or retarget a shot. Visual/AX evidence may corroborate an already-established interaction, never fabricate intent. Ignore synthetic SFX, playback and notification audio completely.
- [ ] Use same event planner at recording stop and subsequent derivation. If delayed AX evidence revises a target, require exact window/focus identity and source timestamp; never show a speculative wrong-side shot before correction. Missing evidence = remain wide, not pick a random focus. Preserve manual zooms, manual suppression, stable IDs, undo, cuts, speed ramps, imported media and markers. Revalidate ID migration so deleted automatic zooms do not reappear.
- [ ] Build typed interaction beats: click/press duration, typing burst, verified drag/selection, causal dialog, explicit marker. Filter navigation/control clicks when wide framing is more useful; treat unexplained context switch as abstention. Nearby same-subject beats merge; distant targets never average into an invented center. No per-frame score battle.
- [ ] Typing: lock first verified field/caret, validate focus epoch, app/window, timestamp, geometry and secure input. Use event time, not stale last pointer position. Unresolved typing stays wide; repeated keystrokes extend same shot, no pan from caret blink or line wrap. New verified field or cut ends ownership. No retroactive unrelated target from pixels.
- [ ] Define one shot model: stable ID, source interval, target point/rect, evidence kind, scale, origin and optional bounded subject path. Pure deterministic planner, no renderer, audio, GPU, UI or mutable global state. Report rejection reasons in debug-only local diagnostics. Keep existing serialized public schema or explicit migration; no duplicate production planner.
- [ ] Explicit tests: audio-only and notification-only footage, hover, typing without focus, stale/wrong-window AX, two same-time events, drag across screen, repeated click, clicks at edges, deleted/duplicated/retimed source, manual reservation, long idle, focus loss, blocked/secure typing, sparse/invalid telemetry, partial capture. No tests removed merely to turn CI green; update obsolete passive-autofocus expectations explicitly.

## 4. Preserve cinematic motion, not cinematic mistakes

Separate what to frame from how to move there. Use the existing motion solver as measured baseline and simplify target-to-track interface; remove scene logic that can choose or silently reassign subjects. A shared deterministic trajectory is sampled at output time for live preview, seek and export. Anticipation in offline playback is based on recorded evidence, not guessed live intent.

- [ ] Fixed subject at settled zoom: constant center and scale, no vertical drift or unsolicited follow. Smooth cursor independently of camera; safe-zone follow only during evidenced drag/manual follow, with bounded movement, frozen release target.
- [ ] Keep critically damped / validated entry and exit shape. Compare with Recordly connected transitions, stable safe-zone framing, zoom envelope and motion blur. Ensure endpoints and first derivatives continuous; bounded velocity/acceleration, no overshoot, no forced teleport. Avoid time compression on distant left-right handoff: widen before re-aiming if both cannot fit. No post-action wrong-side correction.
- [ ] Preserve independent manual classic and loupe semantics, depth, drag/resize, disable/remove and aspect reframe. Respect target rectangle and webcam avoidance without introducing secondary camera controllers.
- [ ] Test 30/60/120 output sampling, arbitrary seeks, cuts, reverse scrubbing, pause/resume, variable speed, long sessions; output identical for same time/input. Actual presentation cadence, not only GPU encode timing. Motion blur derives from same transform derivatives and resets at discontinuities.
- [ ] Require side-by-side approved before/after motion proof. Do not replace smoothness with snap-to-target in pursuit of accuracy.

## 5. True full zoom and roundness

Renderer.swift Geometry.framing currently limits card growth to one gutter and spends remaining zoom on optical magnification. This is a plausible direct cause of the observed partial zoom. Existing tests assert opposite gutter retention; that old contract conflicts with requested full-fill behavior.

- [ ] Define overview as existing composed card, intentional full classic zoom as content covering its target composition viewport when geometrically feasible, and loupe as local magnification retaining surrounding context. Full-fill means no unintended wallpaper gutters within that target, not stretching the source. Explicit split/webcam layout safety exceptions; no accidental webcam/caption coverage.
- [ ] Derive a single affine transform/crop and shared masking contract. Apply it to screen texture, cursor, highlights, shadows, click effects, privacy masks, manual focus hit-test and optical blur. Do not multiply card and optical zoom twice. Uniform scale, proper crop/aspect, pixel exact bounds and exact return to overview.
- [ ] Roundness: existing Inspector Radius binds style.cornerRadius, but Style.radii prefers explicit cornerRadii. Expose clear video roundness with effective uniform value, handle old overrides intentionally, range proposed 0–100 pt (bounded by geometry), immediate preview, undo/save/reopen/export consistency. Radius zero truly square. Do not change unrelated Inspector styling.
- [ ] Test full-fill at all feasible magnifications and centers, non-centered card, arbitrary padding, 16:9/1:1/9:16, zoomed Chrome crop, webcam overlay, split, loupe, return, radius 0/18/100 and mask/pointer alignment. No wrong geometry masked by black background.

## 6. Chrome auto-crop that works on actual recordings

Lumen already has ViewportRecorder polling AXWebArea, CropPlanner and DenseCropTrack; Director comments say offline planner removed. Existing code returns full source if samples missing/invalid/expired. Current failure is unlocalized until actual viewport logs and footage are available.

- [ ] Verify capture selection, AX permission, Chromium accessibility initialization, current window identity, valid web-area and toolbar geometry, viewport sidecar timestamps/flags/sample count, recovery and project reopen. Selected window capture must not follow another foreground window. Exclude DevTools and nested iframes as primary page.
- [ ] Preserve original capture. Reversible crop to actual content rect; no hardcoded Chrome bar height. Hide tabs/address bar in normal page interactions; reveal only explicit chrome interaction (including typing address and tab change), then return smoothly after interaction. Never crop unrelated apps or browser windows without supported evidence. For missing AX use a separately validated pixel-boundary fallback or remain wide with diagnostic; no silent invented crop.
- [ ] Resolve crop before camera target containment. Make layout use crop aspect, keep page edges inside source and cursor projection consistent; no sampled source re-expansion reintroducing chrome. Prevent crop mode changes from causing gratuitous zoom or vertical oscillation.
- [ ] Real fixtures: Chrome normal/fullscreen/maximized/windowed, browser UI variations, bookmarks, multiple tabs/windows, devtools, browser navigation, Retina, moved windows, browser-to-native app, permission denial, old projects without sidecar. Compare exact annotated page bounds and verify actual preview/export frames. Automated geometry tests alone insufficient.

## 7. Requested minimal UI corrections

- [ ] Single status item: remove redundant SwiftUI MenuBarExtra; existing FloatingBarMenuBarToggle must be sole cursor-icon owner. Clicking cursor icon toggles same floating panel; hide button then cursor icon restores it immediately, without opening a Record menu or starting recording. Verify idle/recording/paused, hotkeys, app activation, relaunch, headless, accessibility, monitor switching. Keep approved capture and floating UI appearance.
- [ ] Timeline: opaque pure black background; eliminate Bayer/dither and empty-lane dots, not pixelated content. Bright solid color pixel blocks and continuous stair-stepped real amplitude. Adjacent waveform columns fill their full time-bin width, no horizontal or vertical cell holes. Quiet/silent recorded portions show minimal baseline; missing media stays distinguishable, no fake signal or painted waveform past actual clip bounds. Voice and music use actual samples, preserve timeline mapping and labels, cuts, playhead and all hit-testing. One raster path; no per-frame SwiftUI rebuild or expensive repeated decoding.
- [ ] Visual pixel proof at 1x/2x and viewport zoom levels; check black/bright contrast, no empty-grid noise, full waveform continuity across actual recorded media, no change to editing semantics. Defer general Studio UI and editing redesign.

## 8. Restore real on-device Studio audio only after visual core passes

DeepFilterNet.swift already implements a DeepFilterNet3 subprocess and spectral-gate fallback; ProcessedVoice.swift calls it and persists caches. The existing model was not shown to have been removed. Need prove availability, packaged execution, selected route and actual audible quality. No additional modes, no cloud, no fake neural claims.

- [ ] Read older audio PRs, resource manifests, Package.swift, packaging/signature pipeline and binary provenance. Check executable, arm64 architecture, bundled model/license/version, executable bits, runtime dependencies and valid input/output; exercise installed app, not only source checkout. Verify real model inference in release CI with noise fixture, exact sample count and known latency. Never claim spectral fallback is AI.
- [ ] Single microphone processing pipeline: 48 kHz, finite normalized samples, conservative highpass, real DF3 enhancement, measured declick/dereverb only if needed, speech-preserving dynamics, loudness and limiter. No double denoise, no default voice pitch alteration or pumping. Keep raw track and mix routing; system audio/music/generated sounds must never be passed through mic denoiser. Preserve exact source sample alignment and original offset after latency compensation.
- [ ] Identify why user hears unprocessed noise: fallback errors, bundle path, invalid output, timeout, stale preview cache, raw/processed switching or mix route. Log local engine/result/latency, include actual model identity in cache key, never persist a degraded result under a successful neural key, invalidate old cache correctly, handle replacement and retry without blocking UI. Distinguish failure from success; safe raw/fallback is preferable to damaged speech, but never label it cleaned.
- [ ] Corpus: clean speech, fans, keyboard, HVAC, background room and hallway, competing speech, low/high levels, quiet intervals, short/long recordings, external mic. Paired clean/noisy mixtures for objective comparison and blind human listening, including actual owner recordings. Set targets against baseline: intelligibility and noise reduction without voice damage; exact length, no clipping, no timing drift, no uploads. Complete cancellation and bounded memory on M1. Perfect noise removal is not physically guaranteed when speech/noise overlap.
- [ ] Preview/export/stem/transcription share correct processed source and cache semantics; acceptance requires installed application listening and independently measured improvement. User-facing experience remains one always-on Studio chain, no mode selector.

## 9. Preserve the remainder of the core

- [ ] Classic/manual/loupe editability, camera layouts (fullscreen/split/overlay/screen-only/cutout), face tracking, silence hiding, aspect reframing and captions remain regression-tested.
- [ ] Capture display/window/region, mic/system/webcam, crash recovery, privacy, offline operation and export retain supported behavior. USB iPhone/iPad capture and device mockup must not be marketed as working until genuine hardware recording succeeds; earlier audit lists this as unsupported.
- [ ] Transcript deletion, filler/pause removal, time-map edits, local transcription, captions, backgrounds/presets, agent edits and revision safety: keep non-destructive ownership; no broad rewrite unrelated to core failure. Verify manually after core work; report defects separately, not hide them behind this rewrite.

## 10. Acceptance and release ledger

Proposed targets, not measured results. Owner-approved footage is the release gate. Test suites complement, not replace, real recordings.

| Gate | Proposed pass criterion |
|---|---|
| Intent precision / recall | >=95% precision, >=90% recall on held-out human-labeled intentional actions; report denominators, misses, uncertainty |
| False shots | Zero in scripted audio-only, notification-only, hover-only, idle controls |
| Typing | No wrong-side target on verified field; first keystroke within intended viewport, stable ownership, no unrelated migration |
| Coordinates | All asymmetric corner/shape cases correct; hotspot within one output pixel |
| Motion | No overshoot, visible jump or uncommanded settled drift; actual 1080p60 presentation p99 interval <=18 ms in controlled M1 run; owner compares smoothness |
| Full zoom | No unintended uncovered viewport at intended feasible full-fill; exact overview recovery; preview/export parity |
| Browser | Actual Chrome chrome absent in labeled page-work spans, revealed only when intentional, valid cursor/target mapping |
| Waveform | No gaps inside valid media, real peaks, true silence and missing-media distinction, pure black no dot background |
| Audio | Proven actual DF3 execution, exact sample length and sync, improved noise on paired corpus and blind listening without material voice degradation |
| Integrity | Exact-head green native CI, old projects open, edits/undo/save/reopen, export and recovery; no silently skipped release proof |

Execution order after approval: evidence + coordinate fixes → one planner replacement → motion/full-fill → Chrome crop → narrow UI fixes → real audio → full regression and native acceptance. One implementation branch and small independently reviewable changes, each with regression evidence; do not merge unverified code. Do not mark unchecked items complete or delete legacy systems until replacement and rollback are proven. No further feature additions until owner accepts the fundamental zoom/intent/motion behavior.

---

# Historical reconstruction ledger (retained verbatim)

# Lumen 2.0 — Core backend reconstruction

## Mission
Replace the Studio audio, playback, Director, camera, planner, crop, analysis, compositor and export implementations with a single coherent native Swift backend. Preserve the existing timeline and recording UI, MCP/agent/actuator contracts and raw media. Restore wallpapers, canvas, webcam, keyboard and mouse sounds; support browser content crop/reveal, accurate typing focus, Classic/Loupe, shortcuts, captions, transcript edits, device recording and local privacy. No UI redesign, no merge. Real Mac evidence is mandatory.

## Assumptions and evidence rules
- Base: ba23409789904df4d6db2ddb33567ad6439d6cf9; branch: rebuild/lumen-2-core. Existing uppercase PLAN.MD is archived verbatim as Docs/LEGACY-BUILD-PLAN.md to avoid case collisions on macOS. This file is the new execution ledger.
- Preserve project schema compatibility; incremental replacement rather than deleting working code before its replacement is validated. Existing MCP names, policy and permission checks remain.
- Audio default: one studio chain at 48 kHz; −14 LUFS ±1 LU for eligible speech, true peak ≤ −1 dBTP; synchronized raw audio until enhanced windows are available. Verify asset-specific licensing before distributing Mechvibes.
- Target on M1 8 GB: 1080p60 controlled 60-second run with zero drops; p99 interval ≤18 ms; warm seek p95 ≤100 ms, cold ≤250 ms, first visible frame ≤1 s; hold drift ≤0.1 source px, feasible target ≤0.5 source px, no zoom overshoot; generated cue error ≤1 ms, A/V within one frame; memory target <700 MB, baseline export ≥3x real time. These are acceptance targets, not current results.
- Environment: local tool host is Linux x86_64 with Swift 6.2.1, no Xcode or macOS GUI; GitHub network DNS unavailable locally. GitHub connector can read/write; existing PR workflow runs macos-15. CI is not a substitute for a real interactive Mac session. No fake screenshots, synthetic footage presented as real, or unchecked evidence marked complete.
- Each checkbox requires a one-line evidence note; run affected build/typecheck/runtime checks after code changes. If a gate fails, fix and rerun before marking it. Additional discovered work is recorded as nested substeps without renumbering the original 201. Keep main unchanged, use draft PR until proof complete. No merge.
- Current audit is targeted, not a full line-by-line review. Prior source inspection: EditorModel playback waits for full mix beyond initial window; PreviewView awaits FrameSource decode; Director has distinct stop/editor planning paths; camera/crop baked at 480 Hz; keyboard cues only keyDown and pack only downSlice; artwork and resource packaging remain tracked. These are code findings, not measured runtime root causes.

## 1. Understand and map the repository

1. [x] Pin main SHA and create isolated reconstruction branch. — Pinned main ba23409789904df4d6db2ddb33567ad6439d6cf9; isolated rebuild/lumen-2-core created.
2. [x] Inventory tracked sources, tests, resources and CI; map package targets. — Recursive Git tree inspected; 200 Swift source files, 127 Swift test files, macos-15 PR CI, package targets mapped.
3. [ ] Read every first-party Swift source file, including control and CLI callers; record coverage.
4. [ ] Read all tests and classify independent behavior assertions versus implementation-specific assertions.
5. [ ] Read repository policies, architecture documents and prior incident reports; reconcile contradictions.
6. [ ] Trace LumenCapture/Capture.swift and Session.swift from prepare through finalize.
7. [ ] Trace Input.swift, ViewportRecorder.swift and clock conversion; identify key-up and secure-input evidence.
8. [ ] Trace audio capture formats, offsets, gaps and pause handling.
9. [ ] Map LumenAudio/DSP.swift, Studio.swift, DeepFilterNet.swift and ProcessedVoice.swift.
10. [ ] Map Mixer.swift, AudioMapped.swift, TypingPacks.swift, TypingSampler.swift and SFX.swift.
11. [ ] Inspect both copies of Mechvibes configuration, timings, assets and upstream licensing.
12. [ ] Trace ProjectSession.swift open, audio readiness, revision watcher and save lifecycle.
13. [ ] Trace EditorModel.swift transport, derive, analysis, undo and background tasks.
14. [ ] Trace PreviewView.swift, FrameSource.swift and renderer presentation deadlines.
15. [ ] Trace Director.swift, Planner.swift, Camera.swift, Cursor.swift and crop/focus paths.
16. [ ] Map LumenAnalysis, LumenSpeech, captions, transcript cuts and privacy evidence.
17. [ ] Trace Renderer.swift, shaders, upscaling, webcam and canvas transforms.
18. [ ] Inventory wallpaper manifests, canvas presets, sounds, model binaries and make-app packaging.
19. [ ] Map LumenProject persisted schema, migrations, timeline commands and all MCP/CLI consumers.
20. [ ] Capture baseline build/test/profile/recording evidence or explicitly record unavailable evidence; finalize dependency map.

## 2A. Implement audio foundation

21. [ ] Define audio source descriptor with sample rate, channels, PTS and host offset.
22. [ ] Implement bounded PCM reader and persistent sample-rate conversion.
23. [ ] Handle timestamp gaps and overlaps without silently shifting media.
24. [ ] Implement disk-backed chunked enhanced-voice writer with atomic completion.
25. [ ] Verify DeepFilterNet3 format, model availability, state continuity and latency compensation.
26. [ ] Implement one studio voice chain with high-pass, denoise and conservative adaptive dynamics.
27. [ ] Implement EQ/de-essing with bypass for inappropriate speech spectra.
28. [ ] Implement chunk-boundary continuity and end-of-stream flush.
29. [ ] Implement loudness measurement and true-peak limiting with −14 LUFS default.
30. [ ] Implement explicit raw-audio fallback and honest processing status.

## 2B. Implement sound engine

31. [ ] Define typed sound cue with press/release, event ID and source timestamp.
32. [ ] Decode Mechvibes v2 key-down and key-up ranges independently.
33. [ ] Map physical macOS virtual keycodes and left/right modifiers correctly.
34. [ ] Align sample attacks, normalize format and cache immutable sample data.
35. [ ] Define explicit class-based fallback for unsupported physical keys.
36. [ ] Capture physical key-up and modifier transitions; ignore OS repeats as new physical presses.
37. [ ] Suppress sensitive key identities and shortcut cues during secure input.
38. [ ] Generate deterministic per-event variation, gain and light panning.
39. [ ] Schedule overlapping key sounds and click sounds at exact mapped sample indices.
40. [ ] Restore licensed mouse/touch assets; preserve attribution and voice-aware SFX level.

## 2C. Implement audio mixer and transport

41. [ ] Define immutable audio edit snapshot with independent revision and cache key.
42. [ ] Implement arbitrary-position windowed mix of source mic, system, music and SFX.
43. [ ] Implement bounded output PCM cache and seek-driven prefetch.
44. [ ] Apply non-destructive cut and speed mappings to audio and cues.
45. [ ] Implement click-free splice and music-bed looping with short crossfades.
46. [ ] Implement speech-aware music/SFX ducking without changing source tracks.
47. [ ] Implement AVAudioEngine playback with bounded preloaded windows.
48. [ ] Implement shared host-clock transport and output-latency compensation.
49. [ ] Implement aligned raw-to-enhanced crossfade, rejecting stale results.
50. [ ] Connect audio mixer to preview and export without blocking on full-program mixing.

## 2D. Implement video decode and Studio playback

51. [ ] Define timestamped decoded frame and explicit ownership lifetime.
52. [ ] Implement serial video decoder worker decoupled from display ticks.
53. [ ] Implement bounded video frame queue with latest-seek generation cancellation.
54. [ ] Use hardware-assisted decode where supported; log fallback and failures.
55. [ ] Implement PTS-aware frame selection for variable-frame-rate and held source frames.
56. [ ] Handle reverse seek, far-forward seek, cuts and clip changes without unbounded decoding.
57. [ ] Implement independent webcam decoder with bounded resource budget.
58. [ ] Implement display-linked scheduler consuming only ready frames.
59. [ ] Publish lightweight playhead UI state without rebuilding the timeline view per frame.
60. [ ] Integrate transport start/pause/seek with synchronized audio and visible buffering state.

## 2E. Implement authoritative project and intent

61. [ ] Define source-time edit model and deterministic source/output mapping.
62. [ ] Separate user intent, source metadata and derived-track snapshots.
63. [ ] Define stable IDs and suppression rules for automatic edits.
64. [ ] Implement transactional timeline mutations and targeted invalidation.
65. [ ] Implement ordered event normalization and focus evidence provenance.
66. [ ] Build one click/typing/scroll/application-switch intent analyzer.
67. [ ] Group nearby interactions into stable focus events without cursor wandering zooms.
68. [ ] Resolve typed field focus from verified AX/visual evidence; never invent a field.
69. [ ] Implement asynchronous analysis enrichment with bounded work and stale-result rejection.
70. [ ] Publish one authoritative derived plan and preserve manual overrides.

## 2F. Implement camera, zoom and crop

71. [ ] Define analytic motion segments with position, log scale and boundary derivatives.
72. [ ] Implement quintic stationary transitions and boundary-matched interrupted motion.
73. [ ] Implement bounded target framing with explicit feasible anchor and scale constraints.
74. [ ] Implement automatic zoom anticipation, stable typing holds and exact exit.
75. [ ] Implement manual Classic and Loupe zoom with stable timeline IDs and edit commands.
76. [ ] Implement crop state machine using verified browser viewport geometry.
77. [ ] Reveal chrome before address-bar/control interaction and focus actual typing target.
78. [ ] Restore content-only crop after release; handle unknown viewport with full frame.
79. [ ] Implement unified crop/zoom/source/canvas transform and inverse mapping.
80. [ ] Ensure aspect ratio changes reframe without stretching or camera drift.

## 2G. Implement cursor, effects and shortcuts

81. [ ] Implement timestamped cursor position and shape track.
82. [ ] Implement one configurable cursor smoother with Smooth, Medium, Rapid and None.
83. [ ] Preserve click position and timing through smoothing and coordinate conversion.
84. [ ] Implement idle hide/reappear with deterministic fade and optional loop closure.
85. [ ] Implement cursor skin resolution, size and hotspot mapping.
86. [ ] Implement localized click ripple with continuous expansion and fade.
87. [ ] Implement bounded motion blur based on actual camera/cursor velocity.
88. [ ] Build keyboard shortcut event classifier for supported modifier combinations.
89. [ ] Implement cached native-symbol overlay, 180 ms entry, 3.22 s hold and 600 ms exit.
90. [ ] Integrate overlays with safe margins, crop, cuts, export and secure-input suppression.

## 2H. Implement shared rendering and visual restoration

91. [ ] Implement immutable render snapshot and one pure frame evaluation contract.
92. [ ] Build Metal compositor for background, content, cursor and overlays.
93. [ ] Implement pooled textures and pixel buffers with bounded in-flight ownership.
94. [ ] Implement correct color conversion, orientation and aspect-preserving sampling.
95. [ ] Restore system wallpaper and bundled painting resource resolution.
96. [ ] Restore gradients, custom image import, opacity and blur.
97. [ ] Restore canvas presets, frame, corner radius, padding, shadow and insets.
98. [ ] Persist imported assets into project bundles and restore after reopen.
99. [ ] Implement separate preview and export resource ownership with shared semantics.
100. [ ] Replace old upscaler with optional measured high-quality scaling outside critical playback.

## 2I. Implement camera layouts and local intelligence

101. [ ] Implement screen-only, overlay, split, fullscreen-camera and cutout layouts.
102. [ ] Implement stable focus-aware webcam placement with feasible-target avoidance.
103. [ ] Implement local face tracking and timestamped framing without per-frame inference.
104. [ ] Implement speech-aware webcam visibility with stable transitions.
105. [ ] Implement on-device person segmentation and cached mask retrieval.
106. [ ] Integrate local speech recognition adapter with explicit readiness/errors.
107. [ ] Implement source-aligned words, captions and cached animated text.
108. [ ] Implement reviewable filler/silence suggestions and transcript-to-cut commands.
109. [ ] Implement privacy mask track with verified sensitive evidence and manual override.
110. [ ] Map all layouts, captions, masks and shortcuts for 16:9, 1:1 and 9:16.

## 2J. Implement capture recovery and export

111. [ ] Preserve display/window/area capture and existing permission flow.
112. [ ] Align microphone, screen, system audio, webcam and input clocks.
113. [ ] Implement consistent pause/resume mapping across tracks.
114. [ ] Implement recoverable media checkpoints around two-second intervals.
115. [ ] Recover interrupted projects without modifying originals or inventing missing media.
116. [ ] Preserve USB device capture and verified device mockup metadata.
117. [ ] Implement hardware-assisted export with shared frame evaluator and bounded writer.
118. [ ] Mux finalized audio and video with exact timestamps, frame count and duration.
119. [ ] Support 1080p/4K 30/60 FPS H.264/HEVC and supported transparency formats.
120. [ ] Implement cancellation, progress, failure cleanup and atomic successful export.

## 2K. Integrate compatibility and controls

121. [ ] Implement schema migration for prior projects and preserve raw media.
122. [ ] Preserve manual zoom IDs, cuts, settings, backgrounds and sound selections.
123. [ ] Reconnect existing TimelineStrip and related lanes to new backend without visual redesign.
124. [ ] Reconnect existing inspector bindings for restored functionality; defer visual redesign.
125. [ ] Preserve recording bar, waveform and reversible hide behavior.
126. [ ] Adapt existing LumenControl tools to authoritative edit commands.
127. [ ] Preserve MCP schema, permission gates, audit logs and revision conflict protection.
128. [ ] Preserve LumenActuator and CLI behavior through shared services.
129. [ ] Implement one resource resolver for installed app, checkout and project assets.
130. [ ] Add deterministic backend instrumentation for timing, queue depth, drops and analysis work.

## 3. Edit and refactor

131. [ ] Remove old voice-mode branching from active DSP while decoding legacy settings.
132. [ ] Remove obsolete full-recording mixer and condition-variable waits from playback.
133. [ ] Remove old arbitrary typing-sample fallback and key-down-only cue generation.
134. [ ] Remove old duplicate recording-stop and editor zoom planners.
135. [ ] Remove redundant 480 Hz baked camera and crop tracks where analytic replacement covers behavior.
136. [ ] Remove duplicate smoothing and legacy floating camera path.
137. [ ] Remove old crop transforms and inverse mappings from active renderer.
138. [ ] Remove old decoder-on-display-tick path and obsolete seek polling.
139. [ ] Remove obsolete render caches and upscaling path from active compositor.
140. [ ] Remove unnecessary whole-recording analysis jobs from open and playback.
141. [ ] Consolidate timeline invalidation by affected track and revision.
142. [ ] Consolidate save and external MCP edit conflict handling.
143. [ ] Consolidate source time and output time conversions.
144. [ ] Consolidate sound pack directories and ensure license files ship with assets.
145. [ ] Consolidate wallpaper and canvas resource lookup and fallback handling.
146. [ ] Remove unused imports, dependencies, dead settings and unreferenced old code.
147. [ ] Reconcile Package.swift target graph and tool dependencies.
148. [ ] Update architecture documentation and migration notes to match actual code.
149. [ ] Review source diff for unrelated UI changes and accidental feature removal.
150. [ ] Confirm exactly one active implementation for each replaced subsystem.

## 4. Validate build and static correctness

151. [ ] Validate plan numbering and retain original plan history.
152. [ ] Run swift package dump-package and verify target graph.
153. [ ] Run swift build on macOS 15 Apple Silicon; capture full output.
154. [ ] Run Swift 6 typechecking for all active targets.
155. [ ] Run configured lint or documented repository static checks; capture output.
156. [ ] Build and link Metal shaders with Xcode toolchain.
157. [ ] Run swift test --no-parallel and capture output.
158. [ ] Build release via Tools/make-app.sh and capture output.
159. [ ] Verify packaged code signature and bundle identity.
160. [ ] Audit packaged wallpapers, cursor assets, audio files, licenses, models and shaders.
161. [ ] Launch actual release app with required permissions and capture launch evidence.
162. [ ] Resolve all build, typecheck, lint and packaging failures; rerun affected checks.

## 5. Test unit, integration and real runtime

163. [ ] Test PCM format conversion, timestamp gap repair and chunk continuity.
164. [ ] Test neural latency compensation, loudness, true peak and speech preservation.
165. [ ] Test key-down/up sample mapping, modifiers, repeat handling and secure suppression.
166. [ ] Test sample-accurate cue scheduling, overlaps and cut/speed mapping.
167. [ ] Test arbitrary-position audio window, seek, cancellation and crossfade.
168. [ ] Test video frame selection, decoder cancellation and queue bounds.
169. [ ] Test deterministic intent and stable manual edit preservation.
170. [ ] Test camera monotonicity, endpoint accuracy, zero hold drift and retarget continuity.
171. [ ] Test browser crop/reveal with real Chrome recordings and verified AX geometry.
172. [ ] Test field focus during real VS Code and Terminal typing.
173. [ ] Test cursor hotspots, all styles, motion blur and ripple alignment.
174. [ ] Test shortcut overlays for Command-Z, Command-C and multi-modifier combinations.
175. [ ] Test all restored wallpaper/canvas controls in packaged app and exported frames.
176. [ ] Test all webcam layouts, local cutout, face tracking and silence visibility.
177. [ ] Test aspect ratio changes and manual zoom edits via existing timeline UI.
178. [ ] Test captions, transcript sentence cuts, silence and filler edits with real speech.
179. [ ] Test capture pause/resume and crash recovery through actual forced termination.
180. [ ] Test USB recording with supported real device and mockup accuracy.
181. [ ] Test preview/export frame equivalence, audio mux, 1080p/4K outputs.
182. [ ] Test MCP permissions, schema, concurrent edits, record/edit/export and old projects.

## 6. Edge cases, errors and performance

183. [ ] Exercise zero-length, silent, missing-audio and audio-only source cases.
184. [ ] Exercise corrupted media, absent models, missing assets and permission denial.
185. [ ] Exercise rapid seek, play/pause, undo/redo and cancellation under concurrent analysis.
186. [ ] Exercise browser full screen, address bar, webpage input and unavailable AX evidence.
187. [ ] Exercise high-speed typing, held modifiers, repeated keys, overlapping sounds and secure fields.
188. [ ] Exercise near-edge targets, short clips, overlapping manual zoom and late interactions.
189. [ ] Exercise variable frame rate, imported clips, multiple displays and Retina scale changes.
190. [ ] Exercise low storage, interrupted export, interrupted recording and recovery.
191. [ ] Measure actual 60 Hz presentation for controlled 60-second 1080p workload; require zero drops.
192. [ ] Measure p99 presentation interval, warm/cold seek and first-frame latency.
193. [ ] Measure 30–60 minute memory stability and A/V drift on Apple Silicon.
194. [ ] Measure 1080p60 export throughput and compare output quality on defined fixtures.
195. [ ] Listen to real recordings with whisper, normal speech, fans and keyboard; document residual limitations.

## 7. Final audit and proof

196. [ ] Re-read mission and inspect final implementation against each original core feature.
197. [ ] Re-read all 201 steps and match each checked item to independently reproducible evidence.
198. [ ] Attach complete passing build, typecheck/lint and test logs for exact PR head.
199. [ ] Capture real running Studio screenshots and a short real screen recording of interaction and export.
200. [ ] Review final diff, PR CI status, migrations and MCP preservation; document all remaining risks.
201. [ ] Open or update unmerged PR with final evidence and mark complete only if every step is proven.

## Implementation log — 2026-11-25

User explicitly deferred testing and requested direct reconstruction. The 201 original evidence gates remain unchanged; code existence is not proof of successful build or runtime behavior.

- `1c2e38e`: independent physical keyboard down/up cues, deterministic fallback and modifier capture.
- `91cbfc0`: replacement finite-shot camera solver; removed 541 net lines of old camera implementation; browser reveal during typing enabled by default.
- `6dd49ba`: restored existing inspector canvas/wallpaper/webcam controls, project-local imported background, removed old upscale passes from active compositor. Standalone legacy upscale interfaces retained for compatibility.
- `c373516`: independent preview decode/presentation loops, latest-frame bounded queues, seek generations and capped 60 Hz scheduling.
- `0047d2d`: output-time shortcut events and native-symbol fading/blur overlay shared by renderer.
- `07a0be9`: bounded arbitrary-position raw audio windows, shared SFX scheduling, key bank cache, conservative voice-chain adjustments.
- `ea48c7a`: replaced full-mix transport wait and whole-tail PCM allocation with four-second audio queue, cancellable seek windows, generation checks and noninterrupting final-mix takeover.
- This commit: legacy music compatibility in provisional playback, trimmed keyboard cue filtering, clip/crop replan invalidation and undo/redo handling.

The larger planner/analysis/crop/export rebuild, standalone legacy code retirement, full asset-specific licensing audit, and physical Mac validation are incomplete. The existing offline final mastering path still operates on the whole program; only the preview scheduling and seek path are bounded. Preview raw audio may differ from mastered export until the final program becomes available. No build or tests were executed in this implementation pass, per user request. Main remains unchanged; PR #31 remains draft and unmerged.

## Validation re-opened — 2026-11-25

The user requested validation of the entire backend, not another camera-only rewrite. The preceding implementation is partial, and prior evidence requirements are active again. For commit `9bdfce3`, Swift verification run [462](https://github.com/duggal1/lumen/actions/runs/45569056429) reported successful Metal compiler check and debug build; unit/integration tests were still running when inspected. These results do not apply to the subsequent commit.

### Cross-subsystem findings and repair evidence

- Auto-zoom: stop-time planning did not apply suppression; disabling auto zoom retained generated shots. Both entry points now respect suppression and manual-only mode. Added regressions; existing motion/accuracy tests remain authoritative.
- Editor: a visual edit could be overwritten by an in-flight complete timeline derive; cancelled audio invalidation could be lost. Restart pending derives on changed intent and carry pending audio invalidation across cancellation.
- Export: primary export could consume stale preview derivations; aspect variants ran synchronously on the UI actor. Export now derives all variants against one frozen input snapshot on a cancellable worker.
- Privacy: shortcut labels previously accepted unresolved AX slots; now require resolved nonsecure evidence. Known secure key presses and paired releases no longer produce per-key sounds. Raw key metadata and unknown-context privacy still require an explicit audit.
- Robustness: validate malformed sample slices and time-map input before numeric conversions; dense map remains memory-intensive and the 24-hour safety bound is not a supported performance claim.

### Remaining release gates (in execution order)

1. Run the existing full macOS suite without deleting or weakening failures. Resolve compiler, test, and packaging failures on the exact final SHA.
2. Auto zoom and crop: validate every existing timing, retarget, focus, manual override, browser typing and crop test. Measure real Chrome/Terminal/VS Code captures. Retain manual edits and deterministic IDs.
3. Audio: verify exact sample onset and physical edges, mute/gain/duck, cut/ramp and music-loop seams, seek/refill, processed takeover, missing devices, denoiser and whisper quality. Replace whole-program enhanced PCM with disk-backed bounded processing only after parity evidence.
4. Preview/renderer: verify source frame selection, latest-seek generation, drawable rejection, privacy masks, effects, captions, all canvas/layout controls and preview/export equivalence. Measure 60 Hz/drop/memory on M1 8 GB.
5. Capture/recovery: prove display/window/area, pause/resume, device clocks, USB and forced-kill recovery using real media; verify originals are intact.
6. Export: prove cancellation, destination preservation, output frame/audio timestamps, H.264/HEVC/GIF/alpha support, aspect variants and throughput. Inspect real outputs, not only headless tests.
7. Project/MCP/CLI: test migrations, external revisions, concurrent edits, undo/redo, permissions, all tool contracts and packaged assets/licenses. Delete legacy paths only after equivalent behavior is proven.
8. Record exact SHA, logs, measurements, real runtime evidence and residual limitations. Keep draft and unmerged until the evidence passes.

No claim of flawless behavior or completion is made. The original 201-step checklist is retained; implementation-only steps are not marked verified.

Additional audit repairs: Exporter now propagates cancellation into its mixer, reports reader/encoder failures rather than silently dropping audio, and stages GIF files before replacing the destination. ProjectSession now publishes analysis evidence only while holding the matching generation lock, including the final result. These code changes are not yet validated by the new CI run. Multi-file export sidecar atomicity, real hardware capture/recovery, and long-recording mastering remain open.


## Continuation ledger — 2026-11-29

- Recovered and retained merged local-agent PR #79: custom cursor orientation, full-fill card, roundness, black pixel timeline, slower long re-aim, viewport fallback and neural preview microphone processing.
- Consolidated PR #77's parallel planner into the local agent's production planner. Explicit interactions only, anchored typing, no passive substitutions; normalize nested and outer AX timestamps across stop/editor/control. Preserve motion solver.
- Browser window recording preserves raw chrome, resolves the selected window rather than the foreground app, maps current origin/scale and confines AX lookup to the intended window. Existing recordings with empty viewport observations still need additional evidence.
- Prevent degraded neural output from poisoning model cache; invalidate previous entries, identify executable, stage and sign the helper, respect preview cleaning policy.
- Keep waveform columns contiguous and avoid fake missing-media signals. No general UI redesign.
- Native build, tests, screenshots, actual Chrome recording, M1 playback and listening remain unverified. No acceptance pass claimed; owner requested skipping tests.


## Core acceptance continuation — PR #81

- Causal typing: no backdating, no later-field relocation, bounded loss of evidence, secure fields excluded.
- Crop-aware planning on capture, editor and MCP; geometry and secure/host context invalidate the planning cache.
- Classic framing fills the canvas independently of optical depth with a quintic envelope; split and camera-only layouts retain their geometry. The Max zoom cap is optical.
- Capture stores Retina cursor logical size; shared raster and asymmetric PNG regression exercise the top-left contract.
- Canonical processed microphone mix is prepared off-main before transport; first playback may wait for processing rather than play raw audio. Persistent voice/mix cache still applies.
- Browser discovery retries accessibility activation, bounds traversal, checks window geometry and logs valid samples. No evidence means full source, not invented crop coordinates.
- Updated obsolete directional-gutter and Bayer assertions; added focus, clock, viewport, cursor and audio regression tests. Native CI and actual recordings remain acceptance requirements.
