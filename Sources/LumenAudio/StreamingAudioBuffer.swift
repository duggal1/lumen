import Foundation

/// Chunked streaming replacement for whole-program `[Float]` materialisation
/// on the audio hot path (plan §12.2: "audio DSP streams in chunks — today:
/// ~659 MiB per hour of mono material held whole", `Docs/Part-05/5E-audio.md`).
///
/// # Problem
/// `AudioIO.readMono/readStereo` decode an entire program into whole-file
/// arrays (≈659 MiB/hour mono, ≈1.29 GiB/hour stereo Float32 at 48 kHz), and
/// whole-program DSP/mastering passes hold several such buffers at once. On
/// an 8 GB target that is the difference between streaming and swapping.
///
/// # Design
/// Samples arrive via `appendMono`/`appendStereo` in any piece sizes and are
/// stored in fixed-size chunks (`chunkFrames`, default 48,000 = 1 s at
/// `AudioIO.fs`). Reads are windowed:
/// - `window(from:to:)` — exact frame slice, or `nil` when the range is
///   unavailable (out of range, or evicted under ring retention). Never
///   silently returns wrong/zero-padded audio (plan §10 no-fallback law).
/// - `clampedWindow(from:to:)` — intersection with the retained range.
/// - `forEachWindow(windowFrames:_:)` — forward streaming iteration for DSP
///   that must never hold more than one window (plus chunk assembly) at a
///   time. Stateful DSP (biquads, compressors, ducking envelopes) keeps its
///   state in caller-side variables captured by the closure and carried
///   across windows; this type is the storage/windowing layer only.
///
/// Retention is explicit: `.unbounded` keeps every chunk (total payload
/// equals the whole-program buffer — chunking alone saves peak *working-set*
/// allocations in DSP, not retained storage), while `.ring(maxChunks:)`
/// evicts oldest whole chunks past the bound, making retained memory a
/// constant independent of program length (e.g. 64 × 1 s stereo ≈ 24.6 MB).
/// A file-backed provider can feed the same API chunk-by-chunk (see the
/// Mixer patch request below), at which point even `.unbounded` never needs
/// to hold the program resident.
///
/// # ORCHESTRATOR PATCH REQUEST — Mixer/Audio lane (A08 owns `Mixer.swift`;
/// A11 does not edit it)
/// 1. Decode sources (mic/system/music) via `AudioIO.readStereoWindow` /
///    `readMonoPrefix`-style bounded reads (already windowed file APIs in
///    `AudioIO.swift`) in `chunkFrames`-sized pieces into one
///    `StreamingAudioBuffer` per stem; drop the whole-program
///    `SampleCache`/`StereoSampleCache` decoded arrays for long takes.
/// 2. Run mapping/DSP/mastering through `forEachWindow`, carrying filter/
///    envelope state across windows in the closure; preview windows read
///    `window(from:to:)` around the playhead (bounded look-ahead) instead
///    of the whole-program prefix.
/// 3. Preserve `AudioRange.prefix` semantics by stopping iteration at the
///    prefix frame; keep the existing cancellation checks per window.
/// 4. `MixedAudio`/`AudioStem` remain whole-program value types at the
///    export boundary until the exporter grows a streaming sink — patch
///    that boundary in the same integration step or keep exports on the
///    legacy path explicitly (do not silently mix both).
public struct StreamingAudioBuffer: Sendable {
    /// One retained chunk: planar channels, `right == nil` for mono buffers.
    /// Every chunk except the most recent holds exactly `chunkFrames` frames.
    public struct Chunk: Sendable, Equatable {
        public var left: [Float]
        public var right: [Float]?
        public init(left: [Float], right: [Float]? = nil) {
            self.left = left
            self.right = right
        }
    }

    /// A frame-exact window read. `startFrame` is the absolute program frame
    /// of `left[0]` (0-based from the first appended sample).
    public struct Window: Sendable, Equatable {
        public var startFrame: Int64
        public var left: [Float]
        public var right: [Float]?
        public init(startFrame: Int64, left: [Float], right: [Float]? = nil) {
            self.startFrame = startFrame
            self.left = left
            self.right = right
        }
        public var frameCount: Int { left.count }
        public var endFrame: Int64 { startFrame + Int64(left.count) }
    }

    /// How much of the program stays resident.
    public enum Retention: Sendable, Equatable {
        /// Keep every chunk; retained payload grows with program length.
        case unbounded
        /// Evict oldest whole chunks beyond `maxChunks` retained chunks;
        /// retained payload is bounded by `maxChunks * chunkFrames` frames.
        case ring(maxChunks: Int)
    }

    public let channelCount: Int
    public let chunkFrames: Int
    public let retention: Retention

    private var chunks: [Chunk] = []
    /// Absolute chunk index of `chunks[0]` (advances under ring eviction).
    private var chunkBaseIndex: Int = 0
    private var totalFrames64: Int64 = 0

    /// Failable: invalid configurations (channel count other than 1/2,
    /// non-positive chunk size or ring bound) are caller errors and fail
    /// loudly here rather than being silently clamped.
    public init?(channelCount: Int = 2, chunkFrames: Int = 48_000, retention: Retention = .unbounded) {
        guard channelCount == 1 || channelCount == 2, chunkFrames > 0 else { return nil }
        if case .ring(let maxChunks) = retention {
            guard maxChunks > 0 else { return nil }
        }
        self.channelCount = channelCount
        self.chunkFrames = chunkFrames
        self.retention = retention
    }

    /// Total frames ever appended (program length).
    public var totalFrames: Int64 { totalFrames64 }
    /// First frame still retained; 0 unless ring eviction has run.
    public var firstRetainedFrame: Int64 { Int64(chunkBaseIndex) * Int64(chunkFrames) }
    public var retainedChunkCount: Int { chunks.count }
    /// Frames still resident (`totalFrames - firstRetainedFrame`).
    public var retainedFrameCount: Int64 { totalFrames64 - firstRetainedFrame }
    /// Retained payload bytes (Float32), excluding array-header overhead.
    public var retainedBytes: Int {
        chunks.reduce(0) { $0 + $1.left.count * 4 + ($1.right?.count ?? 0) * 4 }
    }

    /// Appends mono samples (mono buffers only). Returns `false` — leaving
    /// the buffer unchanged — on a stereo buffer or an empty slice.
    @discardableResult
    public mutating func appendMono(_ samples: ArraySlice<Float>) -> Bool {
        guard channelCount == 1, !samples.isEmpty else { return false }
        var rest = samples
        while !rest.isEmpty {
            if chunks.isEmpty || chunks[chunks.count - 1].left.count == chunkFrames {
                chunks.append(Chunk(left: []))
                evictIfNeeded()
            }
            let room = chunkFrames - chunks[chunks.count - 1].left.count
            let take = min(room, rest.count)
            chunks[chunks.count - 1].left.append(contentsOf: rest.prefix(take))
            rest = rest.dropFirst(take)
            totalFrames64 += Int64(take)
        }
        return true
    }

    /// Appends planar stereo samples (stereo buffers only). `left` and
    /// `right` must have equal counts; mismatches return `false` with the
    /// buffer unchanged — never a silent truncate or duplicate.
    @discardableResult
    public mutating func appendStereo(left: ArraySlice<Float>, right: ArraySlice<Float>) -> Bool {
        guard channelCount == 2, !left.isEmpty, left.count == right.count else { return false }
        var restLeft = left
        var restRight = right
        while !restLeft.isEmpty {
            if chunks.isEmpty || chunks[chunks.count - 1].left.count == chunkFrames {
                chunks.append(Chunk(left: [], right: []))
                evictIfNeeded()
            }
            let room = chunkFrames - chunks[chunks.count - 1].left.count
            let take = min(room, restLeft.count)
            chunks[chunks.count - 1].left.append(contentsOf: restLeft.prefix(take))
            if var r = chunks[chunks.count - 1].right {
                r.append(contentsOf: restRight.prefix(take))
                chunks[chunks.count - 1].right = r
            }
            restLeft = restLeft.dropFirst(take)
            restRight = restRight.dropFirst(take)
            totalFrames64 += Int64(take)
        }
        return true
    }

    /// Exact slice `[from..<to]` of the program (frame units), or `nil` if
    /// the range is negative, inverted, beyond `totalFrames`, or touches
    /// evicted frames. An empty range (`from == to`) inside the retained
    /// span returns an empty window.
    public func window(from: Int64, to: Int64) -> Window? {
        guard from >= 0, to >= from, to <= totalFrames64, from >= firstRetainedFrame else { return nil }
        if from == to {
            return Window(startFrame: from, left: [], right: channelCount == 2 ? [] : nil)
        }
        var left: [Float] = []
        left.reserveCapacity(Int(to - from))
        var right: [Float] = []
        if channelCount == 2 { right.reserveCapacity(Int(to - from)) }
        var f = from
        while f < to {
            let rel = Int(f) / chunkFrames - chunkBaseIndex
            guard rel >= 0, rel < chunks.count else { return nil }
            let chunk = chunks[rel]
            let local = Int(f) % chunkFrames
            let take = min(to - f, Int64(chunk.left.count - local))
            guard take > 0 else { return nil }
            left.append(contentsOf: chunk.left[local..<(local + Int(take))])
            if channelCount == 2 {
                right.append(contentsOf: (chunk.right ?? [])[local..<(local + Int(take))])
            }
            f += take
        }
        return Window(startFrame: from, left: left, right: channelCount == 2 ? right : nil)
    }

    /// The intersection of `[from..<to]` with the retained span, or `nil`
    /// when the intersection is empty (or the request is inverted). Ranges
    /// reaching before frame 0 clamp to the first retained frame, which the
    /// returned window's `startFrame` makes explicit to the caller.
    public func clampedWindow(from: Int64, to: Int64) -> Window? {
        guard to >= from else { return nil }
        let lo = max(from, firstRetainedFrame)
        let hi = min(to, totalFrames64)
        guard hi >= lo else { return nil }
        return window(from: lo, to: hi)
    }

    /// Whether `window(from:to:)` would succeed, without copying samples.
    public func isAvailable(from: Int64, to: Int64) -> Bool {
        from >= 0 && to >= from && to <= totalFrames64 && from >= firstRetainedFrame
    }

    /// Streams retained audio in order as windows of `windowFrames` frames
    /// (last window may be shorter). Starts at `firstRetainedFrame` — under
    /// ring eviction the first window's `startFrame` exposes the gap rather
    /// than silently starting at 0. Peak extra memory is one window plus
    /// readout chunk assembly, independent of program length.
    public func forEachWindow(windowFrames: Int, _ body: (Window) throws -> Void) rethrows {
        guard windowFrames > 0 else { return }
        var start = firstRetainedFrame
        while start < totalFrames64 {
            let end = min(start + Int64(windowFrames), totalFrames64)
            if let w = window(from: start, to: end) { try body(w) }
            start = end
        }
    }

    /// Drops oldest whole chunks past the ring bound. Only complete chunks
    /// are ever dropped (the newest chunk may be partial and is kept), so
    /// `firstRetainedFrame` always lands on a chunk boundary.
    private mutating func evictIfNeeded() {
        if case .ring(let maxChunks) = retention {
            while chunks.count > maxChunks {
                chunks.removeFirst()
                chunkBaseIndex += 1
            }
        }
    }
}
