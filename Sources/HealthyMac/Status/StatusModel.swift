import AppKit
import Observation

@MainActor
@Observable
final class StatusModel {
    enum Sort: String, CaseIterable, Identifiable {
        case memory = "Memory", cpu = "CPU"
        var id: String { rawValue }
    }

    /// Seconds between readings, and how many are kept for the sparklines (2 minutes).
    static let interval = 2.0
    static let historyLength = 60

    private(set) var loaded = false
    private(set) var cpu = 0.0
    private(set) var cpuHistory: [Double] = []
    private(set) var loadAverage = 0.0
    private(set) var gpu: Double?
    private(set) var gpuHistory: [Double] = []
    private(set) var memory: MemoryStats?
    private(set) var memoryHistory: [Double] = []
    private(set) var battery: BatteryStats?
    private(set) var disk: (total: Int64, free: Int64)?
    /// Bytes per second.
    private(set) var netDown = 0.0
    private(set) var netUp = 0.0
    private(set) var netHistory: [Double] = []
    private(set) var thermal: ProcessInfo.ThermalState = .nominal
    private(set) var groups: [ProcGroup] = []
    var sort: Sort = .memory

    private var previous: SystemSnapshot?
    private var loop: Task<Void, Never>?
    private var tick = 0

    var health: HealthReport {
        HealthCheck.evaluate(.init(
            diskTotal: disk?.total ?? 0, diskFree: disk?.free ?? 0,
            memoryLevel: memory?.level ?? 1, swapUsed: memory?.swapUsed ?? 0, memoryTotal: memory?.total ?? 0,
            thermal: thermal, batteryHealth: battery?.health,
            loadPerCore: loadAverage / Double(max(SystemSampler.cores, 1))))
    }

    var topGroups: [ProcGroup] {
        let sorted = switch sort {
        case .memory: groups.sorted { $0.memBytes > $1.memBytes }
        case .cpu: groups.sorted { $0.cpu > $1.cpu }
        }
        return Array(sorted.prefix(10))
    }

    func start() {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled {
                if AppVisibility.isVisible || !loaded { await sample() }
                try? await Task.sleep(for: .seconds(Self.interval))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        previous = nil   // rates need two readings close together
    }

    private func sample() async {
        // Asking for the volume's free space is slow (about 10 ms) and it changes slowly.
        let withDisk = tick % 15 == 0
        let snapshot = await Task.detached { SystemSampler.snapshot(includeDisk: withDisk) }.value
        apply(snapshot)
        // The process list costs a `ps` run; every third reading is plenty.
        if tick % 3 == 0 { groups = await Task.detached { ProcessGroups.scan() }.value }
        tick += 1
    }

    private func apply(_ s: SystemSnapshot) {
        if let old = previous {
            if let a = old.cpu, let b = s.cpu {
                cpu = CPUTicks.usage(from: a, to: b)
                push(cpu, to: &cpuHistory)
            }
            let seconds = s.time.timeIntervalSince(old.time)
            if seconds > 0 {
                let moved = NetCounters.delta(from: old.net, to: s.net)
                netDown = Double(moved.received) / seconds
                netUp = Double(moved.sent) / seconds
                push(netDown + netUp, to: &netHistory)
            }
        }
        loadAverage = s.loadAverage
        gpu = s.gpu
        if let gpu { push(gpu, to: &gpuHistory) }
        memory = s.memory
        if let memory { push(memory.usedPercent, to: &memoryHistory) }
        battery = s.battery
        if let d = s.disk { disk = d }
        thermal = s.thermal
        previous = s
        loaded = true
    }

    private func push(_ value: Double, to history: inout [Double]) {
        history.append(value)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }
}

enum StatusFormat {
    /// "8 KB/s", "1.2 MB/s"
    static func rate(_ bytesPerSecond: Double) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowedUnits = bytesPerSecond < 1024 * 1024 ? [.useKB] : [.useMB, .useGB]
        f.zeroPadsFractionDigits = false
        return f.string(fromByteCount: Int64(max(0, bytesPerSecond))) + "/s"
    }

    /// A number in the user's locale, so it matches the sizes shown next to it.
    static func number(_ value: Double, digits: Int = 0) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    /// Memory sizes count in powers of two (a "24 GB" Mac), unlike disk sizes.
    static func memory(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }

    /// "13 hours", "3 days"
    static func duration(_ seconds: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.maximumUnitCount = 1
        f.allowedUnits = seconds < 3600 ? [.minute] : (seconds < 2 * 86400 ? [.hour] : [.day])
        return f.string(from: max(60, seconds)) ?? ""
    }

    static func thermal(_ state: ProcessInfo.ThermalState) -> (label: String, detail: String, symbol: String) {
        switch state {
        case .nominal: ("Normal", "No slowdown from heat", "checkmark.circle")
        case .fair: ("Warm", "Fans may speed up", "thermometer.medium")
        case .serious: ("Hot", "macOS is slowing the Mac down", "exclamationmark.triangle")
        case .critical: ("Overheating", "macOS is slowing the Mac down hard", "exclamationmark.octagon")
        @unknown default: ("Unknown", "", "questionmark.circle")
        }
    }
}
