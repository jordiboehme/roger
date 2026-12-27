import FluidAudio
import Foundation

/// Makes the word timings of a transcript cover its whole text.
///
/// Cohere Transcribe times most words, but not all: a lone dash, a word the
/// aligner could not place or, without the timing models, every word. Meetings
/// and speaker labels are built from the timings, so a missing one would drop
/// words from the transcript. Text between two timed words gets a time between
/// them.
enum TranscriptTimings {
    static func complete(_ timings: [TokenTiming], text: String, duration: Double) -> [TokenTiming] {
        let marker = ASRConstants.sentencePieceWordBoundary
        var result: [TokenTiming] = []
        var cursor = text.startIndex
        var lastEnd = 0.0

        /// Adds one word. A new word starts with the marker; text that follows
        /// without a space, like a dash, joins the word before it. Chinese and
        /// Japanese have no spaces, so there every timed piece is a word.
        func append(_ range: Range<String.Index>, id: Int, start: Double, end: Double, confidence: Float) {
            let startsWord = range.lowerBound == text.startIndex
                || text[text.index(before: range.lowerBound)].isWhitespace
                || text[range.lowerBound].isUnspacedScript
            result.append(TokenTiming(
                token: (startsWord ? marker : "") + text[range], tokenId: id,
                startTime: start, endTime: end, confidence: confidence
            ))
        }

        /// Adds the untimed text before `end`, spread between the last word and `until`.
        func fill(upTo end: String.Index, until: Double) {
            let pieces = text[cursor..<end].split(whereSeparator: \.isWhitespace)
            guard !pieces.isEmpty else { return }
            let step = max(0, until - lastEnd) / Double(pieces.count)
            for (index, piece) in pieces.enumerated() {
                let start = lastEnd + step * Double(index)
                append(piece.startIndex..<piece.endIndex, id: -1, start: start, end: start + step, confidence: 0)
            }
        }

        for timing in timings {
            let word = timing.token
                .replacingOccurrences(of: marker, with: "")
                .trimmingCharacters(in: .whitespaces)
            // A word the text does not have is skipped: its text, if any, is
            // filled in before the next match.
            guard !word.isEmpty, let range = wholeWord(word, in: text, from: cursor) else { continue }
            fill(upTo: range.lowerBound, until: max(lastEnd, timing.startTime))
            append(range, id: timing.tokenId, start: timing.startTime, end: timing.endTime, confidence: timing.confidence)
            cursor = range.upperBound
            lastEnd = max(lastEnd, timing.endTime)
        }
        // After the last timed word, words run at a normal pace instead of
        // being stretched over the silence at the end.
        let rest = Double(text[cursor...].split(whereSeparator: \.isWhitespace).count)
        let end = timings.isEmpty ? duration : min(duration, lastEnd + rest * 0.4)
        fill(upTo: text.endIndex, until: max(lastEnd, end))
        return result
    }

    /// The next place where `word` is not a part of a longer word: "the" is not in "other".
    private static func wholeWord(_ word: String, in text: String, from start: String.Index) -> Range<String.Index>? {
        var from = start
        while let range = text.range(of: word, range: from..<text.endIndex) {
            let cutsBefore = range.lowerBound > text.startIndex
                && continues(text[text.index(before: range.lowerBound)], text[range.lowerBound])
            let cutsAfter = range.upperBound < text.endIndex
                && continues(text[text.index(before: range.upperBound)], text[range.upperBound])
            if !cutsBefore, !cutsAfter { return range }
            from = text.index(after: range.lowerBound)
        }
        return nil
    }

    private static func continues(_ a: Character, _ b: Character) -> Bool {
        (a.isLetter || a.isNumber) && (b.isLetter || b.isNumber) && !a.isUnspacedScript && !b.isUnspacedScript
    }
}

extension Character {
    /// Chinese and Japanese characters, written without spaces between words.
    var isUnspacedScript: Bool {
        guard let scalar = unicodeScalars.first?.value else { return false }
        switch scalar {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x323AF: return true
        default: return false
        }
    }
}
