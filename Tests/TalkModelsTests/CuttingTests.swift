import Testing
@testable import TalkModels

@Suite struct CuttingTests {
    @Test func gluesCutsAndSplitsPads() {
        let chunks = Cutting.chunks([(1, 19), (19.02, 30), (30.5, 33), (33.5, 45), (47, 48)], total: 60)
        // Разрез VAD без паузы - запас по 2 с с обеих сторон и слова до/после разреза; пауза 0.5 с - склейка с соседней,
        // пока кусок не длиннее 22 с; поля налезли - пауза делится посередине.
        let want = [
            SpeechChunk(start: 0.6, end: 21.02, to: 19.02),
            SpeechChunk(start: 17.02, end: 33.25, from: 19.02),
            SpeechChunk(start: 33.25, end: 45.6),
            SpeechChunk(start: 46.6, end: 48.6),
        ]
        #expect(chunks.count == want.count)
        for (a, b) in zip(chunks, want) {
            #expect(abs(a.start - b.start) < 1e-9 && abs(a.end - b.end) < 1e-9)
            #expect(a.from.map { abs($0 - b.from!) < 1e-9 } ?? (b.from == nil))
            #expect(a.to.map { abs($0 - b.to!) < 1e-9 } ?? (b.to == nil))
        }
    }

    @Test func overlappingTurnsMeetHalfway() {
        let turns = Cutting.ordered([
            Turn(start: 5, end: 9, voice: 0),
            Turn(start: 0, end: 6, voice: 3),
            Turn(start: 6.5, end: 8, voice: 3),
            Turn(start: 10, end: 12, voice: 0),
        ])
        #expect(turns == [Turn(start: 0, end: 5.5, voice: 1), Turn(start: 5.5, end: 9, voice: 2), Turn(start: 10, end: 12, voice: 2)])
    }

    @Test func phrasesByPauseAndSentenceEnd() {
        let pivot = [TimedWord(start: 0, end: 0.5, text: "Алло."), TimedWord(start: 0.7, end: 1.0, text: "Да"),
                     TimedWord(start: 1.1, end: 1.4, text: "слышу"), TimedWord(start: 2.2, end: 2.6, text: "ну")]
        let plain = [TimedWord(start: 0, end: 0.5, text: "алло"), TimedWord(start: 0.7, end: 1.0, text: "да"),
                     TimedWord(start: 1.1, end: 1.4, text: "слышу"), TimedWord(start: 2.2, end: 2.6, text: "ну")]
        let c = Recognized(start: 10, end: 13, speaker: "я", hyps: [:], words: ["a": pivot, "b": plain], offset: 10)
        let out = Cutting.phrases([c], models: ["a", "b"])
        #expect(out.map(\.hyps) == [["a": "Алло.", "b": "алло"], ["a": "Да слышу", "b": "да слышу"], ["a": "ну", "b": "ну"]])
        #expect(out.map(\.start) == [10, 10.7, 12.2])
    }

    @Test func wordsGoToOverlappingOrNearestVoice() {
        let words = [TimedWord(start: 0, end: 0.4, text: "Привет."), TimedWord(start: 0.5, end: 0.9, text: "Здравствуйте,"),
                     TimedWord(start: 1.0, end: 1.3, text: "как"), TimedWord(start: 3.0, end: 3.4, text: "хорошо")]
        let c = Recognized(start: 10, end: 14, speaker: "", hyps: [:], words: ["a": words, "b": words], offset: 10)
        // Последнее слово вне реплик - ближайшей, второго голоса.
        let turns = [Turn(start: 9.8, end: 10.45, voice: 1), Turn(start: 10.45, end: 11.5, voice: 2)]
        let out = Cutting.bySpeaker(c, models: ["a", "b"], turns: turns)
        #expect(out.map(\.speaker) == ["голос 1", "голос 2"])
        #expect(out.map { $0.hyps["a"] } == ["Привет.", "Здравствуйте, как хорошо"])
        #expect(out.map(\.start) == [10, 10.5])
    }
}
