import AppKit
import Testing
@testable import Roger

/// A probe that answers from a script: one answer per ping, the last one repeats.
private actor ScriptedProbe: TargetProbe {
    private var answers: [TargetResponse]
    private(set) var pings = 0

    init(_ answers: [TargetResponse]) { self.answers = answers }

    func ping(pid: pid_t) async -> TargetResponse {
        pings += 1
        return answers.count > 1 ? answers.removeFirst() : answers[0]
    }
}

@MainActor
struct ClipboardRestorerTests {
    /// Short timings so the tests stay fast. The order matters, not the values.
    private static let timing = ClipboardRestorer.Timing(
        pollInterval: .milliseconds(5),
        cap: .milliseconds(400),
        busyCap: .milliseconds(800),
        grace: .milliseconds(20)
    )

    private func makePasteboard(holding text: String?) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("roger-tests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        if let text { pasteboard.setString(text, forType: .string) }
        return pasteboard
    }

    private func makeRestorer(_ pasteboard: NSPasteboard, _ answers: [TargetResponse]) -> ClipboardRestorer {
        ClipboardRestorer(pasteboard: pasteboard, probe: ScriptedProbe(answers), timing: Self.timing)
    }

    /// Reads the clipboard like the app that handles the Cmd+V.
    private func paste(from pasteboard: NSPasteboard) -> String? {
        pasteboard.string(forType: .string)
    }

    /// The bug: under load an app answers while the part of it that pastes is
    /// still busy. Restoring then hands the late paste the old text.
    @Test func aLatePasteGetsTheTranscriptEvenWhenTheAppAnswers() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.responsive])

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        try? await Task.sleep(for: .milliseconds(200))

        #expect(paste(from: pasteboard) == "transcript")
        await restorer.waitForPendingRestore()
        #expect(pasteboard.string(forType: .string) == "original")
        #expect(restorer.lastOutcome == .restored)
    }

    /// A clipboard manager can read the text before the busy app does.
    @Test func noRestoreWhileTheTargetIsBusy() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.busy])

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        #expect(paste(from: pasteboard) == "transcript")
        try? await Task.sleep(for: .milliseconds(150))

        #expect(pasteboard.string(forType: .string) == "transcript")
        // The text was read, so the user's clipboard comes back in the end.
        await restorer.waitForPendingRestore()
        #expect(restorer.lastOutcome == .restored)
        #expect(pasteboard.string(forType: .string) == "original")
    }

    /// Nobody pasted: the text stays for a manual Cmd+V and the user hears about it.
    @Test func anUnreadTextStaysAndIsReported() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.responsive])
        var reported: ClipboardRestorer.Failure?

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42) { reported = $0 }
        await restorer.waitForPendingRestore()

        #expect(reported == .notRead)
        #expect(restorer.lastOutcome == .keptTextNotTaken)
        #expect(pasteboard.string(forType: .string) == "transcript")
    }

    /// The late paste gets what was copied since, so the dictation is missing in the app.
    @Test func aChangedClipboardIsKeptAndTheMissingTextReported() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.responsive])
        var reported: ClipboardRestorer.Failure?

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42) { reported = $0 }
        pasteboard.clearContents()
        pasteboard.setString("copied by the user", forType: .string)
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "copied by the user")
        #expect(restorer.lastOutcome == .keptClipboardChanged)
        #expect(reported == .clipboardChanged)
    }

    /// A second dictation waits until the app read the first one, and brings
    /// back the user's clipboard, not the first transcript.
    @Test func aSecondDictationWaitsAndKeepsTheOriginalClipboard() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.busy, .busy, .busy, .responsive])

        restorer.write("first transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        let second = Task {
            #expect(await restorer.waitUntilFree())
            restorer.write("second transcript", restoreOriginal: true)
            restorer.restoreWhenTargetIsDone(pid: 42)
        }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(paste(from: pasteboard) == "first transcript")
        await second.value
        #expect(paste(from: pasteboard) == "second transcript")
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "original")
    }

    /// No way to ask the target (no app, AX error): the read alone counts.
    @Test func anUnknownTargetNeedsOnlyTheRead() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.unknown])

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: nil)
        #expect(paste(from: pasteboard) == "transcript")
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "original")
    }

    @Test func restoreOffLeavesTheTranscript() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.responsive])

        restorer.write("transcript", restoreOriginal: false)
        restorer.restoreWhenTargetIsDone(pid: 42)
        #expect(paste(from: pasteboard) == "transcript")
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "transcript")
        #expect(restorer.lastOutcome == .keptText)
    }

    /// A copied picture used to be lost: only text came back.
    @Test func picturesAndFormattedTextComeBack() async {
        let pasteboard = makePasteboard(holding: nil)
        let item = NSPasteboardItem()
        item.setData(Data([1, 2, 3]), forType: .png)
        item.setString("<b>x</b>", forType: .html)
        pasteboard.writeObjects([item])
        let restorer = makeRestorer(pasteboard, [.responsive])

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        #expect(paste(from: pasteboard) == "transcript")
        await restorer.waitForPendingRestore()

        #expect(pasteboard.data(forType: .png) == Data([1, 2, 3]))
        #expect(pasteboard.string(forType: .html) == "<b>x</b>")
    }

    @Test func copyIsFinal() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.responsive])
        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        restorer.copy("kept")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(pasteboard.string(forType: .string) == "kept")
    }

    /// An unread text belongs to the user now. The next paste must not replace it.
    @Test func theClipboardIsNotFreeAfterAnUnreadText() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.responsive])
        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        #expect(await !restorer.waitUntilFree())
        await restorer.waitForPendingRestore()
        #expect(pasteboard.string(forType: .string) == "transcript")

        // A later dictation may use it, and the user's own clipboard comes back.
        #expect(await restorer.waitUntilFree())
        restorer.write("later", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        #expect(paste(from: pasteboard) == "later")
        await restorer.waitForPendingRestore()
        #expect(pasteboard.string(forType: .string) == "original")
    }

    @Test func anUnreadLineBreakNeverStays() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.responsive])
        restorer.write("\n", restoreOriginal: true, keepsUnreadText: false)
        restorer.restoreWhenTargetIsDone(pid: 42)
        await restorer.waitForPendingRestore()
        #expect(pasteboard.string(forType: .string) == "original")
    }

    @Test func quittingSettlesTheClipboard() {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = makeRestorer(pasteboard, [.responsive])
        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        restorer.finishNow()
        #expect(pasteboard.string(forType: .string) == "transcript")

        restorer.write("second", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        #expect(paste(from: pasteboard) == "second")
        restorer.finishNow()
        #expect(pasteboard.string(forType: .string) == "original")
    }
}
