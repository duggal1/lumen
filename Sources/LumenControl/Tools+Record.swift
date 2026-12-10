import Foundation
import CoreGraphics
import LumenCore
import LumenProject
import LumenCapture

// MARK: - Record tools

public struct RecordStartInput: ToolInput {
    /// Screen-only: the only accepted value is "display" (or omitted).
    /// "window"/"region" are typed refusals, never silent fallbacks.
    public var target: String = "display"
    public var displayID: Int = 0
    // Legacy window/region fields, retained ONLY so their presence can be
    // refused loudly instead of silently recording the wrong thing.
    public var bundleID: String = ""
    public var windowID: Int = 0
    /// Normalized region (0...1) of the target display. Legacy; see above.
    public var regionX: Double = 0
    public var regionY: Double = 0
    public var regionWidth: Double = 1
    public var regionHeight: Double = 1
    public var fps: Int = 60
    public var microphone: Bool = true
    public var systemAudio: Bool = false
    public var webcam: Bool = false
    /// Automatic privacy masking. On by default for agent recordings.
    public var privacyAutoMask: Bool = true
    public init() {}

    enum CodingKeys: String, CodingKey {
    case target
    case displayID = "display_id"
    case bundleID = "bundle_id"
    case windowID = "window_id"
    case regionX = "region_x"
    case regionY = "region_y"
    case regionWidth = "region_width"
    case regionHeight = "region_height"
    case fps
    case microphone
    case systemAudio = "system_audio"
    case webcam
    case privacyAutoMask = "privacy_auto_mask"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
    self.target = try c.decodeIfPresent(String.self, forKey: .target) ?? "display"
    self.displayID = try c.decodeIfPresent(Int.self, forKey: .displayID) ?? 0
    self.bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
    self.windowID = try c.decodeIfPresent(Int.self, forKey: .windowID) ?? 0
    self.regionX = try c.decodeIfPresent(Double.self, forKey: .regionX) ?? 0
    self.regionY = try c.decodeIfPresent(Double.self, forKey: .regionY) ?? 0
    self.regionWidth = try c.decodeIfPresent(Double.self, forKey: .regionWidth) ?? 1
    self.regionHeight = try c.decodeIfPresent(Double.self, forKey: .regionHeight) ?? 1
    self.fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 60
    self.microphone = try c.decodeIfPresent(Bool.self, forKey: .microphone) ?? true
    self.systemAudio = try c.decodeIfPresent(Bool.self, forKey: .systemAudio) ?? false
    self.webcam = try c.decodeIfPresent(Bool.self, forKey: .webcam) ?? false
    self.privacyAutoMask = try c.decodeIfPresent(Bool.self, forKey: .privacyAutoMask) ?? true
    }
}

public extension RecordStartInput {
    /// Screen-only validation. Window/region targets and their legacy fields
    /// (`window_id`, `bundle_id`, `region_*` at non-default values) are typed
    /// refusals: the caller must learn the modes are gone instead of silently
    /// receiving a full-display recording it did not ask for. Fields carrying
    /// exactly the old defaults mean "full display" either way and are not
    /// refused, so schema-default-filling clients keep working.
    func validatedTarget() throws -> RecordingTarget {
        let removed = "Window and region recording were removed — Lumen records the full display only (target: \"display\")."
        switch target {
        case "display", "":
            break
        case "window", "region":
            throw ToolError.invalidArguments(removed)
        default:
            throw ToolError.invalidArguments("target must be \"display\". \(removed)")
        }
        let legacyFieldsPresent = windowID != 0 || !bundleID.isEmpty
            || regionX != 0 || regionY != 0 || regionWidth != 1 || regionHeight != 1
        guard !legacyFieldsPresent else {
            throw ToolError.invalidArguments("window_id, bundle_id and region_* belong to the removed window/region modes. \(removed)")
        }
        return RecordingTarget(kind: .display,
                               displayID: displayID > 0 ? UInt32(clamping: displayID) : CGMainDisplayID())
    }
}

public struct RecordPauseInput: ToolInput {
    public init() {}
}

public struct RecordResumeInput: ToolInput {
    public init() {}
}

public struct RecordMarkerInput: ToolInput {
    public var id: String = ""
    public var label: String = ""
    public init() {}

    enum CodingKeys: String, CodingKey {
    case id
    case label
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
    self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
    self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
    }
}

public struct RecordStopInput: ToolInput {
    public init() {}
}

public extension ToolRegistry {
    func registerRecordTools() {
        register(ToolDefinition<RecordStartInput>(name: "record_start",
            description: "Starts a recording of the full display (screen-only; window/region targets were removed and are refused). Automatic privacy masking is on by default.",
            capability: .record, required: ["target"], mutating: true) { input, ctx in
                // Screen-only law first: refuse removed modes before touching
                // permissions or the runtime, so the refusal is never masked.
                let target = try input.validatedTarget()
                // AGENT: recording cannot proceed safely without the permissions needed for capture and event logging.
                let permissions = await ctx.engine.runtime.runtimeStatus().permissions
                guard permissions.screenRecording else { throw ToolError.permission("screen recording", pane: "ScreenCapture") }
                guard permissions.inputMonitoring else { throw ToolError.permission("input monitoring", pane: "ListenEvent") }
                var options = RecordingOptions()
                options.fps = max(24, min(input.fps, 120))
                options.microphone = input.microphone
                options.systemAudio = input.systemAudio
                options.webcam = input.webcam
                options.privacyAutoMask = input.privacyAutoMask
                do {
                    try await ctx.engine.runtime.startRecording(target, options: options)
                } catch let e as ToolError {
                    throw e
                } catch {
                    throw ToolError.failed("Recording could not start: \(error)")
                }
                return .object(["recording": .bool(true), "target": .string(target.kind.rawValue),
                                "privacy_auto_mask": .bool(options.privacyAutoMask)])
            })

        register(ToolDefinition<RecordPauseInput>(name: "record_pause",
            description: "Pauses the running recording. Frames and audio stop being captured; the paused span is cut out of the final video.",
            capability: .record, mutating: true) { _, ctx in
                try await ctx.engine.runtime.pauseRecording()
                return .object(["paused": .bool(true)])
            })

        register(ToolDefinition<RecordResumeInput>(name: "record_resume",
            description: "Resumes a paused recording.",
            capability: .record, mutating: true) { _, ctx in
                try await ctx.engine.runtime.resumeRecording()
                return .object(["paused": .bool(false)])
            })

        register(ToolDefinition<RecordMarkerInput>(name: "record_marker",
            description: "Drops a named marker into the running recording. Anchor edits and audio to markers instead of seconds.",
            capability: .record, required: ["id"], mutating: true) { input, ctx in
                let now = HostClock.now()
                let marker = CaptureMarker(id: input.id, label: input.label.isEmpty ? nil : input.label,
                                           startHostSeconds: now, endHostSeconds: now, rect: nil)
                try await ctx.engine.runtime.addMarker(marker)
                return .object(["marker_id": .string(input.id), "host_seconds": .number(now)])
            })

        register(ToolDefinition<RecordStopInput>(name: "record_stop",
            description: "Stops the recording, finalizes the project and returns its project id. The project is written to the Lumen library.",
            capability: .record, mutating: true) { _, ctx in
                let url = try await ctx.engine.runtime.stopRecording()
                // AGENT: a failed open used to be swallowed, so every later tool said "no Metal device".
                let ref = try await ctx.engine.openProject(at: url.path)
                var payload: [String: JSONValue] = ["project_id": .string(ref.identifier),
                                                    "path": .string(url.path)]
                // AGENT: agent recordings auto-mask, so the scan starts without being asked.
                // AGENT: failing to start the privacy scan must not look like a successful protected recording.
                if try await ctx.engine.privacyAutoMasked(projectID: ref.identifier) {
                    let job = try await ctx.engine.startPrivacyScan(projectID: ref.identifier)
                    payload["privacy_scan_job"] = .string(job)
                }
                return .object(payload)
            })
    }
}
