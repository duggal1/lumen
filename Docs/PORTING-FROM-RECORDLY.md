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

## Zoom-judgment rows (A03)

Recordly HEAD for all rows in this file unless a row says otherwise:
`36747d7ab60585644a2ef4215904d98537865e9f`
(`git -C ~/side-projects/Recordly rev-parse HEAD`, verified 2026-12-09).

| Recordly source (path @ HEAD) | Behaviour extracted | Lumen target | Equivalence tests | Licence treatment |
|---|---|---|---|---|
| `src/components/video-editor/timeline/zoomSuggestionUtils.ts` — `buildInteractionZoomSuggestions`, `buildClickClusters`, `CLICK_CLUSTER_MERGE_GAP_MS=2500`, `AUTO_ZOOM_LEAD_IN_MS=1000` | Explicit clicks only; clusters merge while gap-from-release ≤2500 ms; block lead-in `max(1000 ms, entry)`; hold until `max(lastClick+zoomIn, release)`; exit after hold; next cluster keeps its lead-in; strongest click owns focus | `Sources/LumenDirector/PlannerZoomSuggestions.swift` (`ZoomSuggestionEngine.suggest`) | `Tests/LumenTests/ZoomSuggestionEngineTests.swift`; mirror `Tools/zoomcorpus/metrics.py` | Clean-room reimplementation in seconds with ms-quantized block edges |
| same file — clip projection (`getClipSourceStartMs`/`getClipSourceEndMs`, per-clip groups) | Project each press into each kept clip by `(t-sourceStart)/speed`; a press entirely outside a kept interval yields nothing for that clip (never snapped); duplicated/reordered source projects independently | `ZoomSuggestionEngine.project` + per-clip groups; Lumen adapter: TimeMap kept intervals (cuts) in `Sources/LumenDirector/Planner.swift` | Engine tests: left-trimmed clip, speed=2, reorder+duplicate, outside-interval | Clean-room; Lumen TimeMap has no reorder/duplication, so kept-interval identity clips are the honest analogue (documented divergence) |
| same file — reserved spans | Cluster overlapping a reserved span anywhere in `[first, release]` is dropped; surviving blocks clamp to reserved edges | Engine `reservedSpans`; planner passes manual zooms (`avoid`) | Engine tests: clamp, whole-hold drop; integration test `manualZoomIsNeverOverriddenByAuto` | Clean-room |
| same file — statuses (`no-telemetry`, `no-interactions`, `no-slots`) | No telemetry or a lone non-click sample → `no-telemetry`; telemetry without explicit clicks → `no-interactions`; clusters consumed by reserved/bounds → `no-slots`; never fabricate | Engine `ZoomSuggestionStatus` + `telemetrySampleCount`/`singleNonClickSample` inputs | `statusesAreExplicitNeverFabricated` | Clean-room; Lumen caller supplies sample counts (engine input is presses, not raw telemetry) |
| `src/components/video-editor/videoPlayback/cursorPress.ts` — `getCursorPressIntervals` | Pair press with its release per button; release extends the interaction | `Sources/LumenDirector/Planner.swift` (`releaseByDownIndex`, primary button) | `pressReleaseExtendsHold`, `clusterGapMeasuredFromRelease` | Clean-room, adapted: **divergence** — Lumen does not adopt held-to-recording-end for unmatched downs (every Lumen down carries button 0; legacy pulse streams would become hold-to-end zooms) |
| `src/components/video-editor/timeline/core/zoomPresentation.ts` — `getZoomPresentationTiming` | Presentation timing as explicit entry/hold/exit inputs; lead-in floor dominates short entries | Engine parameters `entry`/`hold`/`exit`; planner passes `CameraParams.leadIn`/`hold`/`tail` | `entryLongerThanOneSecondExtendsLeadIn` | Clean-room; Recordly spring-settle transition durations intentionally not ported — Lumen's camera solver (separate track) owns rendered ramps |
| `src/components/video-editor/timeline/recordingZoomMarkers.ts` + Recordly live marker concept (Ctrl+Alt+Z) | Explicit live zoom-intent marker recorded with capture provenance; planner treats it as ground truth | Existing journal: `CaptureMarker` (`LumenCore`) → `markers.json` (`LumenProject`) → `DirectorMarker` → planner marker intents; new helper `Director.liveZoomMarker` in `Sources/LumenDirector/Director.swift` | `liveZoomMarkerIsGroundTruth` | Concept ported; capture-side hotkey emission is a patch request (LumenCapture not in A03 ownership — see A03 PR body) |
| `src/components/video-editor/timeline/cursorInteractionCandidates.ts` — dwell heuristics | Dwell/hover-derived candidates exist upstream but suggestion building filters to `source === "explicit"` | Not ported. Lumen hard rule: hover/dwell alone never creates an intent (planner + `VisualAutofocus` hover guard) | Engine uses explicit presses only; `hoverAloneNeverZoomsEndToEnd`, `hoverOnlyScenariosProduceNoZoom` | Deliberate skip recorded (plan §3.5/§5.3: Recordly click-only is the floor, not the ceiling) |

## Notes

- Suggestion-block lead-in (1 s) is a timeline-intent layer. Lumen zoom
  segments are stored event-anchored (`start` == action time) and the
  camera solver owns the rendered ramp (`CameraParams.leadIn`, capped for
  clicks by the solver track). The two layers are reported separately in
  the A03 harness; conflating them would be a false claim.
- Framing: Recordly suggestions carry a focus point. Lumen framing
  (element rects, letterbox/crop-aware `CropSpace.baseView` with the
  canvas aspect) already lives in the planner's scale/focus choices and
  is reused unchanged; the engine therefore carries focus points only.
- Spatial split: Recordly clusters are spatial-blind. Lumen's planner
  passes `spatialSplit: 0.35` (normalized) so a rapid distant click
  re-aims instead of being absorbed — an intentional exceed-the-floor
  divergence (plan §5.3), tested in `spatialSplitReaimsDistantRapidClick`.
