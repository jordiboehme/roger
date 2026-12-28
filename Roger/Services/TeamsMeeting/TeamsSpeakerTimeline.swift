import Foundation

/// Who Teams marked as speaking, on the clock of the transcript. Saved as
/// `teams-speakers.json` in the meeting folder, so a retry has it too.
struct TeamsSpeakerTimeline: Codable, Sendable, Equatable {
    static let fileName = "teams-speakers.json"

    struct Span: Codable, Sendable, Equatable {
        var start: Double
        var end: Double
        /// In the order in which Teams marked them, the newest last.
        var speakers: [String]
    }

    /// One voice of the recording and the name it got.
    struct Match: Sendable, Equatable {
        let voice: String
        /// Nil when the marks are not clear enough.
        let name: String?
        /// The best candidate, also when it was not good enough.
        let best: String?
        /// Share of the best candidate, 0-1.
        let share: Double
        /// Seconds of this voice while Teams marked somebody.
        let seconds: Double
    }

    /// Everybody seen in the call except the user, in order of appearance.
    private(set) var people: [String] = []
    private(set) var spans: [Span] = []

    /// Teams marks a voice up to a second late and drops the mark one to two
    /// seconds after it. nyx measured that this shift fits best.
    static let lag = 0.3
    /// Longest time between two looks that still counts as one span.
    static let longestStep = 4.0
    static let neededSeconds = 3.0
    static let neededShare = 0.6

    init() {}

    mutating func meet(_ names: [String]) {
        for name in names where !people.contains(name) { people.append(name) }
    }

    /// Adds one look. `speakers` is nil when the look does not say who spoke.
    mutating func add(at time: Double, speakers: [String]?) {
        guard let speakers else {
            lastLook = nil
            return
        }
        defer { lastLook = time }
        let before = spans.last?.speakers ?? []
        let ordered = before.filter(speakers.contains) + speakers.filter { !before.contains($0) }
        guard let lastLook, time > lastLook, time - lastLook <= Self.longestStep, let last = spans.indices.last else {
            spans.append(Span(start: time, end: time, speakers: ordered))
            return
        }
        spans[last].end = time
        if ordered != before { spans.append(Span(start: time, end: time, speakers: ordered)) }
    }

    /// Not saved: a loaded timeline gets no more looks.
    private var lastLook: Double?

    private enum CodingKeys: String, CodingKey { case people, spans }

    /// Gives each voice the name that was marked for most of its speech. The
    /// whole meeting decides, so a late mark here and there does no harm.
    func matches(for segments: [SpeakerSegment]) -> [Match] {
        var seconds: [String: [String: Double]] = [:]
        var order: [String] = []
        // Both lists are in time order, so the search start only moves on.
        var first = 0
        for segment in segments.sorted(by: { $0.startTime < $1.startTime }) {
            if !order.contains(segment.speakerId) { order.append(segment.speakerId) }
            while first < spans.count, spans[first].end - Self.lag <= segment.startTime { first += 1 }
            for span in spans[first...] {
                let start = span.start - Self.lag
                guard start < segment.endTime else { break }
                // Two marks: the older one is a person who just finished.
                guard let name = span.speakers.last else { continue }
                let overlap = min(span.end - Self.lag, segment.endTime) - max(start, segment.startTime)
                if overlap > 0 { seconds[segment.speakerId, default: [:]][name, default: 0] += overlap }
            }
        }
        return order.map { voice in
            let votes = seconds[voice] ?? [:]
            let total = votes.values.reduce(0, +)
            guard let best = votes.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), total > 0 else {
                return Match(voice: voice, name: nil, best: nil, share: 0, seconds: 0)
            }
            let share = best.value / total
            let clear = best.value >= Self.neededSeconds && share >= Self.neededShare
            return Match(voice: voice, name: clear ? best.key : nil, best: best.key, share: share, seconds: total)
        }
    }

    func save(to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }

    static func load(from folder: URL) -> TeamsSpeakerTimeline? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(TeamsSpeakerTimeline.self, from: data)
    }
}
