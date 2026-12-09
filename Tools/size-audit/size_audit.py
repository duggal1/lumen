#!/usr/bin/env python3
"""size_audit.py — itemised .app payload accounting for Lumen (Track 12).

Usage:
    python3 Tools/size-audit/size_audit.py                 # source trees vs baseline.json
    python3 Tools/size-audit/size_audit.py --app .build/Lumen.app
                                                           # + staged .app itemisation vs 100 MB gate

Prints per-tree before/after sizes (baseline.json = pre-diet snapshot),
per-file listings for the diet trees (music, wallpapers), invariant checks
the runtime depends on (music count/categories/titles, wallpaper width
floor, credits/manifest hygiene), and — when --app is given — a staged
.app itemisation with the <100 MB verdict. Read-only; builds nothing.
"""
import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
HERE = pathlib.Path(__file__).resolve().parent
MiB = 1024 * 1024
BUDGET_BYTES = 100 * MiB

# Trees that Tools/make-app.sh copies into the .app (source side).
TREES = {
    "music (Audio/music)": "App/public/assets/music",
    "wallpapers (Wallpapers)": "App/public/assets/wallpapers",
    "typing (Audio/typing)": "App/public/assets/typing",
    "cursor-clicks": "App/public/assets/cursor-clicks",
    "Sounds (Resources/Sounds)": "Resources/Sounds",
    "moonshine dylib (Frameworks)": "Vendor/moonshine",
    "DeepFilterNet src (Resources/DeepFilterNet)": "Sources/LumenAudio/Resources/DeepFilterNet",
}

MUSIC_CATEGORIES = ["calm", "epic", "futuristic", "tension", "upbeat"]
# Stems the test suite hard-requires (MusicTimelineTests/DemoScoreTests).
MUSIC_REQUIRED_SUBSTRINGS = [
    "Breathe [BVC73mCYc30]", "Windland ", "Echoe [GGlIv8mo69s]",
    "Signal Bloom", "Clear Horizon",
]
AUDIO_EXTS = {".mp3", ".wav", ".m4a", ".aiff", ".aif"}
WALLPAPER_MIN_WIDTH = 2560  # Inspector.isUsableWallpaper floor


def tree_files(base: pathlib.Path):
    if not base.exists():
        return []
    return sorted(p for p in base.rglob("*") if p.is_file())


def fmt(n):
    return f"{n / MiB:7.2f} MiB"


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--app", help="staged .app to itemise (e.g. .build/Lumen.app)")
    ap.add_argument("--baseline", default=str(HERE / "baseline.json"))
    args = ap.parse_args()
    failures = []

    baseline = {}
    bp = pathlib.Path(args.baseline)
    if bp.exists():
        baseline = {t: v["bytes"] for t, v in json.loads(bp.read_text())["trees"].items()}

    print("== Source trees: before (baseline) -> after (now) ==")
    print(f"{'tree':52s} {'before':>10s} {'after':>10s} {'delta':>10s}  files")
    for label, rel in TREES.items():
        files = tree_files(ROOT / rel)
        now = sum(p.stat().st_size for p in files)
        before = baseline.get(rel)
        delta = f"{(now - before) / MiB:+.2f}" if before is not None else "    n/a "
        print(f"{label:52s} {fmt(before) if before is not None else '       n/a'} "
              f"{fmt(now)} {delta:>10s}  {len(files)}  ({rel})")

    # --- diet trees, per file ---
    for rel in ("App/public/assets/music", "App/public/assets/wallpapers"):
        print(f"\n== {rel} (per file, now) ==")
        for p in tree_files(ROOT / rel):
            print(f"  {fmt(p.stat().st_size)}  {p.relative_to(ROOT / rel)}")

    # --- invariant checks ---
    print("\n== Invariant checks ==")
    music = [p for p in tree_files(ROOT / "App/public/assets/music")
             if p.suffix.lower() in AUDIO_EXTS]
    by_cat = {}
    for p in music:
        by_cat.setdefault(p.parent.name, []).append(p)
    check = lambda ok, msg: (print(("PASS  " if ok else "FAIL  ") + msg),
                             None if ok else failures.append(msg))
    check(len(music) >= 15, f"music track count >= 15 (now {len(music)})")
    check(sorted(by_cat) == MUSIC_CATEGORIES,
          f"music categories == {MUSIC_CATEGORIES} (now {sorted(by_cat)})")
    stems = [p.stem for p in music]
    for sub in MUSIC_REQUIRED_SUBSTRINGS:
        check(any(sub in s for s in stems), f"required track present: ...{sub}...")
    credits = ROOT / "App/public/assets/music/credits.csv"
    check(credits.exists() and credits.stat().st_size > 0,
          "credits.csv present (CI asserts Audio/music/credits.csv in .app)")

    wp_root = ROOT / "App/public/assets/wallpapers/paintings"
    wps = tree_files(wp_root)
    try:
        from PIL import Image
        narrow = [str(p.relative_to(wp_root)) for p in wps if p.suffix.lower() == ".webp"
                  and Image.open(p).size[0] < WALLPAPER_MIN_WIDTH]
        check(not narrow, f"all wallpapers width >= {WALLPAPER_MIN_WIDTH} (narrow: {narrow or 'none'})")
    except ImportError:
        print("SKIP  Pillow unavailable; wallpaper width check skipped")
    manifest_path = wp_root / "manifest.json"
    if manifest_path.exists():
        entries = {a["file"] for a in json.loads(manifest_path.read_text())["artworks"]}
        on_disk = {str(p.relative_to(wp_root)) for p in wps if p.suffix.lower() == ".webp"}
        check(entries == on_disk,
              f"wallpaper manifest == files on disk ({len(entries)} entries, {len(on_disk)} files)")

    print(f"\nMusic+wallpapers now: "
          f"{fmt(sum(p.stat().st_size for p in music) + sum(p.stat().st_size for p in wps))} "
          f"(diet target <= 20.00 MiB combined)")

    # --- staged .app itemisation ---
    if args.app:
        app = pathlib.Path(args.app)
        if not app.exists():
            print(f"\nFAIL  staged app not found: {app}")
            failures.append(f"staged app missing: {app}")
        else:
            print(f"\n== Staged app itemisation: {app} ==")
            total = 0
            for p in sorted(tree_files(app)):
                size = p.stat().st_size
                total += size
                print(f"  {fmt(size)}  {p.relative_to(app)}")
            print(f"\nTOTAL {fmt(total)}  vs 100 MiB gate: "
                  f"{'<100MiB PASS' if total < BUDGET_BYTES else '>=100MiB FAIL'} "
                  f"(margin {(BUDGET_BYTES - total) / MiB:+.2f} MiB)")
            if total >= BUDGET_BYTES:
                failures.append(f"staged .app {total / MiB:.2f} MiB >= 100 MiB gate")

    if failures:
        print(f"\nRESULT: FAIL ({len(failures)} invariant failure(s))")
        return 1
    print("\nRESULT: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
