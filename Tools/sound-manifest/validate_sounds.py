#!/usr/bin/env python3
"""Completeness gate for Resources/Sounds (plan.md S9.2, Track 7).

Fails (exit 1) if ANY of these hold:
  * a mappable macOS keycode (TypingPackLoader.macToMechvibes in
    Sources/LumenAudio/TypingPacks.swift, plus Fn=63) has no keyboardMap entry,
    or its down file is missing / hash / byte-count / format mismatches manifest;
  * a recorded entry claims an up file that is missing, or a single-strike entry
    secretly carries a file (missing->silence must be explicit, never accidental);
  * a class-fallback up file is not a verified-release entry in legacy files[];
  * any legacy files[] entry's hash mismatches or its path lacks a LICENSES.md row;
  * any .wav under the sounds root is not listed in some manifest section;
  * duplicate recording hashes across legacy + recorded + available assets;
  * total bundled size exceeds 5 MiB;
  * the licence-excluded preview-only list is empty or an excluded id is bundled.

Usage: python3 Tools/sound-manifest/validate_sounds.py [--root DIR] [--repo DIR]
Exit 0 = PASS (100% completeness). No build, no network.
"""
import argparse
import array
import hashlib
import json
import math
import pathlib
import re
import sys
import wave

FAILURES = []


def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        FAILURES.append(msg)
    return cond


def probe_peak_db(path):
    with wave.open(str(path)) as w:
        params = (w.getframerate(), w.getnchannels(), w.getsampwidth())
        raw = w.readframes(w.getnframes())
    a = array.array("h")
    a.frombytes(raw)
    peak = max((abs(x) for x in a), default=0) / 32768
    return params, (round(20 * math.log10(peak), 3) if peak > 0 else None)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def mac_table(repo):
    swift = (repo / "Sources/LumenAudio/TypingPacks.swift").read_text()
    block = swift.split("macToMechvibes", 1)[1].split("mechvibesToMac", 1)[0]
    return {int(c): w for c, w in re.findall(r'(\d+):\s*"([A-Za-z0-9]+)"', block)}


def main():
    ap = argparse.ArgumentParser()
    script_repo = pathlib.Path(__file__).resolve().parents[2]
    ap.add_argument("--repo", default=str(script_repo))
    ap.add_argument("--root", default=None, help="defaults to <repo>/Resources/Sounds")
    args = ap.parse_args()
    repo = pathlib.Path(args.repo)
    root = pathlib.Path(args.root) if args.root else repo / "Resources/Sounds"

    manifest = json.loads((root / "manifest.json").read_text())
    licenses = (root / "LICENSES.md").read_text()
    required = mac_table(repo)
    required[63] = "Fn"  # no W3C code; KeyClass.forCode(63) == .modifier

    check(manifest.get("schemaVersion", 0) >= 3, "manifest schemaVersion >= 3 (keyboardMap present)")
    km = manifest.get("keyboardMap") or {}
    entries = km.get("entries") or []
    by_code = {}
    dup_codes = []
    for e in entries:
        if e["macKeyCode"] in by_code:
            dup_codes.append(e["macKeyCode"])
        by_code[e["macKeyCode"]] = e
    check(not dup_codes, f"no duplicate macKeyCode entries (dups: {dup_codes})")

    legacy = {f["path"]: f for f in manifest.get("files", [])}
    recorded_hashes = []

    missing_codes = [c for c in required if c not in by_code]
    check(not missing_codes,
          f"every mappable macOS keycode mapped ({len(required)} required, missing: {missing_codes})")

    for code in sorted(required):
        e = by_code.get(code)
        if e is None:
            continue
        w3c = required[code]
        if code != 63:
            check(e.get("w3cCode") == w3c, f"mac {code}: w3cCode {e.get('w3cCode')!r} == {w3c!r}")
        down, up = e.get("down") or {}, e.get("up") or {}
        check(down.get("mode") in ("recorded", "class-fallback"),
              f"mac {code} ({w3c}): down mode is recorded/class-fallback, got {down.get('mode')!r}")
        dp = root / (down.get("file") or "")
        if check(dp.is_file(), f"mac {code} ({w3c}): down file exists ({down.get('file')})"):
            check(sha256(dp) == down.get("sha256"), f"mac {code}: down sha256 matches manifest")
            check(dp.stat().st_size == down.get("bytes"), f"mac {code}: down bytes match manifest")
            params, peak_db = probe_peak_db(dp)
            check(params == (48000, 1, 2), f"mac {code}: down is 48kHz mono PCM16 {params}")
            if down.get("peakDb") is not None:
                check(abs(peak_db - down["peakDb"]) <= 0.6,
                      f"mac {code}: down peakDb {peak_db} ~= manifest {down['peakDb']}")
        if down.get("mode") == "recorded":
            recorded_hashes.append(down["sha256"])
            check(str(down.get("file", "")).startswith("keyboard/key-"),
                  f"mac {code}: recorded down file under keyboard/key-*")
            check(up.get("mode") == "single-strike" and up.get("file") is None,
                  f"mac {code}: recorded up is explicit single-strike (no fake release)")
        elif down.get("mode") == "class-fallback":
            ref = legacy.get(down.get("file") or "")
            check(ref is not None and ref["sha256"] == down.get("sha256"),
                  f"mac {code}: fallback down references a legacy files[] entry")
            check(up.get("mode") == "class-fallback" and up.get("file") in legacy
                  and legacy[up["file"]].get("releaseEvidence") == "detected-secondary-transient",
                  f"mac {code}: fallback up is a verified-release legacy file")
        lic = (e.get("license") or "").replace("-", " ")
        check(lic == "CC0 1.0", f"mac {code}: license CC0 1.0 (got {e.get('license')!r})")

    n_rec = sum(1 for e in entries if (e.get("down") or {}).get("mode") == "recorded")
    check(n_rec == 61, f"exactly 61 Sound-Library recorded keys (got {n_rec})")

    # Legacy catalogue must stay intact and verifiable.
    bad = []
    for path, f in legacy.items():
        p = root / path
        if not p.is_file() or sha256(p) != f["sha256"] or f.get("license") != "CC0 1.0" \
                or f"`{path}`" not in licenses:
            bad.append(path)
    check(not bad, f"legacy files[] intact (82 entries, hash+licence+LICENSES row); bad: {bad}")

    # Available (A08) assets: present, CC0, clearly labelled not-wired.
    avail = manifest.get("availableAssets") or []
    for a in avail:
        p = root / a["file"]
        ok = p.is_file() and sha256(p) == a["sha256"] \
            and (a.get("license") or "").replace("-", " ") == "CC0 1.0" \
            and "A08" in (a.get("intendedFor") or "") and f"`{a['file']}`" in licenses
        check(ok, f"available asset {a['file']}: exists, hash, CC0, A08-labelled, LICENSES row")
        recorded_hashes.append(a["sha256"])
    check(len(avail) >= 3, f"mouse candidate assets present for A08 (got {len(avail)})")

    # No unlisted wav, no duplicate recordings, size budget.
    listed = set(legacy)
    for e in entries:
        for phase in ("down", "up"):
            f = (e.get(phase) or {}).get("file")
            if f:
                listed.add(f)
    listed.update(a["file"] for a in avail)
    on_disk = {str(p.relative_to(root)) for p in root.rglob("*.wav")}
    check(on_disk == listed,
          f"every .wav on disk is manifest-listed and vice versa "
          f"(unlisted: {sorted(on_disk - listed)}, phantom: {sorted(listed - on_disk)})")
    all_hashes = [f["sha256"] for f in legacy.values()] + recorded_hashes
    check(len(set(all_hashes)) == len(all_hashes),
          f"no duplicate recording hashes ({len(all_hashes)} files)")
    total = sum(p.stat().st_size for p in root.rglob("*") if p.is_file())
    check(total <= 5 * 1024 * 1024, f"total bundled size {total} bytes <= 5 MiB")

    excluded = manifest.get("excluded") or []
    check(len(excluded) >= 2 and all(x.get("reason") for x in excluded),
          f"licence-excluded preview-only list present with reasons ({len(excluded)} entries)")
    check("modern-keyboard-preview" in licenses or "Modern keyboard" in licenses,
          "LICENSES.md documents the excluded Modern keyboard preview")

    print(f"\nSUMMARY root={root} entries={len(entries)} recorded={n_rec} "
          f"fallback={len(entries)-n_rec} legacy={len(legacy)} available={len(avail)} "
          f"totalBytes={total}")
    print("RESULT: " + ("FAIL" if FAILURES else "PASS — 100% completeness"))
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
