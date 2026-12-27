#if DEBUG
import AppKit
import SwiftUI
import os

private let logger = Logger(subsystem: "com.jordiboehme.roger", category: "SettingsSnapshot")

/// Debug-only dev tool: renders every settings pane into PNG files, then
/// Roger quits. Start it with
/// `Roger -RogerSnapshotDir <folder> -RogerSnapshotSettings YES`
/// (or `scripts/settings-snapshots.sh <folder>`). Per pane it writes
/// `settings-<pane>.png` (light, tall enough for the whole pane),
/// `settings-<pane>-dark.png` and `settings-<pane>-min.png` (the minimum
/// window size, to see what gets cut off), then `popover` and `onboarding-<n>`,
/// light and dark. The run remembers no pane and
/// no window frame, and it changes no setting except the one-time
/// duration migration.
@MainActor
enum SettingsSnapshotRunner {
    static let tallSize = NSSize(width: 720, height: 1000)
    /// The run quits on its own after this, whatever state it is in.
    static let watchdog: TimeInterval = 150

    static var isRequested: Bool {
        UserDefaults.standard.bool(forKey: "RogerSnapshotSettings")
    }

    /// One image per pane and variant.
    struct Variant {
        let suffix: String
        let size: NSSize
        let appearance: NSAppearance.Name?
    }

    static let variants = [
        Variant(suffix: "", size: tallSize, appearance: .aqua),
        Variant(suffix: "-dark", size: tallSize, appearance: .darkAqua),
        Variant(suffix: "-min", size: SettingsWindowController.minimumSize, appearance: .aqua),
    ]

    static func fileName(_ pane: SettingsPane, _ variant: Variant) -> String {
        "settings-\(pane.rawValue)\(variant.suffix).png"
    }

    static func run(controller: SettingsWindowController, folder: URL) async {
        DispatchQueue.main.asyncAfter(deadline: .now() + watchdog) {
            logger.error("Settings snapshot run did not finish in time")
            exit(2)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            logger.error("Settings snapshot run: cannot create \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        controller.show(.general)
        guard let window = controller.window else {
            logger.error("Settings snapshot run: no settings window")
            return
        }
        // The first layout of the window takes longer.
        await LibrarySnapshotRunner.settle(seconds: 2)

        for pane in SettingsPane.allCases {
            controller.show(pane)
            // Agents looks for coding agents and Claude Desktop first.
            await LibrarySnapshotRunner.settle(seconds: pane == .agents ? 5 : 1.5)
            for variant in variants {
                window.appearance = variant.appearance.flatMap(NSAppearance.init(named:))
                window.setContentSize(variant.size)
                window.center()
                await LibrarySnapshotRunner.settle(seconds: 0.8)
                LibrarySnapshotRunner.render(window, fileName(pane, variant), into: folder)
            }
        }
        window.appearance = nil

        let coordinator = sharedCoordinator
        coordinator.appState.lastTranscription = "Can you move the review to Thursday? I need one more day for the numbers."
        await render(MenuBarView().environment(coordinator), name: "popover", into: folder)
        for step in 0..<OnboardingView.totalSteps {
            await render(OnboardingView(step: step).environment(coordinator), name: "onboarding-\(step + 1)", into: folder)
        }
    }

    /// A view that has no window of its own, light and dark.
    private static func render(_ view: some View, name: String, into folder: URL) async {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            await LibrarySnapshotRunner.settle(seconds: 0.5)
            LibrarySnapshotRunner.render(window, "\(name)\(suffix).png", into: folder)
        }
        window.close()
    }
}
#endif
