#if targetEnvironment(simulator)
import CoreGraphics
import Foundation

// The iOS simulator SDK has no ScreenCaptureKit. These stand-ins let a Debug
// simulator build compile (App Store screenshots, `ScreenshotMode`); nothing
// starts a share there. Device builds use the real framework.

final class SCContentFilter: NSObject {
    var contentRect: CGRect { .zero }
    var pointPixelScale: Float { 1 }
}

struct SCContentSharingPickerConfiguration {
    var showsMicrophoneControl = true
    var showsCameraControl = true
}

protocol SCContentSharingPickerObserver: AnyObject {}
protocol SCStreamDelegate: AnyObject {}
protocol SCStreamOutput: AnyObject {}

final class SCContentSharingPicker {
    static let shared = SCContentSharingPicker()
    var isActive = false
    var defaultConfiguration = SCContentSharingPickerConfiguration()
    func add(_ observer: SCContentSharingPickerObserver) {}
    func present() {}
}

enum SCStreamOutputType {
    case screen, audio, microphone
}

final class SCStreamConfiguration {
    var width = 0
    var height = 0
}

final class SCStream: NSObject {
    init(filter: SCContentFilter, configuration: SCStreamConfiguration, delegate: SCStreamDelegate?) {}
    func addStreamOutput(_ output: SCStreamOutput, type: SCStreamOutputType, sampleHandlerQueue: DispatchQueue?) throws {}
    func startCapture(completionHandler: ((Error?) -> Void)? = nil) {}
    func stopCapture(completionHandler: ((Error?) -> Void)? = nil) {}
}
#endif
