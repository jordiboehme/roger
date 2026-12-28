import Foundation

/// Writes `teams-debug.log` next to the transcript: what Roger saw in the
/// Teams window and why it did what it did, on the clock of the transcript.
///
/// Names become `Person N` and other texts `text(<length>)`, so the file can
/// be passed on. Only a fixed list of words that Teams itself uses is kept.
struct TeamsDebugLog: Sendable {
    static let fileName = "teams-debug.log"
    static let mostStructures = 12
    static let mostNodes = 1500

    let url: URL
    private var names: [String] = []
    private(set) var structures = 0

    init(folder: URL, people: [String] = []) {
        url = folder.appendingPathComponent(Self.fileName)
        names = people
    }

    // MARK: - Lines

    mutating func write(_ kind: String, _ text: String, at time: Double) {
        append("[\(Self.clock(time))] \(kind.padding(toLength: 9, withPad: " ", startingAt: 0)) \(text)\n")
    }

    private func append(_ text: String) {
        let data = Data(text.utf8)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? data.write(to: url)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    static func clock(_ time: Double) -> String {
        let total = max(0, Int(time.rounded()))
        return String(format: "%02d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
    }

    // MARK: - Names

    mutating func meet(_ people: [String]) {
        for name in people where !names.contains(name) { names.append(name) }
    }

    mutating func alias(_ name: String) -> String {
        meet([name])
        return "Person \(names.firstIndex(of: name)! + 1)"
    }

    // MARK: - Structure of a window

    /// Writes the elements of a window. False when the log has enough of them.
    @discardableResult
    mutating func writeStructure(_ window: TeamsWindowNode, reason: String, at time: Double) -> Bool {
        guard structures < Self.mostStructures else { return false }
        structures += 1
        write("structure", "\(structures) of at most \(Self.mostStructures), \(reason)", at: time)
        var lines = ""
        var count = 0
        window.walk { node, depth in
            count += 1
            guard count <= Self.mostNodes else { return false }
            lines += "    " + String(repeating: "  ", count: min(depth, 40)) + describe(node, in: window) + "\n"
            return true
        }
        if count > Self.mostNodes { lines += "    (cut after \(Self.mostNodes) elements)\n" }
        append(lines)
        return true
    }

    func describe(_ node: TeamsWindowNode, in window: TeamsWindowNode) -> String {
        var parts = [node.role + (node.subrole.isEmpty ? "" : "/\(node.subrole)")]
        if !node.domID.isEmpty { parts.append("#" + Self.hideIDs(node.domID)) }
        parts += node.classes.map { "." + Self.hideIDs($0) }
        // The place inside the window, not on the screen.
        let origin = window.frame.origin
        parts.append("(\(Self.whole(node.frame.minX - origin.x)),\(Self.whole(node.frame.minY - origin.y)) \(Self.whole(node.frame.width))x\(Self.whole(node.frame.height)))")
        if !node.title.isEmpty { parts.append("title=\"\(hideTexts(node.title))\"") }
        if !node.label.isEmpty { parts.append("label=\"\(hideTexts(node.label))\"") }
        if !node.value.isEmpty { parts.append("value=\"\(hideTexts(node.value))\"") }
        return parts.joined(separator: " ")
    }

    /// Accessibility can report frames that do not fit into an Int.
    private static func whole(_ value: CGFloat) -> Int {
        value.isFinite ? Int(max(-99999, min(99999, value.rounded()))) : 0
    }

    // MARK: - Hiding

    /// Words of Teams itself, in English and German. Nothing else is kept.
    private static let keptWords: Set<String> = Set("""
    a area audio aus available away bar bildschirm by call camera chat close compact content context control controls das der die du \
    ein eigenes einblenden external extern fit frame from gallery galerie gast geteilt geteilte geteilter guest hand has ich ihr im \
    inhalt inhalte is ist kamera kontextmenü leave mein meeting menu menü me microphone mikrofon more mute muted myself nicht niemand \
    nobody of off on options optionen organisator organizer participant participants pin pinned presenter presenting raised \
    is screen shared sharing share sie speaking spotlight spricht stage stumm stummgeschaltet teams teilen teilnehmer teilt to \
    unmute unmuted unverified verfügbar verlassen video view von you microsoft window is with
    """.split(whereSeparator: { $0.isWhitespace || $0 == "\\" }).map(String.init))

    /// Replaces the names, then every piece between commas and bars that has
    /// a word that is not on the list.
    func hideTexts(_ text: String) -> String {
        var text = text
        var placeholders: [String] = []
        for (index, name) in names.enumerated().sorted(by: { $0.element.count > $1.element.count }) where text.contains(name) {
            let mark = "\u{1}\(placeholders.count)\u{1}"
            placeholders.append("Person \(index + 1)")
            text = text.replacingOccurrences(of: name, with: mark)
        }
        let pieces = text.split(separator: ",", omittingEmptySubsequences: false).map { part in
            part.split(separator: "|", omittingEmptySubsequences: false).map { hidePiece(String($0)) }.joined(separator: " | ")
        }
        var result = pieces.joined(separator: ", ")
        for (index, placeholder) in placeholders.enumerated() {
            result = result.replacingOccurrences(of: "\u{1}\(index)\u{1}", with: placeholder)
        }
        return result
    }

    private func hidePiece(_ piece: String) -> String {
        let piece = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        // Words next to a name stay readable: "text(7) shared by Person 1".
        return piece.split(whereSeparator: \.isWhitespace).map { word in
            if word.hasPrefix("\u{1}"), word.dropFirst().contains("\u{1}") {
                let end = word.lastIndex(of: "\u{1}")!
                return String(word[...end])
            }
            let plain = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
            return plain.isEmpty || Self.keptWords.contains(plain) ? String(word) : "text(\(word.count))"
        }.joined(separator: " ")
    }

    /// Element IDs can hold the ID of a user or a meeting.
    static func hideIDs(_ id: String) -> String {
        let digits = id.filter(\.isNumber).count
        if id.contains("@") || id.count > 60 || digits >= 6 { return "id(\(id.count))" }
        return id
    }
}
