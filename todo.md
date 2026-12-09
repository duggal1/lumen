# Lumen — open work

Rewritten 2026-12-09 in the markdown purge (baseline `f6e0c35`). Only items
verified still-open at HEAD are listed, each with evidence and the command or
artifact that would prove it done. Completed historical checklists and stale CI
claims were removed; git history is the record. Targets below are targets, not
results.

## Attention, typing, and visual activity (was Part 1)

- [ ] Replay held-out real recordings: hover-only delayed/remote tooltips, menus
  opening on hover, autonomous UI changes (loaders resolving, cards appearing),
  pointer stops/leaves near clicked controls. Evidence needed: annotated clips +
  false-shot count. Code: `Sources/LumenDirector/VisualAutofocus.swift`,
  `Sources/LumenDirector/VisualZoom.swift`. Verify: replay harness on real clips,
  0 shots on hover-only negative controls.
- [ ] Typing-focus replay across Safari, Chrome, VS Code, Terminal, Notes,
  TextEdit, custom web inputs: rapid typing, paste, wrap, backspace,
  autocomplete, stale/denied AX, secure fields (no typed characters stored or
  exposed). Code: `Sources/LumenCapture/Input.swift`,
  `Sources/LumenDirector/TypingFocus.swift`. Verify: per-app replay report with
  target-accuracy numbers (proposed gate ≥98% supported annotated cases).
- [ ] Calibrate remote-uncertainty guard, local suppression radius, confidence
  cutoff, and prolonged-animation abstention against positive/negative footage;
  publish precision/recall on labeled clips (proposed gates ≥95% / ≥90%).
  Verify: labeled-clip report, not unit tests alone.

## Camera motion and framing (was Part 2)

- [ ] Perceptual signoff of natural motion and dense-action handling on real
  clips (fast zoom-ins, retargeting, stale zoom-out), mixed displays, negative
  origins, portrait sources. Contract: `Docs/ZOOM-MOTION-PLAN.md`;
  code: `Sources/LumenDirector/Camera.swift`, `LiveCamera.swift`. Verify:
  frame-by-frame traces + reviewed videos; overshoot ≤1% of intended
  magnification change (proposed gate).
- [ ] Verify classic + loupe zoom, manual region/duration/intensity,
  disable/remove, undo/redo, reopen, and that automatic replan preserves manual
  edits across 16:9 / 1:1 / 9:16. Code: `Sources/LumenProject/Commands.swift`
  (`addLoupe`, `setZoomScale`, `deleteZoom`).

## Sound and voice (was Part 3)

- [ ] Listening acceptance: keyboard bursts, Fresh + retro mouse tones,
  Orange Deluxe private (personal-use, never committed) install on a user's
  own Mac, quiet/AirPods/fan/clipped mic voice before/after. Code:
  `Sources/LumenAudio/{KeySoundEngine,Mixer,Studio,ProcessedVoice}.swift`;
  licences: `Resources/Sounds/LICENSES.md`. Verify: dated listening notes +
  onset error measurement (proposed gate p95 ≤20 ms on real recordings).
- [ ] Voice corpus acceptance for the single automatic studio policy
  (clean/noisy/short input, speech identity preserved, no silence boost).
  Code: `Sources/LumenAudio/Studio.swift`, `DeepFilterNet.swift` (spectral
  fallback on model failure — never raw passthrough).

## Capture, layout, editing reliability (was Part 4)

- [ ] `FloatingGlass.swift`: panels must adapt to actual backdrop luminance
  (light backdrop → light glass), with hysteresis and Reduce Transparency /
  contrast honored. Code: `Sources/LumenUI/Floating/FloatingGlass.swift`.
  Verify: screenshots over light/dark/gradient/moving backgrounds.
- [ ] Layout proof on real recordings: screen-only, camera-only, split,
  overlay, cutout; webcam never obscures the active subject; caption-collision
  and shortcut-overlay placement across aspects. Code:
  `Sources/LumenDirector/Placement.swift`, `WebcamFraming.swift`.
- [ ] Capture fault proof: disconnect, low disk, sleep, pause/resume,
  cancel/finalize races; exact source selection with no substitution.
  Code: `Sources/LumenCapture/{Capture,Session}.swift`.
- [ ] Forced-termination recovery bound: actually kill the recorder mid-take
  and measure recovered media/loss. Mechanism exists (1 s fragments
  `Capture.swift`, journal checkpoint `Session.swift`); the bound is unmeasured.
- [ ] Device (iPhone/iPad) screen capture: **unsupported** — no public API path
  from a Mac app; `DeviceCapture.resolve` throws `screenCaptureUnsupported`
  (`Sources/LumenCapture/DeviceCapture.swift:42`). Stays blocked until Apple
  ships a supported path or a companion-app product decision is made. Never
  present Continuity Camera as device screen recording.

## Performance, export, release proof (was Part 5)

- [ ] Target-Mac proof run: `bash Tools/part5-proof.sh <40s-project.lumen> <out>`
  on M1/8 GB-class hardware — export timing, frame counts/timestamps,
  peak RSS, cadence. Stretch targets (not results): 40 s 1080p60 ≤5 s,
  4K60 ≥3× realtime, p99 frame ≤16.67 ms at 1080p60.
- [ ] Remaining pipeline items from the Part-05 slices: ordered prefetch,
  event-driven writer readiness, whole-program audio streaming, latest-request
  scrub scheduling. Verify: before/after measurements on the target Mac, not
  synthetic-only fixtures.
- [ ] Stress: 30–60 min recordings, memory pressure, repeated seek/edit/cancel,
  interrupted writes. Then fresh full-suite evidence at the release HEAD
  (`make verify`, recorded per `Docs/validation.md` evidence rules).

## Agent platform follow-ups (extracted from deleted plan sets)

- [ ] Bind durable job receipts to the authenticated MCP client, including
  composite child exports; reject cross-client reads/cancellation; add restart
  ownership regression. Source: former autonomy plan set (git history); journal in
  `Sources/LumenControl/AgentJobJournal.swift`.
- [ ] Backend remainders (former backend plan set): uncooperative
  cancel/decode deadlines, transactional sidecar publication, codec/color
  proof, UI close/quit save flush, Studio/MCP caption-sidecar integration,
  seek-latency/memory profiling on a real Mac. Sparse `TimeMap` replacement
  stays unwired until parity + hardware proof (see `Docs/Decisions.md`).

## Documentation-purge tickets (created by A01, owned by code tracks)

- [ ] Update stale comments referencing audits deleted in the markdown purge:
  `Tests/LumenTests/CinematicRender3DGPUTests.swift:152` (rebuild forensics §3.3)
  and `Tests/LumenTests/BackendFixTests.swift:79` (audio RCA note). Deleted text
  is in git history.
- [ ] Remove stale Unsplash mentions in Swift comments:
  `Sources/LumenProject/Models.swift:51`, `Sources/LumenRender/Renderer.swift:486`
  (`PhotoBackground.swift` does not exist).
- [ ] Non-markdown artifacts remain under `Docs/Verification/` (JSON/log/txt
  run outputs): asset-track decision — delete or regenerate, with loaders checked.
- [ ] Single-file agent documentation: `Docs/VIDEO-EDIT-API.md` and
  `Docs/AGENT-MCP-EDITING.md` are both read and asserted by
  `Tests/LumenTests/MCPContractTests.swift`; merging them into one file requires
  a test change (out of A01's no-Swift slice).
