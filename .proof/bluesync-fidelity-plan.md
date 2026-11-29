# BlueSync fidelity pass
Base: ee8cd6c7957ecc44f6b421c7164b6e00b185aa4d
## Requirements
1. Retain approved layout and existing data/edit contracts; Studio-only semantic icon fidelity.
2. Exact sRGB owner 650 timeline colors with 500/300 highlights; black gutters, measured peaks with symmetric 700/500/300 shading.
3. Distinguishable dark neutral hover/selected states; suppress blue focus chrome without removing keyboard accessibility.
4. Reduced vertical button height, local native smooth motion and direct slider position; no artificial progress.
5. Custom grab/closed-grab and trim cursors; Normal/Retro/Smooth actual render skins, unchanged stored pack IDs.
6. Compare source and run macOS CI; native capture/frame pacing is a separate acceptance gate.
## Reference audit
Sound-Library src/core/waveform.ts, src/web/stage.ts and src/web/landing-waveform.ts inspected. Peak plus RMS in that source; Lumen has peak data here, so use radial envelope shading, not fabricated RMS. Recordly cursor README, bold-outline arrow SVG and community licenses inspected via GitHub; local git clone blocked by DNS. Independent vector artwork rather than importing copyleft or Apple-owned assets. 
## Integration
One coherent refinement PR because shared presentation tokens and acceptance tests are coupled; no unrelated backend edits. CursorAtlas changes artwork only, not render pipeline or persistence semantics. Revert the PR independently if regressions occur. 
## Verification
Source-level patch and pure palette tests; macOS CI pending. Actual 60–90fps and visual quality not measured on Linux.
