import Testing
import LumenProject

@Suite struct TranscriptMergeTests {
    @Test func microphoneWinsOnlyOverlappingSystemWords() {
        let mic = Transcript(words: [WordToken(text: "mic", start: 2, end: 3)], locale: "en-US")
        let sys = Transcript(words: [
            WordToken(text: "before", start: 1, end: 2),
            WordToken(text: "overlap", start: 2.5, end: 3.5),
            WordToken(text: "after", start: 4, end: 5)
        ], locale: "en-US")
        #expect(TranscriptMerge.combine(microphone: mic, system: sys).words.map(\.text) == ["before", "mic", "after"])
        #expect(TranscriptMerge.combine(microphone: nil, system: sys) == sys)
    }
    @Test func insertedWordsDoNotMoveExistingCorrections() {
        let word = WordToken(text: "lumen", start: 2, end: 3)
        var plan = CaptionPlan()
        plan.textEdits = ["0": "Lumen"]
        let new = [WordToken(text: "intro", start: 0, end: 1), word]
        #expect(TranscriptMerge.remapEdits(plan, from: [word], to: new).textEdits == ["1": "Lumen"])
    }
}
