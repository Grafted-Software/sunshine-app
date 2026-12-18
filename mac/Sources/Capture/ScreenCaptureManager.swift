import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import Observation
import ScreenCaptureKit

/// The Mac's screen monitor. It has the iOS class's name so code shared with iOS (`TuningSync`) compiles
/// unchanged; it is its own class. Like Windows, it watches every display all the time while signed in and set
/// up: no share to start, so no picker, shields or Live Activities. Scoring is iOS's own (`FrameScorer`), so a
/// frame scores here as it does on an iPhone's screen share.
///
/// Snapshots, not a stream (the owner's call, Dec 7): every `sampleIntervalSeconds` (the Mac's tuning file says 5,
/// Windows' interval) it takes one still of each display with `SCScreenshotManager`, at most
/// `CaptureSampling.longEdgePixels` on its long edge. Nothing stays open between snapshots, so macOS shows no
/// running screen share. Stills go through iOS's gate: skipped when the screen hasn't changed (scored again every
/// `stillRecheckSeconds`). Every display is scored (Dec 7): one still is in inference at a time, and each other
/// display's newest still waits its turn; each display is confirmed on its own (`FrameScorer`). A held capture is
/// looked at again `recheckAfterHoldSeconds` after it. The snapshots run on a timer with a second of leeway, so macOS
/// can line its wake-ups up with others (as Windows' timer). Nothing is taken while the screen is locked or asleep
/// (as Windows). Screenshots are never written or sent.
@Observable
final class ScreenCaptureManager: NSObject {
    /// True while snapshots are being taken. The heartbeat reports it (`broadcastState`).
    private(set) var isCapturing = false
    /// Why monitoring isn't running, for Home and the menu bar; nil while it runs.
    private(set) var stoppedReason: String?
    /// Screen Recording isn't allowed (System Settings → Privacy & Security). Home offers the way there.
    private(set) var needsPermission = false

    /// Partners hear of a change they should know about (`AuthSession.reportMonitoring`, source `screen`).
    @ObservationIgnored var onMonitoringChange: ((String) -> Void)?
    /// Flagged events go here (the sync queue).
    @ObservationIgnored weak var eventSink: EventSink? {
        didSet { scorer.eventSink = eventSink }
    }

    @ObservationIgnored private let scorer = FrameScorer()
    @ObservationIgnored private let processingQueue = DispatchQueue(label: CaptureIDs.processingQueueLabel, qos: .utility)

    /// How long a list of displays and their filters is used before it's read again (a display change reads it
    /// at once).
    private static let displaysRefreshSeconds: TimeInterval = 60

    /// The leeway macOS may add to a snapshot's time to batch wake-ups (Windows gives its timer 1 s too).
    private static let timerLeeway: DispatchTimeInterval = .seconds(1)

    // Main thread.
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var timer: DispatchSourceTimer?
    /// The timer's period now (the interval, 2.5 times it under backoff), to re-arm it when that changes.
    @ObservationIgnored private var armedInterval: TimeInterval = 0
    /// A tick is running (its snapshots are asynchronous); a timer firing meanwhile is skipped.
    @ObservationIgnored private var ticking = false
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var targets: [(id: CGDirectDisplayID, filter: SCContentFilter, config: SCStreamConfiguration)] = []
    @ObservationIgnored private var targetsAt: TimeInterval = -.infinity
    @ObservationIgnored private var backoff = false
    /// The last "off" partners heard about was a lost permission, so its return is reported "on".
    @ObservationIgnored private var reportedPermissionOff = false

    // Processing queue.
    @ObservationIgnored private var lastCells: [CGDirectDisplayID: [UInt8]] = [:]
    @ObservationIgnored private var lastAnalyzedUptime: [CGDirectDisplayID: TimeInterval] = [:]
    @ObservationIgnored private var detectionInFlight = false
    /// Each display's newest still waiting while another is in inference (at most one per display).
    @ObservationIgnored private var waiting: [CGDirectDisplayID: (image: CGImage, at: Date, recheck: Bool)] = [:]

    override init() {
        super.init()
        CaptureDefaults.broadcastState = "idle"
        scorer.onHeld = { [weak self] display, takenAt in
            // A held capture: that display's next still is analysed even if it hasn't changed, and the next
            // snapshot comes `recheckAfterHoldSeconds` after the held one.
            self?.processingQueue.async { self?.lastCells[display] = nil }
            DispatchQueue.main.async { self?.recheckSoon(after: takenAt) }
        }
        scorer.onFinished = { [weak self] in
            self?.processingQueue.async { self?.nextWaiting() }
        }
        observeSystem()
    }

    // MARK: - Start and stop

    /// Starts monitoring once signed in and set up, and keeps it going through display changes, failed snapshots
    /// and the permission coming back.
    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        wanted = true
        guard timer == nil else { return }
        CaptureLog.line("mac-capture start mode=snapshot")
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            self?.fire()
        }
        self.timer = timer
        arm(firstIn: 0)
        timer.resume()
    }

    /// Sunshine Shield: told every scored capture; while its cover is up the snapshots come every
    /// `SunshineShield.scanSeconds`, so it can tell sooner that the content has passed.
    @ObservationIgnored weak var shield: SunshineShield? {
        didSet { scorer.shield = shield }
    }

    /// The period the timer should have now.
    private var wantedInterval: TimeInterval {
        if shield?.isUp == true { return SunshineShield.scanSeconds }
        return max(1, CaptureDefaults.sampleIntervalSeconds * (backoff ? 2.5 : 1))
    }

    /// (Re)schedules the timer: the first snapshot in `firstIn` seconds, then one every interval.
    private func arm(firstIn seconds: TimeInterval) {
        guard let timer else { return }
        armedInterval = wantedInterval
        timer.schedule(
            deadline: .now() + max(0, seconds), repeating: armedInterval, leeway: Self.timerLeeway
        )
    }

    private func fire() {
        guard wanted, !ticking else { return }
        ticking = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.tick()
            self.ticking = false
            // Low Power Mode, heat or a new interval from the tuning changed the period.
            if self.wanted, self.wantedInterval != self.armedInterval {
                self.arm(firstIn: self.wantedInterval)
            }
        }
    }

    /// A capture was held: look again `recheckAfterHoldSeconds` after it, if the next snapshot is later than that.
    private func recheckSoon(after takenAt: Date) {
        guard wanted, timer != nil else { return }
        let wait = max(0, CaptureSampling.recheckAfterHoldSeconds - Date().timeIntervalSince(takenAt))
        guard wait < armedInterval else { return }
        arm(firstIn: wait)
    }

    /// Stops for sign-out or quit.
    func requestStop() {
        dispatchPrecondition(condition: .onQueue(.main))
        wanted = false
        timer?.cancel()
        timer = nil
        targets = []
        targetsAt = -.infinity
        processingQueue.async { [weak self] in
            self?.lastCells = [:]
            self?.lastAnalyzedUptime = [:]
            self?.waiting = [:]
        }
        setCapturing(false, reason: "stop")
        stoppedReason = nil
    }

    /// Asks macOS for Screen Recording: the first time, its prompt; after that, System Settings.
    func requestPermission() {
        if !CGRequestScreenCaptureAccess() {
            MacSettingsLink.open(.screenRecording)
        }
    }

    static var hasPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    // MARK: - Snapshots (main thread; scoring on the processing queue)

    /// On the main actor: it changes what the views observe and calls the app's main-actor closures, and an async
    /// method of this (non-isolated) class would otherwise run on a background executor.
    @MainActor
    private func tick() async {
        guard wanted, !paused else { return }
        guard Self.hasPermission else {
            permissionMissing()
            return
        }
        let wantsBackoff = Self.backoffWanted()
        if wantsBackoff != backoff {
            backoff = wantsBackoff
            scorer.backoff = wantsBackoff
            CaptureLog.line("backoff \(wantsBackoff ? "on" : "off") thermal=\(ProcessStats.thermalState) lowpower=\(ProcessStats.lowPowerMode ? 1 : 0)")
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        if targets.isEmpty || uptime - targetsAt >= Self.displaysRefreshSeconds {
            await loadTargets()
        }
        guard wanted, !paused, !targets.isEmpty else {
            if wanted && !paused { settle(on: false, reason: "no-displays") }
            return
        }
        var taken = 0
        for target in targets {
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: target.filter, configuration: target.config)
                taken += 1
                let now = Date()
                let display = target.id
                processingQueue.async { [weak self] in
                    self?.score(image, display: display, at: now)
                }
            } catch {
                CaptureLog.line("mac-capture snapshot-failed display=\(target.id) code=\((error as NSError).code) \(error.localizedDescription)")
            }
        }
        if taken > 0 {
            CaptureDefaults.lastHeartbeatAt = Date()
            settle(on: true, reason: "snapshot")
        } else if !Self.hasPermission {
            permissionMissing()
        } else {
            // Read the displays again next time: one may have gone.
            targetsAt = -.infinity
            settle(on: false, reason: "snapshot-failed")
        }
    }

    /// Every display, with Sunshine's own windows left out.
    @MainActor
    private func loadTargets() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            targets = content.displays.map { display in
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                return (id: display.displayID, filter: filter, config: Self.configuration(for: filter))
            }
            targetsAt = ProcessInfo.processInfo.systemUptime
        } catch {
            CaptureLog.line("mac-capture content-failed \(error.localizedDescription)")
            targets = []
        }
    }

    private func score(_ image: CGImage, display: CGDirectDisplayID, at now: Date) {
        let uptime = ProcessInfo.processInfo.systemUptime
        let cells = FrameHash.cells(image)
        var recheck = false
        if let cells, let last = lastCells[display],
           FrameHash.changedCells(cells, last, delta: CaptureSampling.changedCellDelta) < CaptureSampling.changedCellsMinimum {
            // A still screen is scored again every `stillRecheckSeconds`, as on iOS.
            let interval = CaptureDefaults.stillRecheckSeconds
            guard interval > 0, uptime - (lastAnalyzedUptime[display] ?? 0) >= interval else { return }
            recheck = true
        }
        lastCells[display] = cells
        lastAnalyzedUptime[display] = uptime
        // At most one still is in inference; another display's waits its turn (only its newest), so every display
        // is scored (before Dec 7 the second display's still was dropped while the first was scored).
        guard !detectionInFlight else {
            waiting[display] = (image, now, recheck)
            return
        }
        submit(image, display: display, at: now, recheck: recheck)
    }

    /// Processing queue.
    private func submit(_ image: CGImage, display: CGDirectDisplayID, at date: Date, recheck: Bool) {
        detectionInFlight = true
        let testMode = (CaptureDefaults.testUntil ?? .distantPast) > date
        scorer.submit(image, at: date, testMode: testMode, recheck: recheck, display: display)
    }

    /// Processing queue: the still in inference is done; a waiting one goes next.
    private func nextWaiting() {
        detectionInFlight = false
        guard let next = waiting.first else { return }
        waiting[next.key] = nil
        submit(next.value.image, display: next.key, at: next.value.at, recheck: next.value.recheck)
    }

    private func settle(on: Bool, reason: String) {
        if on {
            stoppedReason = nil
            needsPermission = false
            if reportedPermissionOff {
                reportedPermissionOff = false
                onMonitoringChange?("on")
            }
        } else if stoppedReason == nil {
            stoppedReason = "Sunshine can't see your screen right now. It tries again shortly."
        }
        guard on != isCapturing else { return }
        CaptureLog.line(
            "mac-capture \(on ? "on" : "off") reason=\(reason) displays=\(targets.count) mode=snapshot"
                + " every=\(Int(CaptureDefaults.sampleIntervalSeconds))s"
                + " \(CaptureDefaults.effectiveThresholds.logDescription)"
                + " stage2=\(CaptureDefaults.developerStage2Mode) model=\(CaptureDefaults.developerStage2Model.rawValue)"
                + " sv=\(FrameScorer.soulairVisionState) \(FrameScorer.stage1Switches) \(FrameScorer.neutralRule)"
                + " tuning=\(CaptureDefaults.remoteTuning.version ?? "-")"
                + " mem=\(Int(ProcessStats.sample().footprintMB))MB"
        )
        setCapturing(on, reason: reason)
    }

    private func setCapturing(_ on: Bool, reason: String) {
        guard on != isCapturing else { return }
        isCapturing = on
        CaptureDefaults.broadcastState = on ? "active" : "idle"
        if on {
            scorer.sessionStarted()
            scorer.preloadStage2()
        }
        // The heartbeat says whether the screen is watched.
        eventSink?.flush(reason: on ? "sharing-start" : "sharing-stop")
    }

    /// Screen Recording was turned off (or never on). Partners hear of it once, as a deliberate off.
    private func permissionMissing() {
        needsPermission = true
        stoppedReason = "Allow Screen Recording for Sunshine in System Settings."
        targets = []
        setCapturing(false, reason: "permission")
        if wanted && !reportedPermissionOff && CaptureDefaults.onboardingComplete {
            reportedPermissionOff = true
            CaptureLog.line("mac-capture permission-off")
            onMonitoringChange?("off")
        }
    }

    /// At most `longEdgePixels` on the long edge (iOS's encoder cap, so the detector sees the same sizes), no cursor.
    private static func configuration(for filter: SCContentFilter) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let width = filter.contentRect.width * scale
        let height = filter.contentRect.height * scale
        let fit = min(1, CaptureSampling.longEdgePixels / max(width, height, 1))
        config.width = max(1, Int((width * fit).rounded()))
        config.height = max(1, Int((height * fit).rounded()))
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        return config
    }

    private static func backoffWanted() -> Bool {
        let thermal = ProcessInfo.processInfo.thermalState
        return thermal == .serious || thermal == .critical || ProcessStats.lowPowerMode
    }

    // MARK: - Lock, sleep and displays

    private func observeSystem() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setPaused(true, reason: "screens-sleep")
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setPaused(false, reason: "screens-wake")
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.setPaused(true, reason: "locked")
        }
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.setPaused(false, reason: "unlocked")
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Read the displays again at the next snapshot.
            self?.targetsAt = -.infinity
        }
    }

    /// No snapshot is taken while the screen is locked or asleep (as Windows, which doesn't tick then).
    private func setPaused(_ value: Bool, reason: String) {
        CaptureLog.line("mac-capture \(value ? "paused" : "resumed") reason=\(reason)")
        paused = value
        processingQueue.async { [weak self] in
            self?.lastCells = [:]
            if value { self?.waiting = [:] }
        }
    }

    // MARK: - Hooks the shared code calls

    /// The server's tuning or Developer changed stage 2 (`TuningSync`).
    func stage2SettingsChanged() {
        scorer.stage2SettingsChanged()
    }

    /// A new stage 2 model was installed (`Stage2ModelStore.onInstalled`).
    func stage2ModelInstalled() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCapturing else { return }
            self.scorer.preloadStage2()
        }
    }

    /// Forgets running episodes so the next flagged frame sends an event.
    func resetEpisodes() {
        scorer.resetEpisodes()
    }
}
