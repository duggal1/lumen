#!/usr/bin/env python3
"""Build-free mirror of ZoomSuggestionEngine (PlannerZoomSuggestions.swift)
plus engine-layer metrics on the synthetic corpus scenarios that are pure
click streams. This validates the arithmetic behind the Swift test vectors
without a build. It is NOT the Swift planner: Director-segment metrics are
measured authoritatively by Tests/LumenTests/ZoomJudgmentMetricsTests.swift
(run by the supervisor; see README.md in this directory).

SYNTHETIC DATA ONLY. No real-footage accuracy claim may be drawn from this.
"""
import math, sys

GAP = 2.5        # clickClusterMergeGap, seconds
LEAD_FLOOR = 1.0 # autoZoomLeadInFloor, seconds

def floor_ms(v): return math.floor(v * 1000) / 1000
def ceil_ms(v): return math.ceil(v * 1000) / 1000

def project(click, clip):
    c, r = click["center"], max(click["release"], click["center"])
    ss, se, sp = clip["sourceStart"], clip["sourceEnd"], clip["speed"]
    if c >= se or r < ss or (r == ss and c < ss):
        return None
    sp = sp if (math.isfinite(sp) and sp > 0) else 1
    return {
        "center": clip["timelineStart"] + (max(c, ss) - ss) / sp,
        "release": clip["timelineStart"] + (min(r, se) - ss) / sp,
        "focusX": click["focusX"], "focusY": click["focusY"],
        "strength": click.get("strength", 900),
    }

def suggest(clicks, total, clips=None, reserved=(), entry=0.2, hold=0.2, exit_=0.286,
            spatial_split=None):
    if not (math.isfinite(total) and total > 0):
        return ("no-slots", [])
    finite = [c for c in clicks if all(math.isfinite(c[k]) for k in ("center", "release", "focusX", "focusY"))]
    if not finite:
        return ("no-interactions", [])
    placements = clips or [{"timelineStart": 0, "timelineEnd": total, "sourceStart": 0, "sourceEnd": total, "speed": 1}]
    placements = sorted(placements, key=lambda c: c["timelineStart"])
    groups = []
    for clip in placements:
        proj = [p for p in (project(c, clip) for c in finite) if p]
        groups.append((proj, max(0, clip["timelineStart"]), min(total, clip["timelineEnd"])))
    if not any(g[0] for g in groups):
        return ("no-interactions", [])
    lead = max(LEAD_FLOOR, entry if entry and math.isfinite(entry) and entry > 0 else 0)
    out = []
    for proj, gs, ge in groups:
        clusters = []
        for click in sorted(proj, key=lambda c: c["center"]):
            rel = max(click["release"], click["center"])
            split_space = spatial_split is not None and clusters and math.hypot(
                click["focusX"] - clusters[-1]["lastFX"], click["focusY"] - clusters[-1]["lastFY"]) > spatial_split
            if clusters and not split_space and click["center"] - clusters[-1]["release"] <= GAP:
                cl = clusters[-1]
                cl["last"] = click["center"]; cl["release"] = max(cl["release"], rel)
                cl["lastFX"], cl["lastFY"] = click["focusX"], click["focusY"]
                if click["strength"] > cl["strongest"]["strength"]:
                    cl["strongest"] = click
            else:
                clusters.append({"first": click["center"], "last": click["center"], "release": rel,
                                 "strongest": click, "lastFX": click["focusX"], "lastFY": click["focusY"]})
        clusters = [cl for cl in clusters if not any(cl["first"] < e and cl["release"] >= s for s, e in reserved)]
        for i, cl in enumerate(clusters):
            hold_until = max(cl["last"] + hold, cl["release"])
            start = max(gs, floor_ms(cl["first"] - lead), out[-1]["end"] if out else 0)
            end = min(ge, ceil_ms(hold_until + exit_))
            for s, e in reserved:
                if e <= cl["first"]: start = max(start, e)
                if s > cl["release"]: end = min(end, s)
            if i + 1 < len(clusters):
                end = min(end, max(cl["release"], floor_ms(clusters[i + 1]["first"] - lead)))
            start, end = ceil_ms(start), floor_ms(end)
            if end > start:
                out.append({"start": start, "end": end,
                            "focusX": cl["strongest"]["focusX"], "focusY": cl["strongest"]["focusY"],
                            "first": cl["first"], "last": cl["last"], "release": cl["release"]})
    out.sort(key=lambda s: s["start"])
    return ("ok", out) if out else ("no-slots", [])

def C(t, x=0.5, y=0.5, release=None, strength=900):
    return {"center": t, "release": t if release is None else release, "focusX": x, "focusY": y, "strength": strength}

def approx(a, b): return abs(a - b) < 1e-9

def check_vectors():
    fails = []
    def expect(name, cond):
        if not cond: fails.append(name)
    # single click, 1 s lead-in
    st, s = suggest([C(5)], 30)
    expect("single", st == "ok" and s[0]["start"] == 4.0 and approx(s[0]["end"], 5.486))
    # entry extends lead
    st, s = suggest([C(5)], 30, entry=1.3)
    expect("entry-lead", approx(s[0]["start"], 3.7))
    # merge / split / chain
    st, s = suggest([C(4), C(6.499)], 30); expect("merge", len(s) == 1 and approx(s[0]["end"], 6.985))
    st, s = suggest([C(3), C(5.501)], 30); expect("split", len(s) == 2 and approx(s[1]["start"], 4.501))
    st, s = suggest([C(0), C(2), C(4)], 30); expect("chain", len(s) == 1 and s[0]["start"] == 0 and approx(s[0]["end"], 4.486))
    # long hold
    st, s = suggest([C(2, release=14)], 30); expect("hold", approx(s[0]["end"], 14.286))
    # reserved clamp / drop (raw end 5.486 clamps to the 5.4 span start)
    st, s = suggest([C(5)], 30, reserved=[(4, 4.5), (5.4, 5.6)])
    expect("reserved-clamp", approx(s[0]["start"], 4.5) and approx(s[0]["end"], 5.4))
    st, s = suggest([C(5)], 30, reserved=[(4, 6)]); expect("reserved-drop", st == "no-slots")
    st, s = suggest([C(2, release=14)], 30, reserved=[(10, 11)]); expect("reserved-hold-drop", st == "no-slots")
    # trimmed clip (binary-clean numbers: projected centre exactly 2.0)
    clip = {"timelineStart": 0, "timelineEnd": 3.712, "sourceStart": 6.0, "sourceEnd": 9.7, "speed": 1}
    st, s = suggest([C(2), C(8, 0.6, 0.4), C(12)], 3.712, clips=[clip])
    expect("trim", len(s) == 1 and approx(s[0]["start"], 1.0) and approx(s[0]["end"], 2.486))
    # speed
    clip = {"timelineStart": 1, "timelineEnd": 5, "sourceStart": 4, "sourceEnd": 12, "speed": 2}
    st, s = suggest([C(8)], 5, clips=[clip]); expect("speed", approx(s[0]["start"], 2.0) and approx(s[0]["end"], 3.486))
    # reorder + duplicate
    clips = [
        {"timelineStart": 4, "timelineEnd": 6, "sourceStart": 8, "sourceEnd": 10, "speed": 1},
        {"timelineStart": 2, "timelineEnd": 4, "sourceStart": 2, "sourceEnd": 4, "speed": 1},
        {"timelineStart": 0, "timelineEnd": 2, "sourceStart": 8, "sourceEnd": 10, "speed": 1},
    ]
    st, s = suggest([C(3, 0.3, 0.5, 3.05), C(9, 0.7, 0.5, 9.05)], 6, clips=clips, exit_=1.0)
    expect("reorder", [o["focusX"] for o in s] == [0.7, 0.3, 0.7] and [o["start"] for o in s] == [0, 2, 4] and [o["end"] for o in s] == [2, 4, 6])
    # outside clip
    clip = {"timelineStart": 0, "timelineEnd": 3, "sourceStart": 3, "sourceEnd": 6, "speed": 1}
    st, s = suggest([C(1), C(6)], 3, clips=[clip]); expect("outside", st == "no-interactions")
    # spatial split
    st, s = suggest([C(5, 0.2, 0.5), C(6, 0.85, 0.65)], 30); expect("spatial-merged", len(s) == 1)
    st, s = suggest([C(5, 0.2, 0.5), C(6, 0.85, 0.65)], 30, spatial_split=0.35); expect("spatial-split", len(s) == 2)
    # duplicates
    st, s = suggest([C(5), C(5), C(5.016), C(5.033)], 30); expect("dup", len(s) == 1 and approx(s[0]["start"], 4.0))
    # boundaries
    st, s = suggest([C(0.2)], 1.0); expect("bounds", s[0]["start"] == 0 and s[0]["end"] <= 1.0)
    return fails

# Engine-layer corpus (click GT only; typing/marker GT are planner-layer).
# (name, duration, [(down, up, x, y)], [(actionStart, actionEnd, fx, fy)], held_out)
CORPUS = [
    ("singleClickCluster", 14, [(5.0,5.08,700,420),(5.4,5.48,712,428),(5.9,5.98,690,415)], [(5.0,5.9,700/1920,420/1080)], False),
    ("spacedDistantClicks", 30, [(4,4.08,300,300),(15,15.08,1600,800),(25,25.08,900,200)], [(4,4,300/1920,300/1080),(15,15,1600/1920,800/1080),(25,25,900/1920,200/1080)], True),
    ("longDragHold", 16, [(3,9.0,400,300)], [(3,9,400/1920,300/1080)], False),
    ("duplicateSubframeClicks", 10, [(5,5.08,700,400)], [(5,5.033,700/1920,400/1080)], True),
    ("rapidDistantPair", 18, [(5,5.08,300,400),(6.2,6.28,1650,700),(14,14.08,1650,700)], [(5,5,300/1920,400/1080),(6.2,6.2,1650/1920,700/1080),(14,14,1650/1920,700/1080)], True),
    ("clickThenRead", 18, [(3,3.08,600,400)], [(3,3,600/1920,400/1080)], True),
    ("cutSkipsClick", 14, [(5,5.08,600,400),(11,11.08,600,400)], [(5,5,600/1920,400/1080),(11,11,600/1920,400/1080)], False),
]

def engine_metrics(spatial_split):
    rows, tot_p = [], [0, 0, 0, 0]  # matchedP,totalP,matchedGT,totalGT
    lead_err = []
    for name, dur, presses, gts, held in CORPUS:
        clicks = [C(d, x/1920, y/1080, u) for d, u, x, y in presses]
        clips = None
        if name == "cutSkipsClick":
            clips = [{"timelineStart": 0, "timelineEnd": 6, "sourceStart": 0, "sourceEnd": 6, "speed": 1},
                     {"timelineStart": 6, "timelineEnd": 11, "sourceStart": 9, "sourceEnd": 14, "speed": 1}]
            # GT/preds compared in source space for this row is wrong clock; compare in output space below.
            gts_out = [(5, 5, 600/1920, 400/1080), (8, 8, 600/1920, 400/1080)]  # 5->5 out; 11->6+(11-9)=8 out
            gts_use = gts_out
        else:
            gts_use = gts
        st, preds = suggest(clicks, dur if name != "cutSkipsClick" else 11, clips=clips,
                            entry=0.45, hold=0.9, exit_=0.7, spatial_split=spatial_split)
        used, matched = set(), 0
        for (gs, ge, fx, fy) in gts_use:
            for i, p in enumerate(preds):
                if i in used: continue
                if p["start"] < ge + 0.05 and p["end"] > gs - 1.05 and math.hypot(p["focusX"]-fx, p["focusY"]-fy) <= 0.20:
                    used.add(i); matched += 1; lead_err.append(abs((gs - p["start"]) - 1.0)); break
        rows.append((name, held, st, len(preds), matched, len(gts_use)))
        tot_p[0] += matched; tot_p[1] += len(preds); tot_p[2] += matched; tot_p[3] += len(gts_use)
    p = tot_p[0]/tot_p[1] if tot_p[1] else 1.0
    r = tot_p[2]/tot_p[3] if tot_p[3] else 1.0
    mle = sum(lead_err)/len(lead_err) if lead_err else 0.0
    return rows, p, r, mle

if __name__ == "__main__":
    fails = check_vectors()
    print("engine-vector checks:", "ALL PASS" if not fails else f"FAIL {fails}")
    for label, split in [("recordly-faithful (no spatial split)", None), ("planner mode (spatial split 0.35)", 0.35)]:
        rows, p, r, mle = engine_metrics(split)
        print(f"\nENGINE-LAYER [{label}] synthetic-only (click GT subset)")
        for name, held, st, npred, matched, ngt in rows:
            print(f"  {name:26s} {'[held-out]' if held else '[dev]     '} status={st} pred={npred} matched={matched}/{ngt}")
        print(f"  TOTAL P={p:.3f} R={r:.3f} meanBlockLeadErrVs1.0={mle:.3f}s")
    sys.exit(1 if fails else 0)
