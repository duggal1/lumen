# Porting ledger — Recordly → Lumen

Clean-room reimplementation (plan.md §2.2): formulas, constants and behaviour
reimplemented idiomatically in Swift; Recordly code used as reference and
test-vector oracle only. No bulk verbatim copy. Recordly source (read-only):
`~/side-projects/Recordly`, HEAD `36747d7ab60585644a2ef4215904d98537865e9f`
("Merge pull request #1415 from webadderallorg/codex/refresh-recording-browser-tests").

| Recordly path + HEAD | Algorithm / behaviour extracted | Lumen target | Equivalence tests |
|---|---|---|---|
| `36747d7a…` `src/components/video-editor/videoPlayback/motionSmoothing.ts` :74-219 | Closed-form under/critical/over-damped oscillator; carried velocity on retarget; overshoot guard for ζ≥1; epsilon rest-snap | `Sources/LumenCore/AnalyticSpring.swift` (`AnalyticSpring.evaluate`, `AnalyticSpringState.step`); legacy `springStep`/`Spring3` in `Core.swift` now evaluate through the ζ=1 branch bit-identically | `Tests/LumenTests/AnalyticSpringPortTests.swift`: independent sin/cos + sinh/cosh recomputation all regimes; analytic velocity = derivative; semigroup stepping; legacy bit-identity (500 vectors) |
| `36747d7a…` `motionSmoothing.ts` :221-338 + `cursorMotionPresets.ts` (cinematic detection) | Cursor smoothing→spring bands (0 / legacy ≤0.5 / extended ≤2, stiffness boost 1.12); zoom smoothness 0-1→0-2 mapping (k=100/scaled, c=21, m=scaled); cursor-cinematic mass×1.6 & damping×1.6; zoom-cinematic mass×1.6 & damping×√1.6 (ζ preserved); tuning multipliers clamped [0.25,3] | `AnalyticSpringConfig.cursor(smoothing:tuning:cinematic:)` / `.zoomCamera(smoothness:tuning:cinematic:)` / `.cinematicPreservingDampingRatio` in `AnalyticSpring.swift` | Same file: factory parameter tables (band edges, ζ=1.05 zoom, cinematic ζ preservation & ω0 scaling, multiplier clamping) |
| `36747d7a…` `motionSmoothing.ts` `clampDeltaMs` + plan §3.3/§5.1 seek law | dt>100ms / non-finite dt = discontinuity, never invented motion (reference zoomTransform resets blur there; its spring clamps dt to ≤80ms — Lumen snaps to target instead, documented deviation) | `AnalyticSpringState.step` discontinuity reset; `CameraMotionBlur.analyze` returns nil | `seekDiscontinuityResetsInsteadOfInventingMotion`, `blurDiscontinuityAndDisabledAmountReturnNil` |
| `36747d7a…` `src/components/video-editor/videoPlayback/cameraMotionBlur.ts` (whole) + `zoomTransform.ts` :215-293 + `types.ts` DEFAULT_ZOOM_MOTION_BLUR_TUNING | Transform quad vs Δt: move/zoom classification by velocity thresholds & size-vs-move dominance; directional blur (pan shutter ×3, kernel 13, offset −mag/32, min magnitude 0.01); radial zoom strength (×4, diagonal ratio); zoom-centre inference by corner-motion line intersection; 100ms discontinuity reset | `Sources/LumenCore/CameraMotionBlur.swift` (pure analysis; NOT yet wired into `LumenRender/Renderer.swift` — shutter sub-frame accumulation already covers perceptual blur; follow-up spec in PR #A02) | `Tests/LumenTests/CameraMotionBlurPortTests.swift`: reference-suite vectors (pan routing both signs/scales, off-centre zoom centre (0,0), 9/10/11px dominance boundary, threshold fallbacks, exact (180,36)/(360,72) pan exposure, discontinuity nil, in/out symmetry) |
| `36747d7a…` `src/components/video-editor/videoPlayback/cursorFollowCamera.ts` | Persistent camera centre + inner safe-zone (snap ratio 0.25) recentering while zoomed; zoom-out freeze; backwards-seek reinit | Already present in refined form: `Sources/LumenDirector/SafeZoneTarget.swift` + `CameraSolver.safeZoneTrack` (source-pixel hold, crop-aware). Recordly's state machine NOT ported — Lumen's bake-time equivalent preserved (§6); follow-camera spring steps now evaluate through the analytic core via `springStep` | Existing `SafeZoneTargetTests`, `CameraAccuracyTests`; no new behaviour claimed |

Deliberately NOT ported (plan §3.7, §5.2): cursor sway/idle oscillation and
any ambient drift; `panResponsePerSecond`/`zoomResponsePerSecond`/
`zoomSafeZoneRadiusPx` tuning fields (they drive the reference's temporal
filter smoothing, which has no consumer in Lumen's shutter model).

Licence treatment for all rows: clean-room reimplementation of formulas and
constants (not copyrightable expression); no Recordly source text copied.
