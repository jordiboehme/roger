import AppKit
import Testing
@testable import Roger

@MainActor
struct TextTyperTests {
    @Test func chunksKeepTheTextAndNeverSplitACharacter() {
        let text = "Grüße an das Team 👨‍👩‍👧‍👦 und an Zoë: das klappt auch unter Last 🚀🚀🚀 ganz gut."
        let chunks = TextTyper.chunks(text)
        #expect(chunks.joined() == text)
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.utf16.count <= TextTyper.maxUnits || $0.count == 1 })
        #expect(TextTyper.chunks("").isEmpty)
    }

    @Test func lineBreaksArePastedNotTyped() {
        #expect(TextTyper.canType("Hello there ", into: "com.mitchellh.ghostty"))
        #expect(TextTyper.canType("Hello", into: nil))
        #expect(TextTyper.canType("The family 👨‍👩‍👧‍👦 is here", into: "com.apple.Terminal"))
        #expect(!TextTyper.canType("one\ntwo", into: "com.mitchellh.ghostty"))
        #expect(!TextTyper.canType("one\ttwo", into: "com.apple.Terminal"))
        #expect(!TextTyper.canType("one\u{2028}two", into: "com.apple.Terminal"))
    }

    @Test func remoteDesktopsGetAPaste() {
        #expect(!TextTyper.canType("Hello", into: "com.apple.ScreenSharing"))
        #expect(!TextTyper.canType("Hello", into: "com.microsoft.rdc.macos"))
    }

    /// The events are read back the way an app reads them. No clipboard and no
    /// modifier, whatever keys are held.
    @Test func theEventsTypeTheTextIntoATextView() throws {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        let window = NSWindow(contentRect: view.frame, styleMask: [], backing: .buffered, defer: true)
        window.contentView = view
        let text = "Prüfe bitte die Zwischenablage, weil der Text nicht ankam 🚀 (danke)."
        for chunk in TextTyper.chunks(text) {
            let events = TextTyper.events(for: chunk)
            #expect(events.map(\.type) == [.keyDown, .keyUp])
            #expect(events.allSatisfy { $0.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]).isEmpty })
            let event = try #require(NSEvent(cgEvent: events[0]))
            #expect(event.characters == chunk)
            view.insertText(event.characters ?? "", replacementRange: view.selectedRange())
        }
        #expect(view.string == text)
    }

    @Test func onlyTheLineBreakAtTheEndIsSplitOff() {
        #expect(TextTyper.splitTrailingLineBreak("one two\n") == ("one two", "\n"))
        #expect(TextTyper.splitTrailingLineBreak("one\ntwo") == ("one\ntwo", ""))
        #expect(TextTyper.splitTrailingLineBreak("one ") == ("one ", ""))
        #expect(TextTyper.splitTrailingLineBreak("\n") == ("", "\n"))
    }

    /// The user switches the app while Roger types: the rest must not land there.
    @Test func typingStopsWhenTheAppLosesTheFocus() async {
        let text = String(repeating: "word ", count: 20)
        var posted = 0
        let stopped = await TextTyper.type(text, while: { posted < 4 }, post: { _ in posted += 1 })
        #expect(stopped == .interrupted(started: true))
        #expect(posted == 4)
        #expect(await TextTyper.type(text, while: { false }, post: { _ in }) == .interrupted(started: false))
        posted = 0
        #expect(await TextTyper.type(text, while: { true }, post: { _ in posted += 1 }) == .typed)
        #expect(posted == TextTyper.chunks(text).count * 2)
    }
}
