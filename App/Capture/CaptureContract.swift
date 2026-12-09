/*
 ARCHITECTURE LOCK — ScreenCaptureKit (iOS 27), not a ReplayKit Broadcast Upload Extension.
 A full-display SCStream satisfies whole-device capture across Settings, Safari, and the Home Screen, and UIBackgroundModes.screen-capture keeps that stream running after the user leaves the app.
 This is Apple's current public replacement for ReplayKit streaming and avoids a second App ID, provisioning profile, executable, and low-memory extension process.
 Frames are sampled directly from the stream callback every CaptureSampling.intervalSeconds (fixed 2 s), downscaled in FrameEncoder to an in-memory CGImage, and dropped when their dHash matches the last analyzed frame. Classification (Detector: the whole frame plus square tiles along its long edge) runs on its own serial detectionQueue with at most one frame in flight; frames arriving meanwhile are dropped. Every classified frame logs its scores (never its content) as `frame-scored`. Only label-only events (category, tier, score, source) leave the device. Screenshots and OCR text are never written to disk, logged, or sent.
 iOS 27 SCStreamConfiguration still marks minimumFrameInterval, queueDepth, captureResolution, showsCursor, and pixelFormat unavailable. Set only width/height from filter.contentRect * pointPixelScale (fallback 1080x1920). Do not read filter.display / UIScreen.main. Call startCapture on the main thread as soon as the picker returns a filter; never wait on other work.
 The tradeoff is explicit: force-quitting or jetsamming the host process stops capture.
 Device lock stops the SCStream (typically SCStreamError.systemStoppedStream, -3821). Lock-screen pixels are not captured. If the user still wants capture, the last picker filter is kept and the stream is started again after unlock when this process is still running. The sticky-On path reopens the system picker when the process or filter is gone. Force-quit still ends capture.
 Full-display selection remains a user action through SCContentSharingPicker, with no private picker automation.
 */

import Foundation

/// The stable host-facing interface implemented by `ScreenCaptureManager`.
protocol CaptureManaging: AnyObject {
    var broadcastState: ScreenCaptureManager.BroadcastState { get }
    var lastHeartbeatAt: Date? { get }
    var deviceId: String { get }
    var lastError: String? { get }
    var isCapturing: Bool { get }

    func ensureDeviceId()
    func startCapture()
    func requestStop()
    func markUserWantsCapture(_ wants: Bool)
    func resumeAfterUnlockIfNeeded()
    func applyStickyOnIfNeeded()
    func presentShareConsent()
}
