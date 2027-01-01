import SwiftUI

/// Settings → Developer (debug builds, and accounts the server marks
/// `developer`): what the detector is doing now, the detection-tuning
/// settings, the stage 2 model and a few tools. Tuning is local only: nothing
/// here reaches the server or partners, except Send report now. Test mode
/// moved to Settings in 1.7.13, so App Review can try it.
struct DeveloperView: View {
    @Environment(AuthSession.self) private var auth
    @Environment(ScreenCaptureManager.self) private var manager
    @Environment(SyncQueue.self) private var syncQueue
    @Environment(OnboardingFlow.self) private var flow

    /// Bumped by Reset tuning so the tuning cards read their settings again.
    @State private var tuningID = 0
    @State private var confirmTuningReset = false
    @State private var confirmReset = false
    @State private var resetBusy = false
    @State private var reportSending = false
    @State private var reportResult: String?
    @State private var uploadFlagged = CaptureDefaults.developerUploadFlagged
    @State private var headVeto = CaptureDefaults.developerHeadVeto
    @State private var headUnderFloor = CaptureDefaults.developerHeadUnderFloor

    private var large = LargeScreen()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NowCard()
                ServerTuningCard(onSynced: { tuningID += 1 })
                Group {
                    ScreenShareDevCard()
                    SafariDevCard()
                    CutOffsCard()
                }
                .id(tuningID)
                AskFirstCard()
                LockTestsCard()
                ModelCard()
                toolsCard
            }
            .padding(large.isOn ? 40 : 24)
            .readableColumn(680)
        }
        .sunScreen()
        .navigationTitle("Developer")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Tools

    private var toolsCard: some View {
        DevCard(title: "Tools", systemImage: "wrench.and.screwdriver") {
            DevSetting(note: "Sends each capture that reaches Concerning, from screen share or Safari, with its scores to your server's private store, for checking false alarms. At most one every 10 seconds. Only developer accounts.") {
                Toggle("Upload flagged captures", isOn: $uploadFlagged)
                    .onChange(of: uploadFlagged) { _, value in
                        CaptureDefaults.developerUploadFlagged = value
                    }
            }
            DevSetting(note: "The head reads what Freepik saw and says whether it agrees with a flag. Off, it only writes its verdict in the log and the uploads; on, a flag it disagrees with isn't reported, from screen share or Safari (Medium and High). Head: \(CaptureDefaults.headStatus(safari: false)). Default: off.") {
                Toggle("Head can drop flags", isOn: $headVeto)
                    .onChange(of: headVeto) { _, value in
                        if value != CaptureDefaults.developerHeadVeto {
                            CaptureDefaults.developerHeadVeto = value
                        }
                    }
            }
            DevSetting(note: "Where Marqo is under its floor and the closer look is skipped, Freepik and the head look anyway from Marqo 0.15, only for the log and the uploads. Reports don't change. More battery. Default: off.") {
                Toggle("Head under Marqo's floor", isOn: $headUnderFloor)
                    .onChange(of: headUnderFloor) { _, value in
                        if value != CaptureDefaults.developerHeadUnderFloor {
                            CaptureDefaults.developerHeadUnderFloor = value
                        }
                    }
            }
            DevSetting(note: reportResult ?? "Sends your partners the report now instead of at its time. Once every 10 minutes.") {
                Button(reportSending ? "Sending…" : "Send report now", action: sendReportNow)
                    .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                    .disabled(reportSending || auth.api == nil)
            }
            DevSetting(note: "Everything under Screen share, Safari and Reporting goes back to the server's tuning, or the built-in default where it sets nothing.") {
                Button("Reset tuning") {
                    confirmTuningReset = true
                }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .confirmationDialog("Reset tuning?", isPresented: $confirmTuningReset, titleVisibility: .visible) {
                    Button("Reset tuning", role: .destructive, action: resetTuning)
                    Button("Cancel", role: .cancel) {}
                }
            }
            DevSetting(note: "Shows onboarding's pages again, from the first. You stay signed in, and nothing is cleared.") {
                Button("See onboarding again") {
                    CaptureDefaults.safariSetupStartedAt = nil
                    CoveredApps.shortcut = nil
                    flow.showsAgain = true
                }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
            }
            DevSetting(note: "Signs out and clears this device's Sunshine data, back to the welcome screen.") {
                Button("Reset onboarding") {
                    confirmReset = true
                }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .disabled(resetBusy)
                .confirmationDialog("Reset Sunshine?", isPresented: $confirmReset, titleVisibility: .visible) {
                    Button("Reset", role: .destructive, action: resetOnboarding)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("You'll be signed out, and your partners will be told.")
                }
            }
        }
    }

    private func sendReportNow() {
        guard let api = auth.api else { return }
        reportSending = true
        reportResult = nil
        Task {
            do {
                try await api.sendReportNow()
                reportResult = "Report sent"
            } catch APIError.http(409, _) {
                reportResult = "No confirmed partner yet"
            } catch APIError.http(429, _) {
                reportResult = "Wait 10 minutes after the last report"
            } catch {
                reportResult = "Couldn't send. Try again."
            }
            reportSending = false
        }
    }

    private func resetTuning() {
        CaptureDefaults.resetDeveloperTuning()
        manager.stage2SettingsChanged()
        tuningID += 1
    }

    private func resetOnboarding() {
        resetBusy = true
        Task {
            await SignOutFlow.run(manager: manager, auth: auth, syncQueue: syncQueue, reset: true)
            resetBusy = false
        }
    }
}

// MARK: - Now

/// Memory and the latest scored frame, every 2 s.
private struct NowCard: View {
    var body: some View {
        DevCard(title: "Now", systemImage: "waveform.path.ecg") {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                VStack(alignment: .leading, spacing: 14) {
                    DevSetting(note: "This app's memory footprint, the number iOS weighs when it frees memory.") {
                        DevValueRow(label: "Memory", value: "\(Int(ProcessStats.sample().footprintMB)) MB")
                    }
                    DevReadout(title: "Last scored", text: CaptureDefaults.lastScoreLine ?? "Nothing scored yet.")
                }
            }
        }
    }
}

// MARK: - Server tuning

/// The tuning the server broadcasts (`GET /v1/config`): when it was last
/// asked, which version is in force, and the JSON itself.
private struct ServerTuningCard: View {
    /// Re-reads the tuning cards, whose values may have come from the server.
    let onSynced: () -> Void
    @Environment(AuthSession.self) private var auth
    @Environment(ScreenCaptureManager.self) private var manager
    @State private var state: String?
    @State private var syncing = false
    @State private var showsJSON = false

    var body: some View {
        DevCard(title: "Server tuning", systemImage: "arrow.triangle.2.circlepath") {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    DevValueRow(label: "Version", value: CaptureDefaults.remoteTuning.version ?? (CaptureDefaults.remoteTuningJSON == nil ? "none" : "unnamed"))
                    DevValueRow(label: "Last asked", value: CaptureDefaults.remoteTuningSyncedAt.map { $0.formatted(date: .omitted, time: .standard) } ?? "never")
                }
            }
            DevSetting(note: state ?? "The server's tuning sets this device's defaults for everything under Detection pipeline and Cut-offs and episodes, the levels' cut-offs and the keyword lists. A setting changed here wins over it until Reset tuning. Asked once each time the app opens.") {
                Button(syncing ? "Asking…" : "Sync now", action: syncNow)
                    .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                    .disabled(syncing || auth.api == nil)
            }
            if let json = CaptureDefaults.remoteTuningJSON {
                DisclosureGroup("Show the JSON", isExpanded: $showsJSON) {
                    Text(json)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.top, 6)
                }
                .font(.footnote)
            }
        }
    }

    private func syncNow() {
        guard let api = auth.api else { return }
        syncing = true
        Task {
            state = await TuningSync.sync(using: api, manager: manager)
            syncing = false
            onSynced()
        }
    }
}

// MARK: - Screen share

/// What screen share runs on each sampled frame, in the order it runs:
/// stage 1's models and crops, stage 2's closer look, then the flags that
/// decide what's reported.
private struct ScreenShareDevCard: View {
    @Environment(ScreenCaptureManager.self) private var manager
    @Environment(AuthSession.self) private var auth

    @State private var mode = CaptureDefaults.developerStage2Mode
    @State private var model = CaptureDefaults.developerStage2Model
    @State private var stage1Crops = CaptureDefaults.developerStage1Crops
    @State private var twoCrops = CaptureDefaults.developerStage2TwoCrops
    @State private var neuralEngineOnly = CaptureDefaults.developerStage2NeuralEngineOnly
    @State private var suggestiveWeight = CaptureDefaults.developerSuggestiveWeight
    @State private var fineGrid = CaptureDefaults.developerFineGrid
    @State private var sampleInterval = CaptureDefaults.sampleIntervalSeconds
    @State private var stillRecheck = CaptureDefaults.stillRecheckSeconds
    @State private var nsfwModel = CaptureDefaults.developerNSFWModel
    @State private var soulairVision = CaptureDefaults.developerSoulairVision
    @State private var explicit = CaptureDefaults.developerExplicit
    @State private var sensitive = CaptureDefaults.developerSensitive
    @State private var urgentNeedsTwo = CaptureDefaults.developerUrgentNeedsTwo
    @State private var reviewNeedsTwo = CaptureDefaults.developerReviewNeedsTwo
    @State private var nextCaptureConfirms = CaptureDefaults.developerNextCaptureConfirms
    @State private var neutralOverrules = CaptureDefaults.developerStage2NeutralOverrules
    @State private var explicitNeedsMarqo = CaptureDefaults.developerStage2ExplicitNeedsMarqo
    @State private var stage2UrgentNeedsBoth = CaptureDefaults.developerStage2UrgentNeedsBoth
    @State private var lowCounts = CaptureDefaults.developerStage2LowCounts
    @State private var neutralOverrulesFrom = CaptureDefaults.developerStage2NeutralOverrulesFrom

    var body: some View {
        DevCard(title: "Screen share", systemImage: "rectangle.on.rectangle") {
            stage1Section
            Divider()
            stage2Section
            Divider()
            flagsSection
        }
        .onChange(of: mode) { _, value in
            CaptureDefaults.developerStage2Mode = value
            manager.stage2SettingsChanged()
        }
        .onChange(of: model) { _, value in
            CaptureDefaults.developerStage2Model = value
            manager.stage2SettingsChanged()
            // Fetches it if this device doesn't have it yet; says "ready" if it does.
            if let api = auth.api {
                Task { await Stage2ModelStore.shared.update(value, using: api) }
            }
        }
        .onChange(of: stage1Crops) { _, value in
            CaptureDefaults.developerStage1Crops = value
        }
        .onChange(of: twoCrops) { _, value in
            CaptureDefaults.developerStage2TwoCrops = value
        }
        .onChange(of: neuralEngineOnly) { _, value in
            CaptureDefaults.developerStage2NeuralEngineOnly = value
            manager.stage2SettingsChanged()
        }
        .onChange(of: suggestiveWeight) { _, value in
            CaptureDefaults.developerSuggestiveWeight = (value * 100).rounded() / 100
        }
        .onChange(of: fineGrid) { _, value in
            CaptureDefaults.developerFineGrid = value
        }
        .onChange(of: sampleInterval) { _, value in
            CaptureDefaults.developerSampleInterval = value
        }
        .onChange(of: stillRecheck) { _, value in
            CaptureDefaults.developerStillRecheck = value
        }
        .onChange(of: nsfwModel) { _, value in
            CaptureDefaults.developerNSFWModel = value
        }
        .onChange(of: soulairVision) { _, value in
            CaptureDefaults.developerSoulairVision = value
            // Fetches it if this device doesn't have it yet; says "ready" if it does.
            if value, let api = auth.api {
                Task { await Stage2ModelStore.shared.update(.soulairVision, using: api) }
            }
        }
        .onChange(of: explicit) { _, value in
            CaptureDefaults.developerExplicit = value
        }
        .onChange(of: sensitive) { _, value in
            CaptureDefaults.developerSensitive = value
        }
        .onChange(of: urgentNeedsTwo) { _, value in
            CaptureDefaults.developerUrgentNeedsTwo = value
        }
        .onChange(of: reviewNeedsTwo) { _, value in
            CaptureDefaults.developerReviewNeedsTwo = value
        }
        .onChange(of: nextCaptureConfirms) { _, value in
            CaptureDefaults.developerNextCaptureConfirms = value
        }
        .onChange(of: neutralOverrules) { _, value in
            CaptureDefaults.developerStage2NeutralOverrules = value
        }
        .onChange(of: neutralOverrulesFrom) { _, value in
            CaptureDefaults.developerStage2NeutralOverrulesFrom = (value * 100).rounded() / 100
        }
        .onChange(of: explicitNeedsMarqo) { _, value in
            CaptureDefaults.developerStage2ExplicitNeedsMarqo = value
        }
        .onChange(of: stage2UrgentNeedsBoth) { _, value in
            CaptureDefaults.developerStage2UrgentNeedsBoth = value
        }
        .onChange(of: lowCounts) { _, value in
            CaptureDefaults.developerStage2LowCounts = value
        }
    }

    /// The crops, the image models and the Marqo check.
    @ViewBuilder private var stage1Section: some View {
        DevHeading("Stage 1")
        DevSetting(note: Self.cropsNote(stage1Crops)) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Looks at")
                Picker("Looks at", selection: $stage1Crops) {
                    Text("Tiles").tag("tiles")
                    Text("Pictures").tag("pictures")
                }
                .pickerStyle(.segmented)
            }
        }
        if mode != "freepik" && stage1Crops == "tiles" {
            DevSetting(note: "On large screens, also classifies a 3×2 grid of half-size tiles. About 130 ms more a frame on an iPad. Default: off.") {
                Toggle("Fine tile grid", isOn: $fineGrid)
                    .tint(Theme.sage)
            }
        }
        DevSetting(note: "The built-in NSFW model (lovoo) on the frame and its crops. Default: off, as in Safari.") {
            Toggle("NSFW model", isOn: $nsfwModel)
                .tint(Theme.sage)
        }
        DevSetting(note: "The Sunshine vision add-on on the same crops, counting on Medium and High at its own cut-offs (concerning 0.60, urgent 0.80; revealing clothes on High only, from 0.75 and 0.90; the server's tuning can move them). Its run also gives the Marqo check. Off, it doesn't run at all. Its model downloads from your server. Default: on.") {
            Toggle("Sunshine vision add-on", isOn: $soulairVision)
                .tint(Theme.sage)
        }
        DevSetting(note: Self.explicitNote + " Stage 2 replaces it whenever it runs. Default: Marqo, as in Safari.") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Marqo check")
                Picker("Marqo check", selection: $explicit) {
                    ForEach(ExplicitScore.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        DevSetting(note: "Apple's Sensitive Content Analysis on the frame and its big tiles: nudity counts at 0.95 when the explicit score that counts (stage 2's) is 0.30 or more, as in Safari. Only with Sensitive Content Warning on in Settings. Default: on.") {
            Toggle("Apple's nudity check", isOn: $sensitive)
                .tint(Theme.sage)
        }
    }

    /// The closer look.
    @ViewBuilder private var stage2Section: some View {
        DevHeading("Stage 2")
        DevSetting(note: Self.modeNote(mode)) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Closer look")
                Picker("Closer look", selection: $mode) {
                    Text("Off").tag("off")
                    Text("Flags").tag("flags")
                    Text("Every").tag("always")
                    // Stored as "freepik", its name from when Freepik was the only model.
                    Text("Only").tag("freepik")
                }
                .pickerStyle(.segmented)
            }
        }
        if mode != "off" {
            DevSetting(note: Self.modelNote(model)) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Model")
                    Picker("Model", selection: $model) {
                        ForEach(Stage2Model.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        if mode == "flags" || mode == "always" {
            DevSetting(note: "Also scores the big tile around the best one and keeps the higher score. About 95 ms more a frame on an iPad. Default: off.") {
                Toggle("Two crops", isOn: $twoCrops)
                    .tint(Theme.sage)
            }
        }
        if mode != "off" {
            DevSetting(note: "Runs the model on the Neural Engine and CPU, without the GPU, which may save memory. A layer the Neural Engine can't run goes to the CPU. The model reloads. Default: off.") {
                Toggle("Neural Engine only", isOn: $neuralEngineOnly)
                    .tint(Theme.sage)
            }
            DevSetting(note: "How much the model's \"low\" (suggestive) class counts: 0 ignores it, 1 counts it like explicit content. Default: 0.") {
                Stepper(value: $suggestiveWeight, in: 0...1, step: 0.05) {
                    DevValueRow(label: "Suggestive weight", value: DetectionSignals.format(suggestiveWeight))
                }
            }
        }
        if mode != "off" && model.id == Stage2Model.freepik.id {
            DevSetting(note: "The Sunshine vision add-on and Vision's swimsuit label count for nothing when Freepik calls the crop they peaked on neutral with at least the probability below. Freepik looks at that crop if it hasn't this frame. Without a verdict from it on the frame, they count as before. Freepik only. Default: on.") {
                Toggle("Freepik's neutral overrules", isOn: $neutralOverrules)
                    .tint(Theme.sage)
            }
            if neutralOverrules {
                DevSetting(note: "Freepik's P(neutral) from which it overrules them. Default: \(DetectionSignals.format(CaptureDefaults.defaultNeutralOverrulesFrom)).") {
                    Stepper(value: $neutralOverrulesFrom, in: 0.5...1, step: 0.01) {
                        DevValueRow(label: "Neutral from", value: DetectionSignals.format(neutralOverrulesFrom))
                    }
                }
            }
        }
        if mode == "flags" || mode == "always" {
            DevSetting(note: "The closer look's explicit score counts only when Marqo's best tile reaches \(DetectionSignals.format(CaptureDefaults.stage2ExplicitMarqoFloor ?? CaptureDefaults.defaultStage2ExplicitMarqoFloor)), as in Safari. Its swimwear class and its neutral count as before. Default: on.") {
                Toggle("Explicit needs Marqo", isOn: $explicitNeedsMarqo)
                    .tint(Theme.sage)
            }
            DevSetting(note: "The closer look at Urgent counts as Urgent only when Marqo reaches Concerning on the same crop; otherwise it's reported as concerning. As in Safari. Default: on.") {
                Toggle("Urgent needs both", isOn: $stage2UrgentNeedsBoth)
                    .tint(Theme.sage)
            }
        }
        if mode != "off" {
            DevSetting(note: "The closer look's suggestive class counts as swimwear through the level's swimwear cut-offs. Off, swimwear counts through Vision's swimsuit label and the add-on alone, as in Safari. Default: off.") {
                Toggle("Closer look's swimwear class", isOn: $lowCounts)
                    .tint(Theme.sage)
            }
        }
    }

    /// Sampling, and which captures are reported.
    @ViewBuilder private var flagsSection: some View {
        DevHeading("Flags")
        DevSetting(note: "Time between sampled frames. A serious thermal state or Low Power Mode makes it 2.5 times longer and gives stage 2 one crop. Default: \(Int(CaptureSampling.intervalSeconds)) s.") {
            Stepper(value: $sampleInterval, in: 1...5, step: 1) {
                DevValueRow(label: "Sample every", value: "\(Int(sampleInterval)) s")
            }
        }
        DevSetting(note: "An unchanged screen isn't scored again, to save battery; this scores it once more every so often, in case its first frame caught a photo mid-load or mid-swipe. Default: \(Int(CaptureSampling.stillRecheckSeconds)) s.") {
            Stepper(value: $stillRecheck, in: 0...60, step: 5) {
                DevValueRow(label: "Recheck a still screen", value: stillRecheck == 0 ? "Never" : "every \(Int(stillRecheck)) s")
            }
        }
        DevSetting(note: "An urgent alert needs two captures at or above Urgent about one sampling interval apart. One alone isn't reported, so something gone within 2 s stays off the report; the next capture is analysed even if the screen hasn't changed, and if it's at the concerning level it's reported as concerning. Default: on.") {
            Toggle("Urgent needs two captures", isOn: $urgentNeedsTwo)
                .tint(Theme.sage)
        }
        DevSetting(note: "A capture at the concerning level isn't reported unless another flagged capture came about one sampling interval either side, so something gone by the next capture stays off the report. The next capture is analysed even if the screen hasn't changed. Default: on.") {
            Toggle("Concerning needs two captures", isOn: $reviewNeedsTwo)
                .tint(Theme.sage)
        }
        DevSetting(note: "Only the next capture confirms a held one: a capture under the concerning level in between drops the hold, so a flagged capture, a clean one and a flagged one aren't reported. Off, any two flagged captures within the window pair. Default: on.") {
            Toggle("Next capture confirms", isOn: $nextCaptureConfirms)
                .tint(Theme.sage)
        }
    }

    /// What the Marqo check's choices do, for both channels' notes.
    static let explicitNote = "How stage 1's explicit score combines the NSFW model with Marqo's own score, which comes with the Sunshine vision add-on's run (so it needs the add-on on), on each crop, the best crop counting: Both takes their geometric mean, so neither alone lifts it; Strict takes the lower; Marqo uses Marqo alone; Off, the NSFW model alone. Both and Strict need the NSFW model on."

    private static func modeNote(_ mode: String) -> String {
        switch mode {
        case "off":
            return "Stage 1 only: the built-in NSFW model, Vision labels, the add-on, keywords and Sensitive Content Analysis. The stage 2 model is freed."
        case "flags":
            return "The stage 2 model scores the best tile when stage 1 reaches 0.30, at most 20 times a minute. Past that, its last verdict stands in for 30 s."
        case "freepik":
            return "The stage 2 model alone scores the whole frame and the three big tiles of every frame. Stage 1's image models are off on the tiles; keywords and Sensitive Content Analysis stay."
        default:
            return "The stage 2 model scores the best tile of every classified frame. Default."
        }
    }

    private static func modelNote(_ model: Stage2Model) -> String {
        model.note + " Switching downloads it if needed and reloads stage 2."
    }

    private static func cropsNote(_ crops: String) -> String {
        crops == "pictures"
            ? "The whole frame and up to two pictures Vision finds on the screen, each classified the way Safari classifies an image. With none found, tiles."
            : "The whole frame and three squares along its long edge, each signal keeping its best score. Default."
    }
}

// MARK: - Safari

/// What the Safari handler runs on each image: stage 1's models, then its
/// stage 2, the Marqo check, and the closer look (Freepik on what the explicit
/// image score sends it; off by default from Nov 10 until the handler's memory
/// was measured, on from 1.7.6), with Freepik's neutral rule (1.7.6).
private struct SafariDevCard: View {
    @Environment(AuthSession.self) private var auth

    @State private var tiles = CaptureDefaults.developerSafariTiles
    @State private var nsfwModel = CaptureDefaults.developerSafariNSFWModel
    @State private var soulairVision = CaptureDefaults.developerSoulairVisionSafari
    @State private var sensitive = CaptureDefaults.developerSafariSensitive
    @State private var explicit = CaptureDefaults.developerSafariExplicit
    @State private var urgentNeedsTwo = CaptureDefaults.developerSafariUrgentNeedsTwo
    @State private var reviewNeedsTwo = CaptureDefaults.developerSafariReviewNeedsTwo
    @State private var closerLook = CaptureDefaults.developerSafariCloserLook
    @State private var closerLookGate = CaptureDefaults.developerSafariCloserLookGate
    @State private var closerLookUnits = CaptureDefaults.developerSafariCloserLookUnits
    @State private var closerLookRelease = CaptureDefaults.developerSafariCloserLookRelease
    @State private var closerLookGateWhole = CaptureDefaults.developerSafariCloserLookGateWhole
    @State private var labelSupportWhole = CaptureDefaults.developerSafariLabelSupportWhole
    @State private var addOnWhole = CaptureDefaults.developerSafariAddOnWhole
    @State private var urgentNeedsBoth = CaptureDefaults.developerSafariUrgentNeedsBoth
    @State private var neutralOverrules = CaptureDefaults.developerSafariNeutralOverrules
    @State private var neutralOverrulesFrom = CaptureDefaults.developerSafariNeutralOverrulesFrom
    @State private var closerLookLogUnder = CaptureDefaults.developerSafariCloserLookLogUnder

    var body: some View {
        DevCard(title: "Safari", systemImage: "safari") {
            stage1Section
            Divider()
            stage2Section
            Divider()
            flagsSection
        }
        .onChange(of: tiles) { _, value in
            CaptureDefaults.developerSafariTiles = value
        }
        .onChange(of: nsfwModel) { _, value in
            CaptureDefaults.developerSafariNSFWModel = value
        }
        .onChange(of: soulairVision) { _, value in
            CaptureDefaults.developerSoulairVisionSafari = value
            // The app downloads the model the Safari handler loads.
            if value, let api = auth.api {
                Task { await Stage2ModelStore.shared.update(.soulairVision, using: api) }
            }
        }
        .onChange(of: sensitive) { _, value in
            CaptureDefaults.developerSafariSensitive = value
        }
        .onChange(of: explicit) { _, value in
            CaptureDefaults.developerSafariExplicit = value
        }
        .onChange(of: urgentNeedsTwo) { _, value in
            CaptureDefaults.developerSafariUrgentNeedsTwo = value
        }
        .onChange(of: reviewNeedsTwo) { _, value in
            CaptureDefaults.developerSafariReviewNeedsTwo = value
        }
        .onChange(of: closerLook) { _, value in
            CaptureDefaults.developerSafariCloserLook = value
            guard value else { return }
            // The handler reads Freepik from the App Group: an older install is
            // copied there, and a device without it fetches it.
            Stage2ModelStore.shared.shareFreepikWithSafari()
            if let api = auth.api {
                Task { await Stage2ModelStore.shared.update(FreepikModel.definition, using: api) }
            }
        }
        .onChange(of: closerLookGate) { _, value in
            CaptureDefaults.developerSafariCloserLookGate = (value * 100).rounded() / 100
        }
        .onChange(of: closerLookUnits) { _, value in
            CaptureDefaults.developerSafariCloserLookUnits = value
        }
        .onChange(of: closerLookRelease) { _, value in
            CaptureDefaults.developerSafariCloserLookRelease = value
        }
        .onChange(of: closerLookGateWhole) { _, value in
            CaptureDefaults.developerSafariCloserLookGateWhole = value
        }
        .onChange(of: labelSupportWhole) { _, value in
            CaptureDefaults.developerSafariLabelSupportWhole = value
        }
        .onChange(of: addOnWhole) { _, value in
            CaptureDefaults.developerSafariAddOnWhole = value
        }
        .onChange(of: urgentNeedsBoth) { _, value in
            CaptureDefaults.developerSafariUrgentNeedsBoth = value
        }
        .onChange(of: neutralOverrules) { _, value in
            CaptureDefaults.developerSafariNeutralOverrules = value
        }
        .onChange(of: neutralOverrulesFrom) { _, value in
            CaptureDefaults.developerSafariNeutralOverrulesFrom = (value * 100).rounded() / 100
        }
        .onChange(of: closerLookLogUnder) { _, value in
            CaptureDefaults.developerSafariCloserLookLogUnder = value
        }
    }

    /// The models each image goes through, and which of their scores count from the whole image.
    @ViewBuilder private var stage1Section: some View {
        DevHeading("Stage 1")
        DevSetting(note: "Also classifies a long image in squares along its long edge, each signal keeping its best score. Default: on.") {
            Toggle("Tiles", isOn: $tiles)
                .tint(Theme.sage)
        }
        DevSetting(note: "The built-in NSFW model (lovoo) on each image. With the Marqo check on Marqo it doesn't count; off, it still runs when the add-on's model isn't there. Default: off.") {
            Toggle("NSFW model", isOn: $nsfwModel)
                .tint(Theme.sage)
        }
        DevSetting(note: "The Sunshine vision add-on on each image, counting on Medium and High at its own cut-offs; its run also gives the Marqo check. Safari's lines in the console log show the handler's memory (mem=) and what iOS still allows it (avail=). Default: on.") {
            Toggle("Sunshine vision add-on", isOn: $soulairVision)
                .tint(Theme.sage)
        }
        DevSetting(note: "Apple's Sensitive Content Analysis on each image: nudity counts at 0.95, but only when the explicit image score (the Marqo check's) is at least 0.30. Only with Sensitive Content Warning on in Settings. Default: on.") {
            Toggle("Apple's nudity check", isOn: $sensitive)
                .tint(Theme.sage)
        }
        DevSetting(note: "Vision's swimsuit label counts only when the add-on's swimwear or underwear output on the whole image, not its best square, reaches 0.20. Off, its best square does, as on screen share. Default: on.") {
            Toggle("Swimsuit label support from the whole image", isOn: $labelSupportWhole)
                .tint(Theme.sage)
        }
        DevSetting(note: "The add-on's own swimwear, underwear and revealing outputs count from the whole image, not its best square. Off, its best square does, as on screen share. Default: on.") {
            Toggle("Add-on from the whole image", isOn: $addOnWhole)
                .tint(Theme.sage)
        }
    }

    /// The Marqo check, then Freepik's closer look and its settings.
    @ViewBuilder private var stage2Section: some View {
        DevHeading("Stage 2")
        DevSetting(note: "With the closer look off, this is Safari's second opinion. " + ScreenShareDevCard.explicitNote + " Default: Marqo.") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Marqo check")
                Picker("Marqo check", selection: $explicit) {
                    ForEach(ExplicitScore.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        DevSetting(note: "Freepik scores an image whose Marqo score reaches the gate, and its medium plus high replaces the explicit image score; below the gate the explicit image score counts for nothing. Without the model, today's score counts, just under urgent. Its model downloads from your server. Default: on.") {
            Toggle("Closer look (Freepik)", isOn: $closerLook)
                .tint(Theme.sage)
        }
        if closerLook {
            DevSetting(note: "The score from which Freepik's verdict counts. Under it, Freepik looks only when a flag asks (below) or to log. Default: \(DetectionSignals.format(CaptureDefaults.defaultSafariCloserLookGate)).") {
                Stepper(value: $closerLookGate, in: 0...1, step: 0.05) {
                    DevValueRow(label: "Gate", value: DetectionSignals.format(closerLookGate))
                }
            }
            DevSetting(note: "The Sunshine vision add-on and Vision's swimsuit label count for nothing when Freepik calls the same image neutral with at least the probability below. A flag from either has Freepik look under the gate too, only for this. Without Freepik's verdict, they count as before. Default: on.") {
                Toggle("Freepik's neutral overrules", isOn: $neutralOverrules)
                    .tint(Theme.sage)
            }
            if neutralOverrules {
                DevSetting(note: "Freepik's P(neutral) from which it overrules them. Default: \(DetectionSignals.format(CaptureDefaults.defaultNeutralOverrulesFrom)).") {
                    Stepper(value: $neutralOverrulesFrom, in: 0.5...1, step: 0.01) {
                        DevValueRow(label: "Neutral from", value: DetectionSignals.format(neutralOverrulesFrom))
                    }
                }
            }
            DevSetting(note: "From \(DetectionSignals.format(CaptureDefaults.safariCloserLookUnderGateFrom)) to the gate, Freepik also looks at every image, and its verdict only goes in the console log (s2under=). A look on most images. Default: off.") {
                Toggle("Log Freepik under the gate", isOn: $closerLookLogUnder)
                    .tint(Theme.sage)
            }
            DevSetting(note: "The gate reads Marqo's score on the whole image, so squares alone send Freepik nothing. Off, it reads the explicit image score's best square. Default: on.") {
                Toggle("Gate on the whole image", isOn: $closerLookGateWhole)
                    .tint(Theme.sage)
            }
            DevSetting(note: "Where Freepik runs: the CPU alone, or every unit including the Neural Engine, whose memory iOS 27 counts against the handler. The model reloads. Default: CPU.") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Runs on")
                    Picker("Runs on", selection: $closerLookUnits) {
                        Text("CPU").tag("cpu")
                        Text("All").tag("all")
                    }
                    .pickerStyle(.segmented)
                }
            }
            DevSetting(note: "Frees Freepik after each look instead of keeping it loaded while the handler runs. Default: off.") {
                Toggle("Free after each look", isOn: $closerLookRelease)
                    .tint(Theme.sage)
            }
            DevSetting(note: "Freepik at Urgent counts as Urgent only when Marqo's best square reaches the concerning cut-off too. Otherwise it is concerning, and needs its second look. Default: on.") {
                Toggle("Urgent needs both models", isOn: $urgentNeedsBoth)
                    .tint(Theme.sage)
            }
        }
    }

    /// Which images and video frames are reported.
    @ViewBuilder private var flagsSection: some View {
        DevHeading("Flags")
        DevSetting(note: "An urgent alert needs a second look 5 s later: the image still on screen, or the video's next frame also at Urgent (only concerning: reported as concerning). Gone by then, it isn't reported; with no answer from the page at all, it's reported as concerning. The page is covered only once it's confirmed. Default: on.") {
            Toggle("Urgent needs two looks", isOn: $urgentNeedsTwo)
                .tint(Theme.sage)
        }
        DevSetting(note: "An image or video frame at the concerning level isn't reported unless the second look 5 s later is flagged too, so something scrolled past stays off the report. Default: on.") {
            Toggle("Concerning needs two looks", isOn: $reviewNeedsTwo)
                .tint(Theme.sage)
        }
    }
}

// MARK: - Reporting

/// Local cut-offs and episode window the detector uses instead of the
/// server's while they're on; the Sensitivity card shows a note meanwhile.
private struct CutOffsCard: View {
    @Environment(ScreenCaptureManager.self) private var manager

    @State private var override: Thresholds? = CaptureDefaults.developerThresholds
    @State private var windowOverridden = CaptureDefaults.developerEpisodeWindowSeconds != nil
    @State private var window: TimeInterval = CaptureDefaults.episodeWindowSeconds
    @State private var episodesReset = false
    @State private var wordsNeedSupport = CaptureDefaults.keywordsNeedSupport

    var body: some View {
        DevCard(title: "Reporting (screen share and Safari)", systemImage: "slider.horizontal.3") {
            DevSetting(note: "A listed word is reported only in the site's address or typed in a search (explicit words). In page text, or read in an image or on screen, only a pair of words (\"free porn\") is, beside an image scoring 0.30 or more. Off: an explicit word is reported on its own. Default: on.") {
                Toggle("A listed word needs support", isOn: $wordsNeedSupport)
                    .tint(Theme.sage)
            }
            DevSetting(note: "Uses these instead of the server's sensitivity. At or above Concerning a frame goes in the next report; at or above Urgent it warns you and emails your partners right away. Default: off.") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Override cut-offs", isOn: overrideOn)
                        .tint(Theme.sage)
                    if let current = override {
                        Stepper(value: digest, in: 0...1, step: 0.05) {
                            DevValueRow(label: "Concerning from", value: DetectionSignals.format(current.digest))
                        }
                        Stepper(value: urgent, in: 0...1, step: 0.05) {
                            DevValueRow(label: "Urgent from", value: DetectionSignals.format(current.urgent))
                        }
                    }
                }
            }
            DevSetting(note: "Flags closer together than this share one event for your partners (emails); the warning on this device doesn't wait for it. 0 sends an event for every flag. Default: off (\(Int(EpisodeTracker.defaultWindowSeconds)) s).") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Override episode window", isOn: windowOn)
                        .tint(Theme.sage)
                    if windowOverridden {
                        Stepper(value: $window, in: 0...600, step: 30) {
                            DevValueRow(label: "Episode window", value: window == 0 ? "Every flag" : "\(Int(window)) s")
                        }
                    }
                }
            }
            DevSetting(note: "Forgets running episodes, so the next flag sends an event.") {
                Button(episodesReset ? "Episodes reset" : "Reset episodes", action: resetEpisodes)
                    .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                    .disabled(episodesReset)
            }
        }
        .onChange(of: override) { _, value in
            CaptureDefaults.developerThresholds = value
        }
        .onChange(of: window) { _, value in
            if windowOverridden {
                CaptureDefaults.developerEpisodeWindowSeconds = value
            }
        }
        .onChange(of: wordsNeedSupport) { _, value in
            CaptureDefaults.keywordsNeedSupport = value
        }
    }

    private var overrideOn: Binding<Bool> {
        Binding(
            get: { override != nil },
            set: { on in
                override = on ? CaptureDefaults.effectiveThresholds : nil
            }
        )
    }

    private var windowOn: Binding<Bool> {
        Binding(
            get: { windowOverridden },
            set: { on in
                windowOverridden = on
                CaptureDefaults.developerEpisodeWindowSeconds = on ? window : nil
            }
        )
    }

    /// Steps of 0.05 kept to two decimals; urgent never drops under for review.
    private var digest: Binding<Double> {
        Binding(
            get: { override?.digest ?? 0 },
            set: { value in
                guard var current = override else { return }
                current.digest = Self.rounded(value)
                current.urgent = max(current.urgent, current.digest)
                override = current
            }
        )
    }

    private var urgent: Binding<Double> {
        Binding(
            get: { override?.urgent ?? 0 },
            set: { value in
                guard var current = override else { return }
                current.urgent = Self.rounded(value)
                current.digest = min(current.digest, current.urgent)
                override = current
            }
        )
    }

    private static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    private func resetEpisodes() {
        manager.resetEpisodes()
        CaptureDefaults.safariEpisodes = EpisodeTracker()
        CaptureLog.line("episodes-reset safari")
        episodesReset = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            episodesReset = false
        }
    }
}

// MARK: - Models

/// Each stage 2 model's download and load state; the buttons act on the
/// model chosen under Detection pipeline.
private struct ModelCard: View {
    @Environment(AuthSession.self) private var auth
    @State private var cellular = CaptureDefaults.developerModelCellular

    var body: some View {
        DevCard(title: "Models", systemImage: "shippingbox") {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let chosen = CaptureDefaults.developerStage2Model
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Stage2Model.allCases, id: \.self) { model in
                        DevReadout(
                            title: model == chosen ? "\(model.title) (chosen)" : model.title,
                            text: CaptureDefaults.stage2Status(model) ?? "not downloaded"
                        )
                    }
                    DevReadout(
                        title: "\(Stage2Model.soulairVision.title) (stage 1)",
                        text: CaptureDefaults.stage2Status(.soulairVision) ?? "not downloaded"
                    )
                    DevReadout(
                        title: Stage2Model.freepikHead.title,
                        text: CaptureDefaults.stage2Status(.freepikHead) ?? "not downloaded"
                    )
                    DevSetting(note: "The head on Freepik's features, from your server, checked against its SHA-256. A newer version downloads by itself when the app opens. Only developer accounts for now.") {
                        HStack(spacing: 10) {
                            Button("Download the head") {
                                guard let api = auth.api else { return }
                                Task { await Stage2ModelStore.shared.update(.freepikHead, using: api) }
                            }
                            .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                            .disabled(auth.api == nil)
                            Button("Delete") {
                                Stage2ModelStore.shared.delete(.freepikHead)
                            }
                            .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                        }
                    }
                    DevSetting(note: "The Sunshine vision add-on's model, from your server, checked against its SHA-256. With the add-on on, a newer version downloads by itself when the app opens.") {
                        HStack(spacing: 10) {
                            Button("Download Sunshine vision") {
                                guard let api = auth.api else { return }
                                Task { await Stage2ModelStore.shared.update(.soulairVision, using: api) }
                            }
                            .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                            .disabled(auth.api == nil)
                            Button("Delete") {
                                Stage2ModelStore.shared.delete(.soulairVision)
                            }
                            .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                        }
                    }
                    DevSetting(note: "From your server, checked against its SHA-256 before it's installed. With stage 2 on, a newer version of the chosen model downloads by itself when the app opens.") {
                        HStack(spacing: 10) {
                            Button("Download \(chosen.title)") {
                                guard let api = auth.api else { return }
                                Task { await Stage2ModelStore.shared.update(chosen, using: api) }
                            }
                            .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                            .disabled(auth.api == nil)
                            Button("Delete") {
                                Stage2ModelStore.shared.delete(chosen)
                            }
                            .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                        }
                    }
                }
            }
            DevSetting(note: "Lets the next download use cellular data. Default: off.") {
                Toggle("Download over cellular", isOn: $cellular)
                    .tint(Theme.sage)
            }
        }
        .onChange(of: cellular) { _, value in
            CaptureDefaults.developerModelCellular = value
        }
    }
}

// MARK: - Test mode

/// Test mode (since 1.6.0; in Settings from 1.7.13): for 60 minutes pictures
/// of dogs count as flags, on top of real monitoring. `serverUntil` is the end
/// time from the settings load, which also updates `CaptureDefaults.testUntil`.
struct TestModeCard: View {
    @Environment(AuthSession.self) private var auth
    let serverUntil: Date?

    @State private var testUntil: Date? = CaptureDefaults.testUntil
    @State private var testBusy = false
    @State private var testError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Test mode", systemImage: "pawprint")
                .font(.headline)
            if let until = testUntil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if until > context.date {
                        testRunning(remaining: until.timeIntervalSince(context.date))
                    } else {
                        testIdle
                    }
                }
            } else {
                testIdle
            }
            if let testError {
                ErrorText(testError)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: serverUntil) { _, until in
            testUntil = until
        }
    }

    private var testIdle: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pictures of dogs count as flags for 60 minutes. Real monitoring keeps running.")
                .fixedSize(horizontal: false, vertical: true)
            Button(action: startTest) {
                if testBusy {
                    ProgressView()
                        .tint(Theme.ink)
                } else {
                    Text("Try a test")
                }
            }
            .buttonStyle(SunButtonStyle(compact: true))
            .accessibilityLabel("Try a test")
            .disabled(testBusy)
        }
    }

    private func testRunning(remaining: TimeInterval) -> some View {
        let seconds = max(0, Int(remaining.rounded(.up)))
        let clock = String(format: "%d:%02d", seconds / 60, seconds % 60)
        return VStack(alignment: .leading, spacing: 12) {
            // Label left, chip right, like every other status row.
            ChipRow(chip: StatusChip(text: "Active", color: Theme.sage)) {
                Text("\(clock) left")
                    .font(.body.monospacedDigit())
                    .accessibilityLabel("\(seconds / 60) minutes left")
            }
            Text("Open a picture of a dog while sharing. You get an email marked as a test; your partners don’t.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("End test", action: endTest)
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .disabled(testBusy)
        }
    }

    private func startTest() {
        guard let api = auth.api, !testBusy else { return }
        testError = nil
        testBusy = true
        Task {
            defer { testBusy = false }
            do {
                testUntil = try await api.startTestMode()
            } catch {
                testError = ErrorCopy.message(for: error)
            }
        }
    }

    private func endTest() {
        guard let api = auth.api, !testBusy else { return }
        testError = nil
        testBusy = true
        Task {
            defer { testBusy = false }
            do {
                try await api.endTestMode()
                testUntil = nil
            } catch {
                testError = ErrorCopy.message(for: error)
            }
        }
    }
}

// MARK: - Pieces

/// One Developer card: a title with its symbol, then its settings. Internal,
/// for `LockTestsCard`, like the pieces below.
struct DevCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content
        }
        .sunCard()
    }
}

/// A section title inside a Developer card ("Stage 1", "Stage 2", "Flags").
struct DevHeading: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

/// A control with a line under it saying what it does.
struct DevSetting<Control: View>: View {
    let note: String
    @ViewBuilder let control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            control
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A label with its value on the right, for steppers and readouts.
struct DevValueRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer(minLength: 8)
            Text(value)
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// A log-style value under a small title, selectable for copying.
struct DevReadout: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.footnote.weight(.semibold))
            Text(text)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}
