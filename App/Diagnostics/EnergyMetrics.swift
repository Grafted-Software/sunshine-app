import Foundation
import MetricKit

/// Keeps the latest daily MetricKit CPU, GPU and background time for Diagnostics. Nothing else is stored.
final class EnergyMetrics: NSObject, MXMetricManagerSubscriber {
    static let shared = EnergyMetrics()

    static func start() {
        MXMetricManager.shared.add(shared)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        guard let latest = payloads.max(by: { $0.timeStampEnd < $1.timeStampEnd }),
              let cpu = latest.cpuMetrics?.cumulativeCPUTime,
              let foreground = latest.applicationTimeMetrics?.cumulativeForegroundTime,
              let background = latest.applicationTimeMetrics?.cumulativeBackgroundTime else {
            return
        }
        // ponytail: no GPU metric in a payload means no GPU time that day.
        let gpu = latest.gpuMetrics?.cumulativeGPUTime.converted(to: .seconds).value ?? 0
        CaptureDefaults.energySeconds = [
            cpu.converted(to: .seconds).value,
            gpu,
            foreground.converted(to: .seconds).value,
            background.converted(to: .seconds).value
        ]
        CaptureLog.line("energy-metrics stored")
    }

    /// "Yesterday: CPU 3m 12s · GPU 41s · foreground 1h 10m · background 2h 05m".
    static var summary: String {
        guard let seconds = CaptureDefaults.energySeconds, seconds.count == 4 else {
            return "Energy data arrives after the first full day"
        }
        return "Yesterday: CPU \(duration(seconds[0])) · GPU \(duration(seconds[1]))"
            + " · foreground \(duration(seconds[2])) · background \(duration(seconds[3]))"
    }

    static func duration(_ value: Double) -> String {
        let total = Int(max(0, value).rounded())
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let seconds = total % 60
        if hours > 0 { return "\(hours)h " + String(format: "%02dm", minutes) }
        if minutes > 0 { return "\(minutes)m \(seconds)s" }
        return "\(seconds)s"
    }
}
