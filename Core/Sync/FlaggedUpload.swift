import CoreGraphics
import Foundation
import ImageIO

/// Settings → Developer → Upload flagged captures (Dec 21, 2026; off by default): a capture that reached the
/// review level goes to the server as a JPEG with its scores (`POST /v1/dev/captures`), so a false alarm can be
/// looked at even when nobody saw the notification. The server takes them only from a developer account
/// (`DEVELOPER_EMAILS`) and refuses everyone else's, so for every other user a screenshot still never leaves the
/// device. Screen share (iOS and the Mac, `FrameScorer`) and Safari (`SafariWebExtensionHandler`) send through here;
/// Windows and Android through `core::flagged`. At most one a channel every `spacingSeconds`; failures are logged
/// and dropped, never retried.
enum FlaggedUpload {
    static let spacingSeconds: TimeInterval = 10
    static let jpegQuality = 0.8
    /// The server takes a JPEG of about 1.5 MB at most.
    static let maxBytes = 1_500_000

    private static let lock = NSLock()
    private static var lastSent: [String: Date] = [:]

    /// True when the switch is on and this channel's last upload is `spacingSeconds` old; it then counts as sent.
    static func claim(channel: String, at now: Date = Date()) -> Bool {
        guard CaptureDefaults.developerUploadFlagged else { return false }
        lock.lock()
        defer { lock.unlock() }
        if let last = lastSent[channel], now.timeIntervalSince(last) < spacingSeconds { return false }
        lastSent[channel] = now
        return true
    }

    /// Encodes and sends in the background. `meta`: scores, cut-offs and switches, as the log has them (no text).
    static func send(_ image: CGImage, channel: String, meta: [String: FlaggedUploadValue]) {
        // The app's server and the shared Keychain token; no sign-out on a 401 here (the app's own calls handle that).
        guard let config = CaptureDefaults.serverConfig, Keychain.token() != nil else {
            CaptureLog.line("flagged-upload-skipped signed-out")
            return
        }
        let api = SunshineAPI(baseURL: config.baseURL, token: { Keychain.token() })
        Task.detached(priority: .utility) {
            guard let jpeg = jpeg(image), jpeg.count <= maxBytes else {
                CaptureLog.line("flagged-upload-skipped encode")
                return
            }
            var all = meta
            all["taken_at"] = .string(ISO8601DateFormatter().string(from: Date()))
            all["app_version"] = .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
            all["tuning"] = .string(CaptureDefaults.remoteTuning.version ?? "-")
            do {
                try await api.uploadFlagged(FlaggedCapture(platform: platform, channel: channel, image: jpeg.base64EncodedString(), meta: all))
                CaptureLog.line("flagged-upload-ok channel=\(channel) bytes=\(jpeg.count)")
            } catch {
                CaptureLog.line("flagged-upload-failed channel=\(channel) \(error)")
            }
        }
    }

    static var platform: String {
        #if os(macOS)
        "macos"
        #else
        "ios"
        #endif
    }

    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// One value in an upload's `meta`: the server takes strings, numbers, booleans and null.
enum FlaggedUploadValue: Encodable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value.isFinite ? (value * 1000).rounded() / 1000 : 0)
        case let .bool(value): try container.encode(value)
        }
    }
}

/// `POST /v1/dev/captures`.
struct FlaggedCapture: Encodable {
    let platform: String
    let channel: String
    let image: String
    let meta: [String: FlaggedUploadValue]
}
