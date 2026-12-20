import Foundation

/// Turns the current readings into one score and a list of what is wrong.
struct HealthReport: Equatable {
    let score: Int
    let issues: [String]

    var label: String {
        switch score {
        case 90...: "Excellent"
        case 70..<90: "Good"
        case 50..<70: "Fair"
        default: "Poor"
        }
    }
}

enum HealthCheck {
    struct Input {
        var diskTotal: Int64 = 0
        var diskFree: Int64 = 0
        /// Kernel memory pressure level: 1 normal, 2 warning, 4 critical.
        var memoryLevel = 1
        var swapUsed: Int64 = 0
        var memoryTotal: Int64 = 0
        var thermal: ProcessInfo.ThermalState = .nominal
        var batteryHealth: Int?
        /// 1-minute load average divided by the number of cores.
        var loadPerCore: Double = 0
    }

    static func evaluate(_ i: Input) -> HealthReport {
        var score = 100
        var issues: [String] = []
        func deduct(_ points: Int, _ issue: String) {
            score -= points
            issues.append(issue)
        }

        if i.diskTotal > 0 {
            let free = Double(i.diskFree) / Double(i.diskTotal)
            if free < 0.05 {
                deduct(30, "Disk almost full — \(FileSize.format(i.diskFree)) free")
            } else if free < 0.10 {
                deduct(20, "Disk space low — \(FileSize.format(i.diskFree)) free")
            } else if free < 0.20 {
                deduct(8, "Less than 20% of the disk is free")
            }
        }

        if i.memoryLevel >= 4 {
            deduct(30, "Memory pressure is critical")
        } else if i.memoryLevel >= 2 {
            deduct(15, "Memory pressure is high")
        }
        if i.memoryTotal > 0, i.swapUsed > i.memoryTotal / 2 {
            deduct(8, "Heavy swap use — \(StatusFormat.memory(i.swapUsed))")
        }

        switch i.thermal {
        case .critical: deduct(30, "Overheating — macOS is slowing the Mac down hard")
        case .serious: deduct(20, "Running hot — macOS is slowing the Mac down")
        case .fair: deduct(5, "Slightly warm")
        default: break
        }

        if let health = i.batteryHealth {
            if health < 70 {
                deduct(15, "Battery holds \(health)% of its original capacity")
            } else if health < 80 {
                deduct(8, "Battery holds \(health)% of its original capacity")
            }
        }

        if i.loadPerCore > 2 {
            deduct(15, "CPU heavily overloaded")
        } else if i.loadPerCore > 1.2 {
            deduct(8, "More work queued than the CPU cores can run")
        }

        return HealthReport(score: max(0, score), issues: issues)
    }
}
