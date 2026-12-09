import Foundation

/// This process's CPU time and memory, for the console log's `stats` line.
/// CPU is user plus system seconds from `getrusage`, so work on the Neural
/// Engine or GPU does not show in it; memory is the physical footprint.
enum ProcessStats {
    struct Sample {
        let cpuSeconds: Double
        let wall: Date
        let footprintMB: Double
    }

    static func sample() -> Sample {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        return Sample(cpuSeconds: cpu, wall: Date(), footprintMB: footprintMB())
    }

    /// Percent of one core used between two samples.
    static func cpuPercent(from start: Sample, to end: Sample) -> Int {
        let wall = end.wall.timeIntervalSince(start.wall)
        guard wall > 0 else { return 0 }
        return Int(((end.cpuSeconds - start.cpuSeconds) / wall * 100).rounded())
    }

    static var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static var lowPowerMode: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private static func footprintMB() -> Double {
        #if canImport(Darwin)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1_048_576
        #else
        return 0
        #endif
    }
}
