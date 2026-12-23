import AVKit
import CoreVideo
import SwiftUI
import UIKit

/// Safari setup's steps in a Picture in Picture window, over Settings while the user follows them (Dec 23, the owner's
/// idea). October's first one (1.4.0) drew them into a sample-buffer layer and never showed on an iPhone. This one is
/// the plain way: a short movie of the steps (`StepsCard`) in a player on the page, and a controller made only once
/// that player shows its first picture. Settings opens with or without the window; the log says how it went
/// (`safari-steps`).
@MainActor @Observable
final class FloatingSteps: NSObject {
    /// From Open Settings until the window is back in the page, which shows the steps meanwhile, not the film.
    private(set) var isUp = false

    /// The player's place in the page. Picture in Picture starts from a layer that is on screen.
    let view = PlayerView()

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var movies: [URL] = []
    @ObservationIgnored private var shown = 0
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var phase = Phase.closed
    @ObservationIgnored private var isPreparing = false

    private enum Phase {
        case closed, opening, open
    }

    // MARK: The page

    /// Makes a movie of each card and then the controller, so all is ready before Open Settings. The first card shows.
    /// Runs again when the colors change.
    func prepare(_ cards: [StepsCard], dark: Bool) async {
        isPreparing = true
        defer { isPreparing = false }
        let appeared = ContinuousClock.now
        // The page slides in first: drawing the steps would hold it up.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        var made: [URL] = []
        do {
            for card in cards {
                made.append(try await Self.movie(of: card, dark: dark))
            }
        } catch {
            CaptureLog.line("safari-steps no-movie \(error)")
        }
        guard made.count == cards.count, !Task.isCancelled else {
            Self.remove(made)
            return
        }
        Self.remove(movies)
        movies = made
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        view.playerLayer.player = player
        show(0)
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
        CaptureLog.line("safari-steps ready=\(controller == nil ? 0 : 1) after=\(appeared.duration(to: .now))")
    }

    /// One of the cards, in the window too while it's up.
    func show(_ card: Int) {
        guard movies.indices.contains(card) else { return }
        shown = card
        player.replaceCurrentItem(with: AVPlayerItem(url: movies[card]))
        if isUp {
            player.play()
        }
    }

    /// The page is gone.
    func close() {
        controller?.stopPictureInPicture()
        controller = nil
        phase = .closed
        isUp = false
        player.replaceCurrentItem(with: nil)
        view.playerLayer.player = nil
        Self.remove(movies)
        movies = []
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(.soloAmbient)
    }

    // MARK: The window

    /// Open Settings was tapped. Returns once the window is up, or after 1.5 s without one.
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
        CaptureLog.line("safari-steps up=\(phase == .open ? 1 : 0) asked=\(asked) possible=\(possible ? 1 : 0) after=\(began.duration(to: .now))")
    }

    /// Back in the app: the window goes back into the page, then the film shows again.
    func stop() async {
        guard isUp else { return }
        CaptureLog.line("safari-steps back up=\(phase == .open ? 1 : 0)")
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.stopPictureInPicture()
        let began = ContinuousClock.now
        while phase != .closed, began.duration(to: .now) < .seconds(1) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        phase = .closed
        player.pause()
        isUp = false
        if shown != 0 {
            show(0)
        }
    }

    // MARK: The movie

    private static func remove(_ movies: [URL]) {
        for movie in movies {
            try? FileManager.default.removeItem(at: movie)
        }
    }

    /// Picture in Picture needs a playback session, though nothing here makes a sound. Someone's music plays on.
    private func openSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: session.isOtherAudioPlaying ? .mixWithOthers : [])
            try session.setActive(true)
        } catch {
            CaptureLog.line("safari-steps no-session \(error)")
        }
    }

    /// The card as a movie: one picture, held for ten minutes.
    private static func movie(of card: StepsCard, dark: Bool) async throws -> URL {
        let renderer = ImageRenderer(content: card.environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 4 // the window can be pinched to nearly the phone's width
        renderer.isOpaque = true
        guard let image = renderer.cgImage, let picture = pixels(of: image) else { throw CocoaError(.fileWriteUnknown) }

        let url = URL.temporaryDirectory.appending(path: "safari-steps-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(url: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: image.width,
            AVVideoHeightKey: image.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ])
        let frames = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        // The second frame is only the end: each takes the encoder a while (0.2 s in a simulator).
        for time in [CMTime.zero, CMTime(value: 600, timescale: 1)] {
            try await frames.append(picture, with: time)
        }
        frames.finish()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return url
    }

    private static func pixels(of image: CGImage) -> CVReadOnlyPixelBuffer? {
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary
        guard CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, attributes, &made) == kCVReturnSuccess,
              let made else { return nil }
        CVPixelBufferLockBaseAddress(made, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(made),
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(made),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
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
        CaptureLog.line("safari-steps failed \(error)")
        Task { @MainActor in phase = .closed }
    }

    /// Put back here, by its own button, or closed.
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        CaptureLog.line("safari-steps closed")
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
                    Image(systemName: steps[index].icon)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 34, height: 34)
                        .background(Theme.accent.opacity(0.18), in: Circle())
                        // The line down to the next step.
                        .overlay(alignment: .bottom) {
                            if index < steps.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.15))
                                    .frame(width: 1.5, height: 10)
                                    .offset(y: 10)
                            }
                        }
                        .accessibilityHidden(true)
                    Text(steps[index].words)
                        .foregroundStyle(.primary)
                }
            }
        }
    }
}

/// Steps as the window shows them: it's about 230 points wide on an iPhone, so few words, one line each.
struct StepsCard: View {
    typealias Step = StepsList.Step

    let steps: [Step]

    var body: some View {
        StepsList(steps: steps)
            .font(.system(size: 17, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 18)
            .frame(width: 300, height: CGFloat(steps.count) * 44 + 24, alignment: .leading)
            .background(Theme.card)
    }
}
