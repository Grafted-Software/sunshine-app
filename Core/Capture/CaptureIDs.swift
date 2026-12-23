import Foundation

/// Locked identifiers for the v1 capture client.
/// Host stays `com.graftedsoftware.sunshine` so existing Codemagic / ASC wiring still applies.
enum CaptureIDs {
    static let hostBundleId = "com.graftedsoftware.sunshine"
    #if os(macOS)
    /// On the Mac an App Group is the team ID plus a name: a Developer ID app gets it without a provisioning
    /// profile or a "would like to access data from other apps" prompt. It's the keychain access group too.
    static let appGroup = "75JK4JUR43.com.graftedsoftware.sunshine"
    #else
    static let appGroup = "group.com.graftedsoftware.sunshine"
    #endif
    #if BLIND_EVAL
    /// The Mac blind evaluation (BlindEval/) keeps its settings to itself, outside any App Group. Not its
    /// bundle ID: macOS refuses that as a suite name (`UserDefaults(suiteName:)` is nil).
    static let defaultsSuite = "com.graftedsoftware.sunshine.blindeval.settings"
    #else
    static let defaultsSuite = appGroup
    #endif

    static let processingQueueLabel = "com.graftedsoftware.sunshine.capture"
    static let detectionQueueLabel = "com.graftedsoftware.sunshine.detection"
    static let stage2LoadQueueLabel = "com.graftedsoftware.sunshine.stage2-load"
}

enum CapturePaths {
    static let logsFolder = "Logs"
    static let consoleLogFile = "console.log"
    /// Screenshot folders written by v1.1 and earlier. Deleted once at launch.
    static let legacyCapturesFolder = "Library/Captures"
    static let legacyExportFolder = "CapturesExport"
    static let legacyShareFolder = "Share"
}

enum CaptureDefaultsKeys {
    static let deviceId = "deviceId"
    static let userWantsCapture = "userWantsCapture"
    static let broadcastState = "broadcastState"
    static let lastHeartbeatAt = "lastHeartbeatAt"
    static let lastError = "lastError"
    static let thresholds = "thresholds"
    static let testUntil = "testUntil"
    static let modelStatus = "modelStatus"
    static let serverConfig = "serverConfig"
    static let onboardingComplete = "onboardingComplete"
    static let installIdCopy = "installIdCopy"
    static let energySeconds = "energySeconds"
    static let safariMonitoringEnabled = "safariMonitoringEnabled"
    static let safariActiveUntil = "safariActiveUntil"
    static let safariExtensionSeenAt = "safariExtensionSeenAt"
    static let safariAllSitesGranted = "safariAllSitesGranted"
    static let safariPrivateSeenAt = "safariPrivateSeenAt"
    static let safariSeenSentAt = "safariSeenSentAt"
    static let safariRegularCheckAt = "safariRegularCheckAt"
    static let safariPrivateCheckAt = "safariPrivateCheckAt"
    static let safariSetupStartedAt = "safariSetupStartedAt"
    static let safariEpisodes = "safariEpisodes"
    static let safariHolds = "safariHolds"
    static let safariReportedImages = "safariReportedImages"
    static let appBlockingEnabled = "appBlockingEnabled"
    static let blockedApps = "blockedApps"
    static let appBlockingAccessReported = "appBlockingAccessReported"
    static let shortcutAskedAt = "shortcutAskedAt"
    static let developerThresholds = "developerThresholds"
    static let developerEpisodeWindow = "developerEpisodeWindow"
    static let lastScoreLine = "lastScoreLine"
    static let developerStage2Mode = "developerStage2Mode"
    static let stage2Status = "stage2Status"
    static let stage2ModelVersion = "stage2ModelVersion"
    static let stage2ModelDescriptor = "stage2ModelDescriptor"
    static let developerModelCellular = "developerModelCellular"
    static let developerFineGrid = "developerFineGrid"
    static let developerSuggestiveWeight = "developerSuggestiveWeight"
    static let developerStage2TwoCrops = "developerStage2TwoCrops"
    static let developerSampleInterval = "developerSampleInterval"
    static let developerStage2NeuralEngineOnly = "developerStage2NeuralEngineOnly"
    static let developerStage2Model = "developerStage2Model"
    static let developerStage1Crops = "developerStage1Crops"
    static let developerUrgentNeedsTwo = "developerUrgentNeedsTwo"
    static let developerReviewNeedsTwo = "developerReviewNeedsTwo"
    static let developerNextCaptureConfirms = "developerNextCaptureConfirms"
    static let developerSoulairVision = "developerSoulairVision"
    static let developerSoulairVisionSafari = "developerSoulairVisionSafari"
    static let developerNSFWModel = "developerNSFWModel"
    static let developerSensitive = "developerSensitive"
    static let developerExplicit = "developerExplicit"
    static let developerSafariTiles = "developerSafariTiles"
    static let developerSafariNSFWModel = "developerSafariNSFWModel"
    static let developerSafariSensitive = "developerSafariSensitive"
    static let developerSafariExplicit = "developerSafariExplicit"
    static let developerSafariUrgentNeedsTwo = "developerSafariUrgentNeedsTwo"
    static let developerSafariReviewNeedsTwo = "developerSafariReviewNeedsTwo"
    static let developerSafariCloserLook = "developerSafariCloserLook"
    static let developerSafariCloserLookGate = "developerSafariCloserLookGate"
    static let developerSafariCloserLookUnits = "developerSafariCloserLookUnits"
    static let developerSafariCloserLookRelease = "developerSafariCloserLookRelease"
    static let developerSafariCloserLookGateWhole = "developerSafariCloserLookGateWhole"
    static let developerSafariLabelSupportWhole = "developerSafariLabelSupportWhole"
    static let developerSafariAddOnWhole = "developerSafariAddOnWhole"
    static let developerSafariUrgentNeedsBoth = "developerSafariUrgentNeedsBoth"
    static let developerSafariNeutralOverrules = "developerSafariNeutralOverrules"
    static let developerSafariNeutralOverrulesFrom = "developerSafariNeutralOverrulesFrom"
    static let developerSafariCloserLookLogUnder = "developerSafariCloserLookLogUnder"
    static let developerStage2NeutralOverrules = "developerStage2NeutralOverrules"
    static let developerStage2NeutralOverrulesFrom = "developerStage2NeutralOverrulesFrom"
    static let developerKeywordsNeedSupport = "developerKeywordsNeedSupport"
    static let developerStage2ExplicitNeedsMarqo = "developerStage2ExplicitNeedsMarqo"
    static let developerStage2UrgentNeedsBoth = "developerStage2UrgentNeedsBoth"
    static let developerStage2LowCounts = "developerStage2LowCounts"
    static let developerStage2SkipUnderFloor = "developerStage2SkipUnderFloor"
    static let developerStage1NeuralEngineOnly = "developerStage1NeuralEngineOnly"
    static let developerUploadFlagged = "developerUploadFlagged"
    static let developerClosePicker = "developerClosePicker"
    static let developerHeadVeto = "developerHeadVeto"
    static let developerHeadUnderFloor = "developerHeadUnderFloor"
    static let developerStillRecheck = "developerStillRecheck"
    static let remoteTuningData = "remoteTuningData"
    static let remoteTuningETag = "remoteTuningETag"
    static let remoteTuningSyncedAt = "remoteTuningSyncedAt"
}

enum CaptureSampling {
    /// A trailer or a scrolled-past image is on screen for a few seconds, so
    /// sampling has to be faster than that. The unchanged-screen check (`FrameHash`) keeps a still
    /// screen from being classified again. 5 s on every client from Dec 7, 2026 (the owner's call,
    /// for battery; iOS sampled every 2 s before, Windows and Mac every 5 s).
    static let intervalSeconds: TimeInterval = 5
    /// A held capture (a report needs two captures) is looked at again this soon, not at the next
    /// interval: the time to look away, as Windows' `confirm::RECHECK_MS` and Safari's `HOLD_MS`.
    /// 5 s from Dec 18, 2026 (4 s before), and the hold is confirmed only by a capture this long
    /// after it (`CaptureConfirm.secondLookSeconds`).
    static let recheckAfterHoldSeconds: TimeInterval = CaptureConfirm.secondLookSeconds
    /// FrameEncoder cap.
    static let longEdgePixels: CGFloat = 1280
    /// Requested stream size. Detectors work at 512 px or less; OCR `.fast` reads fine at 900.
    static let streamLongEdgePixels: CGFloat = 900
    /// A frame is unchanged (not classified) unless at least this many of
    /// its `FrameHash` cells moved by more than `changedCellDelta` since the
    /// last analyzed frame: a photo of about 40x50 px or more appearing counts,
    /// a blinking caret (one or two cells) doesn't.
    static let changedCellsMinimum = 3
    static let changedCellDelta = 12
    /// A still screen is scored again this often (0 never).
    static let stillRecheckSeconds: TimeInterval = 10
    static let pickerTimeoutSeconds: TimeInterval = 90
    static let streamStartTimeoutSeconds: TimeInterval = 15
    /// Each Safari ping counts as active this long (pings come every 30 s).
    static let safariActiveSeconds: TimeInterval = 60
}

enum CaptureDateCoding {
    static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    /// Accepts timestamps with or without fractional seconds.
    static func date(from string: String?) -> Date? {
        guard let string else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
}
