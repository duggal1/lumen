# Verification

How evidence is produced in this repo. A status claim ("green", "verified",
"passes") is only valid with the command, the HEAD it ran at, and its output —
stale CI links and undated "WIRED" stamps are not evidence and were removed in
the December 2026 markdown purge.

## Commands (Makefile)

```sh
make build     # debug build
make test      # standard test lane
make test-all  # full lane incl. heavy tests (see Makefile)
make verify    # test + app packaging + signature checks
make probe     # build + probe lane
```

Builds are serialised machine-wide (the build-slot law in `cleanup.md` §0.5 /
`plan.md` §0.5): never run two build commands at once.

## Evidence rules

- Record command + HEAD + pass/fail counts + duration for every claim.
- Synthetic fixtures prove code paths, not real-footage quality, listening
  quality, or target-hardware speed. Label which kind of evidence each result is.
- Real-project proof exists as opt-in harnesses, e.g.
  `bash Tools/part5-proof.sh <project.lumen> <out-dir>` (target-Mac 40 s project
  proof) and `Tools/prove` (clean-state proof run writing `.proof/<ts>/`).
  A missing or skipped report is not a pass.

## Always-manual gates (not covered by CI)

- Real screen/window/region capture on a physical Mac, incl. permission prompts
  (Screen Recording, Accessibility, Input Monitoring, Microphone, Camera) on a
  clean machine; the bundle is ad-hoc signed unless `CODE_SIGN_IDENTITY` is set
  and is not notarized.
- Forced process termination during recording and the measured recovery loss
  bound (fragments are 1 s; the bound itself is unmeasured — see `todo.md`).
- Listening checks for voice cleanup and interaction sounds on real
  microphones/headphones.
- Perceptual review of camera motion and zoom judgment on held-out real
  recordings (see `todo.md`).

## Explicitly unsupported

- iPhone/iPad screen recording over USB: no public API path exists;
  `DeviceCapture.resolve` throws `screenCaptureUnsupported`
  (`Sources/LumenCapture/DeviceCapture.swift`).
- Captions via Whisper or Apple Speech: transcription is on-device Moonshine
  Medium only (`Sources/LumenSpeech/FileTranscriber.swift`); the model is not
  bundled and is fetched by explicit user action or imported from a folder.
- Unsplash/stock backgrounds: no such client exists in the tree. Backgrounds are
  solid/canvas/wallpaper/local image (`BackgroundKind` in
  `Sources/LumenProject/Models.swift`).
- Email sending: email-triggered notifications open a `mailto:` draft; there is
  no SMTP sender (`Sources/LumenUI/EmailNotifications.swift`).
- Separate cursor/zoom/pan motion-blur controls: there is one `shutter` scalar
  (`CameraParams.shutter`, `Sources/LumenProject/Models.swift`).
