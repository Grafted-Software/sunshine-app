import SwiftUI

/// Screen share status with its start/stop button, on Home and in Settings.
/// Starting opens the system share prompt; stopping falls back to a Control
/// Center hint when the share outlives the request.
struct ScreenShareCard: View {
    @Environment(ScreenCaptureManager.self) private var manager

    @State private var waitingForPicker = false
    @State private var showStopFromControlCenter = false
    @State private var pickerTimeoutTask: Task<Void, Never>?
    @State private var stopCheckTask: Task<Void, Never>?

    var body: some View {
        let state = self.state
        VStack(alignment: .leading, spacing: 12) {
            ChipRow(chip: state.chip) {
                Label("Screen share", systemImage: "rectangle.dashed.badge.record")
                    .font(.headline)
            }
            if let detail = state.detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = manager.lastError, !error.isEmpty {
                ErrorText(error)
            }
            if showStopFromControlCenter {
                ErrorText("If sharing is still on, stop it from Control Center (tap the red pill).")
            }
            Button(isSharingOn ? "Stop sharing" : "Start sharing", action: toggle)
                .buttonStyle(SunButtonStyle(prominent: !isSharingOn))
                .disabled(manager.broadcastState == .stopping)
                .accessibilityHint(isSharingOn ? "Turns sharing off" : "Turns sharing on")
        }
        .sunCard()
        .animation(.easeOut(duration: 0.25), value: state.chip.text)
        .onDisappear {
            pickerTimeoutTask?.cancel()
            stopCheckTask?.cancel()
        }
        .onChange(of: manager.broadcastState) { _, newState in
            if newState == .active {
                waitingForPicker = false
                pickerTimeoutTask?.cancel()
            }
        }
    }

    private struct ShareState {
        let chip: StatusChip
        let detail: String?
    }

    private var state: ShareState {
        if waitingForPicker && manager.broadcastState != .active {
            return ShareState(chip: StatusChip(text: "Starting…", color: Theme.accent), detail: "Confirm in the window that opens.")
        }
        switch manager.broadcastState {
        case .active:
            return ShareState(chip: StatusChip(text: "Active", color: Theme.sage), detail: nil)
        case .starting:
            return ShareState(chip: StatusChip(text: "Starting…", color: Theme.accent), detail: "Confirm in the window that opens.")
        case .stopping:
            return ShareState(chip: StatusChip(text: "Stopping…", color: Theme.accent), detail: nil)
        case .paused:
            return ShareState(chip: StatusChip(text: "Paused", color: Theme.coral), detail: "Sharing resumes when you unlock.")
        case .idle, .interrupted, .failed:
            return ShareState(chip: StatusChip(text: "Not Active", color: Theme.coral), detail: nil)
        }
    }

    // MARK: - On/Off

    private var isSharingOn: Bool {
        if waitingForPicker { return true }
        switch manager.broadcastState {
        case .starting, .active, .stopping, .paused:
            return true
        case .idle, .interrupted, .failed:
            return false
        }
    }

    private func toggle() {
        if isSharingOn {
            turnOff()
        } else {
            turnOn()
        }
    }

    private func turnOn() {
        showStopFromControlCenter = false
        waitingForPicker = true
        manager.presentShareConsent()

        pickerTimeoutTask?.cancel()
        pickerTimeoutTask = Task {
            try? await Task.sleep(
                for: .seconds(CaptureSampling.pickerTimeoutSeconds)
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if manager.broadcastState == .idle
                    || manager.broadcastState == .failed {
                    waitingForPicker = false
                }
            }
        }
    }

    private func turnOff() {
        waitingForPicker = false
        pickerTimeoutTask?.cancel()
        showStopFromControlCenter = false
        manager.userRequestedStop()

        stopCheckTask?.cancel()
        stopCheckTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if manager.broadcastState == .active || manager.broadcastState == .paused {
                    showStopFromControlCenter = true
                }
            }
        }
    }
}
