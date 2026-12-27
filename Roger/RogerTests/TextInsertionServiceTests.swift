import AppKit
import Testing
@testable import Roger

/// The way a text takes into an app, with a scripted app and without real keys.
@MainActor
struct TextInsertionServiceTests {
    private final class FakeApp {
        var frontPID: pid_t? = 1
        var typed = ""
        /// Virtual keys without text of their own: 9 is Cmd+V, 36 is Return.
        var keys: [Int64] = []
        var readsPastes = true
        var pasted: [String] = []
        var onEvent: (() -> Void)?
        let pasteboard = NSPasteboard(name: .init("roger-tests-\(UUID().uuidString)"))

        func receive(_ event: CGEvent) {
            onEvent?()
            guard event.type == .keyDown else { return }
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            guard key == 0 else {
                keys.append(key)
                if key == 9, readsPastes { pasted.append(pasteboard.string(forType: .string) ?? "") }
                return
            }
            typed += NSEvent(cgEvent: event)?.characters ?? ""
        }
    }

    private struct Probe: TargetProbe {
        func ping(pid: pid_t) async -> TargetResponse { .responsive }
    }

    private let app = FakeApp()
    private let target = TextInsertionService.Target(pid: 1, bundleID: "com.example.editor")

    private func makeService(
        _ result: AccessibilityInserter.Result = .notInserted, inputMethod: Bool = false
    ) -> (TextInsertionService, ClipboardRestorer) {
        app.pasteboard.clearContents()
        app.pasteboard.setString("original", forType: .string)
        let clipboard = ClipboardRestorer(pasteboard: app.pasteboard, probe: Probe(), timing: .init(
            pollInterval: .milliseconds(5), cap: .milliseconds(300), busyCap: .milliseconds(600), grace: .milliseconds(20)
        ))
        let service = TextInsertionService(
            clipboard: clipboard,
            frontmostPID: { [app] in app.frontPID },
            accessibilityInsert: { _ in result },
            inputMethodIsActive: { inputMethod },
            post: { [app] in app.receive($0) }
        )
        return (service, clipboard)
    }

    private var clipboardText: String? { app.pasteboard.string(forType: .string) }

    @Test func accessibilityComesFirst() async {
        let (service, _) = makeService(.inserted)
        #expect(await service.insertText("Hello there", into: target, restoreClipboard: true) == .delivered)
        #expect(app.typed.isEmpty && app.keys.isEmpty)
        #expect(clipboardText == "original")
    }

    @Test func typingLeavesTheClipboardAlone() async {
        let (service, _) = makeService()
        let text = "A text that is longer than one keyboard event 🚀"
        #expect(await service.insertText(text, into: target, restoreClipboard: true) == .delivered)
        #expect(app.typed == text)
        #expect(clipboardText == "original")
    }

    /// Inserting again could write the text twice.
    @Test func anUnconfirmedInsertionIsNotRepeated() async {
        let (service, _) = makeService(.unconfirmed)
        #expect(await service.insertText("Hello", into: target, restoreClipboard: true) == .unconfirmed)
        #expect(app.typed.isEmpty && app.keys.isEmpty)
        #expect(clipboardText == "Hello")
    }

    @Test func nothingGoesIntoAnotherApp() async {
        let (service, _) = makeService(.inserted)
        app.frontPID = 2
        #expect(await service.insertText("Hello", into: target, restoreClipboard: true) == .notInserted)
        await service.simulateReturn(into: target)
        #expect(app.typed.isEmpty && app.keys.isEmpty)
        #expect(clipboardText == "Hello")
    }

    @Test func aSwitchWhileTypingKeepsTheWholeText() async {
        let (service, _) = makeService()
        app.onEvent = { [app] in app.frontPID = 2 }
        let text = String(repeating: "word ", count: 20)
        #expect(await service.insertText(text, into: target, restoreClipboard: true) == .partlyTyped)
        #expect(clipboardText == text)
    }

    /// The switch happens between filling the clipboard and Cmd+V.
    @Test func aSwitchBeforeThePasteSendsNoKeys() async {
        let (service, _) = makeService()
        let insertion = Task { await service.insertText("one\ntwo", into: target, restoreClipboard: true) }
        try? await Task.sleep(for: .milliseconds(40))
        app.frontPID = 2
        #expect(await insertion.value == .notInserted)
        #expect(app.keys.isEmpty)
        #expect(clipboardText == "one\ntwo")
    }

    @Test func onlyTheTrailingLineBreakIsPasted() async {
        let (service, clipboard) = makeService()
        #expect(await service.insertText("Hello\n", into: target, restoreClipboard: true) == .delivered)
        #expect(app.typed == "Hello")
        #expect(app.pasted == ["\n"])
        await clipboard.waitForPendingRestore()
        #expect(clipboardText == "original")
    }

    /// Typed keys in a list or an input method would do something else.
    @Test func listsAndInputMethodsGetAPaste() async {
        for (result, inputMethod) in [(AccessibilityInserter.Result.noTextFocus, false), (.notInserted, true)] {
            app.pasted = []
            let (service, clipboard) = makeService(result, inputMethod: inputMethod)
            #expect(await service.insertText("Hello", into: target, restoreClipboard: true) == .delivered)
            #expect(app.typed.isEmpty)
            #expect(app.pasted == ["Hello"])
            await clipboard.waitForPendingRestore()
        }
    }

    /// The first text is still on the clipboard for a manual Cmd+V.
    @Test func anUnreadPasteIsReportedAndNotReplaced() async {
        let (service, clipboard) = makeService()
        app.readsPastes = false
        var failures: [ClipboardRestorer.Failure] = []
        service.onPasteFailed = { failures.append($0) }
        #expect(await service.insertText("first\ntext", into: target, restoreClipboard: true) == .delivered)
        #expect(await service.insertText("second\ntext", into: target, restoreClipboard: true) == .clipboardInUse)
        await clipboard.waitForPendingRestore()
        #expect(failures == [.notRead])
        #expect(clipboardText == "first\ntext")
    }

    @Test func emptyTextDoesNothing() async {
        let (service, _) = makeService(.unconfirmed)
        #expect(await service.insertText("", into: target, restoreClipboard: true) == .delivered)
        #expect(clipboardText == "original")
    }

    // MARK: - What counts as inserted

    @Test func onlyTheTextItselfCountsAsInserted() {
        func shows(_ text: String, _ before: String, _ after: String, _ selection: NSRange? = nil) -> Bool {
            AccessibilityInserter.shows(text, before: before, after: after, selection: selection)
        }
        #expect(shows("Hello", "", "Hello"))
        #expect(shows("Hello", "Hello ", "Hello Hello"))
        // Fields change quotes and line breaks.
        #expect(shows("Say \"hi\"\nnow", "", "Say “hi” now"))
        // The selection had the same words and more.
        #expect(shows("Hello", "Hello world", "Hello", NSRange(location: 0, length: 11)))
        // Something else changed, for example a progress line.
        #expect(!shows("Hello", "50 %", "51 %", NSRange(location: 4, length: 0)))
    }

    @Test func terminalsAreKnown() {
        #expect(AccessibilityInserter.isTerminal("com.apple.Terminal"))
        #expect(AccessibilityInserter.isTerminal("dev.warp.Warp-Stable"))
        #expect(!AccessibilityInserter.isTerminal("com.apple.Notes"))
        #expect(!AccessibilityInserter.isTerminal(nil))
    }
}
