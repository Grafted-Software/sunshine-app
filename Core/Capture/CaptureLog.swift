import Foundation
import os

/// Console log in the App Group container, so the app and the Safari handler
/// write one file and Diagnostics shows both. Each line is one `O_APPEND`
/// write, which keeps the two processes from interleaving. It holds the last
/// `keepSeconds`: each process trims older lines on its first write and at
/// most every `trimSpacing` after, and Diagnostics trims before it reads.
enum CaptureLog {
    private static let logger = Logger(
        subsystem: CaptureIDs.hostBundleId,
        category: "capture"
    )
    private static let queue = DispatchQueue(label: "com.graftedsoftware.sunshine.log")
    static let keepSeconds: TimeInterval = 24 * 60 * 60
    private static let trimSpacing: TimeInterval = 15 * 60
    /// A busy day past this loses its oldest lines first.
    private static let maxBytes = 2 * 1024 * 1024
    /// When this process last trimmed; used only on `queue`.
    private static var lastTrim = Date.distantPast

    static var fileURL: URL { resolvedFileURL }

    /// The App Group file, else (no group container) the app's Documents file
    /// that versions up to 1.6.1 used. An existing Documents log moves over once.
    private static let resolvedFileURL: URL = {
        #if BLIND_EVAL
        // The Mac blind evaluation (BlindEval/) has no App Group, and Documents asks for permission on a Mac.
        return logURL(under: FileManager.default.temporaryDirectory)
        #else
        let legacy = logURL(under: FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        )[0])
        guard let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: CaptureIDs.appGroup
        ) else {
            return legacy
        }
        let shared = logURL(under: group)
        if !FileManager.default.fileExists(atPath: shared.path),
           FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.moveItem(at: legacy, to: shared)
        }
        return shared
        #endif
    }()

    private static func logURL(under base: URL) -> URL {
        let directory = base.appendingPathComponent(
            CapturePaths.logsFolder,
            isDirectory: true
        )
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory.appendingPathComponent(CapturePaths.consoleLogFile)
    }

    static func start() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        line("log-start version=\(version) build=\(build)")
    }

    static func line(_ message: String) {
        logger.log("\(message, privacy: .public)")
        print(message)
        queue.async {
            append(message)
        }
    }

    /// The last day's lines. The file is trimmed first, so sharing it from
    /// Diagnostics sends the same.
    static func contents() -> String {
        queue.sync { () -> String in
            trim(at: fileURL, now: Date())
            return (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        }
    }

    static func clear() {
        queue.sync {
            try? FileManager.default.removeItem(at: fileURL)
        }
        line("log-cleared")
    }

    private static func append(_ message: String) {
        let url = fileURL
        let now = Date()
        // Not `resourceValues`, which a URL caches.
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if now.timeIntervalSince(lastTrim) >= trimSpacing || size > maxBytes {
            trim(at: url, now: now)
        }
        let stamp = CaptureDateCoding.string(from: now)
        let data = Data("\(stamp) \(message)\n".utf8)
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        data.withUnsafeBytes { bytes in
            _ = write(descriptor, bytes.baseAddress, bytes.count)
        }
    }

    /// Rewrites the file without the lines older than `keepSeconds`, and
    /// without the oldest past `maxBytes`. A line the other process appends
    /// between the read and the atomic replace is lost; for diagnostics,
    /// that's accepted over a lock a suspended Safari handler could hold.
    private static func trim(at url: URL, now: Date) {
        lastTrim = now
        guard let data = try? Data(contentsOf: url) else { return }
        let cutoff = CaptureDateCoding.string(from: now.addingTimeInterval(-keepSeconds))
        let kept = trimmed(data, since: cutoff, maxBytes: maxBytes)
        guard kept.count < data.count else { return }
        try? kept.write(to: url, options: .atomic)
    }

    /// `data` from its first line stamped at or after `cutoff`, then cut at a
    /// line start to at most `maxBytes`. Stamps are fixed-width ISO 8601 UTC
    /// (`CaptureDateCoding`), so they compare as bytes; a line without one
    /// counts as recent, so nothing after it is dropped by age.
    static func trimmed(_ data: Data, since cutoff: String, maxBytes: Int) -> Data {
        let newline = UInt8(ascii: "\n")
        let cutoffBytes = Array(cutoff.utf8)
        var start = data.endIndex
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            let stampEnd = min(lineStart + cutoffBytes.count, data.endIndex)
            if !data[lineStart..<stampEnd].lexicographicallyPrecedes(cutoffBytes) {
                start = lineStart
                break
            }
            guard let end = data[lineStart...].firstIndex(of: newline) else { break }
            lineStart = end + 1
        }
        if data.endIndex - start > maxBytes {
            start = data[(data.endIndex - maxBytes)...].firstIndex(of: newline).map { $0 + 1 } ?? data.endIndex
        }
        return Data(data[start...])
    }
}
