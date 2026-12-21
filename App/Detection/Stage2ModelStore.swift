import CoreML
import CryptoKit
import Foundation

/// Fetches a stage 2 model from the user's server (`GET /v1/model?slot=`),
/// checks its SHA-256, unpacks the bundle into an `.mlpackage`, compiles it
/// once and keeps the compiled model in Application Support (excluded from
/// backup). Each `Stage2Model` has its own version, description and state
/// (`CaptureDefaults.stage2Status(_:)`, for the Developer card and the console
/// log). Downloads run in one background URL session, so they finish if the
/// app is sent to the background; each task names its model.
final class Stage2ModelStore: NSObject, URLSessionDownloadDelegate {
    static let shared = Stage2ModelStore()
    static let sessionIdentifier = "com.graftedsoftware.sunshine.model"
    /// Bundle format written by scripts/pack-model.py.
    static let magic = Data("SLRMDL01".utf8)

    private let queue = DispatchQueue(label: "com.graftedsoftware.sunshine.model-store")
    private var pending: [Stage2Model: ModelDescriptor] = [:]
    private var downloading: Set<Stage2Model> = []
    private var checkedThisLaunch = false
    /// Called after a model version is installed, on the download delegate's queue.
    var onInstalled: (() -> Void)?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.allowsCellularAccess = CaptureDefaults.developerModelCellular
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        super.init()
    }

    // MARK: - Installed model

    /// The compiled `model`, when its installed version's directory exists:
    /// where it's installed, else (Freepik installed before Nov 10) the app's
    /// own folder.
    static func installedModelURL(_ model: Stage2Model) -> URL? {
        guard let version = CaptureDefaults.stage2ModelVersion(model) else { return nil }
        let name = model == .freepikHead ? FreepikHeadFile.name(version) : "\(model.modelName)-\(version).mlmodelc"
        for directory in modelsDirectories(for: model) {
            let url = directory.appendingPathComponent(name, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// The soulair-vision add-on, since Nov 10 Freepik, and its head go in the
    /// App Group, where the Safari handler can read them (Freepik for Safari's
    /// closer look, `FreepikModel`); the other stage 2 models stay in the
    /// app's own folder.
    private static func modelsDirectory(for model: Stage2Model) -> URL {
        if model == .soulairVision || model == .freepik || model == .freepikHead, let shared = SoulairVisionModel.directory() {
            return shared
        }
        return modelsDirectory()
    }

    /// Where `model` is installed, then the app's own folder (Freepik's before Nov 10).
    private static func modelsDirectories(for model: Stage2Model) -> [URL] {
        let installed = modelsDirectory(for: model)
        let own = modelsDirectory()
        return installed.standardizedFileURL == own.standardizedFileURL ? [installed] : [installed, own]
    }

    /// Freepik installed before Nov 10 sits in the app's own folder, where the
    /// Safari handler can't read it: copied into the App Group once, under a
    /// temporary name and then renamed, so the handler never sees half a model.
    /// On APFS the copy is a clone and takes almost no space. The app's copy
    /// stays: screen share may have it loaded right now. It goes with the next
    /// version's install or Delete. Only while Safari's closer look is on.
    func shareFreepikWithSafari() {
        guard CaptureDefaults.developerSafariCloserLook else { return }
        queue.async {
            Self.copyFreepikToAppGroup()
        }
    }

    private static func copyFreepikToAppGroup() {
        let model = FreepikModel.definition
        guard let version = CaptureDefaults.stage2ModelVersion(model),
              let shared = SoulairVisionModel.directory() else { return }
        let name = "\(model.modelName)-\(version).mlmodelc"
        let destination = shared.appendingPathComponent(name, isDirectory: true)
        let source = modelsDirectory().appendingPathComponent(name, isDirectory: true)
        let files = FileManager.default
        // A copy cut short by the app being closed (copies run one at a time on `queue`).
        let leftovers = (try? files.contentsOfDirectory(at: shared, includingPropertiesForKeys: nil)) ?? []
        for item in leftovers where item.lastPathComponent.hasSuffix(".partial") {
            try? files.removeItem(at: item)
        }
        guard !files.fileExists(atPath: destination.path), files.fileExists(atPath: source.path) else { return }
        let partial = shared.appendingPathComponent(".\(UUID().uuidString).partial", isDirectory: true)
        do {
            try files.copyItem(at: source, to: partial)
            // A new version installed (on the download's queue) during the copy:
            // this one is stale, and that install has already cleared the old ones.
            guard CaptureDefaults.stage2ModelVersion(model) == version else {
                try? files.removeItem(at: partial)
                return
            }
            try files.moveItem(at: partial, to: destination)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var excluded = destination
            try? excluded.setResourceValues(values)
            CaptureLog.line("stage2-model \(model.rawValue) copied to the App Group for Safari")
        } catch {
            try? files.removeItem(at: partial)
            CaptureLog.line("stage2-model \(model.rawValue) copy to the App Group failed: \(error.localizedDescription)")
        }
    }

    private static func modelsDirectory() -> URL {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? FileManager.default.temporaryDirectory
        let directory = support.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // MARK: - Download

    /// Once per launch, when stage 2 is on: fetches a new model version without
    /// a tap, so a model update needs no app build.
    func checkOnLaunch(using api: SunshineAPI) {
        let first = queue.sync { () -> Bool in
            guard !checkedThisLaunch else { return false }
            checkedThisLaunch = true
            return true
        }
        guard first else { return }
        if CaptureDefaults.developerSoulairVision {
            Task { await update(.soulairVision, using: api) }
        }
        // Safari's closer look runs Freepik whichever model screen share uses.
        shareFreepikWithSafari()
        let screenShare = CaptureDefaults.developerStage2Mode != "off" ? CaptureDefaults.developerStage2Model : nil
        if CaptureDefaults.developerSafariCloserLook, screenShare != FreepikModel.definition {
            Task { await update(FreepikModel.definition, using: api) }
        }
        // The head reads what either one's Freepik sees.
        if CaptureDefaults.developerSafariCloserLook || screenShare == .freepik {
            Task { await update(.freepikHead, using: api) }
        }
        guard let screenShare else { return }
        Task { await update(screenShare, using: api) }
    }

    /// Asks the server what it offers for `model`; downloads it unless that
    /// version is installed.
    func update(_ model: Stage2Model, using api: SunshineAPI) async {
        guard !(queue.sync { downloading.contains(model) }) else {
            note("still downloading", model)
            return
        }
        let descriptor: ModelDescriptor
        do {
            descriptor = try await api.model(model)
        } catch APIError.http(404, _) {
            note("the server has no model", model)
            return
        } catch {
            note("couldn't ask the server: \(ErrorCopy.message(for: error) ?? "unknown error")", model)
            return
        }
        // A server older than model slots answers every slot with Freepik.
        guard descriptor.name == model.modelName else {
            note("the server has no \(model.title) model", model)
            return
        }
        if CaptureDefaults.stage2ModelVersion(model) == descriptor.version,
           Self.installedModelURL(model) != nil {
            note("ready \(descriptor.name) \(descriptor.version)", model)
            return
        }
        queue.sync {
            pending[model] = descriptor
            downloading.insert(model)
            CaptureDefaults.setStage2ModelDescriptor(descriptor, model)
        }
        let request = api.authorizedRequest(for: descriptor.url)
        let task = session.downloadTask(with: request)
        task.taskDescription = model.rawValue
        task.countOfBytesClientExpectsToReceive = Int64(descriptor.bytes)
        task.resume()
        note("downloading 0% of \(descriptor.bytes / 1_000_000) MB", model)
    }

    /// Removes `model`'s installed copy. Stage 2 then reports "unavailable"
    /// for it until the next download.
    func delete(_ model: Stage2Model) {
        queue.sync {
            for item in Self.installedItems(of: model) {
                try? FileManager.default.removeItem(at: item)
            }
            CaptureDefaults.setStage2ModelVersion(nil, model)
            note("not downloaded", model)
        }
    }

    /// Files in the models directories that belong to `model`
    /// (`<name>-<version>.mlmodelc`), the app's own folder's included.
    private static func installedItems(of model: Stage2Model) -> [URL] {
        modelsDirectories(for: model).flatMap { directory -> [URL] in
            let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            return items.filter { $0.lastPathComponent.hasPrefix("\(model.modelName)-") }
        }
    }

    /// The model a download task is for; tasks from before there were two
    /// models carry no description and are Freepik's. The add-on and the head
    /// aren't stage 2 choices, so `Stage2Model(rawValue:)` doesn't know them.
    private static func model(of task: URLSessionTask) -> Stage2Model {
        if task.taskDescription == Stage2Model.soulairVision.id {
            return .soulairVision
        }
        if task.taskDescription == Stage2Model.freepikHead.id {
            return .freepikHead
        }
        return task.taskDescription.flatMap(Stage2Model.init(rawValue:)) ?? .freepik
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0
            ? totalBytesExpectedToWrite
            : downloadTask.countOfBytesClientExpectsToReceive
        guard expected > 0 else { return }
        let percent = Int(totalBytesWritten * 100 / expected)
        if percent % 5 == 0 {
            CaptureDefaults.setStage2Status("downloading \(percent)% of \(expected / 1_000_000) MB", Self.model(of: downloadTask))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let model = Self.model(of: downloadTask)
        queue.sync { _ = downloading.remove(model) }
        // The file is gone once this returns, so move it first.
        let moved = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).soulairmodel")
        do {
            try FileManager.default.moveItem(at: location, to: moved)
        } catch {
            note("failed: couldn't keep the download", model)
            return
        }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            try? FileManager.default.removeItem(at: moved)
            note("failed: server answered \(status)", model)
            return
        }
        // The descriptor from this run, else the one saved before a relaunch.
        let descriptor = queue.sync { pending[model] } ?? CaptureDefaults.stage2ModelDescriptor(model)
        guard let descriptor else {
            try? FileManager.default.removeItem(at: moved)
            note("failed: no model description", model)
            return
        }
        install(bundle: moved, descriptor: descriptor, model: model)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let model = Self.model(of: task)
        queue.sync { _ = downloading.remove(model) }
        if let error {
            note("failed: \(error.localizedDescription)", model)
        }
    }

    // MARK: - Verify, unpack, compile

    private func install(bundle: URL, descriptor: ModelDescriptor, model: Stage2Model) {
        defer { try? FileManager.default.removeItem(at: bundle) }
        note("checking", model)
        do {
            let digest = try Self.sha256(of: bundle)
            guard digest == descriptor.sha256.lowercased() else {
                throw StoreError.checksum
            }
            if model == .freepikHead {
                try installHead(bundle, descriptor: descriptor)
                return
            }
            note("unpacking", model)
            let package = try Self.unpack(bundle: bundle, name: descriptor.name)
            defer { try? FileManager.default.removeItem(at: package) }
            note("compiling", model)
            let compiled = try MLModel.compileModel(at: package)
            let destination = Self.modelsDirectory(for: model)
                .appendingPathComponent("\(descriptor.name)-\(descriptor.version).mlmodelc", isDirectory: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: compiled, to: destination)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var excluded = destination
            try? excluded.setResourceValues(values)
            // This model's older versions go, and its copies in the app's own
            // folder (Freepik's from before Nov 10); the other models' files stay.
            let kept = destination.resolvingSymlinksInPath().path
            for item in Self.installedItems(of: model) where item.resolvingSymlinksInPath().path != kept {
                try? FileManager.default.removeItem(at: item)
            }
            CaptureDefaults.setStage2ModelVersion(descriptor.version, model)
            note("ready \(descriptor.name) \(descriptor.version)", model)
            onInstalled?()
        } catch StoreError.checksum {
            note("failed: checksum mismatch", model)
        } catch StoreError.format {
            note("failed: not a model bundle", model)
        } catch {
            note("failed: \(error.localizedDescription)", model)
        }
    }

    /// The head is a file of numbers, not a model bundle: read once to check it, then kept as it came.
    private func installHead(_ file: URL, descriptor: ModelDescriptor) throws {
        let model = Stage2Model.freepikHead
        let data = try Data(contentsOf: file)
        guard FreepikHead(data: data) != nil else { throw StoreError.format }
        let destination = Self.modelsDirectory(for: model).appendingPathComponent(FreepikHeadFile.name(descriptor.version))
        try data.write(to: destination, options: .atomic)
        for item in Self.installedItems(of: model) where item.lastPathComponent != destination.lastPathComponent {
            try? FileManager.default.removeItem(at: item)
        }
        CaptureDefaults.setStage2ModelVersion(descriptor.version, model)
        note("ready \(descriptor.name) \(descriptor.version)", model)
    }

    private enum StoreError: Error {
        case checksum
        case format
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private struct BundleHeader: Decodable {
        struct Entry: Decodable {
            let path: String
            let offset: Int
            let size: Int
        }
        let name: String
        let files: [Entry]
    }

    /// Writes the bundle's files into `<temp>/<name>.mlpackage` and returns it.
    private static func unpack(bundle: URL, name: String) throws -> URL {
        let handle = try FileHandle(forReadingFrom: bundle)
        defer { try? handle.close() }
        guard let magicRead = try handle.read(upToCount: magic.count), magicRead == magic,
              let lengthData = try handle.read(upToCount: 4), lengthData.count == 4 else {
            throw StoreError.format
        }
        let headerLength = lengthData.reduce(0) { ($0 << 8) | Int($1) }
        guard headerLength > 0, headerLength < 1_048_576,
              let headerData = try handle.read(upToCount: headerLength) else {
            throw StoreError.format
        }
        let header = try JSONDecoder().decode(BundleHeader.self, from: headerData)
        let base = UInt64(magic.count + 4 + headerLength)
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("\(name).mlpackage", isDirectory: true)
        for entry in header.files {
            guard !entry.path.hasPrefix("/"), !entry.path.contains("..") else { throw StoreError.format }
            let target = package.appendingPathComponent(entry.path)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try handle.seek(toOffset: base + UInt64(entry.offset))
            FileManager.default.createFile(atPath: target.path, contents: nil)
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            var remaining = entry.size
            while remaining > 0 {
                guard let chunk = try handle.read(upToCount: min(remaining, 4 * 1_048_576)), !chunk.isEmpty else {
                    throw StoreError.format
                }
                try output.write(contentsOf: chunk)
                remaining -= chunk.count
            }
        }
        return package
    }

    private func note(_ state: String, _ model: Stage2Model) {
        CaptureDefaults.setStage2Status(state, model)
        CaptureLog.line("stage2-model \(model.rawValue) \(state)")
    }
}
