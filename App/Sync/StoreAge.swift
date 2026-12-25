#if os(iOS)
import DeclaredAgeRange
import UIKit

/// The App Store's own answer, asked only where Apple says a law requires it. It wins over the age question. Only iOS
/// comes from a store: the Mac, Windows and Android apps are downloaded from the website.
enum StoreAge {
    @MainActor
    static func check() async -> AgeGroup? {
        do {
            guard try await AgeRangeService.shared.requiredRegulatoryFeatures.contains(.declaredAgeRangeRequired),
                  let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.windows.first }).first,
                  let controller = window.rootViewController else { return nil }
            // Apple may swap these for the ages the local law uses.
            let response = try await AgeRangeService.shared.requestAgeRange(ageGates: 13, 16, 18, in: controller)
            guard case .sharing(let range) = response else { return nil }
            return AgeGroup(lower: range.lowerBound, upper: range.upperBound)
        } catch {
            CaptureLog.line("store-age-failed \(error)")
            return nil
        }
    }
}
#endif
