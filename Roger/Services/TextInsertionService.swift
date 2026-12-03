import AppKit
import ApplicationServices
import os

private let logger = Logger(subsystem: "com.jordiboehme.roger", category: "TextInsertion")

@MainActor
final class TextInsertionService {
    private let clipboard = ClipboardRestorer()

    func insertText(_ text: String, restoreClipboard: Bool) throws {
        let target = NSWorkspace.shared.frontmostApplication
        let targetName = target?.bundleIdentifier ?? "unknown"

        // Try Accessibility API first
        if tryAccessibilityInsertion(text) {
            logger.notice("Text inserted via Accessibility API into \(targetName, privacy: .public)")
            return
        }

        // Fall back to clipboard + Cmd+V
        logger.notice("Accessibility insertion failed in \(targetName, privacy: .public), pasting via the clipboard")
        try clipboardPaste(text, restoreClipboard: restoreClipboard, targetPID: target?.processIdentifier)
    }

    // MARK: - Accessibility API

    private func tryAccessibilityInsertion(_ text: String) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedElement: AnyObject?

        let result = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElement
        )

        guard result == .success, let element = focusedElement else {
            logger.debug("Could not get focused element")
            return false
        }

        let axElement = element as! AXUIElement

        // Check role — only text fields and text areas support selected text insertion
        var roleValue: AnyObject?
        AXUIElementCopyAttributeValue(axElement, kAXRoleAttribute as CFString, &roleValue)
        let role = roleValue as? String

        guard role == kAXTextFieldRole || role == kAXTextAreaRole else {
            logger.debug("Focused element role '\(role ?? "nil")' doesn't support text insertion")
            return false
        }

        // Read current value to verify insertion worked
        var currentValue: AnyObject?
        AXUIElementCopyAttributeValue(axElement, kAXValueAttribute as CFString, &currentValue)
        let valueBefore = currentValue as? String

        // Set selected text (inserts at cursor position)
        let setResult = AXUIElementSetAttributeValue(
            axElement,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )

        guard setResult == .success else {
            logger.debug("AX set selected text failed: \(setResult.rawValue)")
            return false
        }

        // Verify the value actually changed
        var newValue: AnyObject?
        AXUIElementCopyAttributeValue(axElement, kAXValueAttribute as CFString, &newValue)
        let valueAfter = newValue as? String

        if valueBefore == valueAfter {
            logger.debug("AX insertion appeared to succeed but value unchanged — silent failure")
            return false
        }

        return true
    }

    // MARK: - Clipboard + Paste Fallback

    private func clipboardPaste(_ text: String, restoreClipboard: Bool, targetPID: pid_t?) throws {
        // Set our text on the clipboard (remembers the user's clipboard when restoring)
        clipboard.write(text, restoreOriginal: restoreClipboard)

        // Ensure clipboard is committed before pasting
        usleep(100_000) // 100ms

        // Simulate Cmd+V
        simulatePaste()

        // Restore once the target app has had the time to read the paste. Under
        // load that can take seconds; if it never answers, the text stays on
        // the clipboard for a manual Cmd+V.
        clipboard.restoreWhenTargetIsDone(pid: targetPID)
    }

    private func simulatePaste() {
        // Use separate event source to avoid interference with the event tap
        let source = CGEventSource(stateID: .privateState)

        // Key code 9 = V
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)

        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand

        keyDown?.post(tap: .cgAnnotatedSessionEventTap)
        usleep(50_000) // 50ms between key down and up
        keyUp?.post(tap: .cgAnnotatedSessionEventTap)
    }

    /// Posts a Return keystroke. Used to submit forms/prompts after insertion
    /// when a preset has `sendReturnAfterInsert` enabled.
    func simulateReturn() {
        let source = CGEventSource(stateID: .privateState)

        // Key code 36 = Return
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false)

        keyDown?.post(tap: .cgAnnotatedSessionEventTap)
        usleep(50_000)
        keyUp?.post(tap: .cgAnnotatedSessionEventTap)
    }
}
