import Foundation

enum CaptureDefaults {
    private static var defaults: UserDefaults {
        guard let defaults = UserDefaults(suiteName: CaptureIDs.defaultsSuite) else {
            preconditionFailure("Unable to open App Group defaults")
        }
        return defaults
    }

    static var deviceId: String? {
        defaults.string(forKey: CaptureDefaultsKeys.deviceId)
    }

    @discardableResult
    static func ensureDeviceId() -> String {
        if let existing = deviceId, !existing.isEmpty {
            return existing
        }

        let created = UUID().uuidString
        defaults.set(created, forKey: CaptureDefaultsKeys.deviceId)
        return created
    }

    static var userWantsCapture: Bool {
        get { defaults.bool(forKey: CaptureDefaultsKeys.userWantsCapture) }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.userWantsCapture) }
    }

    static var broadcastState: String {
        get { defaults.string(forKey: CaptureDefaultsKeys.broadcastState) ?? "idle" }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.broadcastState) }
    }

    static var lastHeartbeatAt: Date? {
        get {
            CaptureDateCoding.date(
                from: defaults.string(forKey: CaptureDefaultsKeys.lastHeartbeatAt)
            )
        }
        set {
            defaults.set(
                newValue.map { CaptureDateCoding.string(from: $0) },
                forKey: CaptureDefaultsKeys.lastHeartbeatAt
            )
        }
    }

    static var lastError: String? {
        get { defaults.string(forKey: CaptureDefaultsKeys.lastError) }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.lastError) }
    }

    /// Settings → Developer reset: the account's and the device's local state.
    /// Kept: `safariMonitoringEnabled` (always on), `broadcastState` (the
    /// broadcast extension owns it), and the blocking keys (`AppBlocker.reset()`).
    static func resetForDeveloper() {
        let keys = [
            CaptureDefaultsKeys.serverConfig, CaptureDefaultsKeys.onboardingComplete,
            CaptureDefaultsKeys.deviceId, CaptureDefaultsKeys.userWantsCapture,
            CaptureDefaultsKeys.lastHeartbeatAt, CaptureDefaultsKeys.lastError,
            CaptureDefaultsKeys.thresholds, CaptureDefaultsKeys.testUntil,
            CaptureDefaultsKeys.modelStatus, CaptureDefaultsKeys.energySeconds,
            CaptureDefaultsKeys.safariExtensionSeenAt, CaptureDefaultsKeys.safariAllSitesGranted,
            CaptureDefaultsKeys.safariPageSeenAt, CaptureDefaultsKeys.safariPrivateAllowed,
            CaptureDefaultsKeys.safariActiveUntil,
            CaptureDefaultsKeys.safariSeenSentAt, CaptureDefaultsKeys.safariEpisodes,
            CaptureDefaultsKeys.safariHolds, CaptureDefaultsKeys.safariReportedImages,
            CaptureDefaultsKeys.shortcutAskedAt, CaptureDefaultsKeys.shortcutApps,
            CaptureDefaultsKeys.safariSetupStartedAt, CaptureDefaultsKeys.developerThresholds,
            CaptureDefaultsKeys.developerEpisodeWindow, CaptureDefaultsKeys.lastScoreLine,
            CaptureDefaultsKeys.developerStage2Mode, CaptureDefaultsKeys.developerStage2Model,
            CaptureDefaultsKeys.developerModelCellular, CaptureDefaultsKeys.developerFineGrid,
            CaptureDefaultsKeys.developerSuggestiveWeight, CaptureDefaultsKeys.developerStage2TwoCrops,
            CaptureDefaultsKeys.developerSampleInterval, CaptureDefaultsKeys.developerStage2NeuralEngineOnly,
            CaptureDefaultsKeys.developerStillRecheck,
            CaptureDefaultsKeys.developerUrgentNeedsTwo, CaptureDefaultsKeys.developerStage1Crops,
            CaptureDefaultsKeys.developerReviewNeedsTwo, CaptureDefaultsKeys.developerNextCaptureConfirms,
            CaptureDefaultsKeys.developerSoulairVision, CaptureDefaultsKeys.developerSoulairVisionSafari,
            CaptureDefaultsKeys.developerNSFWModel, CaptureDefaultsKeys.developerSensitive,
            CaptureDefaultsKeys.developerExplicit, CaptureDefaultsKeys.developerSafariTiles,
            CaptureDefaultsKeys.developerSafariNSFWModel, CaptureDefaultsKeys.developerSafariSensitive,
            CaptureDefaultsKeys.developerSafariExplicit,
            CaptureDefaultsKeys.developerSafariUrgentNeedsTwo, CaptureDefaultsKeys.developerSafariReviewNeedsTwo,
            CaptureDefaultsKeys.developerSafariCloserLook, CaptureDefaultsKeys.developerSafariCloserLookGate,
            CaptureDefaultsKeys.developerSafariCloserLookUnits, CaptureDefaultsKeys.developerSafariCloserLookRelease,
            CaptureDefaultsKeys.developerSafariCloserLookGateWhole, CaptureDefaultsKeys.developerSafariLabelSupportWhole,
            CaptureDefaultsKeys.developerSafariAddOnWhole, CaptureDefaultsKeys.developerSafariUrgentNeedsBoth,
            CaptureDefaultsKeys.developerSafariNeutralOverrules, CaptureDefaultsKeys.developerSafariNeutralOverrulesFrom,
            CaptureDefaultsKeys.developerSafariCloserLookLogUnder,
            CaptureDefaultsKeys.developerStage2NeutralOverrules, CaptureDefaultsKeys.developerStage2NeutralOverrulesFrom,
            CaptureDefaultsKeys.developerKeywordsNeedSupport, CaptureDefaultsKeys.developerStage2ExplicitNeedsMarqo,
            CaptureDefaultsKeys.developerStage2UrgentNeedsBoth, CaptureDefaultsKeys.developerStage2LowCounts,
            CaptureDefaultsKeys.developerStage2SkipUnderFloor, CaptureDefaultsKeys.developerStage1NeuralEngineOnly,
            CaptureDefaultsKeys.developerUploadFlagged, CaptureDefaultsKeys.developerHeadVeto,
            CaptureDefaultsKeys.developerHeadUnderFloor, CaptureDefaultsKeys.developerClosePicker,
            CaptureDefaultsKeys.remoteTuningData, CaptureDefaultsKeys.remoteTuningETag,
            CaptureDefaultsKeys.remoteTuningSyncedAt,
        ]
        let modelKeys = Stage2Model.allCases.flatMap { model in
            [CaptureDefaultsKeys.stage2Status, CaptureDefaultsKeys.stage2ModelVersion, CaptureDefaultsKeys.stage2ModelDescriptor]
                .map(model.key)
        }
        for key in keys + modelKeys {
            defaults.removeObject(forKey: key)
        }
        removeLegacyKeys()
        safariMonitoringEnabled = true
    }

    /// Keys written by earlier versions and no longer read (`safariStepStartedAt`: 1.4.0).
    static func removeLegacyKeys() {
        for key in [
            "lastImageSHA256", "lastFileWrittenAt", "activeSessionId", "samplingIntervalSeconds",
            "safariStepStartedAt"
        ] {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: - Detection settings (written by the sync layer from the server)

    /// Tier thresholds from the last `/v1/sync` or `/v1/settings` response.
    static var thresholds: Thresholds {
        get {
            guard let data = defaults.data(forKey: CaptureDefaultsKeys.thresholds),
                  let stored = try? JSONDecoder().decode(Thresholds.self, from: data) else {
                return Thresholds()
            }
            return stored
        }
        set {
            if newValue != thresholds {
                CaptureLog.line("thresholds \(newValue.logDescription)")
            }
            defaults.set(
                try? JSONEncoder().encode(newValue),
                forKey: CaptureDefaultsKeys.thresholds
            )
        }
    }

    /// Test mode runs while this is in the future.
    static var testUntil: Date? {
        get {
            CaptureDateCoding.date(
                from: defaults.string(forKey: CaptureDefaultsKeys.testUntil)
            )
        }
        set {
            defaults.set(
                newValue.map { CaptureDateCoding.string(from: $0) },
                forKey: CaptureDefaultsKeys.testUntil
            )
        }
    }

    // MARK: - Server account

    /// Server chosen at sign-in. The token itself lives in the Keychain.
    static var serverConfig: ServerConfig? {
        get {
            guard let data = defaults.data(forKey: CaptureDefaultsKeys.serverConfig),
                  let stored = try? JSONDecoder().decode(ServerConfig.self, from: data) else { return nil }
            // Nov 16: the managed server moved to sunshine.graftedsoftware.com.
            return stored.migrated
        }
        set {
            defaults.set(
                newValue.flatMap { try? JSONEncoder().encode($0) },
                forKey: CaptureDefaultsKeys.serverConfig
            )
        }
    }

    static var onboardingComplete: Bool {
        get { defaults.bool(forKey: CaptureDefaultsKeys.onboardingComplete) }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.onboardingComplete) }
    }

    /// A copy of `Keychain.installId()`, so a keychain reset keeps this device's row on the server (Dec 16).
    static var installIdCopy: String? {
        get { defaults.string(forKey: CaptureDefaultsKeys.installIdCopy) }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.installIdCopy) }
    }

    /// Latest MetricKit day as [cpu, gpu, foreground, background] seconds. Nil until the first payload.
    static var energySeconds: [Double]? {
        get { defaults.array(forKey: CaptureDefaultsKeys.energySeconds) as? [Double] }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.energySeconds) }
    }

    // MARK: - Safari extension

    /// Always on since 1.4.1 (no toggle). Off, written by 1.4.0 and earlier,
    /// makes the extension do nothing until the app's launch migration.
    static var safariMonitoringEnabled: Bool {
        get { defaults.object(forKey: CaptureDefaultsKeys.safariMonitoringEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.safariMonitoringEnabled) }
    }

    /// Last Safari ping + `CaptureSampling.safariActiveSeconds`. Safari counts as active until then.
    static var safariActiveUntil: Date? {
        get { defaults.object(forKey: CaptureDefaultsKeys.safariActiveUntil) as? Date }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.safariActiveUntil) }
    }

    // Setup state for the Safari checklist, written by the extension.

    /// Last message from the extension (background start or a page ping): it's allowed.
    static var safariExtensionSeenAt: Date? {
        get { defaults.object(forKey: CaptureDefaultsKeys.safariExtensionSeenAt) as? Date }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.safariExtensionSeenAt) }
    }

    /// The extension's last `permissions.contains(<all_urls>)`. Reported only:
    /// iOS Safari often answers false with All Websites → Allow on, so nothing waits on it.
    static var safariAllSitesGranted: Bool {
        get { defaults.bool(forKey: CaptureDefaultsKeys.safariAllSitesGranted) }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.safariAllSitesGranted) }
    }

    /// Last page the extension saw, in any tab: Allow Extension and All Websites are on.
    static var safariPageSeenAt: Date? {
        get { defaults.object(forKey: CaptureDefaultsKeys.safariPageSeenAt) as? Date }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.safariPageSeenAt) }
    }

    /// Allow in Private Browsing, as the extension last said. Nil until it has.
    static var safariPrivateAllowed: Bool? {
        get { defaults.object(forKey: CaptureDefaultsKeys.safariPrivateAllowed) as? Bool }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.safariPrivateAllowed) }
    }

    /// When this onboarding run's Safari page first appeared (or Settings' check
    /// sheet opened). Only a page seen after it proves setup. Cleared at sign-in.
    static var safariSetupStartedAt: Date? {
        get { defaults.object(forKey: CaptureDefaultsKeys.safariSetupStartedAt) as? Date }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.safariSetupStartedAt) }
    }

    /// Last time the Start Sharing shortcut asked to share (iOS, Settings → Share automation).
    static var shortcutAskedAt: Date? {
        get { defaults.object(forKey: CaptureDefaultsKeys.shortcutAskedAt) as? Date }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.shortcutAskedAt) }
    }

    /// The apps the ready-made shortcut has run for, by the names Shortcuts hands over, and whether to ask for each
    /// (Settings → Share automation). It covers popular apps, chosen in App Monitoring or not, and Sunshine can't tell
    /// which ones are, so the user can turn one off.
    static var shortcutApps: [String: Bool] {
        get { defaults.dictionary(forKey: CaptureDefaultsKeys.shortcutApps) as? [String: Bool] ?? [:] }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.shortcutApps) }
    }

    /// Whether to ask for the app the shortcut runs for. One it hasn't run for before is asked for.
    static func shortcutAsks(for app: String) -> Bool {
        guard !app.isEmpty else { return true }
        if let asks = shortcutApps[app] { return asks }
        shortcutApps[app] = true
        return true
    }

    /// Last `safari_seen_at` the extension delivered (sent at most hourly).
    static var safariSeenSentAt: Date? {
        get { defaults.object(forKey: CaptureDefaultsKeys.safariSeenSentAt) as? Date }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.safariSeenSentAt) }
    }

    /// The extension's episode state; its processes are too short-lived to keep it in memory.
    /// Safari's held scores, waiting for their second look (`SafariReport`).
    static var safariHolds: [String: SafariReport.Hold] {
        get {
            defaults.data(forKey: CaptureDefaultsKeys.safariHolds)
                .flatMap { try? JSONDecoder().decode([String: SafariReport.Hold].self, from: $0) } ?? [:]
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: CaptureDefaultsKeys.safariHolds)
        }
    }

    /// 1.7.10: the images Safari reported, by address hash (`ReportedImages`).
    static var safariReportedImages: ReportedImages {
        get {
            defaults.data(forKey: CaptureDefaultsKeys.safariReportedImages)
                .flatMap { try? JSONDecoder().decode(ReportedImages.self, from: $0) } ?? ReportedImages()
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: CaptureDefaultsKeys.safariReportedImages)
        }
    }

    /// 1.7.10: how many days an image Safari reported isn't reported again
    /// (`ReportedImages`): the tuning's `safari.reportedImageDays`, 7 by
    /// default, 0 to 60; 0 turns it off.
    static var safariReportedImageDays: Double {
        guard let days = remoteTuning.safari?.reportedImageDays, days.isFinite, days >= 0, days <= 60 else {
            return ReportedImages.defaultDays
        }
        return days
    }

    static var safariEpisodes: EpisodeTracker {
        get {
            defaults.data(forKey: CaptureDefaultsKeys.safariEpisodes)
                .flatMap { try? JSONDecoder().decode(EpisodeTracker.self, from: $0) } ?? EpisodeTracker()
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: CaptureDefaultsKeys.safariEpisodes)
        }
    }

    // MARK: - Developer tuning (Settings → Developer; local only)

    /// Cut-offs the detector uses instead of the server's while set. Never
    /// sent anywhere; `Thresholds` stays what the server has.
    static var developerThresholds: Thresholds? {
        get {
            defaults.data(forKey: CaptureDefaultsKeys.developerThresholds)
                .flatMap { try? JSONDecoder().decode(Thresholds.self, from: $0) }
        }
        set {
            if newValue != developerThresholds {
                CaptureLog.line("developer-thresholds \(newValue?.logDescription ?? "off")")
            }
            defaults.set(
                newValue.flatMap { try? JSONEncoder().encode($0) },
                forKey: CaptureDefaultsKeys.developerThresholds
            )
        }
    }

    /// The episode window the trackers use while set; 0 makes every flagged
    /// frame its own event.
    static var developerEpisodeWindowSeconds: TimeInterval? {
        get {
            defaults.object(forKey: CaptureDefaultsKeys.developerEpisodeWindow) as? Double
        }
        set {
            if newValue != developerEpisodeWindowSeconds {
                CaptureLog.line("developer-episode-window \(newValue.map { "\(Int($0))s" } ?? "off")")
            }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerEpisodeWindow)
        }
    }

    /// Screen-share stage 2 (the Freepik model): "always" (the default: the
    /// best crop of every classified frame), "off" (stage 1 only), "flags"
    /// (the best crop when stage 1 reaches the gate, at most 20 times a
    /// minute) or "freepik" (whole frame and big tiles, stage 1 images off).
    static var developerStage2Mode: String {
        get { defaults.string(forKey: CaptureDefaultsKeys.developerStage2Mode) ?? remoteTuning.stage2?.mode ?? "always" }
        set {
            if newValue != developerStage2Mode {
                CaptureLog.line("developer-stage2 \(newValue)")
            }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerStage2Mode)
        }
    }

    /// Settings → Developer: which model stage 2 runs (Freepik by default).
    static var developerStage2Model: Stage2Model {
        get {
            // A model the server no longer lists falls back to Freepik as the tuning has it.
            (defaults.string(forKey: CaptureDefaultsKeys.developerStage2Model) ?? remoteTuning.stage2?.model)
                .flatMap(Stage2Model.init(rawValue:)) ?? Stage2Model(rawValue: "freepik") ?? .freepik
        }
        set {
            if newValue != developerStage2Model { CaptureLog.line("developer-stage2-model \(newValue.rawValue)") }
            defaults.set(newValue.rawValue, forKey: CaptureDefaultsKeys.developerStage2Model)
        }
    }

    /// A stage 2 model's state (download, install, load), for the Developer card.
    static func stage2Status(_ model: Stage2Model) -> String? {
        defaults.string(forKey: model.key(CaptureDefaultsKeys.stage2Status))
    }

    static func setStage2Status(_ status: String?, _ model: Stage2Model) {
        defaults.set(status, forKey: model.key(CaptureDefaultsKeys.stage2Status))
    }

    /// Version of a model's compiled copy in Application Support, if any.
    static func stage2ModelVersion(_ model: Stage2Model) -> String? {
        defaults.string(forKey: model.key(CaptureDefaultsKeys.stage2ModelVersion))
    }

    static func setStage2ModelVersion(_ version: String?, _ model: Stage2Model) {
        defaults.set(version, forKey: model.key(CaptureDefaultsKeys.stage2ModelVersion))
    }

    /// The server's last description of a model, kept so a download that
    /// finishes after a relaunch can still be checked and installed.
    static func stage2ModelDescriptor(_ model: Stage2Model) -> ModelDescriptor? {
        defaults.data(forKey: model.key(CaptureDefaultsKeys.stage2ModelDescriptor))
            .flatMap { try? JSONDecoder().decode(ModelDescriptor.self, from: $0) }
    }

    static func setStage2ModelDescriptor(_ descriptor: ModelDescriptor?, _ model: Stage2Model) {
        defaults.set(
            descriptor.flatMap { try? JSONEncoder().encode($0) },
            forKey: model.key(CaptureDefaultsKeys.stage2ModelDescriptor)
        )
    }

    /// Settings → Developer: let the model download use cellular data.
    static var developerModelCellular: Bool {
        get { defaults.bool(forKey: CaptureDefaultsKeys.developerModelCellular) }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.developerModelCellular) }
    }

    /// Settings → Developer: the half-size tile grid on large screens (off by default).
    static var developerFineGrid: Bool {
        get { defaults.object(forKey: CaptureDefaultsKeys.developerFineGrid) as? Bool ?? remoteTuning.stage1?.fineGrid ?? false }
        set {
            if newValue != developerFineGrid { CaptureLog.line("developer-fine-grid \(newValue ? 1 : 0)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerFineGrid)
        }
    }

    /// Weight of the graded model's "low" (suggestive) class in the explicit
    /// score. 0 since the Oct 25 blind evaluation: at 0.85 a Freepik bikini
    /// (low 0.97) scored 0.82 and went in for review on Low, which reports
    /// explicit content only, and no explicit image scored higher for it. The
    /// suggestive class still counts on Medium and High through `suggestiveScore`.
    /// Windows scores the same way (explicit is medium plus high).
    static let defaultSuggestiveWeight = 0.0
    static var developerSuggestiveWeight: Double {
        get {
            defaults.object(forKey: CaptureDefaultsKeys.developerSuggestiveWeight) as? Double
                ?? developerStage2Model.suggestiveWeight
                ?? remoteTuning.stage2?.suggestiveWeight ?? defaultSuggestiveWeight
        }
        set {
            if newValue != developerSuggestiveWeight { CaptureLog.line("developer-suggestive-weight \(String(format: "%.2f", newValue))") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerSuggestiveWeight)
        }
    }

    /// Settings → Developer: stage 2 also looks at the big tile around the best crop.
    static var developerStage2TwoCrops: Bool {
        get { defaults.object(forKey: CaptureDefaultsKeys.developerStage2TwoCrops) as? Bool ?? remoteTuning.stage2?.twoCrops ?? false }
        set {
            if newValue != developerStage2TwoCrops { CaptureLog.line("developer-stage2-two-crops \(newValue ? 1 : 0)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerStage2TwoCrops)
        }
    }

    /// Settings → Developer: run stage 2 on the Neural Engine and CPU only,
    /// not the GPU (off by default: all compute units).
    static var developerStage2NeuralEngineOnly: Bool {
        get {
            defaults.object(forKey: CaptureDefaultsKeys.developerStage2NeuralEngineOnly) as? Bool
                ?? remoteTuning.stage2?.neuralEngineOnly ?? false
        }
        set {
            if newValue != developerStage2NeuralEngineOnly { CaptureLog.line("developer-stage2-ane \(newValue ? 1 : 0)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerStage2NeuralEngineOnly)
        }
    }

    /// Settings → Developer: what stage 1 classifies on screen share besides
    /// the whole frame. "tiles" (the default: three squares along the long
    /// edge) or "pictures" (the pictures Vision finds, as Safari classifies images).
    static var developerStage1Crops: String {
        get { defaults.string(forKey: CaptureDefaultsKeys.developerStage1Crops) ?? remoteTuning.stage1?.crops ?? "tiles" }
        set {
            if newValue != developerStage1Crops { CaptureLog.line("developer-stage1-crops \(newValue)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerStage1Crops)
        }
    }

    /// Settings → Developer: on screen share, an urgent alert needs two
    /// captures at or above Urgent about one sampling interval apart; one
    /// alone goes in for review. On by default.
    static var developerUrgentNeedsTwo: Bool {
        get { defaults.object(forKey: CaptureDefaultsKeys.developerUrgentNeedsTwo) as? Bool ?? remoteTuning.urgentNeedsTwoCaptures ?? true }
        set {
            if newValue != developerUrgentNeedsTwo { CaptureLog.line("developer-urgent-needs-two \(newValue ? 1 : 0)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerUrgentNeedsTwo)
        }
    }

    /// Settings → Developer: on screen share, a capture at review level isn't
    /// reported unless another capture at review level or above came within
    /// the same window. Sunshine trains looking away, so something gone by the
    /// next capture stays off the report. On by default (as on Windows).
    static var developerReviewNeedsTwo: Bool {
        get { defaults.object(forKey: CaptureDefaultsKeys.developerReviewNeedsTwo) as? Bool ?? remoteTuning.reviewNeedsTwoCaptures ?? true }
        set {
            if newValue != developerReviewNeedsTwo { CaptureLog.line("developer-review-needs-two \(newValue ? 1 : 0)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerReviewNeedsTwo)
        }
    }

    /// Settings → Developer: on screen share, only the next capture confirms a held one
    /// (`CaptureConfirm`, 1.7.11, field testing): a scored capture under review level drops
    /// the hold, so flagged, clean, flagged isn't a pair. On by default (as on Windows).
    static var developerNextCaptureConfirms: Bool {
        get { defaults.object(forKey: CaptureDefaultsKeys.developerNextCaptureConfirms) as? Bool ?? remoteTuning.nextCaptureConfirms ?? true }
        set {
            if newValue != developerNextCaptureConfirms { CaptureLog.line("developer-next-capture-confirms \(newValue ? 1 : 0)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerNextCaptureConfirms)
        }
    }

    /// Settings → Developer: the soulair-vision add-on runs in stage 1 and
    /// counts, once its model is downloaded. On by default (the server's
    /// `stage1.soulairVision`, as on Windows). Off, it doesn't run at all, so
    /// its cost can be compared.
    static var developerSoulairVision: Bool {
        get { defaults.object(forKey: CaptureDefaultsKeys.developerSoulairVision) as? Bool ?? remoteTuning.stage1?.soulairVision ?? true }
        set {
            if newValue != developerSoulairVision { CaptureLog.line("developer-soulair-vision \(newValue ? 1 : 0)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerSoulairVision)
        }
    }

    /// Settings → Developer → Safari: the add-on runs in the Safari handler too
    /// (it also gives Safari's Marqo check). On by default: on Oct 25 the
    /// handler held it at 41–46 MB with 133 MB still available.
    static var developerSoulairVisionSafari: Bool {
        get { defaults.object(forKey: CaptureDefaultsKeys.developerSoulairVisionSafari) as? Bool ?? remoteTuning.safari?.soulairVision ?? true }
        set {
            if newValue != developerSoulairVisionSafari { CaptureLog.line("developer-soulair-vision-safari \(newValue ? 1 : 0)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerSoulairVisionSafari)
        }
    }

    // MARK: Stage 1 switches, per channel (Settings → Developer → Screen share and Safari)

    /// Screen share: the built-in NSFW model (lovoo) runs. Off by default from 1.7.9,
    /// as in Safari (the owner, Nov 30: Safari's setup is the tuned one).
    static var developerNSFWModel: Bool {
        get { bool(CaptureDefaultsKeys.developerNSFWModel) ?? remoteTuning.stage1?.nsfwModel ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerNSFWModel, "developer-nsfw-model") }
    }

    /// Screen share: Sensitive Content Analysis runs. Off by default from 1.7.12; from 1.7.9 its yes
    /// counts only with support, as in Safari (`Detector.sensitiveSupportScore` of the
    /// explicit score that counts: stage 2's, after its rules).
    static var developerSensitive: Bool {
        get { bool(CaptureDefaultsKeys.developerSensitive) ?? remoteTuning.stage1?.sensitive ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSensitive, "developer-sensitive") }
    }

    /// Screen share: how the explicit image score combines lovoo and Marqo.
    /// Default Marqo alone from 1.7.9 (`both` before), as in Safari; stage 2 replaces
    /// it whenever it runs.
    static var developerExplicit: ExplicitScore {
        get { explicit(CaptureDefaultsKeys.developerExplicit, remote: remoteTuning.stage1?.explicit, otherwise: .marqo) }
        set { setLogged(newValue, CaptureDefaultsKeys.developerExplicit, "developer-explicit") }
    }

    /// Safari: images are also classified in square tiles (when elongated). On by default.
    static var developerSafariTiles: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariTiles) ?? remoteTuning.safari?.tiles ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariTiles, "developer-safari-tiles") }
    }

    /// Safari: the built-in NSFW model (lovoo) runs. Off by default: with the
    /// Marqo check on Marqo alone it doesn't count, and `Detector` still runs it
    /// when the add-on isn't there.
    static var developerSafariNSFWModel: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariNSFWModel) ?? remoteTuning.safari?.nsfwModel ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariNSFWModel, "developer-safari-nsfw-model") }
    }

    /// Safari: Sensitive Content Analysis runs and counts. Off by default from 1.7.12: Apple's terms
    /// rule out reporting on its verdict (ROADMAP "App Review risks").
    static var developerSafariSensitive: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariSensitive) ?? remoteTuning.safari?.sensitive ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariSensitive, "developer-safari-sensitive") }
    }

    /// Safari's stage 2, the Marqo check: how the explicit image score combines
    /// lovoo and Marqo. Default `marqo`: Safari had no closer look to correct
    /// lovoo then, and on its blind evaluation (Oct 25) Marqo alone flagged as few
    /// neutral photos as `both` and caught more of the explicit set. With the
    /// closer look (on by default from 1.7.6) it is what sends Freepik an image.
    static var developerSafariExplicit: ExplicitScore {
        get { explicit(CaptureDefaultsKeys.developerSafariExplicit, remote: remoteTuning.safari?.explicit, otherwise: .marqo) }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariExplicit, "developer-safari-explicit") }
    }

    /// Safari: an image or video frame at Urgent counts as urgent only when a
    /// second look agrees (the image still on screen a few seconds later, or
    /// the video's next frame); one alone goes in for review. The server's
    /// `urgentNeedsTwoCaptures`, as on screen share. On by default.
    static var developerSafariUrgentNeedsTwo: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariUrgentNeedsTwo) ?? remoteTuning.urgentNeedsTwoCaptures ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariUrgentNeedsTwo, "developer-safari-urgent-needs-two") }
    }

    /// Safari: an image or frame at review level isn't reported unless a
    /// second look is flagged too. The server's `reviewNeedsTwoCaptures`, as
    /// on screen share. On by default.
    static var developerSafariReviewNeedsTwo: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariReviewNeedsTwo) ?? remoteTuning.reviewNeedsTwoCaptures ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariReviewNeedsTwo, "developer-safari-review-needs-two") }
    }

    // MARK: Safari's closer look (Nov 10: built for the handler's memory test)

    /// Safari: Freepik, the graded model screen share and Windows use, takes a
    /// closer look at an image whose explicit image score reaches
    /// `developerSafariCloserLookGate`, and its P(medium) + P(high) replaces
    /// that score; below the gate the explicit image score counts for nothing,
    /// as on Windows. Without the model, today's score counts, just under
    /// urgent. Off by default from Nov 10 until the handler's memory was
    /// measured; on by default from 1.7.6 (Nov 27, field testing: Marqo alone
    /// would have put 31 lines at Concerning where the closer look had 3, with
    /// at least 130 MB still available all day). The tuning's `safari.closerLook`.
    static var developerSafariCloserLook: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariCloserLook) ?? remoteTuning.safari?.closerLook ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariCloserLook, "developer-safari-closer-look") }
    }

    /// 0.15 until 1.6.8 (Nov 12): a miss at Marqo 0.14 (field testing). With the
    /// gate on the whole image, 0.05 sends Freepik nearly every image. Back to
    /// 0.15 in 1.7.0 (Nov 16, field testing): at 0.05 Freepik alone reported a
    /// neutral skit twice, on frames Marqo scored 0.06–0.11. 0.15 is Windows' gate.
    static let defaultSafariCloserLookGate = 0.15

    /// Safari: below the gate, from here, Freepik still looks but its verdict
    /// only goes in the log (`s2under=`), to learn what the band would catch
    /// (the Nov 11 miss was Marqo 0.14). 1.7.0. Only with
    /// `developerSafariCloserLookLogUnder` from 1.7.6.
    static let safariCloserLookUnderGateFrom = 0.05

    /// Safari: Freepik's logged-only look under the gate (`safariCloserLookUnderGateFrom`).
    /// Off by default from 1.7.6 (Nov 27): with the closer look on for every user
    /// it would run Freepik on about 80% of images only to log it (716 of 889
    /// lines in field testing). A look a suggestive flag asks for
    /// (`developerSafariNeutralOverrules`) doesn't need it. The tuning's `safari.closerLookLogUnder`.
    static var developerSafariCloserLookLogUnder: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariCloserLookLogUnder) ?? remoteTuning.safari?.closerLookLogUnder ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariCloserLookLogUnder, "developer-safari-closer-look-log-under") }
    }

    /// The P(neutral) from which Freepik overrules a suggestive signal, on every
    /// channel (1.7.6, Nov 27, field testing): on 2,570 stock photos 0.95 lost
    /// 19% of the add-on's swimwear reports and 9% of its underwear ones, and
    /// Freepik put 96% of the log's 804 lines, all three flagged ones among
    /// them, at 0.95 or more. Windows has the same default.
    static let defaultNeutralOverrulesFrom = 0.95

    /// Safari: the soulair-vision add-on's outputs and Vision's swimsuit label
    /// count for nothing when Freepik looked at the same image and its
    /// P(neutral) is at least `developerSafariNeutralOverrulesFrom`; a flag
    /// from either asks Freepik to look under the gate too. Without Freepik's
    /// verdict they count as before. On by default (1.7.6, Nov 27, field testing
    /// 16: all three flagged lines were the add-on or a word, with Freepik
    /// "neutral 1.00"). The tuning's `safari.neutralOverrules`.
    static var developerSafariNeutralOverrules: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariNeutralOverrules) ?? remoteTuning.safari?.neutralOverrules ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariNeutralOverrules, "developer-safari-neutral-overrules") }
    }

    /// Safari: the rule's cut-off, 0 to 1 (default 0.95). The tuning's `safari.neutralOverrulesFrom`.
    static var developerSafariNeutralOverrulesFrom: Double {
        get {
            unit(CaptureDefaultsKeys.developerSafariNeutralOverrulesFrom)
                ?? remoteTuning.safari?.neutralOverrulesFrom ?? defaultNeutralOverrulesFrom
        }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariNeutralOverrulesFrom, "developer-safari-neutral-overrules-from") }
    }

    /// Screen share: as `developerSafariNeutralOverrules`, with Freepik's verdict
    /// on the crop each signal peaked on (`ScreenCaptureManager.overrule`). Only
    /// with Freepik as the stage 2 model. On by default (1.7.6). The tuning's
    /// `stage2.neutralOverrules`, which Windows reads too.
    static var developerStage2NeutralOverrules: Bool {
        get { bool(CaptureDefaultsKeys.developerStage2NeutralOverrules) ?? remoteTuning.stage2?.neutralOverrules ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerStage2NeutralOverrules, "developer-stage2-neutral-overrules") }
    }

    /// Screen share: the rule's cut-off, 0 to 1 (default 0.95). The tuning's `stage2.neutralOverrulesFrom`.
    static var developerStage2NeutralOverrulesFrom: Double {
        get {
            unit(CaptureDefaultsKeys.developerStage2NeutralOverrulesFrom)
                ?? remoteTuning.stage2?.neutralOverrulesFrom ?? defaultNeutralOverrulesFrom
        }
        set { setLogged(newValue, CaptureDefaultsKeys.developerStage2NeutralOverrulesFrom, "developer-stage2-neutral-overrules-from") }
    }

    /// Screen share (1.7.9, Nov 30, field testing): stage 2's explicit part counts only
    /// with Marqo's support (`stage2Explicit`). Developer → Screen share → Stage 2,
    /// on by default; the tuning's `stage2.explicitMarqoFloor` 0 turns it off too.
    static var developerStage2ExplicitNeedsMarqo: Bool {
        get { bool(CaptureDefaultsKeys.developerStage2ExplicitNeedsMarqo) ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerStage2ExplicitNeedsMarqo, "developer-stage2-explicit-needs-marqo") }
    }

    /// The Marqo score from which screen share's stage 2 explicit part counts: the
    /// tuning's `stage2.explicitMarqoFloor`, else 0.15 (Safari's closer-look gate);
    /// nil when the gate is off.
    static var stage2ExplicitMarqoFloor: Double? {
        guard developerStage2ExplicitNeedsMarqo else { return nil }
        let floor = remoteTuning.stage2?.explicitMarqoFloor ?? defaultStage2ExplicitMarqoFloor
        return floor > 0 ? floor : nil
    }

    static let defaultStage2ExplicitMarqoFloor = 0.15

    /// Screen share (1.7.9): stage 2's explicit score at Urgent needs Marqo at the
    /// concerning cut-off on the same crop, else it stops just under Urgent, as Safari's
    /// `developerSafariUrgentNeedsBoth`. On by default. The tuning's `stage2.urgentNeedsBoth`,
    /// which Windows reads too.
    static var developerStage2UrgentNeedsBoth: Bool {
        get { bool(CaptureDefaultsKeys.developerStage2UrgentNeedsBoth) ?? remoteTuning.stage2?.urgentNeedsBoth ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerStage2UrgentNeedsBoth, "developer-stage2-urgent-needs-both") }
    }

    /// Screen share (1.7.9): stage 2's suggestive class (Freepik's "low") counts through
    /// the level's suggestive cut-offs. Off by default from 1.7.9, as in Safari, where it
    /// has only ever been logged; swimwear on screen share counts through Vision's
    /// swimsuit label and the add-on, as in Safari. The tuning's `stage2.lowCounts`.
    /// iOS only: Windows has no swimsuit label, so its P(low) keeps counting.
    static var developerStage2LowCounts: Bool {
        get { bool(CaptureDefaultsKeys.developerStage2LowCounts) ?? remoteTuning.stage2?.lowCounts ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerStage2LowCounts, "developer-stage2-low-counts") }
    }

    /// Screen share (Dec 7, 2026, battery): in "always" mode stage 2 doesn't run on a frame where
    /// Marqo stayed under `stage2ExplicitMarqoFloor` on every crop, where its explicit score would
    /// count for nothing (`Stage2Rules.explicit`); the frame scores as if it had run and said 0.
    /// Freepik's neutral rule still asks it to look where a suggestive signal needs it. Only with
    /// the floor on and its suggestive class not counting. On by default; the tuning's
    /// `stage2.skipUnderFloor` (iOS and Mac).
    static var developerStage2SkipUnderFloor: Bool {
        get { bool(CaptureDefaultsKeys.developerStage2SkipUnderFloor) ?? remoteTuning.stage2?.skipUnderFloor ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerStage2SkipUnderFloor, "developer-stage2-skip-under-floor") }
    }

    /// Screen share (Dec 7, 2026, battery): Marqo and the add-on on the Neural Engine and CPU
    /// only (`.cpuAndNeuralEngine`), as `developerStage2NeuralEngineOnly` for stage 2. Off by
    /// default until measured; the tuning's `stage1.neuralEngineOnly`. Read when the model loads.
    static var developerStage1NeuralEngineOnly: Bool {
        get { bool(CaptureDefaultsKeys.developerStage1NeuralEngineOnly) ?? remoteTuning.stage1?.neuralEngineOnly ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerStage1NeuralEngineOnly, "developer-stage1-ane") }
    }

    /// Settings → Developer → Upload flagged captures (Dec 21, 2026; off by default, not tuning):
    /// each capture that reaches review level goes to the server with its scores (`FlaggedUpload`).
    /// The server takes them only from a developer account. In the App Group, so Safari reads it.
    static var developerUploadFlagged: Bool {
        get { bool(CaptureDefaultsKeys.developerUploadFlagged) ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerUploadFlagged, "developer-upload-flagged") }
    }

    /// Settings → Developer → Put Apple's share card away (Dec 22, 2026; iOS; on by default since Dec 23,
    /// not tuning): the picker is made inactive once the share is on, so nothing has to be tapped away.
    static var developerClosePicker: Bool {
        get { bool(CaptureDefaultsKeys.developerClosePicker) ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerClosePicker, "developer-close-picker") }
    }

    /// Settings → Developer → Head can drop flags (Dec 21, 2026; off by default): the head's verdict
    /// (`FreepikHead`) drops a flag it disagrees with, on screen share and in Safari. Off, it is only
    /// logged. The tuning's `stage2.headVeto` and `safari.headVeto`; set here, it covers both.
    static var developerHeadVeto: Bool {
        get { headVeto(safari: false) }
        set { setLogged(newValue, CaptureDefaultsKeys.developerHeadVeto, "developer-head-veto") }
    }

    static func headVeto(safari: Bool) -> Bool {
        let tuned = safari ? remoteTuning.safari?.headVeto : remoteTuning.stage2?.headVeto
        return bool(CaptureDefaultsKeys.developerHeadVeto) ?? tuned ?? false
    }

    /// Settings → Developer → Head under Marqo's floor (Dec 21, 2026; off by default, not tuning): on
    /// captures where `developerStage2SkipUnderFloor` skips stage 2, Freepik and the head still look from
    /// Marqo 0.15, only to log what they would say. Screen share on iOS and the Mac.
    static var developerHeadUnderFloor: Bool {
        get { bool(CaptureDefaultsKeys.developerHeadUnderFloor) ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerHeadUnderFloor, "developer-head-under-floor") }
    }

    /// The installed head's rule at the level in force, with the tuning's cut over the file's. Nil
    /// without a head, on Low, and on custom cut-offs, where the head has none.
    static func headRule(safari: Bool) -> FreepikHead.LevelRule? {
        guard developerThresholds == nil, let level = thresholds.level, level != .low,
              let head = FreepikHeadFile.current() else { return nil }
        let tuning = remoteTuning
        let tuned = safari
            ? (medium: tuning.safari?.headMedium, high: tuning.safari?.headHigh)
            : (medium: tuning.stage2?.headMedium, high: tuning.stage2?.headHigh)
        var rule = level == .medium ? head.medium : head.high
        if let cut = level == .medium ? tuned.medium : tuned.high {
            rule?.cut = cut
        }
        return rule
    }

    /// For the log and the uploads, as Windows writes it: `v2 cut=0.219 veto=0`, `none` without a head.
    static func headStatus(safari: Bool) -> String {
        guard let head = FreepikHeadFile.current() else { return "none" }
        guard let rule = headRule(safari: safari) else { return "\(head.version) no rule at this level" }
        return "\(head.version) cut=\(FreepikHead.format(rule.cut)) veto=\(headVeto(safari: safari) ? 1 : 0)"
    }

    /// Stage 2's explicit score (Freepik's medium + high) as it counts on screen share,
    /// and a log note (`Stage2Rules.explicit`, with tests): nothing when Marqo on the crop
    /// it judged is under the floor (1.7.9, field testing: Freepik alone at 0.60–0.77 on a
    /// YouTube Short of a man talking, Marqo 0.07), and at Urgent only with Marqo at
    /// Concerning, as in Safari. Without Marqo, as it scored. Stage 2's suggestive class
    /// and its neutral aren't touched. BlindEval's screen rows use it too.
    static func stage2Counted(_ score: Double, marqo: Double?) -> (score: Double, note: String) {
        let cuts = effectiveThresholds
        return Stage2Rules.explicit(
            score, marqo: marqo, floor: stage2ExplicitMarqoFloor, urgentNeedsBoth: developerStage2UrgentNeedsBoth,
            digest: cuts.digest, urgent: cuts.urgent
        )
    }

    /// The rule's state for the log: its cut-off (`0.95`), or `off`.
    static func neutralRuleState(on: Bool, from cutOff: Double) -> String {
        on ? String(format: "%.2f", cutOff) : "off"
    }

    /// Safari: the score from which the closer look counts (0 to 1, default 0.15):
    /// Marqo's on the whole image with `developerSafariCloserLookGateWhole`, else
    /// the explicit image score (its best crop). The tuning's `safari.closerLookGate`.
    static var developerSafariCloserLookGate: Double {
        get {
            let stored = (defaults.object(forKey: CaptureDefaultsKeys.developerSafariCloserLookGate) as? Double)
                .flatMap { (0...1).contains($0) ? $0 : nil }
            return stored ?? remoteTuning.safari?.closerLookGate ?? defaultSafariCloserLookGate
        }
        set {
            if newValue != developerSafariCloserLookGate {
                CaptureLog.line("developer-safari-closer-look-gate \(String(format: "%.2f", newValue))")
            }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerSafariCloserLookGate)
        }
    }

    /// Safari: the compute units Freepik loads with, "cpu" (the default: iOS 27
    /// counts Neural Engine memory against the process) or "all". The tuning's
    /// `safari.closerLookUnits`.
    static var developerSafariCloserLookUnits: String {
        get {
            let stored = defaults.string(forKey: CaptureDefaultsKeys.developerSafariCloserLookUnits)
                .flatMap { RemoteTuning.closerLookUnits.contains($0) ? $0 : nil }
            return stored ?? remoteTuning.safari?.closerLookUnits ?? "cpu"
        }
        set {
            if newValue != developerSafariCloserLookUnits { CaptureLog.line("developer-safari-closer-look-units \(newValue)") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerSafariCloserLookUnits)
        }
    }

    /// Safari: Freepik is freed after each closer look. Off by default: it
    /// stays loaded while the handler process lives. The tuning's `safari.closerLookRelease`.
    static var developerSafariCloserLookRelease: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariCloserLookRelease) ?? remoteTuning.safari?.closerLookRelease ?? false }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariCloserLookRelease, "developer-safari-closer-look-release") }
    }

    /// Safari: the closer look's gate compares Marqo's score on the whole image
    /// (the explicit image score when Marqo didn't run), not its best crop, so
    /// tiles send Freepik nothing. On by default (1.6.8, Nov 12: a Marqo tile at
    /// 0.43–0.79 sent a sand video to Freepik with the whole image at
    /// 0.07–0.14). The tuning's `safari.closerLookGateWhole`.
    /// Safari: Freepik's verdict at Urgent counts as Urgent only when Marqo's
    /// best square (the explicit image score's when Marqo didn't run) reaches
    /// the level's concerning cut-off; otherwise it stops just under Urgent, so
    /// it's concerning and needs its second look. On by default (1.7.0, Nov 16,
    /// field testing: a lone Freepik frame at 0.89 with Marqo at 0.11 was
    /// reported). The tuning's `safari.urgentNeedsBoth`; Windows has the same rule.
    static var developerSafariUrgentNeedsBoth: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariUrgentNeedsBoth) ?? remoteTuning.safari?.urgentNeedsBoth ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariUrgentNeedsBoth, "developer-safari-urgent-needs-both") }
    }

    static var developerSafariCloserLookGateWhole: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariCloserLookGateWhole) ?? remoteTuning.safari?.closerLookGateWhole ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariCloserLookGateWhole, "developer-safari-closer-look-gate-whole") }
    }

    /// Safari: Vision's swimsuit label takes its support (`swimsuitLabel`) from
    /// the add-on's outputs on the whole image, not its best crop. On by default
    /// (1.6.8, Nov 12: a tile's 0.45 backed the label on a clothed photo whose
    /// whole image gave 0.12). Screen share keeps the best crop. The tuning's
    /// `safari.labelSupportWhole`.
    static var developerSafariLabelSupportWhole: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariLabelSupportWhole) ?? remoteTuning.safari?.labelSupportWhole ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariLabelSupportWhole, "developer-safari-label-support-whole") }
    }

    /// Safari: the soulair-vision add-on's own outputs (`visionScore`) count from
    /// the whole image, not its best crop. On by default (1.6.8, Nov 14: three
    /// false alerts at 0.62–0.65 on a tile with the whole image at 0.02–0.11,
    /// field testing). Screen share keeps the best crop. The tuning's
    /// `safari.addOnWhole`.
    static var developerSafariAddOnWhole: Bool {
        get { bool(CaptureDefaultsKeys.developerSafariAddOnWhole) ?? remoteTuning.safari?.addOnWhole ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerSafariAddOnWhole, "developer-safari-add-on-whole") }
    }

    /// 1.7.7 (field testing): a listed word in text (Safari's page text, a word read
    /// in an image or on screen) counts only in the address's domain, an explicit
    /// word in a search, or with an image's support (`KeywordMatch.support`); without
    /// it the word is logged (`kw=~porn`) and nothing is sent. Off: an explicit word
    /// counts on its own, as before. Every channel; the tuning's `keywords.needSupport`,
    /// which Windows reads too.
    static var keywordsNeedSupport: Bool {
        get { bool(CaptureDefaultsKeys.developerKeywordsNeedSupport) ?? remoteTuning.keywords?.needSupport ?? true }
        set { setLogged(newValue, CaptureDefaultsKeys.developerKeywordsNeedSupport, "developer-keywords-need-support") }
    }

    private static func bool(_ key: String) -> Bool? {
        defaults.object(forKey: key) as? Bool
    }

    /// A stored number from 0 to 1; nil when none is stored or it's out of range.
    private static func unit(_ key: String) -> Double? {
        (defaults.object(forKey: key) as? Double).flatMap { (0...1).contains($0) ? $0 : nil }
    }

    private static func explicit(_ key: String, remote: String?, otherwise: ExplicitScore) -> ExplicitScore {
        defaults.string(forKey: key).flatMap(ExplicitScore.init(rawValue:))
            ?? remote.flatMap(ExplicitScore.init(rawValue:))
            ?? otherwise
    }

    private static func setLogged(_ value: Bool, _ key: String, _ line: String) {
        if bool(key) != value { CaptureLog.line("\(line) \(value ? 1 : 0)") }
        defaults.set(value, forKey: key)
    }

    private static func setLogged(_ value: Double, _ key: String, _ line: String) {
        if (defaults.object(forKey: key) as? Double) != value { CaptureLog.line("\(line) \(String(format: "%.2f", value))") }
        defaults.set(value, forKey: key)
    }

    private static func setLogged(_ value: ExplicitScore, _ key: String, _ line: String) {
        if defaults.string(forKey: key) != value.rawValue { CaptureLog.line("\(line) \(value.rawValue)") }
        defaults.set(value.rawValue, forKey: key)
    }

    /// Settings → Developer → Reset tuning: every detection-tuning setting back
    /// to its default. The model, its download setting and test mode stay.
    static func resetDeveloperTuning() {
        let keys = [
            CaptureDefaultsKeys.developerThresholds, CaptureDefaultsKeys.developerEpisodeWindow,
            CaptureDefaultsKeys.developerStage2Mode, CaptureDefaultsKeys.developerFineGrid,
            CaptureDefaultsKeys.developerSuggestiveWeight, CaptureDefaultsKeys.developerStage2TwoCrops,
            CaptureDefaultsKeys.developerSampleInterval, CaptureDefaultsKeys.developerStage2NeuralEngineOnly,
            CaptureDefaultsKeys.developerStillRecheck,
            CaptureDefaultsKeys.developerStage2Model, CaptureDefaultsKeys.developerStage1Crops,
            CaptureDefaultsKeys.developerUrgentNeedsTwo, CaptureDefaultsKeys.developerReviewNeedsTwo,
            CaptureDefaultsKeys.developerNextCaptureConfirms,
            CaptureDefaultsKeys.developerSoulairVision, CaptureDefaultsKeys.developerSoulairVisionSafari,
            CaptureDefaultsKeys.developerNSFWModel, CaptureDefaultsKeys.developerSensitive,
            CaptureDefaultsKeys.developerExplicit, CaptureDefaultsKeys.developerSafariTiles,
            CaptureDefaultsKeys.developerSafariNSFWModel, CaptureDefaultsKeys.developerSafariSensitive,
            CaptureDefaultsKeys.developerSafariExplicit,
            CaptureDefaultsKeys.developerSafariUrgentNeedsTwo, CaptureDefaultsKeys.developerSafariReviewNeedsTwo,
            CaptureDefaultsKeys.developerSafariCloserLook, CaptureDefaultsKeys.developerSafariCloserLookGate,
            CaptureDefaultsKeys.developerSafariCloserLookUnits, CaptureDefaultsKeys.developerSafariCloserLookRelease,
            CaptureDefaultsKeys.developerSafariCloserLookGateWhole, CaptureDefaultsKeys.developerSafariLabelSupportWhole,
            CaptureDefaultsKeys.developerSafariAddOnWhole, CaptureDefaultsKeys.developerSafariUrgentNeedsBoth,
            CaptureDefaultsKeys.developerSafariNeutralOverrules, CaptureDefaultsKeys.developerSafariNeutralOverrulesFrom,
            CaptureDefaultsKeys.developerSafariCloserLookLogUnder,
            CaptureDefaultsKeys.developerStage2NeutralOverrules, CaptureDefaultsKeys.developerStage2NeutralOverrulesFrom,
            CaptureDefaultsKeys.developerKeywordsNeedSupport, CaptureDefaultsKeys.developerStage2ExplicitNeedsMarqo,
            CaptureDefaultsKeys.developerStage2UrgentNeedsBoth, CaptureDefaultsKeys.developerStage2LowCounts,
            CaptureDefaultsKeys.developerStage2SkipUnderFloor, CaptureDefaultsKeys.developerStage1NeuralEngineOnly,
            CaptureDefaultsKeys.developerHeadVeto, CaptureDefaultsKeys.developerHeadUnderFloor,
        ]
        for key in keys {
            defaults.removeObject(forKey: key)
        }
        CaptureLog.line("developer-tuning-reset")
    }

    /// Settings → Developer: how often a still screen is scored again; nil
    /// means the server's tuning or `CaptureSampling.stillRecheckSeconds`. 0 never.
    static var developerStillRecheck: TimeInterval? {
        get { defaults.object(forKey: CaptureDefaultsKeys.developerStillRecheck) as? Double }
        set {
            if newValue != developerStillRecheck { CaptureLog.line("developer-still-recheck \(newValue.map { "\(Int($0))s" } ?? "default")") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerStillRecheck)
        }
    }

    /// Whether this process is sharing the screen. Reliable in the app
    /// process: a fresh launch (an App Intent, say) resets it to idle in
    /// `ScreenCaptureManager.init`.
    static var isSharing: Bool {
        broadcastState == "active"
    }

    static var stillRecheckSeconds: TimeInterval {
        developerStillRecheck ?? remoteTuning.stillRecheckSeconds ?? CaptureSampling.stillRecheckSeconds
    }

    /// Seconds between sampled frames; nil means `CaptureSampling.intervalSeconds`.
    static var developerSampleInterval: TimeInterval? {
        get { defaults.object(forKey: CaptureDefaultsKeys.developerSampleInterval) as? Double }
        set {
            if newValue != developerSampleInterval { CaptureLog.line("developer-sample-interval \(newValue.map { "\(Int($0))s" } ?? "default")") }
            defaults.set(newValue, forKey: CaptureDefaultsKeys.developerSampleInterval)
        }
    }

    static var sampleIntervalSeconds: TimeInterval {
        developerSampleInterval ?? remoteTuning.sampleIntervalSeconds ?? CaptureSampling.intervalSeconds
    }

    /// What the detector should compare scores against right now: the
    /// Developer override, else the user's level (the preset pair the server
    /// stores for them) at the cut-offs the server's tuning gives it, else the
    /// server's pair itself (a custom one).
    static var effectiveThresholds: Thresholds {
        if let developerThresholds { return developerThresholds }
        guard let level = thresholds.level else { return thresholds }
        var cutOffs = level.scoring
        if let tuned = remoteTuning.level(level), let digest = tuned.digest, let urgent = tuned.urgent {
            cutOffs = Thresholds(digest: digest, urgent: urgent)
        }
        return cutOffs
    }

    /// The suggestive signal (swimwear, scant clothing) as a score on
    /// `effectiveThresholds`' scale; 0 on Low, on custom cut-offs and while
    /// the Developer override is on.
    static func suggestiveScore(_ signal: Double) -> Double {
        guard developerThresholds == nil, let level = thresholds.level else { return 0 }
        var levelCuts = level.suggestive
        if let tuned = remoteTuning.level(level), let digest = tuned.suggestiveDigest, let urgent = tuned.suggestiveUrgent {
            levelCuts = (digest: digest, urgent: urgent)
        }
        guard let cuts = levelCuts else { return 0 }
        return effectiveThresholds.suggestiveScore(signal, cuts: cuts)
    }

    /// Vision's swimsuit label as it counts (Nov 7): only when the soulair-vision
    /// add-on's swimwear or underwear output gives it some support, at least
    /// `swimsuitLabelSupport` (the tuning's `stage1.swimsuitLabelSupport` can
    /// move it; 0 lets the label count alone). In the Nov 7 Safari eval (round 2
    /// add-on) the label alone flagged 16% of photos of men in swim shorts on
    /// High; at 0.20, 8%, for 94% → 89% of women's swimwear (0.30 cost 11 points
    /// for 7%). Without the add-on's outputs (off, or not downloaded yet) the
    /// label counts alone, as before.
    static func swimsuitLabel(_ swimwear: Double, vision: [Double]?) -> Double {
        guard let vision, vision.count >= 2 else { return swimwear }
        let support = remoteTuning.stage1?.swimsuitLabelSupport ?? swimsuitLabelSupport
        return max(vision[0], vision[1]) >= support ? swimwear : 0
    }

    static let swimsuitLabelSupport = 0.20

    /// The add-on's outputs Safari passes `swimsuitLabel` as `vision:`: with
    /// `whole` (`developerSafariLabelSupportWhole`) the whole image's, or its
    /// best crop's when the whole image's run is missing; else the best crop's,
    /// as screen share does.
    static func safariLabelSupport(_ signals: DetectionSignals, whole: Bool) -> [Double]? {
        whole ? (signals.soulairVisionWhole ?? signals.soulairVision) : signals.soulairVision
    }

    /// The add-on's outputs Safari scores (`visionScore`, `vision`): with `whole`
    /// (`developerSafariAddOnWhole`) the whole image's, or its best crop's when
    /// the whole image's run is missing; else the best crop's, as screen share does.
    static func safariAddOn(_ signals: DetectionSignals, whole: Bool) -> [Double]? {
        whole ? (signals.soulairVisionWhole ?? signals.soulairVision) : signals.soulairVision
    }

    /// The soulair-vision add-on's [swimwear, underwear, revealing] as a score
    /// on `effectiveThresholds`' scale, as on Windows (`Cuts::score_with`):
    /// swimwear and underwear on Medium and High through the add-on's own
    /// cut-offs (the tuning's `soulairVisionDigest` / `soulairVisionUrgent`
    /// can move them), revealing on High only through its own higher pair
    /// (`soulairVisionRevealingDigest` / `...Urgent`). 0 on Low, on custom
    /// cut-offs, while the Developer override is on, or without outputs.
    static func visionScore(_ outputs: [Double]?) -> Double {
        vision(outputs).score
    }

    /// `visionScore`, and the kind of the output that decided it (swimwear,
    /// underwear or revealing) for the reports; nil when nothing counted.
    static func vision(_ outputs: [Double]?) -> (score: Double, kind: String?) {
        guard let outputs, outputs.count >= 3, developerThresholds == nil, let level = thresholds.level,
              var cuts = level.vision else { return (0, nil) }
        let tuned = remoteTuning.level(level)
        if let digest = tuned?.soulairVisionDigest, let urgent = tuned?.soulairVisionUrgent {
            cuts = (digest: digest, urgent: urgent)
        }
        var revealingCuts = level.revealing
        if revealingCuts != nil, let digest = tuned?.soulairVisionRevealingDigest, let urgent = tuned?.soulairVisionRevealingUrgent {
            revealingCuts = (digest: digest, urgent: urgent)
        }
        let scale = effectiveThresholds
        let scored: [(Double, String)] = [
            (scale.suggestiveScore(outputs[0], cuts: cuts), "swimwear"),
            (scale.suggestiveScore(outputs[1], cuts: cuts), "underwear"),
            (revealingCuts.map { scale.suggestiveScore(outputs[2], cuts: $0) } ?? 0, "revealing"),
        ]
        guard let best = scored.max(by: { $0.0 < $1.0 }), best.0 > 0 else { return (0, nil) }
        return (score: best.0, kind: best.1)
    }

    static var episodeWindowSeconds: TimeInterval {
        developerEpisodeWindowSeconds ?? remoteTuning.episodeWindowSeconds ?? EpisodeTracker.defaultWindowSeconds
    }

    /// Sunshine Shield's quiet time after it's closed (`shieldWindowMinutes`, 0 to 120; 5 minutes when the tuning says
    /// nothing or something out of range, as Windows).
    static var shieldWindowSeconds: TimeInterval {
        guard let minutes = remoteTuning.shieldWindowMinutes, (0...120).contains(minutes) else { return 5 * 60 }
        return minutes * 60
    }

    // MARK: - Remote tuning (GET /v1/config)

    private static let remoteTuningLock = NSLock()
    /// The decoded tuning and the ETag it was decoded for. The getters above
    /// run several times a frame, so it's decoded once per stored version,
    /// in each process (the Safari handler sees a new one on its next read).
    private static var remoteTuningCache: (etag: String?, tuning: RemoteTuning)?

    /// The server's tuning as last synced, validated; empty when there is none.
    static var remoteTuning: RemoteTuning {
        let etag = defaults.string(forKey: CaptureDefaultsKeys.remoteTuningETag)
        remoteTuningLock.lock()
        defer { remoteTuningLock.unlock() }
        if let cached = remoteTuningCache, cached.etag == etag {
            return cached.tuning
        }
        let tuning = defaults.data(forKey: CaptureDefaultsKeys.remoteTuningData)
            .flatMap { try? JSONDecoder().decode(RemoteTuning.self, from: $0) }?
            .validated() ?? RemoteTuning()
        remoteTuningCache = (etag, tuning)
        return tuning
    }

    /// The tuning JSON as the server sent it, for the Developer card.
    static var remoteTuningJSON: String? {
        defaults.data(forKey: CaptureDefaultsKeys.remoteTuningData).flatMap { String(data: $0, encoding: .utf8) }
    }

    static var remoteTuningETag: String? {
        defaults.string(forKey: CaptureDefaultsKeys.remoteTuningETag)
    }

    static var remoteTuningSyncedAt: Date? {
        get { defaults.object(forKey: CaptureDefaultsKeys.remoteTuningSyncedAt) as? Date }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.remoteTuningSyncedAt) }
    }

    /// Keeps a newly fetched tuning when it decodes; returns whether it did.
    /// One that doesn't decode leaves the last good one in force.
    @discardableResult
    static func storeRemoteTuning(_ data: Data, etag: String?) -> Bool {
        guard (try? JSONDecoder().decode(RemoteTuning.self, from: data)) != nil else { return false }
        defaults.set(data, forKey: CaptureDefaultsKeys.remoteTuningData)
        // A missing ETag still has to change the key, or the cache wouldn't notice.
        defaults.set(etag ?? UUID().uuidString, forKey: CaptureDefaultsKeys.remoteTuningETag)
        return true
    }

    /// The server has no tuning (404): built-in defaults apply again.
    static func clearRemoteTuning() {
        defaults.removeObject(forKey: CaptureDefaultsKeys.remoteTuningData)
        defaults.removeObject(forKey: CaptureDefaultsKeys.remoteTuningETag)
    }

    /// The latest scored frame, image or page, for the Developer card:
    /// local time, the channel and the scores. Scores only, no content.
    static var lastScoreLine: String? {
        get { defaults.string(forKey: CaptureDefaultsKeys.lastScoreLine) }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.lastScoreLine) }
    }

    static func noteScore(channel: String, _ summary: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        lastScoreLine = "\(formatter.string(from: Date())) \(channel) \(summary)"
    }

    /// Detector load summary for Diagnostics, e.g. `nsfw=loaded classifier=12 keywords=11`.
    static var modelStatus: String? {
        get { defaults.string(forKey: CaptureDefaultsKeys.modelStatus) }
        set { defaults.set(newValue, forKey: CaptureDefaultsKeys.modelStatus) }
    }
}
