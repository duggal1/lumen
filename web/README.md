# Lumen landing page

Serve `web/` on a static host that supports byte-range requests for MP4 and WebM. The demo uses the genuine public Jupiter browser footage produced by `Tools/capture-jupiter.py`. The layout and timeline reference the SwiftUI Studio. The cursor path and zoom cues are authored for this web demo. They are illustrative and do not come from a native Lumen capture or export.

The original recording is silent. The optional soundtrack is an excerpt of Lumen’s bundled [Signal Bloom](../App/public/assets/music/ORIGINAL-SCORES.md). The waveform uses 256 measured absolute peak windows from the decoded mono mix of that excerpt. Events and voice stay empty. The browser drives camera framing and the playhead from presented video timestamps. The soundtrack follows the video clock when opted in during playback. Short windows, mobile screens and reduced-motion mode use the same controls in an unpinned layout.

The supplied boat loader keeps its original CSS and HTML structure and appears during delayed buffering. The supplied [designs.here Dither field](https://designs.here/licence/) shader runs at a fixed time in the closing section. The Instrument Sans notice is in `assets/instrument-sans-OFL.txt`.
