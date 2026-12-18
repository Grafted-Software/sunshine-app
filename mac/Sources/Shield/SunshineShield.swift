import AppKit
import CoreAudio
import Foundation
import Observation
import SwiftUI

/// Sunshine Shield on the Mac (Dec 18, parity with Windows' `windows/src/win/shield.rs`): when a capture shows a
/// picture at urgent, before its second look, cover every screen with a window that takes focus and mute every output
/// device. The cover counts the seconds while it waits for the content to pass behind it, then offers Close Shield.
/// From the cover the user can close an app (then Close Shield is offered too) or call it a False Alarm (asked to
/// confirm), which marks the alerts it covered on the server.
///
/// The cover windows are Sunshine's, which the capture already leaves out (`ScreenCaptureManager.loadTargets`), so the
/// scan keeps seeing what's behind them. Alerts seen while the cover is up go out at digest level with the Shield note
/// (`OutgoingEvent.shielded`). Once it's closed, monitoring goes on as usual as a new episode, and the cover doesn't
/// go up again for the tuning's `shieldWindowMinutes`. A cover raised by test mode or the Developer button marks
/// nothing and doesn't start that wait. Logs carry counts only, never app names.
@Observable
final class SunshineShield: ShieldHooks {
    static let shared = SunshineShield()

    /// Settings → Sunshine Shield, off by default (as Windows).
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: Keys.on) }
        set {
            UserDefaults.standard.set(newValue, forKey: Keys.on)
            CaptureLog.line("shield \(newValue ? "on" : "off")")
        }
    }

    /// Clean captures in a row, each of a screen that changed, before the cover says the content has passed. A changed
    /// screen is required because a covered page may stop drawing and protected video captures black (Windows'
    /// `CLEAR_SCANS`).
    static let clearScans = 2
    /// How often the screen is captured while the cover is up, so it can tell sooner that the content has passed.
    static let scanSeconds: TimeInterval = 2
    /// After asking an app to quit, look again this soon and offer Force Quit if it's still open.
    static let closeWaitSeconds: TimeInterval = 3
    /// The app list's most rows on screen at once (the owner, Dec 17: a fixed height that scrolls).
    static let listRows = 5

    private enum Keys {
        static let on = "sunshineShield"
        /// Output devices a cover muted (their UIDs), unmuted at the next launch if Sunshine stopped with it up.
        static let muted = "shieldMutedDevices"
        /// Alerts called a false alarm from the cover, still to mark on the server.
        static let falseAlarms = "shieldFalseAlarms"
    }

    // MARK: State shared with the scorer's queue (under `lock`)

    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var lockedUp = false
    @ObservationIgnored private var lockedTest = false
    @ObservationIgnored private var lockedPassed = false
    @ObservationIgnored private var closedAt: Date?
    @ObservationIgnored private var flaggedDisplays: [UInt32: Bool] = [:]
    @ObservationIgnored private var cleanScans = 0
    @ObservationIgnored private var coveredEvents: [String] = []

    /// The cover is up or going up (any thread): the capture runs every `scanSeconds` meanwhile.
    var isUp: Bool { lock.withLock { lockedUp } }

    // MARK: What the cover shows (main thread)

    private(set) var shown = false
    private(set) var upAt = Date()
    /// The scan says the content behind the cover has passed.
    private(set) var passed = false
    /// False Alarm was picked: asking to confirm.
    var confirming = false
    /// An app was closed from the cover: Close Shield is offered.
    private(set) var closedApp = false
    private(set) var apps: [ShieldApp] = []

    /// After the cover comes down (main thread): a new episode, so what's still on screen is a normal alert.
    @ObservationIgnored var onLowered: (() -> Void)?
    /// The server, for False Alarm, and the sync queue's flush, so the covered alerts are there to mark.
    @ObservationIgnored var api: (() -> SunshineAPI?)?
    @ObservationIgnored var flush: ((String) -> Void)?

    @ObservationIgnored private var windows: [ShieldWindow] = []
    @ObservationIgnored private var muted: [String] = []
    @ObservationIgnored private var timer: Timer?
    /// Activity Monitor was opened: the cover stops keeping itself on top until it's clicked again.
    @ObservationIgnored private var yielded = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {}

    // MARK: - ShieldHooks (the scorer's queue)

    func scored(_ sight: ShieldSight) -> Bool {
        var raise: Bool?
        var passedNow: Bool?
        let up: Bool = lock.withLock {
            if !lockedUp, Self.isOn, sight.urgent || sight.testUrgent, mayRaise(Date()) {
                lockedUp = true
                lockedTest = !sight.urgent
                lockedPassed = false
                flaggedDisplays = [:]
                cleanScans = 0
                coveredEvents = []
                raise = lockedTest
            }
            if lockedUp {
                // Behind the cover: has the content passed? A frozen frame neither counts nor resets.
                flaggedDisplays[sight.display] = sight.flagged
                if flaggedDisplays.values.contains(true) {
                    cleanScans = 0
                } else if sight.changed {
                    cleanScans += 1
                }
                let passed = cleanScans >= Self.clearScans
                if passed != lockedPassed {
                    lockedPassed = passed
                    passedNow = passed
                }
            }
            return lockedUp
        }
        if let test = raise {
            CaptureLog.line("shield-asked test=\(test)")
            DispatchQueue.main.async { self.raise(test: test) }
        }
        if let passedNow {
            CaptureLog.line("shield-passed \(passedNow)")
            DispatchQueue.main.async { self.passed = passedNow }
        }
        return up
    }

    func mark(_ event: OutgoingEvent) -> OutgoingEvent {
        lock.withLock {
            guard !lockedTest, event.category != "test" else { return event }
            coveredEvents.append(event.id.uuidString.lowercased())
            return event.shieldedCopy()
        }
    }

    /// Not within `shieldWindowMinutes` of the last real cover being closed. Under `lock`.
    private func mayRaise(_ now: Date) -> Bool {
        guard let closedAt else { return true }
        return now.timeIntervalSince(closedAt) >= CaptureDefaults.shieldWindowSeconds
    }

    // MARK: - Up and down (main thread)

    /// Developer → Raise Sunshine Shield now: a test cover, whatever the setting says.
    func raiseTest() {
        let start = lock.withLock {
            guard !lockedUp else { return false }
            lockedUp = true
            lockedTest = true
            lockedPassed = false
            flaggedDisplays = [:]
            cleanScans = 0
            coveredEvents = []
            return true
        }
        if start { raise(test: true) }
    }

    /// Puts the cover up on every screen and mutes every output device.
    private func raise(test: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard windows.isEmpty else { return }
        muted = ShieldAudio.muteAll()
        UserDefaults.standard.set(muted, forKey: Keys.muted)
        upAt = Date()
        passed = false
        confirming = false
        closedApp = false
        yielded = false
        apps = Self.openApps()
        shown = true
        openWindows()
        guard !windows.isEmpty else {
            CaptureLog.line("shield-no-window")
            lower(reason: "no-window")
            return
        }
        NSApp.activate()
        windows.first?.makeKeyAndOrderFront(nil)
        startTimer()
        observe()
        CaptureLog.line("shield-up test=\(test) screens=\(windows.count) muted=\(muted.count) apps=\(apps.count)")
    }

    /// Takes the cover down and gives the sound back. `reason` "false-alarm" marks the alerts it covered.
    private func lower(reason: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        timer?.invalidate()
        timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers = []
        windows.forEach { $0.orderOut(nil) }
        windows = []
        ShieldAudio.unmute(muted)
        muted = []
        UserDefaults.standard.removeObject(forKey: Keys.muted)
        let (test, covered) = lock.withLock {
            let result = (lockedTest, coveredEvents)
            lockedUp = false
            lockedPassed = false
            // A test cover doesn't hold the next real one back (the owner, Dec 17).
            if !lockedTest { closedAt = Date() }
            coveredEvents = []
            flaggedDisplays = [:]
            return result
        }
        shown = false
        apps = []
        let seconds = Int(Date().timeIntervalSince(upAt))
        CaptureLog.line("shield-down reason=\(reason) test=\(test) seconds=\(seconds) events=\(covered.count)")
        if reason == "false-alarm", !test, !covered.isEmpty {
            let pending = (UserDefaults.standard.stringArray(forKey: Keys.falseAlarms) ?? []) + covered
            UserDefaults.standard.set(pending, forKey: Keys.falseAlarms)
            sendFalseAlarms()
        }
        onLowered?()
    }

    /// At launch: a cover that was up when Sunshine stopped left the sound muted; give it back. And mark any false
    /// alarm that couldn't be sent.
    func restoreAfterRestart() {
        if let ids = UserDefaults.standard.stringArray(forKey: Keys.muted), !ids.isEmpty {
            ShieldAudio.unmute(ids)
            UserDefaults.standard.removeObject(forKey: Keys.muted)
            CaptureLog.line("shield-unmuted-after-restart devices=\(ids.count)")
        }
        sendFalseAlarms()
    }

    // MARK: - The cover's choices

    func closeShield() { lower(reason: "closed") }

    func confirmFalseAlarm() { lower(reason: "false-alarm") }

    /// Asks the app to quit, as its own Quit would (it may ask to save, behind the cover). Force Quit is offered if
    /// it's still open after `closeWaitSeconds`.
    func close(_ app: ShieldApp) {
        guard let running = NSRunningApplication(processIdentifier: app.pid) else { return refreshApps() }
        set(app.pid, .closing)
        if !running.terminate() {
            set(app.pid, .stuck)
            return
        }
        CaptureLog.line("shield-app-close")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeWaitSeconds) { [weak self] in
            guard let self, self.shown else { return }
            if running.isTerminated {
                self.refreshApps()
            } else {
                self.set(app.pid, .stuck)
            }
        }
    }

    /// Unsaved work is lost.
    func forceQuit(_ app: ShieldApp) {
        guard let running = NSRunningApplication(processIdentifier: app.pid) else { return refreshApps() }
        set(app.pid, .closing)
        if running.forceTerminate() {
            CaptureLog.line("shield-app-force-quit")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refreshApps() }
        } else {
            CaptureLog.line("shield-app-refused")
            set(app.pid, .refused)
        }
    }

    /// Activity Monitor, for an app the list can't close. The cover steps back until it's clicked.
    func openActivityMonitor() {
        yielded = true
        windows.forEach { $0.level = .normal }
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        CaptureLog.line("shield-activity-monitor")
    }

    /// The cover was clicked (became key): on top again.
    fileprivate func coverActivated() {
        guard yielded else { return }
        yielded = false
        windows.forEach {
            $0.level = ShieldWindow.coverLevel
            $0.orderFrontRegardless()
        }
    }

    // MARK: - Open apps

    /// The apps in the Dock (regular apps), by name, Sunshine and Finder left out (Finder quits back into itself).
    private static func openApps() -> [ShieldApp] {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter {
                $0.activationPolicy == .regular && $0.processIdentifier != own && !$0.isTerminated
                    && $0.bundleIdentifier != "com.apple.finder"
            }
            .map { ShieldApp(pid: $0.processIdentifier, name: $0.localizedName ?? "App", state: .open) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The list again, keeping each app's state; one that's gone was closed.
    private func refreshApps() {
        guard shown else { return }
        let fresh = Self.openApps()
        let before = Set(apps.map(\.pid))
        if !before.subtracting(fresh.map(\.pid)).isEmpty, apps.contains(where: { $0.state != .open }) {
            closedApp = true
        }
        apps = fresh.map { app in apps.first { $0.pid == app.pid }.map { ShieldApp(pid: app.pid, name: app.name, state: $0.state) } ?? app }
    }

    private func set(_ pid: pid_t, _ state: ShieldApp.State) {
        if let i = apps.firstIndex(where: { $0.pid == pid }) {
            apps[i].state = state
        }
    }

    // MARK: - Windows

    private func openWindows() {
        windows = NSScreen.screens.map { screen in
            let window = ShieldWindow(screen: screen)
            window.contentView = NSHostingView(rootView: ShieldCoverView(shield: self))
            window.onKey = { [weak self] in self?.coverActivated() }
            window.orderFrontRegardless()
            return window
        }
    }

    /// Back on top every second (another app may have raised a window), unless Activity Monitor was opened; the app
    /// list again every 5 s unless an app is quitting.
    private func startTimer() {
        timer?.invalidate()
        var ticks = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            ticks += 1
            if !self.yielded {
                self.windows.forEach { $0.orderFrontRegardless() }
            }
            if ticks % 5 == 0, !self.apps.contains(where: { $0.state == .closing }) {
                self.refreshApps()
            }
        }
    }

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshApps()
        })
        // A screen came or went: one cover per screen again.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.shown else { return }
            self.windows.forEach { $0.orderOut(nil) }
            self.openWindows()
            CaptureLog.line("shield-screens-changed screens=\(self.windows.count)")
        })
    }

    // MARK: - False Alarm on the server

    /// Marks the covered alerts as false alarms once they've synced: the queue is flushed first, then each is marked;
    /// one the server doesn't know yet is tried again a little later (up to a few minutes), one it refuses is dropped.
    private func sendFalseAlarms(attempt: Int = 0) {
        let ids = UserDefaults.standard.stringArray(forKey: Keys.falseAlarms) ?? []
        guard !ids.isEmpty, let api = api?() else { return }
        if attempt == 0 { flush?("shield") }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(attempt == 0 ? 5 : 30))
            var left: [String] = []
            for id in ids {
                do {
                    try await api.setFalseAlarm(id: id, true)
                } catch APIError.http(let status, _) where status == 404 && attempt < 6 {
                    left.append(id)
                } catch APIError.http(let status, _) where status < 500 {
                    // Already reported or not this account's: nothing to do.
                } catch {
                    left.append(id)
                }
            }
            CaptureLog.line("shield-false-alarm-sent left=\(left.count)")
            // Others may have been added meanwhile.
            let now = UserDefaults.standard.stringArray(forKey: Keys.falseAlarms) ?? []
            let remaining = left + now.filter { !ids.contains($0) }
            UserDefaults.standard.set(remaining, forKey: Keys.falseAlarms)
            if !remaining.isEmpty, attempt < 6 {
                self.sendFalseAlarms(attempt: attempt + 1)
            }
        }
    }
}

/// An app the cover can close.
struct ShieldApp: Identifiable, Equatable {
    enum State: Equatable {
        case open
        case closing
        /// Still open after a polite quit: Force Quit is offered.
        case stuck
        /// Sunshine can't quit it: Activity Monitor can.
        case refused
    }

    let pid: pid_t
    let name: String
    var state: State

    var id: pid_t { pid }
}

/// A borderless window over a whole screen, above everything (the menu bar, the Dock, full-screen apps), on every
/// Space. It takes keyboard focus so keys don't reach the app behind.
final class ShieldWindow: NSWindow {
    static let coverLevel = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))

    var onKey: (() -> Void)?

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = Self.coverLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Not opaque, so the windows behind don't count as hidden and keep drawing: the scan can tell when the
        // content has passed (macOS stops redrawing windows it considers covered).
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func becomeKey() {
        super.becomeKey()
        onKey?()
    }

    /// ⌘W and Escape don't close the cover: its buttons do.
    override func performClose(_ sender: Any?) {}
    override func cancelOperation(_ sender: Any?) {}
}

/// Every output device's mute, through Core Audio.
enum ShieldAudio {
    /// Mutes each output device that can be muted and isn't already; returns their UIDs.
    static func muteAll() -> [String] {
        var muted: [String] = []
        for device in outputDevices() {
            guard let uid = uid(of: device), canMute(device), mute(of: device) == false else { continue }
            if setMute(device, true) { muted.append(uid) }
        }
        return muted
    }

    static func unmute(_ uids: [String]) {
        guard !uids.isEmpty else { return }
        for device in outputDevices() {
            guard let uid = uid(of: device), uids.contains(uid) else { continue }
            _ = setMute(device, false)
        }
    }

    private static func outputDevices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
        else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids.filter { device in
            var streams = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var bytes: UInt32 = 0
            return AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes) == noErr && bytes > 0
        }
    }

    private static func uid(of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    private static var muteAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func canMute(_ device: AudioDeviceID) -> Bool {
        var address = muteAddress
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private static func mute(of device: AudioDeviceID) -> Bool? {
        var address = muteAddress
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private static func setMute(_ device: AudioDeviceID, _ on: Bool) -> Bool {
        var address = muteAddress
        var value: UInt32 = on ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}
