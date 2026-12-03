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
        grace: .milliseconds(20),
        unknownDelay: .milliseconds(300)
    )

    private func makePasteboard(holding text: String?) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("roger-tests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        if let text { pasteboard.setString(text, forType: .string) }
        return pasteboard
    }

    /// The bug: under load the target app reads the clipboard late. Today the
    /// clipboard is restored on a fixed timer, so a late paste gets the old text.
    /// The restore must wait while the target app is busy.
    @Test func noRestoreWhileTheTargetIsBusy() async {
        let pasteboard = makePasteboard(holding: "original")
        let probe = ScriptedProbe([.busy])
        let restorer = ClipboardRestorer(pasteboard: pasteboard, probe: probe, timing: Self.timing)

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        try? await Task.sleep(for: .milliseconds(150))

        #expect(pasteboard.string(forType: .string) == "transcript")
        #expect(await probe.pings > 1)
        await restorer.waitForPendingRestore()
    }

    @Test func restoresAfterTheTargetAnswersAndTheGracePeriod() async {
        let pasteboard = makePasteboard(holding: "original")
        let probe = ScriptedProbe([.busy, .busy, .responsive])
        let restorer = ClipboardRestorer(pasteboard: pasteboard, probe: probe, timing: Self.timing)

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "original")
        #expect(restorer.lastOutcome == .restored)
    }

    /// A target that never answers may still paste later. Keep the transcript
    /// on the clipboard so a manual Cmd+V works.
    @Test func neverRestoresWhenTheTargetStaysBusy() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = ClipboardRestorer(pasteboard: pasteboard, probe: ScriptedProbe([.busy]), timing: Self.timing)

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "transcript")
        #expect(restorer.lastOutcome == .keptTranscriptTargetBusy)
    }

    @Test func noRestoreWhenSomethingElseWasCopied() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = ClipboardRestorer(pasteboard: pasteboard, probe: ScriptedProbe([.responsive]), timing: Self.timing)

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        pasteboard.clearContents()
        pasteboard.setString("copied by the user", forType: .string)
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "copied by the user")
        #expect(restorer.lastOutcome == .keptClipboardChanged)
    }

    /// A second dictation while the first restore waits must bring back the
    /// user's clipboard, not the first transcript.
    @Test func aSecondDictationKeepsTheOriginalClipboard() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = ClipboardRestorer(
            pasteboard: pasteboard, probe: ScriptedProbe([.busy, .busy, .busy, .responsive]), timing: Self.timing)

        restorer.write("first transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: 42)
        restorer.write("second transcript", restoreOriginal: true)
        #expect(pasteboard.string(forType: .string) == "second transcript")
        restorer.restoreWhenTargetIsDone(pid: 42)
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "original")
    }

    /// No way to ask the target (no app, AX error): fall back to a fixed delay.
    @Test func unknownTargetFallsBackToTheFixedDelay() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = ClipboardRestorer(pasteboard: pasteboard, probe: ScriptedProbe([.unknown]), timing: Self.timing)

        restorer.write("transcript", restoreOriginal: true)
        restorer.restoreWhenTargetIsDone(pid: nil)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(pasteboard.string(forType: .string) == "transcript")
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "original")
        #expect(restorer.lastOutcome == .restored)
    }

    @Test func restoreOffLeavesTheTranscript() async {
        let pasteboard = makePasteboard(holding: "original")
        let restorer = ClipboardRestorer(pasteboard: pasteboard, probe: ScriptedProbe([.responsive]), timing: Self.timing)

        restorer.write("transcript", restoreOriginal: false)
        restorer.restoreWhenTargetIsDone(pid: 42)
        await restorer.waitForPendingRestore()

        #expect(pasteboard.string(forType: .string) == "transcript")
    }
}
