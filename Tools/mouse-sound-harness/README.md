# Mouse sound harness (A08)

Build-free gain/clipping simulation for Lumen's mouse sound themes (plan §9.3–9.4).

- `mouse_sound_harness.py` — stdlib only. Reads the real Sound-Library
  collection WAVs (`wave` module), verifies each mapped file's CC0 licence row
  in the source `manifest.json`, measures peaks, applies the per-theme default
  gains (mirroring `MouseSoundSettings` in `Sources/LumenAudio/Mixer.swift`),
  sums dense click bursts sample-by-sample through a port of Swift's
  `BusLimiter` (ceiling 0.89), and checks the −1 dBTP master ceiling with a
  4× oversampled true-peak estimate. Includes a +6 dB worst-case burst.
- `last-run.json` — output of the last run.

Run: `python3 Tools/mouse-sound-harness/mouse_sound_harness.py` (exit 1 on
missing/non-CC0 file or ceiling breach). `--library DIR` overrides the
Sound-Library collection path.
