import FluidAudio
import Testing
@testable import Roger

struct TranscriptTimingsTests {
    private func t(_ word: String, _ start: Double, _ end: Double) -> TokenTiming {
        TokenTiming(token: "▁" + word, tokenId: -1, startTime: start, endTime: end, confidence: 1)
    }

    private func joined(_ tokens: [TokenTiming]) -> String {
        SpeakerAligner.segment(tokens: tokens, gapThreshold: 1000).map(\.text).joined()
    }

    @Test func completeTimingsStayAsTheyAre() {
        let tokens = [t("Hello,", 0.1, 0.4), t("world.", 0.5, 0.9)]
        let result = TranscriptTimings.complete(tokens, text: "Hello, world.", duration: 2)
        #expect(result.map(\.token) == tokens.map(\.token))
        #expect(result.map(\.startTime) == [0.1, 0.5])
    }

    @Test func untimedWordsAreKept() {
        let text = "Well – we ship it next week. Really!"
        let result = TranscriptTimings.complete(
            [t("Well", 0, 0.3), t("we", 1, 1.2), t("week.", 3, 3.4)], text: text, duration: 10
        )
        #expect(joined(result) == text)
        #expect(zip(result, result.dropFirst()).allSatisfy { $0.startTime <= $1.startTime })
        #expect(result.last!.endTime <= 4)
    }

    @Test func aWordTheTextLacksIsSkipped() {
        let result = TranscriptTimings.complete([t("one", 0, 1), t("ghost", 1, 2), t("three", 2, 3)], text: "one two three", duration: 3)
        #expect(joined(result) == "one two three")
    }

    @Test func noTimingsSpreadTheTextOverTheAudio() {
        let result = TranscriptTimings.complete([], text: "one two three four", duration: 8)
        #expect(result.map(\.startTime) == [0, 2, 4, 6])
        #expect(TranscriptTimings.complete([], text: "", duration: 8).isEmpty)
    }

    @Test func japaneseStaysWithoutSpaces() {
        let text = "今日は、いい天気です。"
        let result = TranscriptTimings.complete([t("今日", 0, 0.5), t("は", 0.5, 0.6), t("いい", 1, 1.3), t("天気", 1.3, 1.8), t("です", 1.8, 2)], text: text, duration: 3)
        #expect(joined(result) == text)
    }

    /// "the" must not match inside the untimed "other".
    @Test func onlyWholeWordsMatch() {
        let text = "some other day the well—we part"
        let result = TranscriptTimings.complete([t("the", 3, 3.2), t("we", 4, 4.2)], text: text, duration: 6)
        #expect(joined(result) == text)
        #expect(result.first { $0.token.hasSuffix("the") }?.startTime == 3)
    }

    @Test func piecesJoinWithoutSpacesInJapanese() {
        #expect(SpeakerAligner.joined(["今日は。", "いい天気。"]) == "今日は。いい天気。")
        #expect(SpeakerAligner.joined(["Hello there.", "Fine."]) == "Hello there. Fine.")
    }
}
