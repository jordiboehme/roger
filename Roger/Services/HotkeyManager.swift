import Carbon
import Cocoa
import os

private let logger = Logger(subsystem: "com.jordiboehme.roger", category: "HotkeyManager")

final class HotkeyManager: @unchecked Sendable {
    var onRecordingStarted: (@Sendable (CapsModifier?) -> Void)?
    var onRecordingStopped: (@Sendable () -> Void)?
    var onRotatePreset: (@Sendable (PresetRotationDirection) -> Void)?
    /// Fired (once per key-down) when the trigger key is pressed while a
    /// meeting recording is active — toggles the system mic mute.
    var onMicMuteToggle: (@Sendable () -> Void)?

    /// When true, the trigger key toggles the system mic mute instead of
    /// driving dictation. Set by the coordinator while a meeting recording is
    /// in progress. Read/written on the main thread (the event tap runs on the
    /// main run loop).
    var meetingRecordingActive = false

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isRecording = false

    /// Keeps the key in step with the recording: a start can be refused, and a
    /// recording can stop by itself.
    func setRecording(_ recording: Bool) { isRecording = recording }

    var activationMode: ActivationMode = .pushToTalk {
        didSet {
            // Reset recording state so the next event is interpreted cleanly
            // under the new mode. Otherwise a stale isRecording=true could
            // treat a fresh push-to-talk press as a toggle-stop.
            isRecording = false
        }
    }

    /// Virtual key code to listen for.
    /// Default: F18 (0x4F / 79) — Caps Lock remapped via hidutil.
    var triggerKeyCode: CGKeyCode = 79 // F18

    private static let leftArrowKeyCode: CGKeyCode = 123
    private static let rightArrowKeyCode: CGKeyCode = 124

    deinit {
        stop()
    }

    @discardableResult
    func start(mode: ActivationMode) -> Bool {
        activationMode = mode
        return setupEventTap()
    }

    func stop() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isRecording = false
    }

    // MARK: - Caps Lock Remap

    /// Remaps Caps Lock to F18 via hidutil for the current session.
    @discardableResult
    static func remapCapsLockToF18() -> Bool {
        // Caps Lock = 0x700000039, F18 = 0x70000006D
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        task.arguments = [
            "property", "--set",
            #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":0x700000039,"HIDKeyboardModifierMappingDst":0x70000006D}]}"#
        ]

        do {
            try task.run()
            task.waitUntilExit()
            let success = task.terminationStatus == 0
            if success {
                logger.info("Caps Lock remapped to F18 via hidutil")
            }
            return success
        } catch {
            logger.error("hidutil remap failed: \(error)")
            return false
        }
    }

    /// Installs a LaunchAgent to persist the Caps Lock → F18 remap across reboots.
    static func installRemapLaunchAgent() throws {
        let plistContent = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>com.jordiboehme.roger.capslock-remap</string>
            <key>ProgramArguments</key>
            <array>
                <string>/usr/bin/hidutil</string>
                <string>property</string>
                <string>--set</string>
                <string>{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":0x700000039,"HIDKeyboardModifierMappingDst":0x70000006D}]}</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
        </dict>
        </plist>
        """

        let launchAgentDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents")
        try FileManager.default.createDirectory(at: launchAgentDir, withIntermediateDirectories: true)

        let plistURL = launchAgentDir.appendingPathComponent("com.jordiboehme.roger.capslock-remap.plist")
        try plistContent.write(to: plistURL, atomically: true, encoding: .utf8)
        logger.info("Caps Lock remap LaunchAgent installed at \(plistURL.path)")
    }

    /// Removes the Caps Lock → F18 remap and its LaunchAgent.
    static func removeRemapLaunchAgent() {
        let plistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.jordiboehme.roger.capslock-remap.plist")
        try? FileManager.default.removeItem(at: plistURL)

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        task.arguments = ["property", "--set", #"{"UserKeyMapping":[]}"#]
        try? task.run()
        task.waitUntilExit()
    }

    // MARK: - Event Tap

    @discardableResult
    private func setupEventTap() -> Bool {
        let eventMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon -> Unmanaged<CGEvent>? in
            guard let refcon else { return Unmanaged.passRetained(event) }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = manager.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passRetained(event)
            }

            // Ignore OS-injected key-repeat keyDowns. They would flip toggle
            // mode on every repeat tick while Caps Lock is held and double-fire
            // the arrow-rotation branch.
            if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                // Swallow the trigger key's own repeats. F18 (the remapped Caps
                // Lock) is unbound system-wide, so letting each repeat through
                // makes macOS play the unhandled-key "funk" alert on every tick
                // while the key is held. Other keys' repeats still pass through
                // so normal typing autorepeat keeps working.
                let repeatKeyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
                if repeatKeyCode == manager.triggerKeyCode {
                    return nil
                }
                return Unmanaged.passRetained(event)
            }

            let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

            // While a recording is in progress, let the user cycle presets
            // with ← / → without the arrow keys reaching the focused app.
            if manager.isRecording
                && type == .keyDown
                && (keyCode == HotkeyManager.leftArrowKeyCode || keyCode == HotkeyManager.rightArrowKeyCode) {
                let direction: PresetRotationDirection = keyCode == HotkeyManager.leftArrowKeyCode ? .previous : .next
                manager.onRotatePreset?(direction)
                return nil
            }

            guard keyCode == manager.triggerKeyCode else {
                return Unmanaged.passRetained(event)
            }

            logger.debug("Event tap: keyCode=\(keyCode) type=\(type.rawValue)")

            // For flagsChanged events (caps lock path), detect press/release via flags
            let isKeyDown: Bool
            if type == .flagsChanged {
                // When a remapped key sends flagsChanged, the key is "down" when
                // its modifier flag is set, "up" when cleared
                let flags = event.flags
                isKeyDown = flags.contains(.maskNonCoalesced) || flags.rawValue & 0x20000 != 0
                // Fallback: toggle on each flagsChanged
            } else {
                isKeyDown = type == .keyDown
            }

            let modifier = CapsModifier.from(event.flags)

            // While a meeting recording is active, the trigger key toggles the
            // system-level mic mute instead of dictation. Fire once per press
            // (key-down), ignore the release, and consume both so the key never
            // starts dictation or reaches the focused app.
            if manager.meetingRecordingActive {
                if isKeyDown {
                    manager.onMicMuteToggle?()
                }
                return nil
            }

            switch manager.activationMode {
            case .pushToTalk:
                if isKeyDown && !manager.isRecording {
                    manager.isRecording = true
                    manager.onRecordingStarted?(modifier)
                } else if !isKeyDown && manager.isRecording {
                    manager.isRecording = false
                    manager.onRecordingStopped?()
                }
            case .toggle:
                if isKeyDown {
                    if manager.isRecording {
                        manager.isRecording = false
                        manager.onRecordingStopped?()
                    } else {
                        manager.isRecording = true
                        manager.onRecordingStarted?(modifier)
                    }
                }
            }

            // Consume the event so it doesn't propagate
            return nil
        }

        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: refcon
        ) else {
            logger.error("Failed to create event tap — Accessibility permission required")
            return false
        }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        logger.info("Event tap active, listening for keyCode \(self.triggerKeyCode)")
        return true
    }
}
