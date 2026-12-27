import CoreGraphics
import Foundation

/// Types text with keyboard events that carry the characters themselves.
///
/// Nothing goes through the clipboard: a busy app gets the events late, but it
/// gets the right text in the right order.
enum TextTyper {
    /// Longest text one keyboard event carries, in UTF-16 units.
    static let maxUnits = 20

    /// Apps that forward key codes to another computer and ignore the text of an event.
    private static let keyCodeApps = [
        "com.apple.ScreenSharing", "com.apple.RemoteDesktop", "com.microsoft.rdc",
        "com.parallels.", "com.vmware.", "com.utmapp.", "com.citrix.",
        "com.teamviewer.", "com.philandro.anydesk", "org.virtualbox.",
        "com.omnissa.", "com.carriez.rustdesk", "com.nomachine.", "com.realvnc.",
        "com.p5sys.jump.", "com.edovia.", "tv.parsec.", "com.apple.ScreenContinuity",
    ]

    /// Text with line breaks or tabs is pasted: typed, a line break is a
    /// Return and would send a half-finished prompt.
    static func canType(_ text: String, into bundleID: String?) -> Bool {
        // Not `CharacterSet.controlCharacters`: that has the joiner inside emoji like 👨‍👩‍👧.
        let needsPaste = text.unicodeScalars.contains {
            $0.properties.generalCategory == .control || CharacterSet.newlines.contains($0)
        }
        guard !text.isEmpty, !needsPaste else { return false }
        guard let bundleID else { return true }
        return !keyCodeApps.contains { bundleID.lowercased().hasPrefix($0.lowercased()) }
    }

    /// Splits text into event-sized pieces and never inside a character.
    static func chunks(_ text: String) -> [String] {
        var chunks: [String] = []
        var current = ""
        for character in text {
            if !current.isEmpty, current.utf16.count + character.utf16.count > maxUnits {
                chunks.append(current)
                current = ""
            }
            current.append(character)
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// Key down and key up for one piece. The flags are empty, so a modifier
    /// still held from the hotkey does not turn the text into a shortcut.
    static func events(for chunk: String) -> [CGEvent] {
        let source = CGEventSource(stateID: .privateState)
        let units = Array(chunk.utf16)
        return [true, false].compactMap { down in
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return nil }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            return event
        }
    }

    /// The text without the line breaks at its end, and those line breaks.
    static func splitTrailingLineBreak(_ text: String) -> (body: String, lineBreak: String) {
        let end = text.lastIndex { !$0.isNewline }.map(text.index(after:)) ?? text.startIndex
        return (String(text[..<end]), String(text[end...]))
    }

    enum Outcome: Equatable {
        case typed
        /// `condition` became false. `started`: a part of the text is typed.
        case interrupted(started: Bool)
        /// Nothing was typed.
        case unavailable
    }

    /// Posts the text piece by piece while `condition` holds. Pauses between
    /// the pieces without blocking the main thread, which also runs the hotkey.
    @MainActor
    static func type(
        _ text: String,
        while condition: () -> Bool,
        post: (CGEvent) -> Void = { $0.post(tap: .cgAnnotatedSessionEventTap) }
    ) async -> Outcome {
        // All events first: a failure halfway would leave half a text.
        let pieces = chunks(text).map(events(for:))
        guard pieces.allSatisfy({ $0.count == 2 }) else { return .unavailable }
        for (index, piece) in pieces.enumerated() {
            guard condition() else { return .interrupted(started: index > 0) }
            piece.forEach(post)
            try? await Task.sleep(for: .milliseconds(8))
        }
        return .typed
    }
}
