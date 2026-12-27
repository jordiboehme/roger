import ApplicationServices
import Foundation
import os

private let logger = Logger(subsystem: "com.jordiboehme.roger", category: "TextInsertion")

/// Inserts text into the focused text field over Accessibility.
///
/// Every call waits for the target app, so all of them run off the main
/// thread, which also runs the hotkey.
enum AccessibilityInserter {
    enum Result: Sendable {
        case inserted
        case notInserted
        /// The focus is on a list, a table or a button, not on text.
        case noTextFocus
        /// The app got the text, but nothing shows what became of it.
        case unconfirmed
    }

    /// Longest wait for one answer. The system default is 6 s.
    private static let messagingTimeout: Float = 0.5
    /// Longest wait for a busy app to say whether the text arrived.
    private static let confirmationTimeout: Duration = .seconds(15)
    /// An app with several processes can answer before the text shows up.
    private static let settleTime: Duration = .milliseconds(300)

    /// Terminals show their whole screen as one text area. It changes all the
    /// time, so it cannot tell whether the text arrived.
    private static let terminals = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby",
    ]

    static func isTerminal(_ bundleID: String?) -> Bool {
        guard let bundleID = bundleID?.lowercased() else { return false }
        return terminals.contains { bundleID.hasPrefix($0) }
    }

    private static let rolesWithoutText: Set<String> = [
        kAXOutlineRole, kAXTableRole, kAXListRole, kAXBrowserRole, kAXRowRole, kAXCellRole,
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXSliderRole, kAXImageRole,
    ]

    private enum Value: Equatable {
        case text(String)
        case busy
        case unreadable
    }

    static func insert(_ text: String) async -> Result {
        await Task.detached(priority: .userInitiated) { await insertDetached(text) }.value
    }

    private static func insertDetached(_ text: String) async -> Result {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, messagingTimeout)
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else {
            logger.debug("Could not get focused element")
            return .notInserted
        }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, messagingTimeout)

        // Only text fields and text areas support inserting at the selection.
        let role = attribute(kAXRoleAttribute, of: element) as? String
        guard role == kAXTextFieldRole || role == kAXTextAreaRole else {
            logger.debug("Focused element role '\(role ?? "nil")' doesn't support text insertion")
            return role.map(rolesWithoutText.contains) == true ? .noTextFocus : .notInserted
        }
        // The value of a password field cannot tell whether the text arrived.
        guard attribute(kAXSubroleAttribute, of: element) as? String != kAXSecureTextFieldSubrole else { return .notInserted }

        guard case .text(let before) = value(of: element) else {
            logger.debug("Value not readable or app busy, not using Accessibility")
            return .notInserted
        }
        let selection = selectedRange(of: element)

        let set = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFTypeRef)
        guard set == .success || set == .cannotComplete else {
            logger.debug("AX set selected text failed: \(set.rawValue)")
            return .notInserted
        }

        // Some apps report success and insert nothing, so compare the value.
        let start = ContinuousClock.now
        var lastAnswer = start
        while true {
            switch value(of: element) {
            case .busy:
                guard ContinuousClock.now - start < confirmationTimeout else { return .unconfirmed }
                try? await Task.sleep(for: .milliseconds(200))
                lastAnswer = .now
            case .unreadable:
                // The field or its app went away.
                return .unconfirmed
            case .text(let after):
                if after != before {
                    return shows(text, before: before, after: after, selection: selection) ? .inserted : .unconfirmed
                }
                // The selected text was the same as the dictation.
                if let selection, selection.length > 0, let now = selectedRange(of: element), now != selection { return .inserted }
                guard ContinuousClock.now - lastAnswer < settleTime else {
                    logger.debug("AX insertion left the value unchanged")
                    return .notInserted
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// Whether the change from `before` to `after` is the inserted text and not
    /// something else that changed meanwhile. Only letters and digits count,
    /// because fields change quotes, spaces and line breaks.
    static func shows(_ text: String, before: String, after: String, selection: NSRange?) -> Bool {
        func plain(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }
        let (needle, old, new) = (plain(text), plain(before), plain(after))
        // Nothing to look for in "?!": the change has to do.
        guard !needle.isEmpty else { return true }
        if new.components(separatedBy: needle).count > old.components(separatedBy: needle).count { return true }
        guard let selection, NSMaxRange(selection) <= (before as NSString).length else { return false }
        return plain((before as NSString).replacingCharacters(in: selection, with: text)) == new
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> AnyObject? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    private static func selectedRange(of element: AXUIElement) -> NSRange? {
        guard let value = attribute(kAXSelectedTextRangeAttribute, of: element), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func value(of element: AXUIElement) -> Value {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
        switch result {
        case .success: return (value as? String).map(Value.text) ?? .unreadable
        case .noValue: return .text("")
        case .cannotComplete: return .busy
        default: return .unreadable
        }
    }
}
