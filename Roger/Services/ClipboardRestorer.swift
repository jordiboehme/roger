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

/// Text on the clipboard that is handed over only when somebody reads it, so
/// Roger knows whether the paste happened.
private final class PromisedText: NSObject, NSPasteboardItemDataProvider, Sendable {
    private let text: String
    private let read = OSAllocatedUnfairLock(initialState: false)

    init(_ text: String) { self.text = text }

    var wasRead: Bool { read.withLock { $0 } }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        item.setString(text, forType: type)
        read.withLock { $0 = true }
    }
}

/// Puts the dictation on the clipboard for the Cmd+V fallback and brings the
/// user's clipboard back afterwards.
///
/// The target app reads the clipboard whenever it handles the Cmd+V. Under CPU
/// load that can take seconds, and an app with several processes can answer
/// while the one that pastes is still busy. So the user's clipboard comes back
/// only after the text was read and the app answers, plus a grace period. If
/// nobody reads the text, it stays on the clipboard for a manual Cmd+V.
@MainActor
final class ClipboardRestorer {
    struct Timing: Sendable {
        var pollInterval: Duration
        /// Longest wait for the target app to read the text. After that the text stays.
        var cap: Duration
        /// Longest wait for a busy app after the read. After that the user's
        /// clipboard comes back anyway.
        var busyCap: Duration
        /// Extra time after the read. The reader can also be a clipboard manager:
        /// Flycut reads at once, also with the transient marker. Then only this
        /// time protects a late paste, so it is long.
        var grace: Duration

        static let standard = Timing(pollInterval: .milliseconds(100), cap: .seconds(30), busyCap: .seconds(300), grace: .seconds(10))
    }

    enum Outcome: Sendable, Equatable {
        case restored
        /// Nothing to bring back: restoring is off or the clipboard was empty.
        case keptText
        case keptClipboardChanged
        case keptTextNotTaken
    }

    /// Why a paste did not arrive.
    enum Failure: Sendable, Equatable {
        /// Nobody read the text. It is on the clipboard now.
        case notRead
        /// Something else was copied before the app read the text.
        case clipboardChanged
    }

    /// Clipboard managers that follow nspasteboard.org skip such text, so they
    /// neither store it nor look like the target app.
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private typealias Contents = [[NSPasteboard.PasteboardType: Data]]

    private struct Pending {
        let text: String
        let promise: PromisedText
        let original: Contents?
        let changeCount: Int
        /// False for a lone line break: nobody wants that on the clipboard.
        let keepsUnreadText: Bool
    }

    private let pasteboard: NSPasteboard
    private let probe: TargetProbe
    private let timing: Timing
    private var pending: Pending?
    private var restoreTask: Task<Void, Never>?
    /// A paste is on its way and the app is not done with it.
    private var isWaiting = false
    /// The user's clipboard from before a text that was not read and stayed.
    private var replaced: (changeCount: Int, original: Contents?)?
    private(set) var lastOutcome: Outcome?

    init(pasteboard: NSPasteboard = .general, probe: TargetProbe = AccessibilityTargetProbe(), timing: Timing = .standard) {
        self.pasteboard = pasteboard
        self.probe = probe
        self.timing = timing
    }

    /// Puts `text` on the clipboard for good. A paste still waiting notices
    /// the change by itself.
    func copy(_ text: String) {
        if !isWaiting { drop() }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Puts `text` on the clipboard for one paste. With `restoreOriginal`,
    /// remembers the user's clipboard. A restore still waiting from an earlier
    /// dictation is taken over, so the user's clipboard comes back, not an
    /// older transcript.
    func write(_ text: String, restoreOriginal: Bool, keepsUnreadText: Bool = true) {
        var original: Contents?
        if restoreOriginal {
            if let pending, pending.changeCount == pasteboard.changeCount {
                original = pending.original
            } else if let replaced, replaced.changeCount == pasteboard.changeCount {
                original = replaced.original
            } else {
                original = contents()
            }
        }
        drop()

        let promise = PromisedText(text)
        let item = NSPasteboardItem()
        item.setDataProvider(promise, forTypes: [.string])
        if restoreOriginal { item.setData(Data(), forType: Self.transientType) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        pending = Pending(text: text, promise: promise, original: original,
                          changeCount: pasteboard.changeCount, keepsUnreadText: keepsUnreadText)
    }

    /// Waits until the last paste is through. False when it was not read or the
    /// app is still busy with it: then the clipboard belongs to that text.
    func waitUntilFree() async -> Bool {
        guard isWaiting else { return true }
        let start = ContinuousClock.now
        while isWaiting, ContinuousClock.now - start < timing.cap {
            try? await Task.sleep(for: timing.pollInterval)
        }
        return !isWaiting && lastOutcome != .keptTextNotTaken
    }

    /// Restores the user's clipboard once the app with `pid` has read the
    /// paste. `onFailure` runs when the text did not arrive.
    func restoreWhenTargetIsDone(pid: pid_t?, onFailure: @escaping @MainActor (Failure) -> Void = { _ in }) {
        guard let pending else { return }
        restoreTask?.cancel()
        isWaiting = true
        lastOutcome = nil
        restoreTask = Task { [weak self, probe, timing, pasteboard] in
            let start = ContinuousClock.now
            while pasteboard.changeCount == pending.changeCount {
                var answer = TargetResponse.unknown
                if let pid { answer = await probe.ping(pid: pid) }
                guard !Task.isCancelled else { return }
                let wasRead = pending.promise.wasRead
                if wasRead, answer != .busy { break }
                let mayWaitLonger = wasRead || (!pending.keepsUnreadText && answer == .busy)
                guard ContinuousClock.now - start < (mayWaitLonger ? timing.busyCap : timing.cap) else { break }
                try? await Task.sleep(for: timing.pollInterval)
                guard !Task.isCancelled else { return }
            }
            let waited = Int((ContinuousClock.now - start) / .milliseconds(1))
            if pending.promise.wasRead, pending.original != nil, pasteboard.changeCount == pending.changeCount {
                self?.isWaiting = false
                try? await Task.sleep(for: timing.grace)
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            let wasRead = pending.promise.wasRead
            self.settle(pending)
            logger.notice("Paste after \(waited, privacy: .public) ms: \(String(describing: self.lastOutcome), privacy: .public)")
            if !wasRead { onFailure(self.lastOutcome == .keptClipboardChanged ? .clipboardChanged : .notRead) }
        }
    }

    /// Settles a paste right away, without waiting for the app.
    func finishNow() {
        guard let pending else { return }
        restoreTask?.cancel()
        settle(pending)
    }

    /// Waits for a restore in progress. For tests.
    func waitForPendingRestore() async {
        await restoreTask?.value
    }

    private func settle(_ pending: Pending) {
        if pasteboard.changeCount != pending.changeCount {
            lastOutcome = .keptClipboardChanged
        } else if !pending.promise.wasRead, pending.keepsUnreadText {
            // As plain text: it has to outlive Roger and show up in clipboard managers.
            pasteboard.clearContents()
            pasteboard.setString(pending.text, forType: .string)
            replaced = (pasteboard.changeCount, pending.original)
            lastOutcome = .keptTextNotTaken
        } else if let original = pending.original {
            restore(original)
            lastOutcome = .restored
        } else {
            lastOutcome = .keptText
        }
        self.pending = nil
        restoreTask = nil
        isWaiting = false
    }

    /// Forgets the last paste.
    private func drop() {
        restoreTask?.cancel()
        restoreTask = nil
        pending = nil
        isWaiting = false
        replaced = nil
    }

    /// Everything on the clipboard, pictures and formatted text too. Nil when it is empty.
    private func contents() -> Contents? {
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }, uniquingKeysWith: { first, _ in first })
        }.filter { !$0.isEmpty }
        return items.isEmpty ? nil : items
    }

    private func restore(_ contents: Contents) {
        pasteboard.clearContents()
        pasteboard.writeObjects(contents.map { data in
            let item = NSPasteboardItem()
            for (type, value) in data { item.setData(value, forType: type) }
            return item
        })
    }
}
