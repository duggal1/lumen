# Track 12 (A12) — Size <100 MB & MCP slim: SIZE-REPORT

Date: 2026-12-09. Strategy per supervisor/user decision: **bundle-slim subset**
(no first-use downloads; moonshine + DeepFilterNet stay bundled and slimmed
in place). Hard gate: staged `.app` itemised < 100 MiB (100×1024×1024 bytes).
No builds were run except the one slot-gated staged `make app` measurement
(protocol: `.lumen-build-slot` mkdir lock); all other verification is
`du`/hash/accounting and ffmpeg/PIL trials on copies in /tmp.

## Before/after per tree (MiB, `Tools/size-audit/size_audit.py` vs `baseline.json`)

| Tree (staged destination) | Before | After | Δ | Files now |
|---|---:|---:|---:|---:|
| `App/public/assets/music` (Audio/music) | 96.75 | 12.92 | −83.82 | 19 (16 audio + credits + 2 md) |
| `App/public/assets/wallpapers` (Wallpapers) | 70.37 | 6.25 | −64.12 | 15 (14 webp + manifest) |
| **Music + wallpapers combined** | **167.12** | **19.16** | **−147.96** | target ≤20 ✓ |
| `App/public/assets/typing` (Audio/typing) | 5.04 | 5.04 | 0 | 20 (Track 7 territory; untouched) |
| `App/public/assets/cursor-clicks` | 0.01 | 0.01 | 0 | 5 |
| `Resources/Sounds` (Sounds) | 1.36 | 1.36 | 0 | 149 (Track 7 territory; grew 0.61→1.36 during session, not by A12) |
| `Vendor/moonshine` (Frameworks) | 38.57 | 38.57 source / **27.76 staged** | −10.81 staged | 1 dylib (strip at packaging) |
| `Sources/LumenAudio/Resources/DeepFilterNet` | 26.59 | 26.59 source / **22.85 staged** | −3.74 staged + −26.59 dedup | strip + single copy |

## Music diet (96.75 → 12.92 MiB)

Runtime consumers checked first (grep): `BundledAudioAssets.music`
enumeration of the 5 category dirs, extensions mp3/wav/m4a/aiff
(`Sources/LumenAudio/BundledAudioAssets.swift:90-102`); `MusicPicker`;
mixer loop-bed rendering with crossfade loop period (`Mixer.swift:918-934`,
"same loop period" lanes at `:900-915`) — beds loop by design, so excerpted
beds are functionally equivalent. Test floors honoured: ≥15 tracks, all 5
categories, titles Breathe/Windland/"Echoes in the Dark"
(`MusicTimelineTests`), Signal Bloom + Clear Horizon as `.wav`
(`DemoScoreTests`) — all present (16 tracks). CI asserts
`Audio/music/credits.csv` ships (`.github/workflows/swift-verify.yml:54`).

Kept (14 re-encoded MP3 192k → AAC-LC 64k stereo `.m4a`, same stem so
`musicTitles` mapping is unchanged; 2 original WAVs byte-untouched):
Breathe 7.03→0.71 (90 s excerpt @77 s), quiet-room 2.18→0.42,
afterglow-vast 3.49→0.68, Echoes in the Dark 3.63→0.71 (90 s @39 s),
Épica 1.39→0.47, Powerful 2.75→0.71 (90 s @30 s), Universe 2.55→0.66
(90 s @27 s requested; source ends 111.4 s → 84.4 s incl. outro),
overdrive-signal-lost 2.29→0.51, Time's Up 1.82→0.62, Shadow Tension
1.83→0.63, Against the Clock 1.91→0.66, Windland 7.19→0.71 (90 s @78 s),
Uplifting 1.73→0.60, evergreen-open-road 1.47→0.31; Signal Bloom.wav 2.35
and Clear Horizon.wav 2.20 unchanged. Verification on copies before apply:
every output decodes fully (`ffmpeg -f null`), durations exact, integrated
loudness vs source segment within ±0.28 LUFS (mixer additionally
LUFS-normalises, `Mixer.swift:717`).

Deleted outright (12 files, 52.8 MiB sources): ferrn, Long Way, Quiet
Night, horizon-monolith, signal-lost (CC0 AERIS set partly deleted —
survivors stay credited via `DEMO-MUSIC.md` + credits.csv), Echo of the
Brave, Dying Star, On the Run, The Silent Chamber, Dark Tension, Daybreak,
Dramatic (JP Bianchini). `credits.csv` pruned to the 14 kept credited
pieces (rows: Time's Up, Against the Clock, Shadow Tension, Uplifting,
Windland, Breathe, Powerful, Echoes, Épica, Universe, Evergreen,
Overdrive, Afterglow, Quiet Room); every kept CC-BY/CC0 piece remains
credited with uploader + licence + URL intact. `ORIGINAL-SCORES.md`
unchanged and still truthful (demo WAVs untouched). Excerpts are
derivative works: CC-BY pieces keep attribution in credits.csv; CC0 pieces
need none. `musicTitles` in `BundledAudioAssets.swift` still contains
entries for deleted stems — inert dead keys, Swift-side cleanup is
Track-7/orchestrator scope (no code edits in this slice).

## Wallpaper diet (70.37 → 6.25 MiB)

Consumer: `Inspector.loadWallpaperChoices` enumerates the tree and drops
width < 2560 (`Inspector.swift:591-641`) — hence resize floor **2560 px
wide** (the code's own floor), quality 82 WebP method 6, LANCZOS. Trials
on copies visually inspected (Oxbow, Pissarro Edge) — no visible artifacts
at display size. Kept 14 paintings / 13 artists (Bierstadt×2, Corot, Monet
Water Lilies, Boudin, Lane, Church, Inness, Turner, Jongkind, Constable,
Kensett, Heade, Cole Oxbow), 0.27–0.90 MiB each. Deleted 15 (incl. both
Pissarros and Monet's two 4+ MiB detail-heavy canvases). All 29 are
CC0 (Cleveland Museum of Art Open Access / Met Open Access);
`manifest.json` pruned to kept entries with new dimensions updated —
artist/title/date/credit/licence/page fields preserved verbatim.

## make-app.sh slimming (owned file, bundle logic only)

1. **DeepFilterNet dedup (−26.59 MiB staged):** SwiftPM embeds the binary
   in `Lumen_LumenAudio.bundle` *and* the script staged it again at
   `Resources/DeepFilterNet` (identical SHA-256 `4601e7f4…`). Runtime
   resolution checks Bundle.main first (`DeepFilterNet.swift:26-30`), so
   the bundle copy is unreachable; packaging now deletes it from the
   copied bundle. The explicit staged copy (with its codesign/verify) is
   kept as the single canonical payload.
2. **Test-bundle exclusion:** `*Tests*.bundle` (dev fixtures) no longer
   copied into release `.app`.
3. **Packaging-time `strip -x`** (before all codesigning): Lumen +
   lumen-cli staged copies; `libmoonshine.dylib` 38.57→27.76 MiB
   (exports verified: 3366/3366 symbols resolve identically orig vs
   stripped via ctypes parity + `nm -g` diff; plain `strip` refuses, `-x`
   is required); `deep-filter` 26.59→22.85 MiB (stripped copy runs
   `--help` OK). Source binaries in tree untouched (strip applies only
   to staged copies).

## Binary payload investigation (no deletions)

- `libmoonshine.dylib`: single-arch arm64 (no thinning win), 40,447,104 B.
  Sections: `__TEXT` 25.15 MB (ONNX-Runtime-derived code + constants),
  `__LINKEDIT` 12.06 MB (symbol/string tables — removed by `strip -x`),
  `__DATA` 2.6 MB. Floor without upstream rebuild ≈ 27.8 MiB staged.
  Moonshine *models* are not in the `.app` (pre-existing design:
  `~/Library/Application Support/Lumen/Models/…`, "Nothing is downloaded
  by the app", `Sources/LumenSpeech/Models.swift:3`; CI provisions them).
  Flag for orchestrator: provisioning of that folder is outside the
  <100 MiB bundle accounting by design, unchanged by this slice.
- `deep-filter`: arm64 Rust binary, `__TEXT` ≈22.5 MB (DeepFilterNet3
  weights embedded); already near-stripped. Floor ≈22.85 MiB staged.
  Moonshine + DeepFilterNet floors combined: **50.6 MiB** of the 100 MiB
  budget — irreducible without upstream rebuilds or feature cuts (both
  out of scope/forbidden).

## MCP / LumenControl footprint (= audit list; zero Swift edits)

`LumenControl` is a library linked into both shipped binaries
(`Package.swift` LumenApp/LumenCLI targets); it has no separate bundle
payload. `lumen-cli` (the MCP command path,
`/Applications/Lumen.app/Contents/MacOS/lumen-cli`) ships by design and
is stripped at packaging (debug 22.16 MiB unstripped; release+strip size
in staged itemisation below). No other executables ship
(LumenRecordDemo/LumenSeed are built but never copied). Dev-payload
exclusion implemented: test bundles. Capability/policy code untouched.

## Staged `.app` measurement

PENDING — filled from the slot-gated staged build (see below).

## Estimate model (used until staged total lands)

Staged payload = Lumen release (stripped) + lumen-cli release (stripped)
+ moonshine 27.76 + DeepFilterNet 22.85 (single copy) + music 12.92 +
wallpapers 6.25 + typing 5.04 + Sounds 1.36 (growing under Track 7) +
cursor-clicks 0.01 + SPM resource bundles (~2.2 MiB debug-measured:
Render metallib+cursors, Analysis) + icon/misc ≈ 78.4 MiB + binary pair.
Break-even for <100 MiB: Lumen+lumen-cli stripped release ≤ ~21 MiB
combined (debug stripped copies measured 18.28 + 12.91 MiB; release
binaries are smaller before stripping, so the gate is plausible but
must be proven by the staged build).

## Remaining blockers / decisions for orchestrator

- Staged total is the gate evidence (below). If ≥100 MiB, the remaining
  gap can only come from: release-binary sizes (Package.swift settings —
  orchestrator-owned), typing pack (Track 7 rebuild), Render cursor PNGs
  (Track 4), or upstream moonshine/DeepFilterNet slim rebuilds. No
  further owned-scope cuts exist: music+wallpapers already ≤20 MiB
  combined, DFN single-copy, binaries stripped.
- Attempt 1 of the staged build failed to compile in Track 13's
  in-progress `Sources/LumenExport` (`Exporter.swift:636`:
  `SystemExportDiskSpaceProvider` lacks `ExportDiskSpaceProvider`
  conformance in `ExportPreflight.swift:12`) — unrelated to this slice;
  retry queued behind the slot protocol once that lands.

**Supervisor build request: make app (staging) + du -sh .build/Lumen.app**
