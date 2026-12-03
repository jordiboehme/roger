import AppKit
import ApplicationServices
import os

private let logger = Logger(subsystem: "com.jordiboehme.roger", category: "TextInsertion")

/// What one ping of the target app says.
enum TargetResponse: Sendable, Equatable {
    /// The app answered: its main thread runs again.
    case responsive
    /// The app did not answer in time: it is busy and has maybe not read the paste yet.
    case busy
    /// No way to ask (no app, or an Accessibility error other than a timeout).
    case unknown
}

protocol TargetProbe: Sendable {
    func ping(pid: pid_t) async -> TargetResponse
}

/// Pings an app over Accessibility. An answer needs the app's main thread, the
/// same thread that handles the pasted Cmd+V.
struct AccessibilityTargetProbe: TargetProbe {
    var timeout: Float = 0.25

    func ping(pid: pid_t) async -> TargetResponse {
        let timeout = self.timeout
        return await Task.detached(priority: .userInitiated) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, timeout)
            var role: AnyObject?
            switch AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role) {
            case .success: return TargetResponse.responsive
            case .cannotComplete: return TargetResponse.busy
            default: return TargetResponse.unknown
            }
        }.value
    }
}

/// Puts the dictation on the clipboard for the Cmd+V fallback and brings the
/// user's clipboard back afterwards.
///
/// The paste is read by the target app whenever it handles the Cmd+V. Under
/// CPU load that can take seconds. A restore on a fixed timer then hands the
/// late paste the old clipboard and takes the transcript away. So the restore
/// waits until the target app answers again, plus a grace period. If it never
/// answers, the transcript stays on the clipboard for a manual Cmd+V.
@MainActor
final class ClipboardRestorer {
    struct Timing: Sendable {
        var pollInterval: Duration
        /// Longest wait for the target app. After that the transcript stays.
        var cap: Duration
        /// Time for the app to read the clipboard once it answers again
        /// (Chromium and Electron read it in a second step).
        var grace: Duration
        /// Fixed delay when the target app cannot be asked.
        var unknownDelay: Duration

        static let standard = Timing(
            pollInterval: .milliseconds(100),
            cap: .seconds(30),
            grace: .seconds(2),
            unknownDelay: .seconds(5)
        )
    }

    enum Outcome: Sendable, Equatable {
        case restored
        case keptClipboardChanged
        case keptTranscriptTargetBusy
        case cancelled
    }

    private struct Pending {
        let original: String
        let changeCount: Int
    }

    private let pasteboard: NSPasteboard
    private let probe: TargetProbe
    private let timing: Timing
    private var pending: Pending?
    private var restoreTask: Task<Void, Never>?
    private(set) var lastOutcome: Outcome?

    init(pasteboard: NSPasteboard = .general, probe: TargetProbe = AccessibilityTargetProbe(), timing: Timing = .standard) {
        self.pasteboard = pasteboard
        self.probe = probe
        self.timing = timing
    }

    /// Writes `text` to the clipboard. With `restoreOriginal`, remembers the
    /// user's clipboard. A restore still waiting from an earlier dictation is
    /// taken over, so the user's clipboard comes back, not an older transcript.
    func write(_ text: String, restoreOriginal: Bool) {
        restoreTask?.cancel()
        restoreTask = nil

        var original: String?
        if restoreOriginal {
            if let pending, pending.changeCount == pasteboard.changeCount {
                original = pending.original
            } else {
                original = pasteboard.string(forType: .string)
            }
        }

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pending = original.map { Pending(original: $0, changeCount: pasteboard.changeCount) }
    }

    /// Restores the user's clipboard once the app with `pid` has had the time
    /// to read the paste. Does nothing when there is nothing to restore.
    func restoreWhenTargetIsDone(pid: pid_t?) {
        guard let pending else { return }
        restoreTask?.cancel()
        restoreTask = Task { [weak self, probe, timing] in
            let start = ContinuousClock.now
            var answer = TargetResponse.unknown
            if let pid {
                answer = await probe.ping(pid: pid)
                while answer == .busy, ContinuousClock.now - start < timing.cap, !Task.isCancelled {
                    try? await Task.sleep(for: timing.pollInterval)
                    answer = await probe.ping(pid: pid)
                }
            }
            let waited = ContinuousClock.now - start

            switch answer {
            case .busy:
                guard !Task.isCancelled else { return }
                logger.notice("Target app still busy after \(Self.milliseconds(waited)) ms: kept the transcript on the clipboard")
                self?.finish(.keptTranscriptTargetBusy)
                return
            case .responsive:
                try? await Task.sleep(for: timing.grace)
            case .unknown:
                try? await Task.sleep(for: timing.unknownDelay)
            }
            guard !Task.isCancelled else { return }
            self?.restore(pending, waited: waited, answer: answer)
        }
    }

    /// Waits for a restore in progress. For tests.
    func waitForPendingRestore() async {
        await restoreTask?.value
    }

    private func restore(_ pending: Pending, waited: Duration, answer: TargetResponse) {
        let waitedText = "\(Self.milliseconds(waited)) ms"
        guard pasteboard.changeCount == pending.changeCount else {
            logger.notice("Clipboard changed after the paste (target \(String(describing: answer), privacy: .public) after \(waitedText, privacy: .public)): not restored")
            finish(.keptClipboardChanged)
            return
        }
        pasteboard.clearContents()
        pasteboard.setString(pending.original, forType: .string)
        logger.notice("Clipboard restored (target \(String(describing: answer), privacy: .public) after \(waitedText, privacy: .public))")
        finish(.restored)
    }

    private nonisolated static func milliseconds(_ duration: Duration) -> Int {
        Int(duration / .milliseconds(1))
    }

    private func finish(_ outcome: Outcome) {
        lastOutcome = outcome
        pending = nil
        restoreTask = nil
    }
}
