// For the Screen Time targets and `tests/AskFirst` (scripts/linux-typecheck). Not part of any build.
import Foundation

/// Foundation on Linux has no App Groups. The test that runs sets a folder.
extension FileManager {
    static var appGroupFolder: URL?
    func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL? { Self.appGroupFolder }
}
