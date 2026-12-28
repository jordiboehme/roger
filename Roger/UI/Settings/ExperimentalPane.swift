import CoreGraphics
import SwiftUI

/// Settings > Experimental: features that are still in development. All of
/// them are off until the user switches them on.
struct ExperimentalPane: View {
    @Environment(AppCoordinator.self) private var coordinator
    @State private var screenRecordingAllowed = SharedScreenCapturer.isAllowed

    var body: some View {
        @Bindable var state = coordinator.appState
        let pm = coordinator.permissionManager
        SettingsForm {
            Section {
                SettingsToggle(
                    title: "Names of the speakers",
                    note: state.meetingDiarizeSystem
                        ? "Uses the names Teams shows instead of Other 1 and Other 2. Unclear voices keep their number."
                        : "Needs the speaker detection in Library & Meetings, which is off.",
                    isOn: $state.experimentalTeamsNames
                )
                SettingsToggle(
                    title: "Images of shared screens",
                    note: "Adds an image to the transcript when somebody shares a screen and when the content changes.",
                    isOn: $state.experimentalSharedScreens
                )
                if state.experimentalTeamsNames || state.experimentalSharedScreens, !pm.accessibilityAuthorized {
                    SettingsRow(title: "Accessibility", note: "Roger needs it to read the Teams window.") {
                        HStack {
                            SettingsStatus(level: .bad, text: "Not allowed")
                            Button("Open System Settings") { pm.openAccessibilitySettings() }
                        }
                    }
                }
                if state.experimentalSharedScreens {
                    SettingsRow(title: "Screen recording", note: "Roger only takes images of the shared part of the Teams window.") {
                        HStack {
                            SettingsStatus(level: screenRecordingAllowed ? .good : .bad, text: screenRecordingAllowed ? "Allowed" : "Not allowed")
                            if !screenRecordingAllowed {
                                Button("Grant Access") { CGRequestScreenCaptureAccess() }
                            }
                        }
                    }
                }
            } header: {
                Text("Microsoft Teams meetings")
            } footer: {
                Text("These features are in development and may not work with your version of Teams. They run while Roger records a meeting and the Teams window is open. Roger writes the file teams-debug.log next to the transcript, with names and texts replaced. Tell the others that you record.")
            }
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            pm.checkPermissions()
            screenRecordingAllowed = SharedScreenCapturer.isAllowed
        }
    }
}
