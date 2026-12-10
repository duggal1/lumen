<p align="center">
  <img src="App/public/assets/brand/logo/lumen.svg" alt="Lumen" width="280" />
</p>

<p align="center">Native macOS screen recording, intelligent direction and an editable pixel timeline.</p>

## Why I built this

Screen Studio was $29/month when I started. I tried at least ten alternatives, including [Cap](https://cap.so/). None gave me the output quality, intelligent intent tracking or editing experience I wanted. Some had deeper capture and post-processing problems; poor UI was the cherry on top.

I built the first prototype on November 4, 2026. A basic recorder worked the next day.

## Architecture

![Six-stage system: capture, project, Director, composition, preview and export.](readme-assets/architecture.svg)

![Non-destructive source-to-output time mapping.](readme-assets/project.svg)

Original media and events stay in a `.lumen` bundle; edits live on the timeline. `ProjectSession` coordinates readers, analysis and audio; `TimeMap` resolves source and output time.

## The Director

![Signals, shot plan and continuous camera motion.](readme-assets/director.svg)

The Planner groups clicks, typing, visual activity and context into shots. A critically damped camera solver produces continuous motion. Automatic direction stays editable.

![Shared Metal composition and audio feed preview and export.](readme-assets/render.svg)

## Product judgment

![Native macOS, editable direction and a focused recording workflow.](readme-assets/judgment.svg)

Strong defaults over feature sprawl. Manual control where automation gets it wrong.

## Design language

![Orange timeline, semantic media colors and blue controls.](readme-assets/design.svg)

Neutral black surfaces, blue for actions and selection, signal orange for the timeline and zooms. A 4-point lattice with deterministic Bayer cells; real audio peaks in the editor and no continuous idle raster loop.

## The first failure

Recording worked in a day. Reliable post-processing was harder: attention, timing, camera motion and audio had to agree on the final frame.

**Under construction, not release-ready.** The pipeline has been substantially revised; real-device and end-to-end verification remain. Diagrams are illustrative, not benchmarks.

## Build from source

Apple Silicon · macOS 15+ · Xcode + Metal toolchain.

```sh
make build
make test
make app
make verify
open .build/Lumen.app
make probe
```

If needed: `xcodebuild -downloadComponent MetalToolchain`. Local signing is ad hoc unless `CODE_SIGN_IDENTITY` is set; the bundle is not notarized. Clean-machine permissions and physical-device acceptance are not certified by `make verify`.

[Core features](CORE-FEATURES.MD) · [MCP and agent guide](Docs/AGENT-MCP-EDITING.md) · [Verification](Docs/validation.md) · [Open work](todo.md)

<details>
<summary>Implementation notes</summary>

- When the bundled DeepFilterNet3 binary is missing or fails, voice cleanup falls back to bounded spectral suppression (logged and counted), never to raw passthrough presented as cleaned; CLI sync reports offsets, not render-level validation.
- Music beds loop/trim rather than beat-detecting.
- iPhone/iPad screen capture over USB is unsupported (no public API path); email notifications open a `mailto:` draft, not SMTP.
- The Moonshine Medium speech model is not bundled: captions need it installed first (folder import or explicit download in Live Captions).
- Agents talk to a headless daemon over a private Unix socket (`~/.lumen/run/agent.sock`) or stdio via `lumen mcp`; capabilities are granted per client by a human (`read` only by default). See [the agent guide](Docs/AGENT-MCP-EDITING.md).
- Regenerate diagrams: `python3 scripts/generate_readme_svgs.py`.

</details>
