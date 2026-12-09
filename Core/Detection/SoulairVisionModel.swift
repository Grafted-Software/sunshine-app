import Foundation

/// Where the soulair-vision add-on's compiled model lives: the App Group
/// container, so the Safari handler can load what the app downloaded
/// (`Stage2ModelStore`, model `Stage2Model.soulairVision`). The stage 2 models
/// stay in the app's own Application Support.
enum SoulairVisionModel {
    /// `<App Group>/Library/Application Support/Models`, created when missing;
    /// nil where there's no App Group (BlindEval on a Mac).
    static func directory() -> URL? {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: CaptureIDs.appGroup) else {
            return nil
        }
        let directory = group.appendingPathComponent("Library/Application Support/Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// A compiled model to use instead of the installed one: BlindEval's, which
    /// it converts itself and has no App Group to install into.
    static var overrideURL: URL?

    /// The installed version's compiled model, when it's there.
    static func installedURL() -> URL? {
        if let overrideURL {
            return overrideURL
        }
        let model = Stage2Model.soulairVision
        guard let version = CaptureDefaults.stage2ModelVersion(model), let directory = directory() else { return nil }
        let url = directory.appendingPathComponent("\(model.modelName)-\(version).mlmodelc", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
