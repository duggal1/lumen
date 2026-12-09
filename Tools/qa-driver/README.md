# qa-driver (A15) — brutal QA driver for the real Lumen app

One job: exercise the **real running app** the way `rules.yaml` `macos_native`
allows (background launch, Accessibility API, per-window capture), and prove
what it touched in one JSON report. Stdlib-only Python 3; Accessibility and
window enumeration go through `ctypes` bindings to ApplicationServices /
CoreGraphics / CoreFoundation, so **pyobjc is not required**.

## Usage

```sh
# defaults: library + headless-daemon + cli-probes + selftest
python3 Tools/qa-driver/qa_driver.py

# everything in the default set plus the floating record bar
python3 Tools/qa-driver/qa_driver.py --all

# editor/inspector debug fixtures (the APP self-activates in these — see below)
python3 Tools/qa-driver/qa_driver.py --allow-activating \
  --scenario editor-debug --scenario inspector-debug

# record panels (--bar-preview path, DEBUG builds)
python3 Tools/qa-driver/qa_driver.py --scenario record-panel-window \
  --scenario record-panel-camera --scenario record-panel-microphone \
  --scenario record-panel-area

# AX actions on the app's own elements (opt-in; no synthesized events ever)
python3 Tools/qa-driver/qa_driver.py --allow-ax-actions --ax-press Undo \
  --scenario library
```

Options: `--binary` (default `.build/debug/Lumen`), `--cli`
(default `.build/debug/lumen-cli`), `--out` (default `.proof/a15`),
`--use-open` (launch a `.app` via `open -g -j`), `--wait`, `--ax-max-nodes`,
`--ax-max-depth`, `--cli-timeout`, `--keep-running`.

Output: `.proof/a15/a15-report.json` + per-scenario `*.png` screenshots,
`*-ax-tree.json` AX dumps and `*.log` launch logs. Exit codes: `0` all pass,
`1` a scenario failed, `2` blocked by a named TCC permission, `3` usage error.
Every scenario carries `evidence_level`: `smoke` (launched + screenshotted)
or `behavioral` (state re-read after an AX action / daemon liveness probed).
**Smoke is never proof** — see `plan.md` §15.

## Headless law compliance

- The driver **never activates** the app, **never moves the user's cursor**,
  and **never posts global keystrokes/clicks**. Interaction is limited to
  `AXPress` / `AXSetValue` performed on elements belonging to the app's own
  process, behind `--allow-ax-actions`.
- Raw executables are launched in a detached session (`start_new_session`),
  `.app` bundles via `open -g -j`. Only PIDs the driver started are killed
  (SIGTERM → SIGKILL its own process group, `--keep-running` to skip).
- **App-side exception (recorded as defect, not driver behavior):**
  `--debug-screen` fixtures call `NSApp.activate(ignoringOtherApps: true)`
  in `Sources/LumenUI/DebugHarness.swift`. Those scenarios are marked
  `activating_app_path: true` and require `--allow-activating`.
- Screenshots are per-window (`screencapture -x -l <windowid>`), PNG-probed
  (dims + non-blank heuristic) in pure Python.

## TCC permissions (exact names; granted to the *controlling* process)

| Permission | Needed for | Grant where |
|---|---|---|
| Accessibility | AX tree walk, AXPress/AXSetValue | System Settings → Privacy & Security → Accessibility (terminal/python running this driver) |
| Screen Recording | `screencapture -l` per-window PNGs | System Settings → Privacy & Security → Screen Recording (terminal/python running this driver) |

Missing either one does not abort the run: affected scenarios report
`verdict: "blocked"` with the remedy, everything else still executes.

## Scenarios

| Name | Exercises | Evidence |
|---|---|---|
| `library` | default Library window launch, windows, screenshots, AX tree | smoke |
| `editor-debug` / `inspector-debug` / `editor-debug-narrow` / `hud-debug` | DEBUG fixture screens incl. inspector pane, narrow-window layout stress | smoke (`--allow-activating`) |
| `record-bar` | `--bar-preview` floating recording controls | smoke |
| `record-panel-{window,camera,microphone,area}` | `--bar-panel <id>` panels | smoke |
| `headless-daemon` | `--headless` accessory daemon: alive after 3 s, **zero** windows for its pid, `~/.lumen/run/agent.sock` state | behavioral |
| `cli-probes` | `lumen-cli --help`, `help <sub>` ×4, no-args, bogus subcommand/help (bogus **must** exit nonzero) | smoke |
| `selftest` | build-free hostile-input harness over the driver's own parsers (PNG probe, string caps, reason-code partition) | behavioral |

## Known limits (measured on a00, 2026-12-09)

- Windows of a never-activated app do **not** appear in
  `CGWindowListCopyWindowInfo(OnScreenOnly)` from a background process, but
  **do** appear under optionAll (layer 0, pid-matched). The driver therefore
  enumerates optionAll and flags `onscreen` per window. Windows also
  register at 0×0 before first layout; the driver settle-waits for nonzero
  bounds (and re-lists once, for late floating panels) before capturing.
- Floating panel windows (layer 25/101, e.g. "Lumen recording controls")
  enumerate fine but **`screencapture -l` fails** with
  `could not create image from window` while the app stays inactive —
  panels are not composited on-screen. Reported as `verdict: blocked` with
  the exact stderr; the driver never region-captures the user's screen as a
  substitute (that would photograph whatever is behind the panel).
- AX walk budgets (`--ax-max-nodes/--ax-max-depth`) prevent runaway trees on
  hostile/degenerate hierarchies; truncation is reported, not hidden.
