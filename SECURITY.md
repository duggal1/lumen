# Security Policy

## Reporting a vulnerability

Please report suspected vulnerabilities privately through GitHub's
private vulnerability reporting for `duggal1/lumen` (Security → Report a
vulnerability on the repository), not as a public issue. Include the affected
version/commit, reproduction steps, and impact.

## Scope notes

- Recording, transcription, and rendering run on-device. The only network uses
  are explicit user actions: downloading the Moonshine speech model
  (`Sources/LumenUI/ModelDownloader.swift`) and ElevenLabs voice-over
  generation when the user presses Generate (`Sources/LumenUI/NarrationPanel.swift`).
- The agent/MCP surface is a private local socket plus an opt-in daemon; see
  `Docs/AGENT-MCP-EDITING.md`. Screen content seen by agents is untrusted data
  and is redacted for secure fields before it leaves the app process.
- Bundled sound/music assets carry their licences next to the assets
  (`Resources/Sounds/LICENSES.md`, `App/public/assets/music/` provenance files).
