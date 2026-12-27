import AppKit
import Carbon.HIToolbox
import os

private let logger = Logger(subsystem: "com.jordiboehme.roger", category: "TextInsertion")

@MainActor
final class TextInsertionService {
    /// The app a dictation belongs to: the one in front when the text was ready.
    struct Target: Equatable, Sendable {
        var pid: pid_t?
        var bundleID: String?
        /// Electron apps report an Accessibility insertion as done and insert nothing.
        var isElectron = false

        @MainActor static var current: Target {
            let app = NSWorkspace.shared.frontmostApplication
            let electron = app?.bundleURL?.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
            return Target(
                pid: app?.processIdentifier,
                bundleID: app?.bundleIdentifier,
                isElectron: electron.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            )
        }
    }

    enum Outcome: Equatable {
        /// The text is in the app, or in its queue in the right order.
        case delivered
        /// Nothing arrived. The text is on the clipboard.
        case notInserted
        /// The app took the text and never answered. It is on the clipboard too.
        case unconfirmed
        /// The user switched the app while Roger typed. The whole text is on the clipboard.
        case partlyTyped
        /// The clipboard still holds an earlier dictation, so it was left alone.
        case clipboardInUse
    }

    /// Called when a pasted text never arrived.
    var onPasteFailed: ((ClipboardRestorer.Failure) -> Void)?

    private let clipboard: ClipboardRestorer
    private let frontmostPID: @MainActor () -> pid_t?
    private let accessibilityInsert: @Sendable (String) async -> AccessibilityInserter.Result
    private let post: @MainActor (CGEvent) -> Void
    private let inputMethodIsActive: @MainActor () -> Bool

    init(
        clipboard: ClipboardRestorer? = nil,
        frontmostPID: @escaping @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        accessibilityInsert: @escaping @Sendable (String) async -> AccessibilityInserter.Result = { await AccessibilityInserter.insert($0) },
        inputMethodIsActive: @escaping @MainActor () -> Bool = { TextInsertionService.usesInputMethod },
        post: @escaping @MainActor (CGEvent) -> Void = { $0.post(tap: .cgAnnotatedSessionEventTap) }
    ) {
        self.clipboard = clipboard ?? ClipboardRestorer()
        self.frontmostPID = frontmostPID
        self.accessibilityInsert = accessibilityInsert
        self.inputMethodIsActive = inputMethodIsActive
        self.post = post
    }

    /// Tries Accessibility, then types the text, then pastes it. Typing comes
    /// before pasting because a busy app reads the clipboard at a time Roger
    /// cannot know.
    func insertText(_ text: String, into target: Target, restoreClipboard: Bool) async -> Outcome {
        // Empty text would delete what the user has selected.
        guard !text.isEmpty else { return .delivered }
        let name = target.bundleID ?? "unknown"
        guard isInFront(target) else {
            logger.notice("\(name, privacy: .public) is no longer in front")
            return await keepOnClipboard(text, as: .notInserted)
        }

        var focusIsText = true
        if !target.isElectron, !AccessibilityInserter.isTerminal(target.bundleID) {
            switch await accessibilityInsert(text) {
            case .inserted:
                logger.notice("Text inserted via Accessibility API into \(name, privacy: .public)")
                return .delivered
            case .unconfirmed:
                // Inserting again could write the text twice.
                logger.error("\(name, privacy: .public) took the text but did not confirm it")
                return await keepOnClipboard(text, as: .unconfirmed)
            case .notInserted:
                break
            case .noTextFocus:
                // Typed keys would trigger shortcuts there. A paste nobody reads is reported.
                focusIsText = false
            }
            // Waiting for a busy app takes time. The text must not land in another one.
            guard isInFront(target) else {
                logger.notice("\(name, privacy: .public) is no longer in front")
                return await keepOnClipboard(text, as: .notInserted)
            }
        }

        // Only the line break at the end needs a paste then, not the dictation.
        let (body, lineBreak) = TextTyper.splitTrailingLineBreak(text)
        if focusIsText, TextTyper.canType(body, into: target.bundleID), !inputMethodIsActive() {
            switch await TextTyper.type(body, while: { isInFront(target) }, post: post) {
            case .typed:
                logger.notice("Typed \(body.count, privacy: .public) characters into \(name, privacy: .public)")
                if !lineBreak.isEmpty {
                    await pasteLineBreak(lineBreak, into: target, restoreClipboard: restoreClipboard)
                }
                return .delivered
            case .interrupted(let started):
                logger.notice("\(name, privacy: .public) left the front while typing")
                return await keepOnClipboard(text, as: started ? .partlyTyped : .notInserted)
            case .unavailable:
                logger.error("Could not create keyboard events, pasting instead")
            }
        }

        logger.notice("Pasting via the clipboard into \(name, privacy: .public)")
        // An earlier paste still waiting in a busy app would read this text instead.
        guard await clipboard.waitUntilFree() else { return .clipboardInUse }
        guard await paste(text, into: target, restoreClipboard: restoreClipboard, keepsUnreadText: true) else {
            clipboard.copy(text)
            return .notInserted
        }
        return .delivered
    }

    /// Puts text on the clipboard for good.
    func copyToClipboard(_ text: String) {
        clipboard.copy(text)
    }

    /// Posts a Return keystroke. Used to submit forms/prompts after insertion
    /// when a preset has `sendReturnAfterInsert` enabled. Never into another
    /// app: there it could send something unfinished.
    func simulateReturn(into target: Target) async {
        guard isInFront(target) else {
            logger.notice("Return skipped, the app is no longer in front")
            return
        }
        await press(Key.return)
    }

    /// Roger quits: the clipboard cannot wait any longer.
    func finishBeforeQuit() {
        clipboard.finishNow()
    }

    private func isInFront(_ target: Target) -> Bool {
        frontmostPID() == target.pid
    }

    private func keepOnClipboard(_ text: String, as outcome: Outcome) async -> Outcome {
        guard await clipboard.waitUntilFree() else { return .clipboardInUse }
        clipboard.copy(text)
        return outcome
    }

    /// Japanese, Chinese and Korean input methods would take typed characters as input.
    static var usesInputMethod: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceType)
        else { return false }
        let type = Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue()
        return type != kTISTypeKeyboardLayout
    }

    // MARK: - Clipboard + Cmd+V

    private func pasteLineBreak(_ lineBreak: String, into target: Target, restoreClipboard: Bool) async {
        guard await clipboard.waitUntilFree() else { return }
        if await !paste(lineBreak, into: target, restoreClipboard: restoreClipboard, keepsUnreadText: false) {
            clipboard.finishNow()
        }
    }

    /// False when another app came to the front: then nothing was pasted.
    private func paste(_ text: String, into target: Target, restoreClipboard: Bool, keepsUnreadText: Bool) async -> Bool {
        guard isInFront(target) else { return false }
        clipboard.write(text, restoreOriginal: restoreClipboard, keepsUnreadText: keepsUnreadText)
        try? await Task.sleep(for: .milliseconds(100))
        guard isInFront(target) else { return false }
        await press(Key.v, flags: .maskCommand)
        clipboard.restoreWhenTargetIsDone(pid: target.pid) { [weak self] failure in
            if keepsUnreadText { self?.onPasteFailed?(failure) }
        }
        return true
    }

    // MARK: - Keys

    private enum Key {
        static let v: CGKeyCode = 9
        static let `return`: CGKeyCode = 36
    }

    /// Always sets the flags, so a modifier still held from the hotkey does not count.
    private func press(_ key: CGKeyCode, flags: CGEventFlags = []) async {
        // Use separate event source to avoid interference with the event tap
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            if let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) {
                event.flags = flags
                post(event)
            }
            if down { try? await Task.sleep(for: .milliseconds(50)) }
        }
    }
}
