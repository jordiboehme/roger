import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(AppCoordinator.self) private var coordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusHeader
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            if case .error(let msg) = coordinator.appState.dictationState {
                alertBanner(msg, isRetryable: msg.contains("Model") || msg.contains("download")) {
                    coordinator.dismissError()
                    Task { await coordinator.setupModel() }
                } onDismiss: {
                    coordinator.dismissError()
                }
            }

            if let message = commandFailureMessage {
                alertBanner(message, actionTitle: "Show", isRetryable: true, onRetry: {
                    coordinator.openSettings(.commands)
                }, onDismiss: nil)
            }

            if !coordinator.hotkeyActive && coordinator.appState.dictationState == .idle {
                alertBanner("The dictation key is not active. Roger needs Accessibility access.", actionTitle: "Fix", isRetryable: true, onRetry: {
                    coordinator.openSettings(.permissions)
                }, onDismiss: nil)
            }

            if coordinator.isSettingUpModel {
                VStack(alignment: .leading, spacing: 4) {
                    if let progress = coordinator.modelSetupProgress {
                        ProgressView(value: progress.fraction)
                        Text("\(progress.stage) (\(Int(progress.fraction * 100))%)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading model…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            if let text = coordinator.appState.lastTranscription, !text.isEmpty, !isMeetingRecording {
                LastDictationCard(
                    text: text,
                    logURL: coordinator.appState.lastLogEntryURL,
                    onCopy: { coordinator.textInsertionService.copyToClipboard($0) },
                    onShowInLibrary: { coordinator.openLibrary(selecting: $0) }
                )
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }

            ForEach(coordinator.pendingMeetingSessions) { session in
                pendingMeetingBanner(session: session)
            }

            if AgentsHint.shouldShow(
                outdated: coordinator.agentSkillOutdated,
                dismissedVersion: coordinator.appState.agentSkillHintDismissedVersion,
                appVersion: Bundle.main.shortVersion
            ) {
                agentSkillHint
            }

            Divider().padding(.horizontal, 10)

            shortcutsSection
                .padding(.vertical, 8)

            Divider().padding(.horizontal, 10)

            meetingRecordingRow
                .padding(.vertical, 4)

            Divider().padding(.horizontal, 10)

            VStack(spacing: 0) {
                PopoverRow(title: "Open Library", systemImage: "books.vertical") {
                    coordinator.openLibrary()
                }
                PopoverRow(title: "Settings…", systemImage: "gear") {
                    coordinator.openSettings()
                }
                PopoverRow(title: "Quit Roger", systemImage: "power", detail: "over & out") {
                    NSApp.terminate(nil)
                }
            }
            .padding(.vertical, 4)
        }
        .frame(width: 280)
        .task {
            coordinator.permissionManager.checkPermissions()
        }
    }

    // MARK: - Meeting Recording

    private var isMeetingRecording: Bool {
        if case .recording = coordinator.meetingRecorder.state { return true }
        return false
    }

    private var agentSkillHint: some View {
        HStack(spacing: 8) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .foregroundStyle(.secondary)
            Button {
                coordinator.openSettings(.agents)
            } label: {
                Text("Agent skill outdated - update in Settings")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            Spacer()
            Button {
                coordinator.appState.agentSkillHintDismissedVersion = Bundle.main.shortVersion
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide")
            .help("Hide until the next Roger version")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var canStartMeeting: Bool {
        switch coordinator.meetingRecorder.state {
        case .idle, .error: true
        case .starting, .recording, .finalising: false
        }
    }

    @ViewBuilder
    private var meetingRecordingRow: some View {
        if canStartMeeting {
            Button {
                Task { await coordinator.startMeetingRecording() }
            } label: {
                meetingRowLabel
            }
            .buttonStyle(PopoverRowStyle())
        } else {
            meetingRowLabel
                .padding(.horizontal, 16)
                .padding(.vertical, 5)
        }
    }

    private var meetingRowLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: meetingIcon)
                .frame(width: 16)
                .foregroundStyle(meetingIconTint)

            VStack(alignment: .leading, spacing: 1) {
                Text(meetingRowTitle)
                    .foregroundStyle(.primary)
                if let detail = meetingRowDetail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let startedAt = currentMeetingStart {
                Button {
                    coordinator.toggleMeetingMicMute()
                } label: {
                    Image(systemName: coordinator.systemMicMute.isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background((coordinator.systemMicMute.isMuted ? Color.orange : Color.secondary).opacity(0.15), in: Capsule())
                        .foregroundStyle(coordinator.systemMicMute.isMuted ? Color.orange : Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(coordinator.systemMicMute.isMuted ? "Unmute microphone" : "Mute microphone")
                .help(coordinator.systemMicMute.isMuted ? "Mic muted system-wide. Click to unmute." : "Mute mic system-wide (also mutes the meeting app)")

                Button {
                    coordinator.setMeetingOverlayHidden(!coordinator.meetingOverlayHidden)
                } label: {
                    Image(systemName: coordinator.meetingOverlayHidden ? "eye" : "eye.slash")
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.secondary.opacity(0.15), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(coordinator.meetingOverlayHidden ? "Show overlay" : "Hide overlay")
                .help(coordinator.meetingOverlayHidden ? "Show overlay" : "Hide overlay (recording continues)")

                Button {
                    Task { await coordinator.stopMeetingRecording() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill").font(.caption2)
                        ElapsedTime(since: startedAt)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.red.opacity(0.15), in: Capsule())
                    .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop meeting recording")
                .help("Stop meeting recording")
            }
        }
    }

    private var currentMeetingStart: Date? {
        if case .recording(let at) = coordinator.meetingRecorder.state { return at }
        return nil
    }

    private var meetingIcon: String {
        switch coordinator.meetingRecorder.state {
        case .recording:
            return "record.circle.fill"
        case .finalising:
            return "ellipsis.circle"
        default:
            return "record.circle"
        }
    }

    private var meetingIconTint: Color {
        switch coordinator.meetingRecorder.state {
        case .recording: return .red
        case .finalising: return .orange
        default: return .secondary
        }
    }

    private var meetingRowTitle: String {
        switch coordinator.meetingRecorder.state {
        case .recording: return "Recording meeting"
        case .finalising: return "Finalising meeting…"
        case .starting: return "Starting recording…"
        default: return "Record meeting"
        }
    }

    private var meetingRowDetail: String? {
        switch coordinator.meetingRecorder.state {
        case .finalising(let progress):
            return "Transcribing (\(Int(progress * 100))%)"
        case .recording:
            return nil
        default:
            return "Microphone and system audio"
        }
    }

    private func pendingMeetingBanner(session: MeetingSession) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "tray.full.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            VStack(alignment: .leading, spacing: 1) {
                Text("Unfinished recording")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(session.folder.lastPathComponent)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Finalise") {
                Task { await coordinator.resumeMeetingFinalisation(session) }
            }
            .buttonStyle(.borderless)
            .font(.caption2)
            Button {
                coordinator.dismissPendingMeeting(session)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(8)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(.orange.opacity(0.35), lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // MARK: - Status

    private var statusHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.2))
                    .frame(width: 24, height: 24)
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(statusTitle)
                    .font(.body.weight(.semibold))
                Text(statusSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    /// Roger is only ready when it can transcribe.
    private var isWaitingForModel: Bool {
        coordinator.appState.dictationState == .idle && !coordinator.transcriptionEngine.isReady
    }

    private var statusTitle: String {
        guard isWaitingForModel else { return coordinator.appState.statusText }
        return coordinator.isSettingUpModel ? "Getting ready" : "Not ready"
    }

    private var statusSubtitle: String {
        if coordinator.transcriptionEngine.isReady { return TranscriptionEngine.modelName }
        return coordinator.isSettingUpModel ? "Loading the speech model" : "Speech model not loaded"
    }

    // MARK: - Shortcuts cheat sheet

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Shortcuts")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    coordinator.openSettings(.presets)
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit presets")
                .help("Edit presets")
            }
            .padding(.horizontal, 16)

            VStack(spacing: 2) {
                ForEach(Array(shortcutRows.enumerated()), id: \.offset) { _, row in
                    PresetCheatSheetRow(
                        preset: row.preset,
                        modifier: row.modifier,
                        isPrimary: row.modifier == nil
                    )
                }
            }
        }
    }

    private var shortcutRows: [(modifier: CapsModifier?, preset: DictationPreset)] {
        var rows: [(CapsModifier?, DictationPreset)] = [(nil, coordinator.appState.activePreset)]
        for modifier in CapsModifier.allCases {
            if let presetID = coordinator.appState.modifierBindings[modifier],
               let preset = coordinator.appState.presets.first(where: { $0.id == presetID }) {
                rows.append((modifier, preset))
            }
        }
        return rows
    }

    // MARK: - Alert banner

    /// "Command <name> failed", or how many failed. Nil when nothing failed
    /// since the Commands pane was last opened.
    private var commandFailureMessage: String? {
        let scheduler = coordinator.commandScheduler
        let failed = scheduler.unseenFailures
        guard let first = failed.first else { return nil }
        if failed.count > 1 { return "\(failed.count) commands failed" }
        let name = coordinator.appState.command(id: first)?.displayName ?? scheduler.lastRuns[first]?.commandName ?? "Untitled"
        return "Command \(name) failed"
    }

    private func alertBanner(_ message: String, actionTitle: String = "Retry", isRetryable: Bool, onRetry: @escaping () -> Void, onDismiss: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            Text(message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if isRetryable {
                Button(actionTitle) { onRetry() }
                    .buttonStyle(.borderless)
                    .font(.caption2)
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
                .help("Dismiss")
            }
        }
        .padding(8)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(.orange.opacity(0.35), lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // MARK: - Helpers

    private var statusColor: Color {
        if isWaitingForModel { return .orange }
        return switch coordinator.appState.dictationState {
        case .idle: .green
        case .listening: .red
        case .transcribing, .processing: .orange
        case .error: .red
        }
    }
}

// MARK: - Rows

/// A menu-like row: highlighted under the pointer, the whole width clicks.
private struct PopoverRow: View {
    let title: String
    let systemImage: String
    var detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .frame(width: 16)
                    .foregroundStyle(.secondary)
                Text(title)
                Spacer()
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(PopoverRowStyle())
    }
}

private struct PopoverRowStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                .primary.opacity(configuration.isPressed ? 0.14 : isHovering ? 0.08 : 0),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
            .padding(.horizontal, 6)
            .onHover { isHovering = $0 }
    }
}

// MARK: - Last-dictation card

private struct LastDictationCard: View {
    let text: String
    let logURL: URL?
    let onCopy: (String) -> Void
    let onShowInLibrary: (URL) -> Void
    @State private var isHovering = false
    @State private var justCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            card
            if let logURL {
                Button {
                    onShowInLibrary(logURL)
                } label: {
                    Label("Saved to log - Show in Library", systemImage: "book.closed")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var card: some View {
        Button(action: copy) {
            Text(text)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary.opacity(isHovering ? 0.55 : 0.3))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.primary.opacity(0.06), lineWidth: 0.5)
        }
        .overlay(alignment: .topTrailing) {
            ZStack {
                if justCopied {
                    copiedBadge
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                } else if isHovering {
                    Image(systemName: "doc.on.doc")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(.thinMaterial, in: Capsule())
                        .transition(.opacity)
                }
            }
            .padding(6)
        }
        .onHover { isHovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: isHovering)
        .animation(.easeInOut(duration: 0.2), value: justCopied)
        .accessibilityHint("Copies the text")
        .help("Click to copy")
    }

    private var copiedBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
            Text("Copied")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.accentColor, in: Capsule())
    }

    private func copy() {
        onCopy(text)
        justCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            justCopied = false
        }
    }
}

// MARK: - Cheat-sheet row

private struct PresetCheatSheetRow: View {
    let preset: DictationPreset
    let modifier: CapsModifier?
    let isPrimary: Bool

    var body: some View {
        HStack(spacing: 10) {
            // One width for every badge, so the names line up.
            KeyComboBadge(modifier: modifier)
                .frame(width: 66, alignment: .leading)
            Text(preset.displayName)
                .fontWeight(isPrimary ? .semibold : .regular)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isPrimary ? Color.accentColor.opacity(0.08) : Color.clear)
        )
        .padding(.horizontal, 6)
    }
}

