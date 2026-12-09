import Foundation

/// Stands in for the app's model download (App/Detection/Stage2ModelStore.swift): the models are the server's,
/// fetched and compiled before the run (`main.swift`), and `Stage2Classifier` finds them here.
enum Stage2ModelStore {
    static var directory: URL?

    static func installedModelURL(_ model: Stage2Model) -> URL? {
        guard let url = directory?.appendingPathComponent("\(model.modelName).mlmodelc", isDirectory: true),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}
