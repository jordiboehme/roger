import CoreGraphics
import Foundation

/// What one look at the Teams windows says about the call.
struct TeamsReading: Sendable, Equatable {
    struct Person: Sendable, Equatable {
        var name: String
        var isSelf: Bool
        var isSpeaking: Bool
    }

    struct SharedArea: Sendable, Equatable {
        /// Screen points, origin at the top left.
        var frame: CGRect
        var windowFrame: CGRect
        /// The rule that found the area, for the debug log.
        var sign: String
    }

    enum State: String, Sendable {
        /// The call window was read.
        case visible
        /// There is a call, but its window is minimized or hidden.
        case away
        /// The call window could not be read completely.
        case incomplete
        /// No window of Teams shows a call.
        case noCall
    }

    var state: State
    var people: [Person] = []
    /// A speaking frame on somebody whose name could not be read.
    var unknownSpeaker = false
    var sharedArea: SharedArea?
    /// Tiles whose name no rule could read.
    var unnamedTiles = 0

    /// The other people who are marked as speaking, or nil when the reading
    /// does not say who speaks.
    var speakers: [String]? {
        guard state == .visible, !unknownSpeaker else { return nil }
        return people.filter { $0.isSpeaking && !$0.isSelf }.map(\.name)
    }
}

/// Finds the people, the speaker and the shared screen in the Teams windows.
///
/// Teams documents none of this. The signs for tiles and the speaking frame
/// were seen in real calls by the projects nyx and hex (Nov/Dec 2026); most
/// class names of Teams are generated and change, these did not. The signs
/// for a shared screen are not confirmed in a real call yet, except the
/// label "Content shared by". `TeamsDebugLog` writes what the rules saw.
struct TeamsCallParser: Sendable {
    static let hangUpID = "hangup-button"
    static let nameBarClass = "vdi-occlusion"
    static let speakingClass = "vdi-frame-occlusion"
    static let ownTileClass = "vdi-dynamic-occlusion"

    /// Menus and text fields never hold tiles.
    static let skippedRoles: Set<String> = ["AXMenu", "AXMenuBar", "AXTextArea", "AXTextField"]
    private static let selfPrefixes = ["Myself video, ", "Mein Video, ", "Eigenes Video, "]
    private static let nameTags = [
        "(Guest)", "(External)", "(Unverified)", "(Organizer)", "Unverified",
        "(Gast)", "(Extern)", "(Nicht überprüft)", "(Organisator)", "Nicht überprüft",
    ]
    private static let selfTags = ["(You)", "(Me)", "(Sie)", "(Ich)", "(Du)"]
    private static let tileEndings: Set<String> = ["context menu is available", "has context menu"]
    private static let tileStates: Set<String> = [
        "muted", "unmuted", "pinned", "organizer", "organiser", "co-organizer", "presenter", "attendee", "guest", "meeting guest",
    ]
    private static let tileStatePrefixes = ["video is ", "fit to ", "has control of"]
    private static let speakingSuffixes = [" is speaking", " spricht"]
    private static let sharedLabels = [
        "content shared by", "shared content", "screen shared by", "geteilte inhalte", "geteilter inhalt", "inhalte geteilt von",
        "inhalt geteilt von", "bildschirm geteilt von",
    ]
    private static let sharedMarks = ["screenshare", "sharedcontent", "contentshare", "sharingstage", "sharedscreen", "screensharing"]
    static let smallestShare = CGSize(width: 240, height: 135)

    /// Names Teams wrote on a tile. The small call window has labels only,
    /// so its names are found with these.
    private(set) var knownNames: Set<String> = []

    mutating func read(_ windows: [TeamsWindow]) -> TeamsReading {
        let calls = windows.filter { Self.isCall($0.root) }
        guard !calls.isEmpty else { return TeamsReading(state: .noCall) }
        let present = calls.filter { !$0.isAway }
        guard !present.isEmpty else { return TeamsReading(state: .away) }

        // Names first: the small window may come before the big one.
        let tiles = present.map { Self.tiles(in: $0.root) }
        for tile in tiles.joined() { learnName(of: tile) }

        var reading = TeamsReading(state: present.contains(where: \.isCutShort) ? .incomplete : .visible)
        // The small window is the live one while both are open.
        let small = present.indices.filter { present[$0].root.subrole == "AXSystemDialog" && !tiles[$0].isEmpty }
        for index in small.isEmpty ? Array(present.indices) : small {
            readPeople(tiles[index], into: &reading)
        }
        for window in present { readSpokenLabels(window.root, into: &reading) }
        reading.sharedArea = present
            .compactMap { Self.sharedArea(in: $0.root) }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        return reading
    }

    // MARK: - Windows

    static func isCall(_ window: TeamsWindowNode) -> Bool {
        if window.title.hasPrefix("Meeting compact view") { return true }
        if window.contains(where: { $0.domID == hangUpID }) { return true }
        // The small window in another language: no title to go by.
        return window.subrole == "AXSystemDialog" && !tiles(in: window).isEmpty
    }

    /// Menu items that hold a name bar or a speaking frame.
    static func tiles(in window: TeamsWindowNode) -> [TeamsWindowNode] {
        var found: [TeamsWindowNode] = []
        window.walk { node, _ in
            if skippedRoles.contains(node.role) { return false }
            guard isTile(node) else { return true }
            found.append(node)
            return false
        }
        return found
    }

    static func isTile(_ node: TeamsWindowNode) -> Bool {
        node.role == "AXMenuItem" && node.contains { $0.classes.contains(nameBarClass) || $0.classes.contains(speakingClass) }
    }

    // MARK: - People

    private mutating func learnName(of tile: TeamsWindowNode) {
        let label = tile.text
        for name in Self.writtenNames(on: tile) where Self.label(label, startsWith: name) || label.contains(", \(name)") {
            knownNames.insert(name)
        }
    }

    private static func writtenNames(on tile: TeamsWindowNode) -> [String] {
        var names: [String] = []
        func collect(_ node: TeamsWindowNode, inBar: Bool) {
            let inBar = inBar || node.classes.contains(nameBarClass)
            let text = node.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if inBar, node.role == "AXStaticText", !text.isEmpty { names.append(text) }
            for child in node.children { collect(child, inBar: inBar) }
        }
        collect(tile, inBar: false)
        return names
    }

    private static func label(_ label: String, startsWith name: String) -> Bool {
        label == name || label.hasPrefix(name + ",")
    }

    private func readPeople(_ tiles: [TeamsWindowNode], into reading: inout TeamsReading) {
        for tile in tiles where !Self.isShareLabel(tile.text) {
            let speaking = tile.contains { $0.classes.contains(Self.speakingClass) }
            guard let person = person(on: tile) else {
                reading.unnamedTiles += 1
                if speaking { reading.unknownSpeaker = true }
                continue
            }
            Self.add(.init(name: person.name, isSelf: person.isSelf, isSpeaking: speaking), to: &reading)
        }
    }

    /// Somebody who left and came back can have two tiles for a while.
    private static func add(_ person: TeamsReading.Person, to reading: inout TeamsReading) {
        if let index = reading.people.firstIndex(where: { $0.name == person.name }) {
            reading.people[index].isSpeaking = reading.people[index].isSpeaking || person.isSpeaking
        } else {
            reading.people.append(person)
        }
    }

    private func person(on tile: TeamsWindowNode) -> (name: String, isSelf: Bool)? {
        var label = tile.text
        var isSelf = tile.classes.contains(Self.ownTileClass)
        for prefix in Self.selfPrefixes where label.hasPrefix(prefix) {
            label = String(label.dropFirst(prefix.count))
            isSelf = true
        }
        if let name = knownNames.filter({ Self.label(label, startsWith: $0) }).max(by: { $0.count < $1.count }) {
            return Self.clean(name, isSelf: isSelf)
        }
        // The user's own label says so before the name, in the language of Teams.
        if let name = knownNames.filter({ label.contains(", \($0)") }).max(by: { $0.count < $1.count }) {
            return Self.clean(name, isSelf: true)
        }
        return Self.englishName(in: label).flatMap { Self.clean($0, isSelf: isSelf) }
    }

    /// "Moss, Ada (Guest), muted, Context menu is available" without its
    /// states. Nil when the end is not known: the rest may not be a name.
    private static func englishName(in label: String) -> String? {
        var parts = label.components(separatedBy: ", ")
        guard let last = parts.last, tileEndings.contains(last.lowercased()) else { return nil }
        parts.removeLast()
        while let last = parts.last?.lowercased(),
              tileStates.contains(last) || tileStatePrefixes.contains(where: last.hasPrefix) {
            parts.removeLast()
        }
        // "Moss, Ada" is a name, three parts are not. Unknown states are written in small letters.
        guard (1 ... 2).contains(parts.count), parts.allSatisfy({ $0.first?.isLowercase == false }) else { return nil }
        return parts.joined(separator: ", ")
    }

    /// The name as it goes into the transcript. The other person chose it,
    /// so it must not break the Markdown.
    static func clean(_ raw: String, isSelf: Bool) -> (name: String, isSelf: Bool)? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var isSelf = isSelf
        var changed = true
        while changed {
            changed = false
            for tag in nameTags + selfTags where name.hasSuffix(" " + tag) {
                name = String(name.dropLast(tag.count + 1)).trimmingCharacters(in: .whitespaces)
                if selfTags.contains(tag) { isSelf = true }
                changed = true
            }
        }
        name = name.components(separatedBy: CharacterSet(charactersIn: "*_[]<>`#\\").union(.controlCharacters).union(.newlines)).joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
        name = String(name.prefix(60))
        return name.contains(where: \.isLetter) ? (name, isSelf) : nil
    }

    /// The small window can say "Ada Moss is speaking".
    private func readSpokenLabels(_ window: TeamsWindowNode, into reading: inout TeamsReading) {
        window.walk { node, _ in
            if Self.skippedRoles.contains(node.role) { return false }
            guard node.role == "AXGroup" else { return true }
            for suffix in Self.speakingSuffixes where node.text.hasSuffix(suffix) {
                let raw = String(node.text.dropLast(suffix.count))
                guard !["Nobody", "Niemand"].contains(raw), let person = Self.clean(raw, isSelf: false) else { continue }
                Self.add(.init(name: person.name, isSelf: person.isSelf, isSpeaking: true), to: &reading)
            }
            return true
        }
    }

    // MARK: - Shared screen

    static func isShareLabel(_ text: String) -> Bool {
        let text = text.lowercased()
        return sharedLabels.contains { text.contains($0) }
    }

    /// Which sign marks the element as shared content, nil without one.
    static func shareSign(of node: TeamsWindowNode) -> String? {
        guard node.role != "AXButton", node.role != "AXWindow" else { return nil }
        if isShareLabel(node.text) { return "label" }
        let marks = ([node.domID] + node.classes).map { $0.lowercased().filter(\.isLetter) }
        return marks.contains { mark in sharedMarks.contains { mark.contains($0) } } ? "mark" : nil
    }

    /// The biggest area with a sign of shared content. Buttons are left out:
    /// "Share" is always there.
    static func sharedArea(in window: TeamsWindowNode) -> TeamsReading.SharedArea? {
        var best: TeamsReading.SharedArea?
        window.walk { node, _ in
            if skippedRoles.contains(node.role) || node.role == "AXButton" { return false }
            guard let sign = shareSign(of: node) else { return true }
            let frame = node.frame.intersection(window.frame)
            guard !frame.isNull, frame.width >= smallestShare.width, frame.height >= smallestShare.height else { return true }
            if best.map({ frame.width * frame.height > $0.frame.width * $0.frame.height }) ?? true {
                best = .init(frame: frame, windowFrame: window.frame, sign: sign)
            }
            return true
        }
        return best
    }
}
