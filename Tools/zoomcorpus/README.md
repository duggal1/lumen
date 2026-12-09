# Tools/zoomcorpus — zoom-judgment measurement harness (A03)

Synthetic corpus + metrics for Lumen zoom judgment (plan §5.3). **Synthetic
data only — UNVERIFIED-ON-REAL-FOOTAGE.** No number here is a real-recording
gate. Real held-out footage with human labels does not yet exist in this
repo; when it does, it replaces this corpus for gate purposes (media stays
out of git; hashes/labels in-repo per plan §5.3).

## Pieces

- `Tests/LumenTests/ZoomCorpusFixtures.swift` — 15 deterministic synthetic
  scenarios (click clusters, typing bursts with AX field and with pixel
  traces, hover/read stretches, mixed click+typing+marker, cut/duplicate/
  hostile streams, hover-associated visual change), each with labelled
  ground-truth regions and reading spans. Six scenarios are the held-out
  split (`heldOutNames`): tuning against them is forbidden; gates are
  reported on them separately.
- `Tests/LumenTests/ZoomJudgmentMetricsTests.swift` — harness measuring
  Director-segment layer metrics (precision / recall / false-zoom-during-
  reading / segment arrival-lead error) and printing dev + held-out tables.
- `Tests/LumenTests/ZoomSuggestionEngineTests.swift` — clean-room port
  vectors for the suggestion engine (Recordly behaviour shapes).
- `Tests/LumenTests/ZoomPlannerIntegrationTests.swift` — integration
  acceptance incl. supervisor floors on the synthetic held-out split and
  the §5.4 supremacy / hover hard-rule tests.
- `metrics.py` (this directory) — build-free Python mirror of the
  suggestion engine. Validates every Swift engine test vector's arithmetic
  and reports engine-layer (click-GT subset) metrics. It is a mirror, not
  the Swift planner; Director-segment numbers come from the Swift harness.

## Run

Build-free mirror:

```
python3 Tools/zoomcorpus/metrics.py
```

Authoritative Swift harness (needs the one-build slot; -j 4 max):

```
swift test --filter "ZoomJudgmentMetricsTests|ZoomSuggestionEngineTests|ZoomPlannerIntegrationTests" -j 4
```

## Metric definitions

Matching: a prediction matches a ground-truth region when it overlaps
`[actionStart - 1.05 s, actionEnd]` and (for fixed/element focus) its focus
is within 0.20 normalized units of the labelled focus. `.follow` segments
match on overlap alone. Each prediction matches at most one region.

- precision = matched predictions / total predictions
- recall = matched ground truth / total ground truth
- false-zoom-during-hover = predicted zoom seconds inside labelled reading
  spans; reported as rate and as max sustained overlap (gate: none > 2 s)
- lead-in: suggestion layer ideal is a 1.0 s block lead-in
  (`|actionStart - blockStart - 1.0|`); segment layer is event-anchored by
  Lumen convention (ideal `|actionStart - segment.start| = 0`, rendered
  ramp owned by the camera solver). Layers are never conflated.

## Gates (supervisor-approved floors)

Precision ≥ 0.90 and recall ≥ 0.85 on held-out corpus; zero sustained
(> 2 s) false zooms during reading stretches. On this synthetic corpus
these are regression floors only — **UNVERIFIED-ON-REAL-FOOTAGE**.
