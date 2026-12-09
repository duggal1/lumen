# Lumen — Core Features

What the code at HEAD actually does. Design intent that is not yet proven on
real footage is tracked in `todo.md`, not claimed here.

## 1. Focus & Zoom (The Main Event)

### Automatic Zoom
- Detects clicks, typing focus, and meaningful visual changes during recording.
- Places animated zooms on those moments; the planner works in source time and
  the camera track is baked at 480 Hz (`Sources/LumenDirector/Camera.swift`).
- Zooms can start early (lead-in) so the frame is settled when the action lands.

### Manual Zoom
- Add a zoom anywhere on the timeline and aim it at any region.
- Set level, easing, duration; disable or delete individual zooms
  (`setZoomScale` / `setZoomFocus` / `deleteZoom` in
  `Sources/LumenProject/Commands.swift`).

### Zoom Types
- **Classic Zoom** — animated zoom that moves the frame.
- **Loupe** — a magnifying overlay that keeps surrounding context visible
  (`Sources/LumenProject/Overlays.swift`).

### Smart Framing
- Webcam placement avoids covering the cursor and the active subject
  (`Sources/LumenDirector/Placement.swift`).
- Layouts re-solve when the output aspect ratio changes.

## 2. Motion That Feels Filmed

### Motion Blur
- Shutter-style motion blur shared by cursor movement, zooms, and panning —
  one `shutter` strength parameter (`CameraParams.shutter`,
  `Sources/LumenProject/Models.swift`). There are **not** separate
  cursor/zoom/pan blur controls.

### Cursor Handling
- Cursor paths are smoothed (`smoothingSigma`, `glide` in `CursorStyle`).
- The cursor hides when idle (`idleHide`) and can loop back to its start
  position (`loop`, toggleable in the inspector).
- Click effects (ripple, pulse, burst, glass) are available; cursor pack,
  size, and ink are editable.

## 3. Layouts & Framing System

Five layout kinds (`LayoutKind` in `Sources/LumenProject/Overlays.swift`):
fullscreen camera, split screen, camera overlay, screen only, and camera
cutout (background removed on-device via person segmentation).

- **Face auto-framing** — keeps the face framed as you move
  (`Sources/LumenDirector/WebcamFraming.swift`).
- **Hide during silence** — the camera steps aside during long silences and
  returns when speech resumes (`Placement.swift`).

## 4. Aspect Ratio Flexibility

Record once, output in 16:9, 1:1, 9:16, and other supported aspects
(`Sources/LumenProject/Models.swift`). Zoom aim, layout placement, and caption
placement are resolved per output aspect.

## 5. Recording Foundation

Built on Apple's ScreenCaptureKit: full display, single window, or custom
region, with webcam, microphone, and system audio captured as separate tracks.

Crash safety is mechanistic, not a guarantee: video is written as 1-second
movie fragments and the recording journal is checkpointed during capture
(`Sources/LumenCapture/Capture.swift`, `Session.swift`), so a crash usually
leaves a recoverable take. The measured recovery bound is still open work
(`todo.md`).

## 6. Transcript-Based Editing

- Deleting a sentence cuts the corresponding video (single `Transcript` type
  shared by captions and editing, `Sources/LumenProject/TranscriptEdits.swift`).
- One-pass removal of filler words and long pauses (`removeFillerWords`).

## 7. Voice Processing (On-Device)

- DeepFilterNet3 noise reduction for the microphone track. If the bundled
  model binary is missing or fails, processing falls back to bounded spectral
  suppression — it never silently passes raw audio through as "cleaned"
  (`Sources/LumenAudio/DeepFilterNet.swift`).
- There is no user-facing Podcast mode. A legacy persisted `podcast` value
  still resolves to the −16 LUFS Apple Podcasts target for old projects
  (`MicMode.targetLUFS`, `Sources/LumenProject/Models.swift`); the app applies
  one automatic studio policy.
- Voice processing is local. The one network voice feature is ElevenLabs
  narration generation, only when the user presses Generate
  (`Sources/LumenUI/NarrationPanel.swift`).

## 8. Captions

- Generated locally with the **Moonshine Medium** model — the only supported
  speech engine. There is no Whisper and no Apple Speech path
  (`Sources/LumenSpeech/FileTranscriber.swift`).
- The model is **not bundled** with the app: it lives in
  `~/Library/Application Support/Lumen/Models/`, imported from a folder or
  downloaded on explicit user action (`ModelDownloader.swift`).
- Caption text/animation style is configurable (`CaptionStyle` in
  `Sources/LumenProject/Overlays.swift`).

## 9. Visual Style System

- Backgrounds: solid, canvas presets, macOS wallpaper, or a local image
  (`BackgroundKind.offered` in `Sources/LumenProject/Models.swift`).
  There is no Unsplash/stock integration.
- Padding insets, per-corner radii, and shadow controls; curated canvas
  presets for consistent branding (`CanvasPresets`).

## 10. Device Recording — Not Supported

iPhone/iPad screen recording over USB is **not supported**: no public API
captures an iOS device's screen from a Mac app, and Lumen refuses loudly
(`screenCaptureUnsupported`, `Sources/LumenCapture/DeviceCapture.swift`)
instead of substituting a camera feed. Continuity Camera shows the device's
camera, not its screen.

## 11. Privacy & Offline-First Design

On-device by default: recording and project files, transcription and captions,
voice enhancement, face tracking and cutout, analysis, and export.

The app uses the network only for explicit user actions:

- downloading the Moonshine speech model (Live Captions),
- ElevenLabs narration generation when the user presses Generate.

There is no cloud transcription, no shareable-link upload, and no shared-project
service in the app.
