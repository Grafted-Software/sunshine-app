import AVKit
import CoreVideo
import SwiftUI
import UIKit

/// Setup's steps in a Picture in Picture window, over Settings or Shortcuts while the user follows them there (Dec 23, the
/// owner's idea). October's first one (1.4.0) drew them into a sample-buffer layer and never showed on an iPhone. This one
/// is the plain way: a short movie of the steps (`StepsCard`) in a player on the page, and a controller made only once
/// that player shows its first picture. Settings opens with or without the window; the log says how it went
/// (`floating-steps`).
///
/// It follows along (Dec 24, the owner's), as an app runs on while its window is up: in Safari setup two steps, the next
/// two once Safari says that the extension is on, and then the way back.
@MainActor @Observable
final class FloatingSteps: NSObject {
    /// What the window shows (`StepsCard`).
    enum Card {
        /// Safari setup: from Safari's list of extensions, where Open Settings leads.
        case turnOn
        /// The extension is on. Its other two switches may not be.
        case rest
        case back
        /// From Sunshine's own page in Settings, when iOS won't open that list.
        case byHand
        /// Quick-Start: the shortcut's page in Shortcuts, and the way back.
        case add, added
        /// Its automation's switch there, and the way back.
        case automation, switched
    }

    static let safari: [Card] = [.turnOn, .rest, .back, .byHand]

    /// In the movie's order. The first is what the window opens with.
    private let cards: [Card]

    /// From Open Settings until the window is back in the page, which shows the steps meanwhile, not the film.
    private(set) var isUp = false

    /// The player's place in the page. Picture in Picture starts from a layer that is on screen.
    let view = PlayerView()

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var movie: URL?
    @ObservationIgnored private var shown: Card
    @ObservationIgnored private var shownAt = ContinuousClock.now
    @ObservationIgnored private var following: Task<Void, Never>?
    /// Safari's last answer on the extension (`follow`).
    @ObservationIgnored private var isOn: Bool?
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var phase = Phase.closed
    @ObservationIgnored private var isPreparing = false

    /// Whose audio session it is: one step's guide comes as the one before it goes.
    private static weak var current: FloatingSteps?

    private enum Phase {
        case closed, opening, open
    }

    init(_ cards: [Card]) {
        self.cards = cards
        shown = cards[0]
    }

    // MARK: The page

    /// Makes the movie and then the controller, so all is ready before Open Settings. Runs again when the colors change.
    func prepare(dark: Bool) async {
        isPreparing = true
        defer { isPreparing = false }
        let appeared = ContinuousClock.now
        // The page slides in first: drawing the steps would hold it up.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        do {
            let made = try await Self.movie(of: cards, dark: dark)
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: made)
                return
            }
            removeMovie()
            movie = made
        } catch {
            CaptureLog.line("floating-steps no-movie \(error)")
            return
        }
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        view.playerLayer.player = player
        player.replaceCurrentItem(with: movie.map { AVPlayerItem(url: $0) })
        show(isUp ? shown : cards[0])
        if isUp {
            player.play()
        }
        guard controller == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        openSession()
        let began = ContinuousClock.now
        while !view.showsPicture, !Task.isCancelled, began.duration(to: .now) < .seconds(5) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !Task.isCancelled else { return }
        if view.showsPicture {
            controller = AVPictureInPictureController(playerLayer: view.playerLayer)
            controller?.requiresLinearPlayback = true
            controller?.delegate = self
        }
        CaptureLog.line("floating-steps ready=\(controller == nil ? 0 : 1) after=\(appeared.duration(to: .now))")
    }

    /// The page is gone.
    func close() {
        following?.cancel()
        controller?.stopPictureInPicture()
        controller = nil
        phase = .closed
        isUp = false
        player.replaceCurrentItem(with: nil)
        view.playerLayer.player = nil
        removeMovie()
        guard Self.current === self else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(.soloAmbient)
    }

    // MARK: The window

    /// The way to Settings or Shortcuts was tapped. Returns once the window is up, or after 1.5 s without one.
    func start() async {
        guard !isUp, view.window != nil, controller != nil || isPreparing else { return }
        openSession()
        let began = ContinuousClock.now
        var asked = 0
        var askedAt = began
        while phase != .open, began.duration(to: .now) < .seconds(phase == .opening ? 3 : 1.5) {
            if controller != nil, !isUp {
                isUp = true
                player.play()
            }
            // It can say it's possible a moment before the system takes a start, so one without an answer is asked again.
            if phase == .closed, let controller, controller.isPictureInPicturePossible,
               asked == 0 || askedAt.duration(to: .now) > .milliseconds(400) {
                controller.startPictureInPicture()
                asked += 1
                askedAt = .now
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        // One more chance: iOS opens the window itself as the app leaves.
        controller?.canStartPictureInPictureAutomaticallyFromInline = phase != .open
        let possible = controller?.isPictureInPicturePossible == true
        CaptureLog.line("floating-steps up=\(phase == .open ? 1 : 0) asked=\(asked) possible=\(possible ? 1 : 0) after=\(began.duration(to: .now))")
        guard isUp else { return }
        shownAt = .now
        following = Task { await follow() }
    }

    /// iOS won't open Safari's extensions, so the way there comes first.
    func showByHand() {
        show(.byHand)
    }

    private func follow() async {
        if cards == Self.safari {
            await followInSafari()
        } else {
            // Nothing says what the user does in Shortcuts, so there it goes by time alone.
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            show(cards[1])
        }
    }

    /// Nothing says when the other two switches are on (iOS 27), so from there it goes by time.
    private func followInSafari() async {
        var wasOff = false
        while !Task.isCancelled {
            // Not waited for, should Safari not answer an app behind Settings.
            isOn = nil
            Task { isOn = await SafariExtension.isOn() }
            try? await Task.sleep(for: .milliseconds(500))
            wasOff = wasOff || isOn == false
            if isOn == true && wasOff { break }
            // On from the start, or no answer: as long as it takes to get there.
            if isOn != false && shownAt.duration(to: .now) > .seconds(8) { break }
        }
        guard !Task.isCancelled else { return }
        show(.rest)
        try? await Task.sleep(for: .seconds(12))
        guard !Task.isCancelled else { return }
        show(.back)
    }

    private func show(_ card: Card) {
        shown = card
        shownAt = .now
        player.seek(to: Self.start(of: cards.firstIndex(of: card) ?? 0), toleranceBefore: .zero, toleranceAfter: .zero)
        if isUp {
            let safari = cards == Self.safari ? " extension=\(isOn.map { $0 ? "on" : "off" } ?? "no-answer")" : ""
            CaptureLog.line("floating-steps card=\(card)\(safari)")
        }
    }

    /// Back in the app: the window goes back into the page, then the film shows again.
    func stop() async {
        guard isUp else { return }
        following?.cancel()
        CaptureLog.line("floating-steps back up=\(phase == .open ? 1 : 0)")
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.stopPictureInPicture()
        let began = ContinuousClock.now
        while phase != .closed, began.duration(to: .now) < .seconds(1) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        phase = .closed
        player.pause()
        isUp = false
        show(cards[0])
    }

    // MARK: The movie

    private func removeMovie() {
        if let movie { try? FileManager.default.removeItem(at: movie) }
        movie = nil
    }

    /// Picture in Picture needs a playback session, though nothing here makes a sound. Someone's music plays on.
    private func openSession() {
        Self.current = self
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: session.isOtherAudioPlaying ? .mixWithOthers : [])
            try session.setActive(true)
        } catch {
            CaptureLog.line("floating-steps no-session \(error)")
        }
    }

    /// Each card is a still picture for ten minutes of the movie.
    private static func start(of index: Int) -> CMTime {
        CMTime(value: CMTimeValue(index) * 600, timescale: 1)
    }

    private static func movie(of cards: [Card], dark: Bool) async throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "floating-steps-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(url: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ])
        let frames = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        // The last one again is only the end.
        for (index, card) in (cards + cards.suffix(1)).enumerated() {
            try await frames.append(picture(of: card, dark: dark), with: start(of: index))
        }
        frames.finish()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return url
    }

    /// Four pixels to a point: the window can be pinched to nearly the phone's width.
    private static let width = Int(StepsCard.size.width) * 4
    private static let height = Int(StepsCard.size.height) * 4

    private static func picture(of card: Card, dark: Bool) throws -> CVReadOnlyPixelBuffer {
        let renderer = ImageRenderer(content: StepsCard(card: card).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 4
        renderer.isOpaque = true
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary
        guard let image = renderer.cgImage,
              CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &made) == kCVReturnSuccess,
              let made else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(made, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(made),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(made),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(made, [])
        return CVReadOnlyPixelBuffer(unsafeBuffer: made)
    }
}

// AVKit doesn't promise the main thread for these, so each hops to it.
extension FloatingSteps: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in phase = .opening }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in phase = .open }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
        CaptureLog.line("floating-steps failed \(error)")
        Task { @MainActor in phase = .closed }
    }

    /// Put back here, by its own button, or closed.
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        CaptureLog.line("floating-steps closed")
        Task { @MainActor in phase = .closed }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping @Sendable (Bool) -> Void) {
        completionHandler(true)
    }
}

/// A view whose layer is a player's.
final class PlayerView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    /// On screen, with a picture in it.
    var showsPicture: Bool {
        window != nil && !bounds.isEmpty && playerLayer.isReadyForDisplay
    }
}

/// Steps with an icon each and a line down to the next.
struct StepsList: View {
    struct Step {
        let icon: String
        let words: LocalizedStringKey
    }

    let steps: [Step]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(steps.indices, id: \.self) { index in
                HStack(spacing: 12) {
                    StepIcon(name: steps[index].icon)
                        // The line down to the next step.
                        .overlay(alignment: .bottom) {
                            if index < steps.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.15))
                                    .frame(width: 1.5, height: 10)
                                    .offset(y: 10)
                                    .accessibilityHidden(true)
                            }
                        }
                    Text(steps[index].words)
                        .foregroundStyle(.primary)
                }
            }
        }
    }
}

/// A step's icon, in amber.
struct StepIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Theme.accent)
            .frame(width: 34, height: 34)
            .background(Theme.accent.opacity(0.18), in: Circle())
            .accessibilityHidden(true)
    }
}
