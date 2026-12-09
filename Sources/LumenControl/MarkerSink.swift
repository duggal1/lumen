import Foundation
import os
import LumenCore
import LumenActuator

/// Forwards markers from a script run into the running recording.
///
/// The sink protocol is non-throwing (it lives in LumenActuator), so a
/// rejected marker cannot be thrown to the runner. Instead the failure is
/// kept in `lastFailure` and logged as a fault: demo markers are zoom
/// ground truth, and losing one silently used to look exactly like success.
final class EngineMarkerSink: MarkerSink, @unchecked Sendable {
    let engine: Engine
    private let lock = NSLock()
    private var storedFailure: String?
    private static let log = Logger(subsystem: "com.lumen.studio", category: "control")

    /// The most recent recording failure, or nil when the last marker landed.
    var lastFailure: String? { lock.withLock { storedFailure } }

    init(engine: Engine) { self.engine = engine }

    func record(marker: CaptureMarker) async {
        do {
            try await engine.addMarker(marker)
            lock.withLock { storedFailure = nil }
        } catch {
            let message = error.localizedDescription
            lock.withLock { storedFailure = message }
            Self.log.error("marker sink failed to record marker \(marker.id, privacy: .public): \(message, privacy: .public)")
        }
    }
}
