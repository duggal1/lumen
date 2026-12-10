import Foundation
import Testing
import CoreGraphics
import LumenCore
import LumenProject
import LumenCapture
@testable import LumenDirector

/// A17 — screen-only capture + natural crop.
///
/// Laws under test (user requirement, verbatim intent):
/// 1. The only capture source is a whole display (`RecordingConfig.Source`
///    has exactly one case). Legacy persisted window/region selections and
///    crop modes decode-migrate without crashing.
/// 2. Browser front + valid AXWebArea => crop to web content (minus inset).
/// 3. Omnibox/address-bar focus + typing => uncrop to the FULL SCREEN.
/// 4. Page typing never uncrops (incl. legacy `anyTyping` policy).
/// 5. Tab/address-bar click (inside window, outside web) => uncrop span.
/// 6. Front loss / AX invalid => full frame (never a guessed crop).
/// 7. Stable AX rects bake to bit-identical rects (no subpixel breathing).
@Suite struct ScreenOnlyNaturalCropTests {
    static let source = PxRect(x: 0, y: 0, w: 1920, h: 1080)
    /// Browser window frame differs from the screen so "uncrop to full
    /// screen" is distinguishable from the retired window-rect uncrop.
    static let win = PxRect(x: 100, y: 40, w: 1600, h: 900)
    static let web = PxRect(x: 100, y: 130, w: 1600, h: 770)

    static func samples(duration: Double = 12, front: (Double) -> Bool = { _ in true },
                        valid: (Double) -> Bool = { _ in true },
                        ui: (Double) -> Bool = { _ in false }) -> [ViewportSample] {
        (0...Int(duration * 10)).map { i in
            let t = Double(i) / 10
            var flags: ViewportRecord.Flags = []
            if front(t) { flags.insert(.browserFront) }
            if ui(t) { flags.insert(.uiFocus) }
            let w = valid(t) ? web : PxRect(x: 0, y: 0, w: 0, h: 0)
            if valid(t) { flags.insert(.webValid) }
            return ViewportSample(ViewportRecord(t: t, flags: flags, window: win, web: w))
        }
    }

    static func plan(_ samples: [ViewportSample], _ inputs: CropInputs,
                     duration: Double = 12, settings: CropSettings = CropSettings()) -> ViewportCropPlan {
        CropPlanner.plan(samples: samples, inputs: inputs, duration: duration,
                         source: source, settings: settings)
    }

    static func key(_ t: Double, ax: UInt32 = 0) -> InputEvent {
        InputEvent(t: t, kind: .keyDown, keyCode: 0, axFrameIndex: ax)
    }

    /// Focused omnibox field frame (source pixels): inside window, above web.
    static func omniboxFrame(at t: Double) -> AXFrame {
        AXFrame(x: 300, y: 60, w: 700, h: 30, label: "Address and search bar",
                anchor: FocusAnchor(epoch: 1, sampledAt: t, appName: "Google Chrome", resolved: true))
    }

    /// Focused page field frame: centred inside the web area.
    static func pageFrame(at t: Double) -> AXFrame {
        AXFrame(x: 400, y: 400, w: 300, h: 30, label: "Search",
                anchor: FocusAnchor(epoch: 1, sampledAt: t, appName: "Google Chrome", resolved: true))
    }

    // MARK: - Screen-only source + legacy migration

    @Test func onlyDisplaySourceExists() {
        let s = RecordingConfig.Source.display(42)
        if case .display(let id) = s { #expect(id == 42) } else { Issue.record("display lost id") }
    }

    @Test func legacyCropModeWindowDecodesToFull() throws {
        let dec = JSONDecoder()
        #expect(try dec.decode(CropMode.self, from: Data("\"window\"".utf8)) == .full)
        #expect(try dec.decode(CropMode.self, from: Data("\"content\"".utf8)) == .content)
        #expect(try dec.decode(CropMode.self, from: Data("\"full\"".utf8)) == .full)
        // Unknown/hostile values migrate to full instead of failing decode.
        #expect(try dec.decode(CropMode.self, from: Data("\"bogus\"".utf8)) == .full)
        #expect(try dec.decode(CropMode.self, from: Data("\"region\"".utf8)) == .full)
    }

    @Test func legacyUncropPolicyDecodesTolerantly() throws {
        let dec = JSONDecoder()
        #expect(try dec.decode(UncropPolicy.self, from: Data("\"chromeTyping\"".utf8)) == .chromeTyping)
        #expect(try dec.decode(UncropPolicy.self, from: Data("\"never\"".utf8)) == .never)
        #expect(try dec.decode(UncropPolicy.self, from: Data("\"bogus\"".utf8)) == .chromeTyping)
    }

    /// A legacy project/timeline JSON carrying removed values (`anyTyping`,
    /// override mode `window`) decodes without crashing; the override becomes
    /// a full-screen span and the policy shim behaves chrome-only (proven in
    /// `legacyAnyTypingPolicyNeverUncropsOnPageTyping`).
    @Test func legacyTimelineCropSettingsFixtureDecodes() throws {
        // Start from a real encoding, then rewrite the two legacy values the
        // way an old project file would carry them.
        var settings = CropSettings()
        settings.overrides = [CropOverride(start: 2, end: 3, mode: .full)]
        let encoded = try JSONEncoder().encode(settings)
        var obj = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        obj["uncrop"] = "anyTyping"
        obj["overrides"] = [[
            "id": UUID().uuidString, "start": 2.0, "end": 3.0, "mode": "window",
        ]]
        let legacy = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try JSONDecoder().decode(CropSettings.self, from: legacy)
        #expect(decoded.overrides.first?.mode == .full)
        #expect(decoded.uncrop == .anyTyping)   // lossless shim decode

        // …and inside a Timeline (the persisted intent a project actually loads).
        var tl = Timeline(duration: 8)
        tl.cropSettings = settings
        let tlData = try JSONEncoder().encode(tl)
        var tlObj = try JSONSerialization.jsonObject(with: tlData) as! [String: Any]
        var cs = tlObj["cropSettings"] as! [String: Any]
        cs["uncrop"] = "anyTyping"
        cs["overrides"] = [["id": UUID().uuidString, "start": 2.0, "end": 3.0, "mode": "window"]]
        tlObj["cropSettings"] = cs
        let legacyTl = try JSONSerialization.data(withJSONObject: tlObj)
        let loaded = try JSONDecoder().decode(Timeline.self, from: legacyTl)
        #expect(loaded.cropSettings.overrides.first?.mode == .full)
    }

    // MARK: - Natural crop decision table (via CropInputs.make)

    @Test func browseCropsToWebContentMinusInset() {
        let s = Self.samples()
        let p = Self.plan(s, CropInputs.make(events: [], samples: s))
        let r = p.track.rect(at: 1.0)
        #expect(r == PxRect(x: 102, y: 132, w: 1596, h: 766), "\(r)")
        #expect(p.changes.allSatisfy { $0.mode == .content || $0.mode == .full })
    }

    @Test func omniboxTypingUncropsToFullScreenViaSamples() {
        let s = Self.samples(ui: { (2...3).contains($0) })
        let events = (0..<6).map { Self.key(2.1 + Double($0) * 0.15) }
        let inputs = CropInputs.make(events: events, samples: s)
        #expect(inputs.chromeKeys?.count == 6, "\(String(describing: inputs.chromeKeys))")
        let p = Self.plan(s, inputs)
        #expect(abs(p.track.rect(at: 1.0).y - 132) < 1.5, "before: \(p.track.rect(at: 1.0))")
        // Full SCREEN (0,0,1920,1080) — not the window rect (100,40,1600,900).
        #expect(p.track.rect(at: 2.5) == Self.source, "\(p.track.rect(at: 2.5))")
        #expect(abs(p.track.rect(at: 6).y - 132) < 1.5, "recrop failed: \(p.track.rect(at: 6))")
    }

    @Test func omniboxTypingUncropsViaPerKeyAXFrame() {
        // uiFocus lags/misses a poll: the per-key AX focus frame still
        // classifies the key as chrome (inside window, outside web).
        let s = Self.samples()
        let ax = [Self.omniboxFrame(at: 2.1)]
        let events = [Self.key(2.1, ax: 1), Self.key(2.2, ax: 1)]
        let inputs = CropInputs.make(events: events, samples: s, ax: ax)
        #expect(inputs.chromeKeys == [2.1, 2.2], "\(String(describing: inputs.chromeKeys))")
    }

    @Test func pageTypingStaysCropped() {
        let s = Self.samples()
        let ax = [Self.pageFrame(at: 3.0)]
        let events = (0..<8).map { Self.key(3.0 + Double($0) * 0.2, ax: 1) }
        let inputs = CropInputs.make(events: events, samples: s, ax: ax)
        #expect(inputs.chromeKeys?.isEmpty == true, "page keys classified chrome: \(String(describing: inputs.chromeKeys))")
        let p = Self.plan(s, inputs)
        for t in stride(from: 2.5, through: 6.0, by: 0.25) {
            #expect(abs(p.track.rect(at: t).y - 132) < 1.5, "page typing uncroped at \(t): \(p.track.rect(at: t))")
        }
    }

    @Test func legacyAnyTypingPolicyNeverUncropsOnPageTyping() {
        let s = Self.samples()
        let events = (0..<10).map { Self.key(3.0 + Double($0) * 0.11) }
        let inputs = CropInputs.make(events: events, samples: s)
        var settings = CropSettings()
        settings.uncrop = .anyTyping   // legacy persisted value (shim)
        let p = Self.plan(s, inputs, settings: settings)
        #expect(abs(p.track.rect(at: 3.5).y - 132) < 1.5, "\(p.track.rect(at: 3.5))")
        #expect(abs(p.track.rect(at: 5.0).y - 132) < 1.5, "\(p.track.rect(at: 5.0))")
    }

    @Test func tabClickUncropsPageClickDoesNot() {
        let s = Self.samples()
        let tab = InputEvent(t: 4.0, kind: .down, x: 200, y: 60, button: 0)
        let page = InputEvent(t: 8.0, kind: .down, x: 800, y: 500, button: 0)
        let inputs = CropInputs.make(events: [tab, page], samples: s)
        #expect(inputs.uiClicks == [4.0], "\(inputs.uiClicks)")
        let p = Self.plan(s, inputs)
        #expect(p.track.rect(at: 4.3) == Self.source, "\(p.track.rect(at: 4.3))")
        #expect(abs(p.track.rect(at: 8.3).y - 132) < 1.5, "page click uncroped: \(p.track.rect(at: 8.3))")
    }

    @Test func frontLossAndAXLossShowFullFrameNeverGuess() {
        let s = Self.samples(front: { $0 < 3 || $0 >= 9 },
                             valid: { $0 < 3 || $0 >= 9 })
        let p = Self.plan(s, CropInputs.make(events: [], samples: s))
        #expect(abs(p.track.rect(at: 1.0).y - 132) < 1.5)
        #expect(p.track.rect(at: 5.0) == Self.source, "\(p.track.rect(at: 5.0))")
        #expect(abs(p.track.rect(at: 11.0).y - 132) < 1.5, "recovery failed")
        // Vision fallback with an all-chrome grid yields nil (=> full), never a guess.
        let dense = [Float](repeating: 0.9, count: 12 * 8)
        #expect(CaptureVisionFallback.cropRect(edges: dense, gridW: 12, gridH: 8, source: Self.source) == nil)
    }

    @Test func omniboxFocusWithoutTypingDoesNotUncrop() {
        let s = Self.samples(ui: { (4...5).contains($0) })
        let p = Self.plan(s, CropInputs.make(events: [], samples: s))
        #expect(abs(p.track.rect(at: 4.5).y - 132) < 1.5, "\(p.track.rect(at: 4.5))")
    }

    @Test func nonBrowserRecordingIsFullScreen() {
        let s = Self.samples(front: { _ in false }, valid: { _ in false })
        let p = Self.plan(s, CropInputs.make(events: [], samples: s))
        #expect(p.track.rect(at: 1.0) == Self.source)
        #expect(p.track.rect(at: 11.0) == Self.source)
    }

    @Test func rapidOmniboxPageTogglesSettleWithoutOscillation() {
        // Bursts 3.5 s apart (span 1.7 s + merge gap 1.7 s): each burst is one
        // clean reveal→recrop, page keys between bursts never flicker it.
        var uiIntervals: [(Double, Double)] = []
        var events: [InputEvent] = []
        for t0 in [1.5, 5.0, 8.5] {
            uiIntervals.append((t0, t0 + 0.3))
            events.append(Self.key(t0 + 0.1))
            events.append(Self.key(t0 + 0.2))
            events.append(Self.key(t0 + 0.5))   // page key after focus leaves
            events.append(Self.key(t0 + 1.5))   // sustained page typing between bursts
        }
        let s = Self.samples(ui: { t in uiIntervals.contains { t >= $0.0 && t <= $0.1 } })
        let inputs = CropInputs.make(events: events, samples: s)
        let p = Self.plan(s, inputs)
        // Anti-jitter merge law: bounded transitions, not a flicker per key.
        #expect(p.changes.count <= 10, "oscillation: \(p.changes.count) changes")
        for c in p.changes {
            #expect(c.duration.isFinite && c.start.isFinite)
        }
        #expect(p.track.rect(at: 1.8) == Self.source, "\(p.track.rect(at: 1.8))")
        #expect(abs(p.track.rect(at: 3.4).y - 132) < 1.5, "settled page: \(p.track.rect(at: 3.4))")
        // Burst 2's span releases at 6.1 (UI end 5.3 + holdAfterTyping 0.8);
        // the recrop transition runs 6.1 -> 6.8 (recropDuration 0.7), so the
        // settled window between bursts is 6.8...7.9 (burst 3 reveal). The
        // previous 6.5 check landed mid-transition by the planner's own law.
        #expect(abs(p.track.rect(at: 7.2).y - 132) < 1.5, "settled page 2: \(p.track.rect(at: 7.2))")
        // Burst 3: span releases 9.6, recrop settles 10.3.
        #expect(abs(p.track.rect(at: 10.6).y - 132) < 1.5, "settled page 3: \(p.track.rect(at: 10.6))")
    }

    @Test func manualFullOverrideDecodesAndSpans() {
        var settings = CropSettings()
        settings.overrides = [CropOverride(start: 3, end: 4, mode: .full)]
        let s = Self.samples()
        let p = Self.plan(s, CropInputs.make(events: [], samples: s), settings: settings)
        #expect(p.track.rect(at: 3.8) == Self.source, "\(p.track.rect(at: 3.8))")
        #expect(abs(p.track.rect(at: 5.0).y - 132) < 1.5)
    }

    // MARK: - No breathing / hostile geometry

    @Test func stableSubpixelWebRectBakesBitIdentical() {
        // ±0.4px AX jitter at 10 Hz must quantize away: settled rects identical.
        let samples = (0...50).map { i in
            let j = i.isMultiple(of: 2) ? 0.4 : -0.4
            let web = PxRect(x: 100 + j, y: 130 + j, w: 1600 - j, h: 770 - j)
            return ViewportSample(ViewportRecord(t: Double(i) / 10,
                                                 flags: [.browserFront, .webValid],
                                                 window: Self.win, web: web))
        }
        let p = CropPlanner.plan(samples: samples, inputs: CropInputs(keys: [], uiClicks: []),
                                 duration: 5, source: Self.source, settings: CropSettings())
        let settled = stride(from: 2.0, through: 4.0, by: 1.0 / 60).map { p.track.rect(at: $0) }
        #expect(!settled.isEmpty)
        #expect(settled.allSatisfy { $0 == settled[0] }, "breathing track: \(Set(settled.map { "\($0.x),\($0.y),\($0.w),\($0.h)" })))")
    }

    @Test func zeroDurationAndEmptyInputsAreFullFrame() {
        let empty = CropPlanner.plan(samples: [], inputs: CropInputs(keys: [], uiClicks: []),
                                     duration: 0, source: Self.source, settings: CropSettings())
        #expect(empty.track.rect(at: 0) == Self.source)
        let tiny = CropPlanner.plan(samples: Self.samples(duration: 0.4),
                                    inputs: CropInputs(keys: [], uiClicks: []),
                                    duration: 0.4, source: Self.source, settings: CropSettings())
        #expect(tiny.track.rect(at: 0.2) == Self.source)
        // NaN samples are filtered, never propagated into the track.
        var hostile = Self.samples(duration: 4)
        hostile[5].web = PxRect(x: .nan, y: 0, w: .infinity, h: 100)
        hostile[6].t = .nan
        let p = CropPlanner.plan(samples: hostile, inputs: CropInputs(keys: [.nan], uiClicks: []),
                                 duration: 4, source: Self.source, settings: CropSettings())
        let r = p.track.rect(at: 2.0)
        #expect(r.isValid && r.x >= 0 && r.y >= 0 && r.maxX <= 1920 && r.maxY <= 1080, "\(r)")
    }

    @Test func subpixelWebRectIsContainedAndIntegral() {
        let web = PxRect(x: 100.4, y: 90.6, w: 799.6, h: 299.4)
        let samples = Self.samples().map { s -> ViewportSample in
            var s = s; s.web = web; s.webValid = true; return s
        }
        let p = Self.plan(samples, CropInputs(keys: [], uiClicks: []))
        let r = p.track.rect(at: 5)
        #expect(r.isValid && r.x >= 0 && r.y >= 0 && r.maxX <= 1920 && r.maxY <= 1080, "\(r)")
        #expect([r.x, r.y, r.w, r.h].allSatisfy { $0 == $0.rounded() }, "non-integral settled rect \(r)")
    }

    @Test func secondDisplayOriginClampsCropInsideSource() {
        // Display-migration-shaped evidence: source starts at x=1920 (second
        // display) and the reported web rect spills past its right edge.
        let source2 = PxRect(x: 1920, y: 0, w: 1920, h: 1080)
        let wide = PxRect(x: 2000, y: 90, w: 2400, h: 990)
        let samples = Self.samples().map { s -> ViewportSample in
            var s = s; s.web = wide; s.window = PxRect(x: 1920, y: 0, w: 1920, h: 1080); return s
        }
        let p = CropPlanner.plan(samples: samples, inputs: CropInputs(keys: [], uiClicks: []),
                                 duration: 12, source: source2, settings: CropSettings())
        let r = p.track.rect(at: 5)
        #expect(r.isValid && r.x >= 1920 && r.maxX <= 3840, "\(r)")
    }
}
