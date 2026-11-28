import AppKit
import ApplicationServices
import Foundation
import os
import LumenCore
import LumenProject

/// Polls the focused browser's AXWebArea at 10 Hz and appends one 48-byte
/// `ViewportRecord` per poll to `viewport.bin`.
///
/// Ownership: one instance per recording, owned by `RecordingSession`.
/// Threading: ALL mutable state is confined to the private serial `queue`.
/// Never call into this from the SCK sample queue or the event-tap thread;
/// Accessibility can block for a frame and must not stall capture.
public final class ViewportRecorder: @unchecked Sendable {
    /// How source pixels map to the global display the browser sits on.
    public struct Geometry: Sendable {
        /// Global top-left origin of the captured area, in points.
        public var originPt: @Sendable () -> (x: Double, y: Double)
        public var pixelsPerPoint: Double
        public var currentScale: (@Sendable () -> Double)?

        public init(originPt: @escaping @Sendable () -> (x: Double, y: Double), pixelsPerPoint: Double,
                    currentScale: (@Sendable () -> Double)? = nil) {
            self.originPt = originPt; self.pixelsPerPoint = pixelsPerPoint
            self.currentScale = currentScale
        }
    }

    /// Chromium requires an explicit opt-in before its AX tree is populated.
    static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera"
    ]
    static let browsers: Set<String> = chromium.union(["com.apple.Safari"])

    private let queue = DispatchQueue(label: "lumen.viewport", qos: .utility)
    private let logger = Logger(subsystem: "com.lumen.studio", category: "viewport")
    private let signpost = OSLog(subsystem: "com.lumen.studio", category: "viewport")
    private let writer: ViewportLog.Writer
    private let geometry: Geometry
    private let selectedWindowID: CGWindowID?
    private var selectedOrigin: CGPoint?
    private var lastSelectedFrame: CGRect?
    private var lastSelectedPage: CGRect?
    /// Source seconds; `nil` while paused or before the first video frame.
    private let now: @Sendable () -> Double?
    private var timer: DispatchSourceTimer?
    private var observer: NSObjectProtocol?
    private var enabledPID: pid_t = 0
    private var cachedWeb: AXUIElement?
    private var lastWindow: AXUIElement?
    private var lastSearch = -10.0
    private var lastFlush = 0.0
    private var warnedNoWeb = false
    private var lastAXEnable = -10.0
    private var recordedSamples = 0
    private var validSamples = 0
    private var structuralPage: CGRect?
    private var structuralFrame: CGRect?

    public init(writer: ViewportLog.Writer, geometry: Geometry, selectedWindowID: CGWindowID? = nil,
                now: @escaping @Sendable () -> Double?) {
        self.writer = writer; self.geometry = geometry; self.selectedWindowID = selectedWindowID; self.now = now
    }

    public func start() {
        queue.sync {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(10))
            t.setEventHandler { [weak self] in self?.poll() }
            t.resume()
            timer = t
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.poll() }
            }
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel(); timer = nil
            if let o = observer { NSWorkspace.shared.notificationCenter.removeObserver(o); observer = nil }
            writer.close()
            logger.info("Viewport capture: \(self.validSamples, privacy: .public) valid page samples / \(self.recordedSamples, privacy: .public) total")
        }
    }

    private func poll() {
        guard let t = now() else { return }
        os_signpost(.begin, log: signpost, name: "viewport.poll")
        defer { os_signpost(.end, log: signpost, name: "viewport.poll") }
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.05)
        if let selectedWindowID {
            return pollSelectedWindow(selectedWindowID, at: t, system: sys)
        }
        var foreground = NSWorkspace.shared.frontmostApplication
        if foreground == nil, let focused = element(sys, kAXFocusedApplicationAttribute as CFString) {
            var focusedPID: pid_t = 0
            if AXUIElementGetPid(focused, &focusedPID) == .success {
                foreground = NSRunningApplication(processIdentifier: focusedPID)
            }
        }
        guard let front = foreground,
              let bid = front.bundleIdentifier, Self.browsers.contains(bid) else {
            cachedWeb = nil
            structuralPage = nil; structuralFrame = nil; lastSearch = -10
            lastWindow = nil
            return emit(t, front: false)
        }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        if pid != enabledPID {
            enabledPID = pid; cachedWeb = nil; warnedNoWeb = false; lastAXEnable = -10
            structuralPage = nil; structuralFrame = nil; lastSearch = -10
        }
        if Self.chromium.contains(bid), cachedWeb == nil, t - lastAXEnable >= 2 {
            lastAXEnable = t
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        guard let win = element(app, kAXFocusedWindowAttribute as CFString) ?? element(app, kAXMainWindowAttribute as CFString),
              let winFrame = frame(of: win) else { return emitWindowFallback(t, pid: pid) }
        if let lw = lastWindow, !CFEqual(lw, win) {
            cachedWeb = nil; structuralPage = nil; structuralFrame = nil; lastSearch = -10
        }
        lastWindow = win

        var webFrame = cachedWeb.flatMap { frame(of: $0) }
        if (webFrame == nil && t - lastSearch >= 0.5) || t - lastSearch > 2.0 {
            lastSearch = t
            if let found = findWebArea(in: win) { cachedWeb = found; webFrame = frame(of: found) }
            else { cachedWeb = nil; webFrame = nil }
        }
        if webFrame == nil {
            if structuralFrame != winFrame || t - lastSearch < 0.15 {
                structuralFrame = winFrame
                structuralPage = WindowContent.resolveContent(windowID: kCGNullWindowID, processID: pid, frame: winFrame)?.rect
            }
            webFrame = structuralPage
        } else { structuralPage = nil; structuralFrame = nil }
        if webFrame == nil, !warnedNoWeb {
            warnedNoWeb = true
            logger.warning("No verified page bounds for \(bid, privacy: .public); retaining full source until evidence arrives")
        } else if webFrame != nil { warnedNoWeb = false }
        var ui = false
        if let wf = webFrame, let fe = element(sys, kAXFocusedUIElementAttribute as CFString), let ff = frame(of: fe),
           ff.width > 0, ff.height > 0 {
            ui = !wf.contains(CGPoint(x: ff.midX, y: ff.midY))
        }
        emit(t, front: true, window: winFrame, web: webFrame, ui: ui)
    }

    /// Selected-window recordings must not follow an unrelated foreground app.
    private func pollSelectedWindow(_ id: CGWindowID, at t: Double, system: AXUIElement) {
        guard let windows = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let item = windows.first,
              let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let bid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
              Self.browsers.contains(bid),
              let bounds = item[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              rect.width > 8, rect.height > 8 else {
            selectedOrigin = nil; lastSelectedFrame = nil; lastSelectedPage = nil
            return emit(t, front: false)
        }
        selectedOrigin = rect.origin
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        if pid != enabledPID {
            enabledPID = pid; lastSelectedPage = nil; lastAXEnable = -10
        }
        if Self.chromium.contains(bid), lastSelectedPage == nil, t - lastAXEnable >= 2 {
            lastAXEnable = t
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        if lastSelectedFrame != rect || t - lastSearch >= 0.5 {
            lastSearch = t
            lastSelectedFrame = rect
            lastSelectedPage = WindowContent.resolveContent(windowID: id, processID: pid, frame: rect)?.rect
        }
        var ui = false
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
           let page = lastSelectedPage,
           let focus = element(system, kAXFocusedUIElementAttribute as CFString),
           let f = frame(of: focus), rect.contains(CGPoint(x: f.midX, y: f.midY)) {
            ui = !page.contains(CGPoint(x: f.midX, y: f.midY))
        }
        emit(t, front: true, window: rect, web: lastSelectedPage, ui: ui)
    }

    private func emitWindowFallback(_ t: Double, pid: pid_t) {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let id = window[kCGWindowNumber as String] as? UInt32,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 240, rect.height >= 135 else { continue }
            let page = WindowContent.contentRect(windowID: id, processID: pid, frame: rect)
            return emit(t, front: true, window: rect, web: page)
        }
        emit(t, front: true)
    }

    private func emit(_ t: Double, front: Bool, window: CGRect? = nil, web: CGRect? = nil, ui: Bool = false) {
        let origin = geometry.originPt()
        let o = selectedOrigin ?? CGPoint(x: origin.x, y: origin.y)
        let current = geometry.currentScale?() ?? geometry.pixelsPerPoint
        let k = current.isFinite && current > 0 ? current : geometry.pixelsPerPoint
        func px(_ r: CGRect?) -> PxRect {
            guard let r, !r.isNull, r.width.isFinite, r.height.isFinite else { return PxRect(x: 0, y: 0, w: 0, h: 0) }
            return PxRect(x: (r.minX - o.x) * k, y: (r.minY - o.y) * k,
                          w: r.width * k, h: r.height * k)
        }
        var flags: ViewportRecord.Flags = []
        if front { flags.insert(.browserFront) }
        if ui { flags.insert(.uiFocus) }
        let boundedPage: CGRect? = {
            guard let web, let window else { return nil }
            let overlap = web.intersection(window)
            guard !overlap.isNull, overlap.width > 8, overlap.height > 8 else { return nil }
            return overlap
        }()
        let w = px(boundedPage)
        recordedSamples += 1
        if w.isValid { flags.insert(.webValid); validSamples += 1 }
        writer.append(ViewportRecord(t: t, flags: flags, window: px(window), web: w))
        if t - lastFlush >= 0.25 {
            writer.flush(sync: t - lastFlush >= 2.0)
            lastFlush = t
        }
    }

    /// BFS, depth <= 14, <= 600 nodes. Returns the largest AXWebArea so the
    /// DevTools pane or a popup never wins over the real page.
    private func findWebArea(in root: AXUIElement) -> AXUIElement? {
        var nodes: [(AXUIElement, Int)] = [(root, 0)]
        var best: (AXUIElement, Double)?
        var visited = 0, head = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        while head < nodes.count, visited < 600, ProcessInfo.processInfo.systemUptime < deadline {
            let (el, depth) = nodes[head]; head += 1; visited += 1
            AXUIElementSetMessagingTimeout(el, 0.04)
            if role(el) == "AXWebArea" {
                if let f = frame(of: el), f.width * f.height > (best?.1 ?? 0) {
                    best = (el, f.width * f.height)
                }
                continue
            }
            if depth < 14 { for c in children(el) { nodes.append((c, depth + 1)) } }
        }
        return best?.0
    }
}

// MARK: AX helpers (free functions; no shared state, never on a hot queue)

private func element(_ el: AXUIElement, _ attr: CFString) -> AXUIElement? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr, &v) == .success,
          let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

private func children(_ el: AXUIElement) -> [AXUIElement] {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success,
          let arr = v as? [AXUIElement] else { return [] }
    return arr
}

private func role(_ el: AXUIElement) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &v) == .success else { return nil }
    return v as? String
}

private func frame(of el: AXUIElement) -> CGRect? {
    var p: CFTypeRef?, s: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success,
          AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success,
          let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
    return CGRect(origin: pt, size: sz)
}
