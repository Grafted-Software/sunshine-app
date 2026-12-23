import AVFAudio
import CoreGraphics
import CoreMedia
import Foundation
import LocalAuthentication
import Observation
#if !targetEnvironment(simulator)
import ScreenCaptureKit
#endif
import UIKit

/// Owns the iOS 27 full-display stream and the on-device detection pipeline.
/// Observable properties are changed only on the main queue. The serial frame
/// queue throttles, encodes and hash-gates frames; classification runs on its
/// own serial `detectionQueue` so the frame queue never waits on inference.
/// Screenshots are never written to disk or sent anywhere.
@Observable
final class ScreenCaptureManager: NSObject, CaptureManaging,
    SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput {

    enum BroadcastState: String {
        case idle
        case starting
        case active
        case stopping
        case paused
        case interrupted
        case failed
    }

    private(set) var broadcastState: BroadcastState = .idle

    #if DEBUG
    /// Screenshot mode (Debug builds only): shows sharing as on without a broadcast.
    func showSharingForScreenshots() {
        broadcastState = .active
    }
    #endif
    /// Full-screen "swipe back" hint after a block-screen start. Cleared when the app backgrounds.
    var showSwipeBackHint = false
    /// The Start Sharing shortcut is waiting for the share, or has just got it and
    /// its shortcut is about to open the app it came from (1.7.7): Sunshine shows
    /// only a quiet cover and no swipe-back hint, so nothing else flashes past.
    /// Ends when Sunshine goes to the background, or 2 s after a share (1 s after a
    /// skipped one) with Sunshine still in front: no Open App followed. After a share
    /// the hint shows then, as for any share asked for over another app.
    private(set) var shortcutCover = false
    /// Which Start Sharing the cover belongs to, so an older one's timer leaves a newer one's cover.
    @ObservationIgnored private var shortcutCoverID = UUID()
    /// The app `ShortcutQuestion` asks about, over the cover, before Start Sharing's first prompt for it.
    private(set) var shortcutQuestion: String?
    /// When the share last started, to log how long Sunshine stayed in front after it.
    @ObservationIgnored private var shareStartedAt: Date?
    private(set) var lastHeartbeatAt: Date?
    private(set) var deviceId: String = ""
    private(set) var lastError: String?

    /// Receives flagged events on the main queue. Set by the sync layer.
    @ObservationIgnored weak var eventSink: EventSink? {
        didSet { scorer.eventSink = eventSink }
    }
    /// Reports a deliberate screen "on"/"off" (`POST /v1/monitoring`). Set by the app.
    @ObservationIgnored var onMonitoringChange: ((_ state: String) -> Void)?

    var isCapturing: Bool {
        broadcastState == .active
    }

    private let processingQueue = DispatchQueue(
        label: CaptureIDs.processingQueueLabel,
        qos: .utility
    )
    /// Scores frames on its own queue, as the Mac does (`App/Capture/FrameScorer.swift`).
    @ObservationIgnored private let scorer = FrameScorer()
    private let encoder = FrameEncoder()
    private var stream: SCStream?
    private var observerRegistered = false
    private var pickerAttempt = UUID()
    private var streamStartAttempt = UUID()
    /// The last share choice. iOS 27 won't start a stream with it again
    /// (-3802, field testing), so it only marks that a share was on before a stop.
    private var lastFilter: SCContentFilter?
    /// A lock paused the share and Sunshine wants it back: the prompt opens the
    /// next time Sunshine is in front and unlocked (`resumeAfterUnlockIfNeeded`).
    private var resumeAfterUnlock = false
    private var lastResumeAttemptUptime: TimeInterval = 0
    /// Set by a user-initiated start; reported once the stream reaches `.active`.
    private var reportOnWhenActive = false
    /// A -3817 stop not yet told apart from a lock (`classifyUserStop`).
    @ObservationIgnored private var pendingUserStop: (code: Int, uptime: TimeInterval, id: UUID)?
    /// How long a -3817 stop waits for the lock signal. On iOS 27 the signal
    /// comes with the stop (field logs Nov 21 and Dec 18: every lock within 0.3 s),
    /// and a longer wait keeps the shields down after a deliberate stop.
    private static let userStopLockWindowSeconds = 5
    /// A lock signal this long before the stop still marks it a lock: it can
    /// arrive just before the stop does (Dec 18, the owner's log).
    private static let lockSignalLeadSeconds: TimeInterval = 2
    /// `systemUptime` of the last lock signal (`protectedDataWillBecomeUnavailable`).
    @ObservationIgnored private var lastLockSignalUptime: TimeInterval?

    // Accessed only on processingQueue.
    private var nextSampleDeadline: TimeInterval = 0
    private var acceptsFrames = false
    @ObservationIgnored private var lastAnalyzedCells: [UInt8]?
    /// `systemUptime` of the last frame sent to detection, for the still-screen recheck.
    @ObservationIgnored private var lastAnalyzedUptime: TimeInterval = 0
    @ObservationIgnored private var detectionInFlight = false
    /// Serious thermal state or Low Power Mode: sample 2.5x slower and give stage 2 one crop.
    @ObservationIgnored private var backoffActive = false





    /// The app's one manager, for the Check Monitoring shortcut, which runs in
    /// the app's process without UI (the App's `init` makes the manager first).
    static weak var current: ScreenCaptureManager?

    override init() {
        super.init()
        Self.current = self
        // A held capture: the next one is analysed even on a still screen, and comes
        // `recheckAfterHoldSeconds` after the held one rather than at the next interval (Dec 7, 2026,
        // with the 5 s interval; as Windows). The frame is done: the next may come.
        scorer.onHeld = { [weak self] _, takenAt in
            self?.processingQueue.async {
                guard let self else { return }
                self.lastAnalyzedCells = nil
                let wait = max(0, CaptureSampling.recheckAfterHoldSeconds - Date().timeIntervalSince(takenAt))
                self.nextSampleDeadline = min(self.nextSampleDeadline, ProcessInfo.processInfo.systemUptime + wait)
            }
        }
        scorer.onFinished = { [weak self] in
            self?.processingQueue.async { self?.detectionInFlight = false }
        }
        deviceId = CaptureDefaults.ensureDeviceId()
        lastHeartbeatAt = CaptureDefaults.lastHeartbeatAt
        CaptureDefaults.broadcastState = BroadcastState.idle.rawValue
        DispatchQueue.global(qos: .utility).async {
            ScreenCaptureManager.purgeLegacyCaptures()
        }
        registerLifecycleObservers()
        // A launch never inherits a lock grace: a kill or crash during one shields again.
        LockGrace.end(reason: "launch")
        transition(to: .idle)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        stream?.stopCapture { _ in }
    }

    func ensureDeviceId() {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        deviceId = CaptureDefaults.ensureDeviceId()
    }

    func markUserWantsCapture(_ wants: Bool) {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        CaptureDefaults.userWantsCapture = wants
    }

    /// Presents Apple's full-display content picker. Picker cancellation is
    /// handled by its observer callback, with a timeout as a safety net.
    func startCapture() {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        guard broadcastState != .starting, !isCapturing else { return }

        ensureDeviceId()
        registerObserverIfNeeded()
        lastError = nil
        resumeAfterUnlock = false
        transition(to: .starting)

        pickerAttempt = UUID()
        let attempt = pickerAttempt
        DispatchQueue.main.asyncAfter(
            deadline: .now() + CaptureSampling.pickerTimeoutSeconds
        ) { [weak self] in
            guard let self,
                  self.pickerAttempt == attempt,
                  self.broadcastState == .starting else {
                return
            }
            self.settlePendingStopAsDeclined(reason: "picker-timeout")
            self.markUserWantsCapture(false)
            CaptureLog.line("picker-timeout")
            self.transition(to: .idle)
        }

        picker.isActive = true
        var configuration = SCContentSharingPickerConfiguration()
        configuration.showsMicrophoneControl = false
        configuration.showsCameraControl = false
        picker.defaultConfiguration = configuration
        CaptureLog.line("picker-present")
        picker.present()
    }

    /// Home Off. Lock, system and sign-out stops call `requestStop` directly.
    func userRequestedStop() {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        if CaptureDefaults.userWantsCapture {
            onMonitoringChange?("off")
        }
        requestStop()
    }

    func requestStop() {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        CaptureLaunch.pendingShareConsent = false
        markUserWantsCapture(false)
        pickerAttempt = UUID()
        resumeAfterUnlock = false
        lastFilter = nil
        CaptureLog.line("stop-requested")

        guard let currentStream = stream else {
            transition(to: .idle)
            return
        }

        guard broadcastState != .stopping else { return }
        transition(to: .stopping)
        processingQueue.async { [weak self, weak currentStream] in
            guard let self else { return }
            self.acceptsFrames = false
            currentStream?.stopCapture { [weak self, weak currentStream] error in
                DispatchQueue.main.async {
                    guard let self, currentStream === self.stream else { return }
                    self.stream = nil
                    if let error {
                        self.fail("Could not stop capture: \(error.localizedDescription)")
                    } else {
                        self.transition(to: .idle)
                    }
                }
            }
        }
    }

    private var picker: SCContentSharingPicker { .shared }

    private func registerObserverIfNeeded() {
        guard !observerRegistered else { return }
        picker.add(self)
        observerRegistered = true
    }

    // MARK: - SCContentSharingPickerObserver

    func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        DispatchQueue.main.async { [weak self] in
            let rect = filter.contentRect
            CaptureLog.line(
                "picker-filter stream=\(stream == nil ? "nil" : "set") rect=\(Int(rect.width))x\(Int(rect.height)) scale=\(filter.pointPixelScale)"
            )
            self?.startStream(with: filter)
        }
    }

    func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didCancelFor stream: SCStream?
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.broadcastState == .starting else { return }
            // A cancel after the share choice (field testing: 0.2 s after
            // picker-filter) left a running share that Sunshine didn't want, so its
            // next stop was neither a lock nor reported. The stream decides then.
            guard self.stream == nil else {
                CaptureLog.line("picker-cancel ignored stream-starting")
                return
            }
            self.settlePendingStopAsDeclined(reason: "picker-cancel")
            self.markUserWantsCapture(false)
            self.pickerAttempt = UUID()
            CaptureLog.line("picker-cancel")
            self.transition(to: .idle)
        }
    }

    /// "Not now" on the backdrop: the share prompt is gone (or never came) and
    /// the user wants Sunshine, not the share. As a picker cancel: no prompt at
    /// the next open, Home's Start turns it on again.
    func declineShareConsent() {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        CaptureLaunch.pendingShareConsent = false
        guard stream == nil else { return }
        settlePendingStopAsDeclined(reason: "not-now")
        markUserWantsCapture(false)
        pickerAttempt = UUID()
        CaptureLog.line("share-not-now state=\(broadcastState.rawValue)")
        transition(to: .idle)
    }

    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        DispatchQueue.main.async { [weak self] in
            CaptureLog.line("picker-fail \(error.localizedDescription)")
            self?.fail("Could not start picker: \(error.localizedDescription)")
        }
    }

    // MARK: - Stream

    func presentShareConsent() {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        CaptureLaunch.pendingShareConsent = false
        markUserWantsCapture(true)
        startCapture()
        // After startCapture: it leaves .starting/.active alone, and a non-starting transition clears this.
        reportOnWhenActive = broadcastState == .starting
    }

    func applyStickyOnIfNeeded() {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        // Start Sharing asks about the app first, and opens the prompt itself after a yes.
        guard shortcutQuestion == nil, newShortcutApp == nil else { return }
        if consumeLaunchIntents() {
            return
        }

        guard CaptureDefaults.userWantsCapture else { return }

        switch broadcastState {
        case .paused:
            resumeAfterUnlockIfNeeded()
        case .idle, .failed, .interrupted:
            startCapture()
        default:
            break
        }
    }

    /// A launch asked for the share (`pendingShareConsent`: the block screen's
    /// Start, the quick action, Share Screen): the share prompt. 1.7.4
    /// first tried the saved share choice; iOS 27 refused it every time (-3802,
    /// field testing), so 1.7.5 goes straight to the prompt.
    @discardableResult
    private func consumeLaunchIntents() -> Bool {
        guard CaptureLaunch.pendingShareConsent else { return false }
        presentShareConsent()
        return true
    }

    /// A lock paused the share: open the share prompt once Sunshine is in front
    /// and the phone unlocked (an unlock signal, a foreground, the relock check).
    /// iOS 27 won't restart a stream with the saved choice (-3802 every time,
    /// field testing), so this asks instead. Never while locked: a picker shown
    /// at the lock itself (Sunshine in front as the phone locks) only got cancelled.
    func resumeAfterUnlockIfNeeded() {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        guard resumeAfterUnlock, CaptureDefaults.userWantsCapture else { return }
        guard broadcastState == .paused else { return }
        guard UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastResumeAttemptUptime > 2 else { return }
        lastResumeAttemptUptime = now
        CaptureLog.line("resume-after-unlock show-picker")
        startCapture()
    }

    private func startStream(with filter: SCContentFilter) {
        pickerAttempt = UUID()
        lastFilter = filter
        resumeAfterUnlock = false

        if let oldStream = stream {
            oldStream.stopCapture { _ in }
        }

        let configuration = makeStreamConfiguration(for: filter)
        let newStream = SCStream(
            filter: filter,
            configuration: configuration,
            delegate: self
        )
        do {
            try newStream.addStreamOutput(
                self,
                type: .screen,
                sampleHandlerQueue: processingQueue
            )
        } catch {
            fail("Could not attach capture output: \(error.localizedDescription)")
            return
        }

        stream = newStream
        transition(to: .starting)

        processingQueue.async { [weak self] in
            guard let self else { return }
            self.lastAnalyzedCells = nil
            self.nextSampleDeadline = ProcessInfo.processInfo.systemUptime
            self.acceptsFrames = true
            CaptureLog.line(
                "session-ready \(CaptureDefaults.effectiveThresholds.logDescription)"
                    + " stage2=\(CaptureDefaults.developerStage2Mode)"
                    + " model=\(CaptureDefaults.developerStage2Model.rawValue)"
                    + " s1=\(CaptureDefaults.developerStage1Crops)"
                    + " sv=\(FrameScorer.soulairVisionState) \(FrameScorer.stage1Switches) \(FrameScorer.neutralRule)"
                    + " tuning=\(CaptureDefaults.remoteTuning.version ?? "-")"
                    + " mem=\(Int(ProcessStats.sample().footprintMB))MB"
            )
            // A new share starts with nothing for a lone flagged capture to pair with.
            self.scorer.sessionStarted()
        }

        // The system connecting UI stays on a spinner until startCapture
        // runs. Do that on the main thread and do not wait for other work.
        let startAttempt = UUID()
        streamStartAttempt = startAttempt
        CaptureLog.line("startCapture-call")
        newStream.startCapture { [weak self, weak newStream] error in
            DispatchQueue.main.async {
                guard let self, newStream === self.stream else { return }
                self.streamStartAttempt = UUID()
                if let error {
                    let value = error as NSError
                    CaptureLog.line("startCapture-error code=\(value.code) domain=\(value.domain) \(error.localizedDescription)")
                    self.fail(
                        "Capture failed to start: \(error.localizedDescription)"
                    )
                } else {
                    CaptureLog.line("startCapture-ok")
                    self.shareStartedAt = Date()
                    self.transition(to: .active)
                    if CaptureDefaults.developerClosePicker {
                        // Apple's share card stays up after the tap that starts the share. This
                        // puts it away, and the share goes on (Dec 22, field testing). A
                        // `stream-stopped` right after would say that it didn't.
                        self.picker.isActive = false
                        CaptureLog.line("picker-closed after-start")
                    }
                    if CaptureLaunch.backToPreviousApp {
                        // Asked for over another app: stay put, so a bottom-bar swipe returns to it.
                        // Start Sharing's shortcut takes the user back itself: no hint over its cover.
                        CaptureLaunch.backToPreviousApp = false
                        self.showSwipeBackHint = !self.shortcutCover
                    }
                    // Started from Sunshine itself, it stays in front. Until 1.7.13 it sent the undocumented
                    // `suspend` to UIApplication to go to the Home Screen, which App Review rejects (2.5.1).
                }
            }
        }

        DispatchQueue.main.asyncAfter(
            deadline: .now() + CaptureSampling.streamStartTimeoutSeconds
        ) { [weak self, weak newStream] in
            guard let self,
                  self.streamStartAttempt == startAttempt,
                  newStream === self.stream,
                  self.broadcastState == .starting else {
                return
            }
            CaptureLog.line("startCapture-watchdog")
            self.fail(
                "Capture did not start. Tap On again and choose entire screen."
            )
        }
    }

    private func makeStreamConfiguration(
        for filter: SCContentFilter
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        // width/height compile on iOS 27. Do not read filter.display or
        // UIScreen.main. minimumFrameInterval / queueDepth / pixelFormat are
        // still API_UNAVAILABLE on iOS even in the 27 SDK.
        let rect = filter.contentRect
        let scale = filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : 1
        var pixelWidth = rect.width * scale
        var pixelHeight = rect.height * scale
        if pixelWidth < 2 || pixelHeight < 2 {
            pixelWidth = 1080
            pixelHeight = 1920
        }
        let downscale = min(
            1,
            CaptureSampling.streamLongEdgePixels / max(pixelWidth, pixelHeight)
        )
        var width = max(2, Int((pixelWidth * downscale).rounded()))
        var height = max(2, Int((pixelHeight * downscale).rounded()))
        if width % 2 != 0 { width -= 1 }
        if height % 2 != 0 { height -= 1 }
        configuration.width = width
        configuration.height = height
        CaptureLog.line(
            "stream-config \(width)x\(height) cap=\(Int(CaptureSampling.streamLongEdgePixels)) from-rect=\(Int(rect.width))x\(Int(rect.height)) scale=\(scale)"
        )
        return configuration
    }

    // MARK: - SCStreamOutput

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard outputType == .screen, acceptsFrames, stream === self.stream else {
            return
        }

        let uptime = ProcessInfo.processInfo.systemUptime
        guard uptime >= nextSampleDeadline else { return }
        let backoff = Self.backoffWanted()
        if backoff != backoffActive {
            backoffActive = backoff
            scorer.backoff = backoff
            CaptureLog.line(
                "backoff \(backoff ? "on" : "off") thermal=\(ProcessStats.thermalState)"
                    + " lowpower=\(ProcessStats.lowPowerMode ? 1 : 0)"
            )
        }
        nextSampleDeadline = uptime + CaptureDefaults.sampleIntervalSeconds * (backoff ? 2.5 : 1)

        let heartbeat = Date()
        publishHeartbeat(at: heartbeat, error: nil)
        ShareBackstop.pushCheck()

        autoreleasepool {
            guard let image = encoder.encode(sampleBuffer) else {
                publishHeartbeat(at: heartbeat, error: "Frame encoding failed.")
                return
            }

            let cells = FrameHash.cells(image)
            var recheck = false
            if let cells, let last = lastAnalyzedCells,
               FrameHash.changedCells(cells, last, delta: CaptureSampling.changedCellDelta)
                < CaptureSampling.changedCellsMinimum {
                // A still screen is scored again every `stillRecheckSeconds`: its
                // first frame may have caught a photo mid-load or mid-swipe
                // (Oct 24: gaps of 22 to 68 s between scored frames on a still photo).
                let interval = CaptureDefaults.stillRecheckSeconds
                guard interval > 0, uptime - lastAnalyzedUptime >= interval else { return }
                recheck = true
            }
            // Drop rather than queue: at most one frame is ever in inference.
            guard !detectionInFlight else { return }
            lastAnalyzedCells = cells
            lastAnalyzedUptime = uptime
            detectionInFlight = true

            let testMode = (CaptureDefaults.testUntil ?? .distantPast) > heartbeat
            scorer.submit(image, at: heartbeat, testMode: testMode, recheck: recheck)
        }
    }


    private static func backoffWanted() -> Bool {
        let thermal = ProcessInfo.processInfo.thermalState
        return thermal == .serious || thermal == .critical || ProcessStats.lowPowerMode
    }

    // MARK: - Stage 2 and models (FrameScorer)

    /// Settings → Developer: forgets running episodes so the next flagged
    /// frame sends an event. The Safari tracker is reset by the caller.
    func resetEpisodes() {
        scorer.resetEpisodes()
    }

    /// Loads the stage 2 model ahead of the first frame (`FrameScorer.preloadStage2`).
    func preloadStage2() {
        scorer.preloadStage2()
    }

    /// Settings → Developer or the server's tuning changed stage 2 (`FrameScorer.stage2SettingsChanged`).
    func stage2SettingsChanged() {
        scorer.stage2SettingsChanged()
    }

    /// Frees the models (`FrameScorer.releaseModels`).
    func releaseModels(reason: String, includingDetector: Bool = true) {
        scorer.releaseModels(reason: reason, includingDetector: includingDetector)
    }

    /// A new model version was installed (any queue). Loads it now, unless
    /// the app is in the background with nothing to monitor: the next app
    /// open or share does it then.
    func stage2ModelInstalled() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.isCapturing || UIApplication.shared.applicationState != .background else { return }
            self.preloadStage2()
        }
    }

    /// The app went to the background. Without a share there's nothing to
    /// monitor, so the models go until the next app open or share.
    func appDidEnterBackground() {
        // How long Sunshine stayed in front after the share started (1.7.7: Start
        // Sharing's shortcut opens the app it came from as soon as the share is on).
        if let started = shareStartedAt, isCapturing, Date().timeIntervalSince(started) < 30 {
            CaptureLog.line(
                "app-background after-share-start ms=\(Int(Date().timeIntervalSince(started) * 1000))"
                    + " cover=\(shortcutCover ? 1 : 0)"
            )
        }
        shareStartedAt = nil
        shortcutCover = false
        if broadcastState == .starting, stream == nil {
            // Left with the share prompt up and nothing chosen (1.7.13, the owner's
            // test, Dec 11): iOS takes the prompt down with no cancel, so Sunshine came
            // back to its "Choose what to share" backdrop with nothing to tap until the
            // 90 s timeout. The attempt ends here; `userWantsCapture` stays, so the
            // prompt opens again the next time Sunshine is in front, as at a launch.
            pickerAttempt = UUID()
            CaptureLog.line("picker-left")
            transition(to: .idle)
        }
        if !isCapturing {
            releaseModels(reason: "background")
        }
    }





    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // Dec 18 (the owner's log): iOS froze Sunshine about 40 ms after a stop, partway
        // through the work below, once with the apps opened for a lock grace and its
        // backstop not yet armed, for hours. Background time is asked for here, before
        // the hop to main (beginBackgroundTask is safe on any thread), and given back
        // once the stop is handled; the lock check holds its own.
        let stoppedAt = ProcessInfo.processInfo.systemUptime
        let stopTask = UIApplication.shared.beginBackgroundTask(withName: "stream-stopped")
        DispatchQueue.main.async { [weak self, weak stream] in
            defer {
                if stopTask != .invalid { UIApplication.shared.endBackgroundTask(stopTask) }
            }
            guard let self, stream === self.stream else { return }
            self.stream = nil
            self.processingQueue.async {
                self.acceptsFrames = false
            }
            let value = error as NSError
            let remaining = UIApplication.shared.backgroundTimeRemaining
            CaptureLog.line(
                "stream-stopped code=\(value.code) \(error.localizedDescription)"
                    + " bg-task=\(stopTask != .invalid ? 1 : 0)"
                    + " bg-left=\(remaining > 1_000_000 ? "fg" : "\(Int(remaining))s")"
                    + " delay-ms=\(Int((ProcessInfo.processInfo.systemUptime - stoppedAt) * 1000))"
            )
            if self.shouldResumeAfterUnlock(code: value.code) {
                // The lock signal: protected data only flips about 10 s after the lock.
                self.pauseForLock(code: value.code)
                self.scheduleRelockCheck()
            } else if value.code == -3824 {
                self.lastError =
                    "Capture stopped after the app went to the background (missing screen-capture mode)."
                self.transition(to: .interrupted)
            } else if value.code == -3817 && CaptureDefaults.userWantsCapture {
                // userStopped (-3817): Control Center, the red pill, another app taking
                // the share, and on iOS 27 a lock too (field testing, Nov 18: every lock
                // ended the share this way). Shield now, then tell a lock from a stop by
                // the lock signal before reporting "off" (`classifyUserStop`).
                self.lastError = "\(error.localizedDescription) (code \(value.code))"
                if self.beginGraceWhileTellingApart(code: value.code) {
                    // Dec 11 (the owner's test): shielding first, even for a moment, paused
                    // the video app's audio at the lock. With a lock grace mode on, the
                    // apps stay open until the stop is told apart, at most the window.
                    self.transition(to: .paused)
                } else {
                    self.transition(to: .interrupted)
                }
                self.classifyUserStop(code: value.code, stoppedAt: stoppedAt)
            } else {
                // Any other stop. userWantsCapture is false after our own requestStop,
                // so that path never reports here.
                self.lastError = "\(error.localizedDescription) (code \(value.code))"
                self.transition(to: .interrupted)
            }
        }
    }

    private func shouldResumeAfterUnlock(code: Int) -> Bool {
        guard CaptureDefaults.userWantsCapture, lastFilter != nil else {
            return false
        }
        // userStopped (-3817) is Control Center / red pill — do not restart.
        return code == -3821 || code == -3805 || code == -3804
    }

    /// A -3817 stop is a lock if the phone's protected data goes away within
    /// `userStopLockWindowSeconds` (the lock signal, with a passcode): then it's
    /// handled as a lock (paused, grace, resume) and not reported. Otherwise it was
    /// a deliberate stop and partners are told, as before (at most one email per
    /// 30 min on the server). Without a passcode a lock can't be told apart.
    private func classifyUserStop(code: Int, stoppedAt: TimeInterval) {
        let id = UUID()
        pendingUserStop = (code, ProcessInfo.processInfo.systemUptime, id)
        guard lastFilter != nil, LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            settleUserStop(asLock: false, reason: lastFilter == nil ? "no-filter" : "no-passcode")
            return
        }
        // The lock signal came just before the stop, or between the stop and now
        // (Dec 18: a lock's signal 0 ms ahead of its stop was missed, and the lock
        // was reported as a deliberate stop).
        if let signal = lastLockSignalUptime, signal >= stoppedAt - Self.lockSignalLeadSeconds,
           signal <= stoppedAt + TimeInterval(Self.userStopLockWindowSeconds) {
            settleUserStop(asLock: true, reason: "protected-data-first")
            return
        }
        CaptureLog.line("stop-or-lock waiting code=\(code) window=\(Self.userStopLockWindowSeconds)s")
        let background = BackgroundTask(name: "stop-or-lock")
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(Self.userStopLockWindowSeconds)) { [weak self] in
            if let self, self.pendingUserStop?.id == id {
                self.settleUserStop(asLock: !UIApplication.shared.isProtectedDataAvailable, reason: "timer")
            }
            background.end()
        }
    }

    private func settleUserStop(asLock: Bool, reason: String) {
        guard let pending = pendingUserStop else { return }
        pendingUserStop = nil
        let after = Int(ProcessInfo.processInfo.systemUptime - pending.uptime)
        CaptureLog.line(
            "stop-classified \(asLock ? "lock" : "user") reason=\(reason) after=\(after)s state=\(broadcastState.rawValue)"
        )
        if asLock {
            // Unless the share was started again or stopped from Home meanwhile.
            guard broadcastState == .interrupted || broadcastState == .paused,
                  CaptureDefaults.userWantsCapture, lastFilter != nil else {
                endLockGrace(reason: "lock-check-moot")
                return
            }
            pauseForLock(code: pending.code)
        } else {
            // A deliberate stop: the grace begun while telling it apart ends, and the
            // shields go up (`transition` ends it and applies them).
            if broadcastState == .paused && !resumeAfterUnlock {
                transition(to: .interrupted)
            } else {
                endLockGrace(reason: "user-stop")
            }
            if CaptureDefaults.userWantsCapture {
                // Home Off meanwhile already reported it (userWantsCapture is false then).
                onMonitoringChange?("off")
            }
        }
    }

    /// A -3817 stop with a lock grace mode on and a lock signal to wait for: the
    /// grace begins now, before any shield, so a lock never shields the video app
    /// first. A deliberate stop ends it when told apart (`settleUserStop`).
    private func beginGraceWhileTellingApart(code: Int) -> Bool {
        guard lastFilter != nil, LockGrace.mode != .off,
              LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        else { return false }
        guard LockGrace.begin(code: code) else { return false }
        if LockGrace.mode == .hold {
            scheduleHoldEnd()
        }
        return true
    }

    /// The share prompt was cancelled or timed out while a -3817 stop was still
    /// being told apart from a lock (opened on the way back within the window):
    /// the share isn't coming back, so it's reported as a deliberate stop
    /// now, before `userWantsCapture` goes false and the report would be skipped.
    private func settlePendingStopAsDeclined(reason: String) {
        guard pendingUserStop != nil else { return }
        settleUserStop(asLock: false, reason: reason)
    }

    /// The lock stopped the share: paused until Sunshine is in front again and
    /// unlocked, when the prompt opens (`resumeAfterUnlockIfNeeded`). May start a
    /// lock grace (Developer, `LockGrace`).
    private func pauseForLock(code: Int) {
        resumeAfterUnlock = true
        lastError = "Paused on lock. Share again when you're back."
        CaptureDefaults.lastError = lastError
        CaptureLog.line("paused-for-lock code=\(code)")
        // A grace begun while the stop was told apart goes on (its hold, if any, is set).
        if !LockGrace.isActive, LockGrace.begin(code: code), LockGrace.mode == .hold {
            scheduleHoldEnd()
        }
        transition(to: .paused)
        // Awake for as long as iOS allows, about 30 s: it tells only a running app of an
        // unlock. Dec 22 (the owner's log): unlocked seconds after a lock, the app that was in
        // front stayed open until the first unlock check, 32 s after the lock.
        let background = BackgroundTask(name: "lock-wait")
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { background.end() }
        // Logged to learn whether this can tell a lock with audio on: without any, the
        // apps wouldn't have to stay open.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            LockGrace.log("lock-wait audio=\(AVAudioSession.sharedInstance().isOtherAudioPlaying ? 1 : 0) grace=\(LockGrace.isActive ? 1 : 0)")
        }
    }

    // MARK: - Lock grace (Developer → Lock and background audio)

    /// Ends a lock grace, if one is on, and puts the shields back unless the share is.
    func endLockGrace(reason: String) {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        if LockGrace.end(reason: reason) {
            AppBlocker.shared.apply(sharingActive: isCapturing)
        }
    }

    /// Hold mode: the shields go up `holdSeconds` after the lock, while a
    /// background task keeps the app running.
    private func scheduleHoldEnd() {
        guard let start = LockGrace.since else { return }
        let background = BackgroundTask(name: "lock-hold")
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(LockGrace.holdSeconds)) { [weak self] in
            if let since = LockGrace.since, abs(since.timeIntervalSince(start)) < 0.01 {
                self?.endLockGrace(reason: "hold")
            }
            background.end()
        }
    }

    /// Sunshine runs again during a grace: an unlock signal, a foreground, or the
    /// relock check. With "Shield again when Sunshine wakes", the share prompt
    /// opens if Sunshine is in front and unlocked (the grace ends if the share
    /// isn't back in 5 s), else the shields go up now, or 10 s after an unlock with
    /// audio on. A restart with the saved choice isn't possible on iOS 27 (-3802,
    /// field testing).
    private func wakeDuringGrace(signal: String) {
        let canResume = resumeAfterUnlock && CaptureDefaults.userWantsCapture && broadcastState == .paused
            && UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
        let audio = signal == "protected-data" && AVAudioSession.sharedInstance().isOtherAudioPlaying
        LockGrace.log(
            "lock-wake signal=\(signal) state=\(broadcastState.rawValue) can-resume=\(canResume ? 1 : 0)"
                + " reshield-on-wake=\(LockGrace.reshieldOnWake ? 1 : 0) app=\(Self.appStateName) locked=\(LockGrace.lockedState)"
                + " audio=\(audio ? 1 : 0)"
        )
        guard LockGrace.reshieldOnWake else {
            resumeAfterUnlockIfNeeded()
            return
        }
        // A resume already under way: its result or the timeout below decides.
        guard broadcastState != .starting else { return }
        guard canResume else {
            // Face ID may unlock the phone at a glance at the lock screen, and a shield would
            // stop the audio the grace is for. Locked again within 10 s, the grace goes on.
            if audio {
                let unlockedAt = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self, LockGrace.isActive, (self.lastLockSignalUptime ?? 0) < unlockedAt else { return }
                    self.endLockGrace(reason: "wake-\(signal)-audio")
                }
                return
            }
            endLockGrace(reason: "wake-\(signal)")
            return
        }
        resumeAfterUnlockIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, LockGrace.isActive, !self.isCapturing else { return }
            self.endLockGrace(reason: "wake-resume-timeout")
        }
    }

    /// The Check Monitoring shortcut (`CheckMonitoringIntent`): says whether the
    /// share is on. If it isn't, first tries the paused share's last choice
    /// (Developer "Shortcut tries the saved share"), then ends any grace and
    /// shields. Logged in full, to learn what an automation can do.
    @MainActor
    func shortcutCheckMonitoring() async -> Bool {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        let started = Date()
        let grace = LockGrace.isActive
        let before = broadcastState.rawValue
        let hasFilter = lastFilter != nil
        var resume = "-"
        if !isCapturing, LockGrace.shortcutResume, CaptureDefaults.userWantsCapture, hasFilter,
           broadcastState == .paused || broadcastState == .starting {
            if broadcastState == .paused {
                lastResumeAttemptUptime = 0
                resumeAfterUnlockIfNeeded()
            }
            var waited = 0
            while broadcastState == .starting && waited < 24 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                waited += 1
            }
            resume = isCapturing ? "ok" : "failed"
        }
        if !isCapturing {
            askFirstCheckIn(from: "check-monitoring")
            endLockGrace(reason: "shortcut")
            AppBlocker.shared.apply(sharingActive: false)
        }
        LockGrace.log(
            "lock-shortcut-check sharing=\(isCapturing ? 1 : 0) grace=\(grace ? 1 : 0) state=\(before)->\(broadcastState.rawValue)"
                + " resume=\(resume) has-filter=\(hasFilter ? 1 : 0) app=\(Self.appStateName)"
                + " locked=\(LockGrace.lockedState) ms=\(Int(Date().timeIntervalSince(started) * 1000))"
        )
        return isCapturing
    }

    /// The Start Sharing shortcut (`StartSharingIntent`, 1.7.7): asks for the
    /// share as Share Screen does, then waits for the answer and says whether
    /// Sunshine is sharing, so an automation can go back to the app it came
    /// from ("If true → Open [app]"). The prompt opens once Sunshine is in
    /// front (the `.active` pass), or here if it already was. The wait ends when
    /// the share is on (the shields are down by then: `transition` lifts them
    /// as the state turns active), when the prompt is cancelled, times out or
    /// fails, or after `shortcutWaitSteps` (Sunshine shows only `shortcutCover`
    /// meanwhile): Shortcuts stops an action at about
    /// 30 s. The prompt stays up and can still be answered. Bounded by a count
    /// of sleeps, as `shortcutCheckMonitoring` is, because a cancelled task's
    /// sleep returns at once. Logged in full, to learn what Shortcuts allows.
    @MainActor
    func shortcutStartSharing() async -> Bool {
        precondition(Thread.isMainThread, "Capture UI API must run on the main thread")
        let started = Date()
        let before = broadcastState.rawValue
        var outcome = "timeout"
        var sharedAfter: Int?
        // With the shortcut there twice, the second Start Sharing waits for the same answer.
        let newApp = newShortcutApp ?? shortcutQuestion
        CaptureLaunch.shortcutApp = nil
        if isCapturing {
            outcome = "already"
        } else if CaptureDefaults.serverConfig == nil || Keychain.token() == nil || !CaptureDefaults.onboardingComplete {
            // As the share link: before sign-in and onboarding there's nothing to start, and no flag is left behind.
            outcome = "not-ready"
            askFirstCheckIn(from: "start-sharing", canAsk: false)
        } else {
            shortcutCover = true
            let cover = UUID()
            shortcutCoverID = cover
            defer { endShortcutCover(cover) }
            var firstStep = 0
            if let newApp {
                firstStep = await askIfMonitored(newApp)
                let monitored = CaptureDefaults.shortcutApps[newApp]
                CaptureLog.line(
                    "shortcut-question \(monitored.map { $0 ? "yes" : "no" } ?? "unanswered") ms=\(Int(Date().timeIntervalSince(started) * 1000))"
                )
                // Back to the app: nothing was skipped, so nothing is blocked.
                if monitored == false { return false }
                if monitored == nil, broadcastState != .starting, !isCapturing {
                    // Left, or no answer in time: as a skipped share.
                    askFirstCheckIn(from: "start-sharing")
                    CaptureLaunch.shareSkippedAt = Date()
                    return false
                }
            }
            askFirstCheckIn(from: "start-sharing")
            CaptureDefaults.shortcutAskedAt = started
            CaptureLaunch.backToPreviousApp = true
            CaptureLaunch.pendingShareConsent = true
            var asked = false
            var cameForward = false
            for step in firstStep..<Self.shortcutWaitSteps {
                if isCapturing {
                    outcome = "sharing"
                    break
                }
                cameForward = cameForward || UIApplication.shared.applicationState != .background
                if !cameForward && step >= Self.shortcutForwardSteps {
                    // 1.7.8 (field testing): iOS sometimes runs the action without
                    // bringing Sunshine forward, and no prompt can show from the background.
                    // Say so in 3 s rather than after 25. The share is still asked for: it
                    // comes up the next time Sunshine is opened.
                    outcome = "not-opened"
                    break
                }
                if broadcastState == .starting {
                    asked = true
                } else if asked {
                    // The prompt was cancelled, timed out or failed.
                    outcome = broadcastState.rawValue
                    break
                } else if step >= Self.shortcutPromptSteps, CaptureLaunch.pendingShareConsent,
                          UIApplication.shared.applicationState == .active {
                    // Sunshine was in front already, so no `.active` pass opened the prompt.
                    consumeLaunchIntents()
                }
                try? await Task.sleep(nanoseconds: Self.shortcutStepNanoseconds)
            }
            if isCapturing {
                // 1.7.8 (field testing): a second more before returning, the cover still up.
                // Opened the moment the share started, the app the shortcut went back to
                // came up black until it was force-closed (the share's system UI or the
                // shields being lifted still settling); a 1 s wait in the shortcut fixed it.
                // Bounded by a count of sleeps, as the wait is.
                sharedAfter = Int(Date().timeIntervalSince(started) * 1000)
                for _ in 0..<Self.shortcutSettleSteps where isCapturing {
                    try? await Task.sleep(nanoseconds: Self.shortcutStepNanoseconds)
                }
            }
        }
        if !isCapturing {
            CaptureLaunch.shareSkippedAt = Date()
        }
        CaptureLog.line(
            "shortcut-start-sharing \(outcome) sharing=\(isCapturing ? 1 : 0) state=\(before)->\(broadcastState.rawValue)"
                + " app=\(Self.appStateName) ms=\(Int(Date().timeIntervalSince(started) * 1000))"
                + (sharedAfter.map { " shared-ms=\($0)" } ?? "")
        )
        return isCapturing
    }

    /// The shortcut opens the app it came from next. If nothing has taken
    /// Sunshine to the background 2 s on, no Open App followed: the hint.
    /// After a skipped share, Home 1 s on.
    private func endShortcutCover(_ cover: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (isCapturing ? 2 : 1)) { [weak self] in
            guard let self, self.shortcutCover, self.shortcutCoverID == cover else { return }
            self.shortcutCover = false
            if self.isCapturing, UIApplication.shared.applicationState == .active {
                self.showSwipeBackHint = true
                CaptureLog.line("shortcut-start-sharing stayed")
            }
        }
    }

    /// The app the ready-made shortcut has just run for, until the user has said whether they monitor it.
    private var newShortcutApp: String? {
        CaptureLaunch.shortcutApp.flatMap { CaptureDefaults.shortcutApps[$0] == nil ? $0 : nil }
    }

    /// The ready-made shortcut runs for popular apps, and Screen Time never tells Sunshine
    /// which of them were chosen in App Monitoring. So it asks, once for each (Dec 23,
    /// `ShortcutQuestion`), and again next time when there was no answer. Returns how
    /// many of `shortcutWaitSteps` it took.
    @MainActor
    private func askIfMonitored(_ app: String) async -> Int {
        shortcutQuestion = app
        defer { shortcutQuestion = nil }
        var cameForward = false
        for step in 0..<Self.shortcutWaitSteps {
            // Answered, or a prompt that was on its way is up.
            if shortcutQuestion == nil || broadcastState == .starting || isCapturing { return step }
            let inFront = UIApplication.shared.applicationState != .background
            if !inFront && (cameForward || step >= Self.shortcutForwardSteps) { return step }
            cameForward = cameForward || inFront
            try? await Task.sleep(nanoseconds: Self.shortcutStepNanoseconds)
        }
        return Self.shortcutWaitSteps
    }

    /// Yes and No on `ShortcutQuestion`.
    func answerShortcutQuestion(monitored: Bool) {
        guard let app = shortcutQuestion else { return }
        CaptureDefaults.shortcutApps[app] = monitored
        shortcutQuestion = nil
    }

    /// Ask first (`AskFirst`): a shortcut's action ran with no share on.
    /// The apps are blocked from here, before the prompt; a share opens them again.
    private func askFirstCheckIn(from action: String, canAsk: Bool = true) {
        let started = Date()
        guard let before = AskFirst.checkIn(canAsk: canAsk) else { return }
        LockGrace.end(reason: "shortcut")
        AppBlocker.shared.apply(sharingActive: false)
        AskFirst.log(
            "check-in from=\(action) was=\(before) can-ask=\(canAsk ? 1 : 0)"
                + " ms=\(Int(Date().timeIntervalSince(started) * 1000))"
        )
    }

    /// Start Sharing's wait: 250 looks 0.1 s apart, 25 s, under the about 30 s
    /// Shortcuts gives an action; the share is seen within 0.1 s of starting.
    static let shortcutWaitSteps = 250
    static let shortcutStepNanoseconds: UInt64 = 100_000_000
    /// After 1 s with no prompt, Start Sharing opens it itself (Sunshine was in front already).
    static let shortcutPromptSteps = 10
    /// 1.7.8: how long Start Sharing waits after the share starts before it returns,
    /// 10 sleeps of 0.1 s, 1 s (field testing: a tester's 1 s wait in the shortcut).
    static let shortcutSettleSteps = 10
    /// 1.7.8: Start Sharing stops waiting after 3 s (30 looks) if Sunshine never came forward.
    static let shortcutForwardSteps = 30

    private static var appStateName: String {
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    /// A lock and unlock inside the ~10 s protected-data grace posts no unlock
    /// notification, which would leave capture paused. With a passcode,
    /// protected data is gone 10 s after a real lock, so still having it
    /// at 15 s means the phone is unlocked. Without a passcode it never goes away,
    /// so the check can't tell; skip it and wait for a foreground or unlock signal.
    private func scheduleRelockCheck() {
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return }
        let background = BackgroundTask(name: "relock-check")
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            if UIApplication.shared.isProtectedDataAvailable {
                CaptureLog.line("relock-check unlocked")
                self?.possibleUnlock(signal: "relock-check")
            }
            background.end()
        }
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(handleBecameActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleProtectedDataAvailable),
            name: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleProtectedDataUnavailable),
            name: UIApplication.protectedDataWillBecomeUnavailableNotification,
            object: nil
        )
    }

    @objc private func handleBecameActive() {
        possibleUnlock(signal: "active")
    }

    @objc private func handleWillEnterForeground() {
        possibleUnlock(signal: "foreground")
    }

    @objc private func handleProtectedDataAvailable() {
        if LockGrace.isActive {
            LockGrace.log("lock-signal protected-data-available state=\(broadcastState.rawValue)")
        }
        possibleUnlock(signal: "protected-data")
    }

    /// About 10 s after a lock with a passcode. Logged only, for the lock tests' timeline.
    @objc private func handleProtectedDataUnavailable() {
        lastLockSignalUptime = ProcessInfo.processInfo.systemUptime
        LockGrace.log("lock-signal protected-data-unavailable state=\(broadcastState.rawValue) grace=\(LockGrace.isActive ? 1 : 0)")
        if pendingUserStop != nil {
            settleUserStop(asLock: true, reason: "protected-data")
        }
    }

    private func possibleUnlock(signal: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if LockGrace.isActive {
                self.wakeDuringGrace(signal: signal)
            } else {
                self.resumeAfterUnlockIfNeeded()
            }
        }
    }

    private func publishHeartbeat(at date: Date, error: String?) {
        CaptureDefaults.lastHeartbeatAt = date
        CaptureDefaults.lastError = error
        DispatchQueue.main.async { [weak self] in
            self?.lastHeartbeatAt = date
            self?.lastError = error
        }
    }

    private func transition(to state: BroadcastState) {
        precondition(Thread.isMainThread, "Observable state must change on main")
        let wasActive = broadcastState == .active
        broadcastState = state
        CaptureDefaults.broadcastState = state.rawValue
        // A lock grace lasts through a pause and a resume's start, nothing else:
        // the share back, a stop or a failure ends it before the shields are set.
        if state != .starting && state != .paused {
            LockGrace.end(reason: "state-\(state.rawValue)")
        }
        if wasActive != (state == .active) {
            eventSink?.flush(reason: state == .active ? "sharing-start" : "sharing-stop")
        }
        AppBlocker.shared.apply(sharingActive: state == .active)
        if state == .starting {
            preloadStage2()
        } else if wasActive, state != .active, UIApplication.shared.applicationState == .background {
            // Stopped from Control Center, or ended by a lock: nothing to monitor.
            releaseModels(reason: "sharing-stopped")
        }
        if state != .starting && state != .active {
            // A cancelled picker or a stop ends the block-screen start.
            CaptureLaunch.backToPreviousApp = false
            showSwipeBackHint = false
        }
        if state == .active, let pending = pendingUserStop {
            // The share is back before the stop was told apart from a lock: nothing to report.
            pendingUserStop = nil
            let after = Int(ProcessInfo.processInfo.systemUptime - pending.uptime)
            CaptureLog.line("stop-classified resumed after=\(after)s")
        }
        if state == .active && reportOnWhenActive {
            onMonitoringChange?("on")
        }
        if state != .starting {
            reportOnWhenActive = false
        }
        if state == .idle || state == .failed || state == .interrupted {
            picker.isActive = false
        }
    }

    private func fail(_ message: String) {
        precondition(Thread.isMainThread, "Observable state must change on main")
        let failedStream = stream
        stream = nil
        processingQueue.async { [weak self, weak failedStream] in
            self?.acceptsFrames = false
            failedStream?.stopCapture { _ in }
        }
        lastError = message
        CaptureDefaults.lastError = message
        resumeAfterUnlock = false
        lastFilter = nil
        CaptureLog.line("fail \(message)")
        transition(to: .failed)
    }

    // MARK: - Legacy cleanup

    /// v1.1 and earlier kept screenshots on disk. Delete whatever is left,
    /// plus the App Group keys that described them.
    private static func purgeLegacyCaptures() {
        CaptureDefaults.removeLegacyKeys()
        let files = FileManager.default
        var folders: [URL] = []
        if let group = files.containerURL(
            forSecurityApplicationGroupIdentifier: CaptureIDs.appGroup
        ) {
            folders.append(group.appendingPathComponent(
                CapturePaths.legacyCapturesFolder,
                isDirectory: true
            ))
        }
        if let support = files.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            folders.append(support
                .appendingPathComponent(CaptureIDs.hostBundleId, isDirectory: true)
                .appendingPathComponent(CapturePaths.legacyCapturesFolder, isDirectory: true))
        }
        if let docs = files.urls(for: .documentDirectory, in: .userDomainMask).first {
            folders.append(docs.appendingPathComponent(
                CapturePaths.legacyExportFolder,
                isDirectory: true
            ))
            folders.append(docs.appendingPathComponent(
                CapturePaths.legacyShareFolder,
                isDirectory: true
            ))
        }
        if let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            // v1.1 HelperEmailsStore partner list.
            try? files.removeItem(at: support
                .appendingPathComponent(CaptureIDs.hostBundleId, isDirectory: true)
                .appendingPathComponent("helper-emails.json"))
        }
        for folder in folders where files.fileExists(atPath: folder.path) {
            do {
                try files.removeItem(at: folder)
                CaptureLog.line("legacy-purged \(folder.lastPathComponent)")
            } catch {
                CaptureLog.line("legacy-purge-fail \(error.localizedDescription)")
            }
        }
    }
}

