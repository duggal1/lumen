import Foundation

/// Present one readable transcript while keeping the independent recognitions
/// in TranscriptFile. Microphone wins overlap; unopposed system words survive.
public enum TranscriptMerge {
    public static func combine(microphone: Transcript?, system: Transcript?) -> Transcript {
        func valid(_ words: [WordToken]) -> [WordToken] {
            words.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && $0.end > 0 }
                .map { w in var x = w; x.start = max(0, x.start); return x }
                .sorted { $0.start < $1.start }
        }
        let mic = valid(microphone?.words ?? [])
        let sys = valid(system?.words ?? [])
        var intervals: [(Double, Double)] = []
        for word in mic {
            if let last = intervals.last, word.start <= last.1 {
                intervals[intervals.count - 1].1 = max(last.1, word.end)
            } else { intervals.append((word.start, word.end)) }
        }
        var cursor = 0
        let retained = sys.filter { word in
            while cursor < intervals.count, intervals[cursor].1 <= word.start { cursor += 1 }
            return cursor == intervals.count || intervals[cursor].0 >= word.end
        }
        let words = (mic + retained).sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end < $1.end }
            return $0.text < $1.text
        }
        return Transcript(words: words, locale: microphone?.locale ?? system?.locale ?? "en-US")
    }

    /// The stored edits are word-indexed. Re-recognition may insert system
    /// words before them; remap only the same word at the same source moment.
    public static func remapEdits(_ plan: CaptionPlan, from old: [WordToken], to new: [WordToken]) -> CaptionPlan {
        var result = plan
        func match(_ index: Int) -> Int? {
            guard old.indices.contains(index) else { return nil }
            let word = old[index]
            return new.indices.filter {
                new[$0].text.caseInsensitiveCompare(word.text) == .orderedSame &&
                abs(new[$0].start - word.start) < 0.25 && abs(new[$0].end - word.end) < 0.25
            }.min { abs(new[$0].start - word.start) < abs(new[$1].start - word.start) }
        }
        result.deletedWords = Array(Set(plan.deletedWords.compactMap(match))).sorted()
        result.textEdits = [:]
        for (key, value) in plan.textEdits.sorted(by: { $0.key < $1.key }) {
            if let index = Int(key), let target = match(index) { result.textEdits[String(target)] = value }
        }
        return result
    }
}
