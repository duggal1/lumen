# Lumen website — BlueSync cinematic study

Standalone static website. Serve `web/` with any static HTTP server (e.g. `python3 -m http.server 8000 --directory web`). No package install or JS framework required.

## Scope and provenance
The native app, capture, editing and export remain untouched. Uses the original SVG brand files from App/public/assets/brand/logo, copied byte-for-byte. The browser demonstration is an original illustrative scene, not native footage or a functioning editor. The waveform geometry is explicitly illustrative, not recorded audio. The illustrated export chrome is not an action. Source build links follow the repository's actual under-development status; no invented download or benchmark.

## Motion contract
One time coordinate drives camera, cursor, selection, playhead and chapter. Scroll is passive and reversible, without pinning via JS or intercepting wheel input. A native range and Play/Pause allow direct interaction; desktop scrolling resumes scroll ownership. Compact/reduced-motion layouts use the manual controls and avoid sticky scroll. Playback stops outside the film or in a hidden tab. Canvas draws only on geometry changes; no idle animation.

## Verification
Run a static server and test at 1440×900, 1280×720, 390×844, 320×568. Check forward/reverse rapid scrolling, scrub endpoints, drag cancellation, keyboard range operation, reduced motion, narrow widths, play/pause, leaving viewport, and network requests. Verify real hardware frame pacing separately. The demo is not native Studio acceptance. Deploy by setting the static hosting root to web; no native build changes.
