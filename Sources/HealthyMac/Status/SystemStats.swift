import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Kernel CPU time counters since boot (they wrap around; always subtract with `&-`).
struct CPUTicks: Equatable, Sendable {
    var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32

    /// Share of time the CPUs were busy between two readings, 0…100.
    static func usage(from old: CPUTicks, to new: CPUTicks) -> Double {
        let busy = Double(new.user &- old.user) + Double(new.system &- old.system) + Double(new.nice &- old.nice)
        let total = busy + Double(new.idle &- old.idle)
        return total > 0 ? min(100, busy / total * 100) : 0
    }
}

struct MemoryStats: Equatable, Sendable {
    var total: Int64
    /// App memory + wired + compressed: "Memory Used" in Activity Monitor.
    var used: Int64
    var swapUsed: Int64
    /// 0…100: how little memory the system can still hand out.
    var pressure: Int
    /// The kernel's own verdict: 1 normal, 2 warning, 4 critical.
    var level: Int

    var usedPercent: Double { total > 0 ? Double(used) / Double(total) * 100 : 0 }
}

struct BatteryStats: Equatable, Sendable {
    var percent: Int
    var charging: Bool
    var onAC: Bool
    var adapterWatts: Int?
    var minutesLeft: Int?
    var cycles: Int?
    /// Full-charge capacity against design capacity, percent.
    var health: Int?
    var temperature: Double?
}

/// Bytes received/sent per network interface since boot (32-bit, wrapping).
struct NetCounters: Equatable, Sendable {
    var interfaces: [String: Pair] = [:]

    struct Pair: Equatable, Sendable { var received: UInt32, sent: UInt32 }

    /// Bytes moved between two readings. Interfaces that appeared in between are skipped.
    static func delta(from old: NetCounters, to new: NetCounters) -> (received: Int64, sent: Int64) {
        var received: Int64 = 0
        var sent: Int64 = 0
        for (name, now) in new.interfaces {
            guard let before = old.interfaces[name] else { continue }
            received += Int64(now.received &- before.received)
            sent += Int64(now.sent &- before.sent)
        }
        return (received, sent)
    }
}

/// One reading of everything the Status screen shows. Cheap: a few kernel calls, no tools.
struct SystemSnapshot: Sendable {
    var time = Date()
    var cpu: CPUTicks?
    var loadAverage: Double = 0
    var gpu: Double?
    var memory: MemoryStats?
    var battery: BatteryStats?
    var disk: (total: Int64, free: Int64)?
    var net = NetCounters()
    var thermal: ProcessInfo.ThermalState = .nominal
}

enum SystemSampler {
    static func snapshot(includeDisk: Bool = true) -> SystemSnapshot {
        var s = SystemSnapshot()
        s.cpu = cpuTicks()
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) > 0 { s.loadAverage = loads[0] }
        s.gpu = gpuUtilization()
        s.memory = memory()
        s.battery = battery()
        if includeDisk { s.disk = DiskScanner.volumeInfo(for: NSHomeDirectory()) }
        s.net = netCounters()
        s.thermal = ProcessInfo.processInfo.thermalState
        return s
    }

    // MARK: Machine facts (do not change while running)

    static let chip: String = sysctlString("machdep.cpu.brand_string") ?? "Mac"
    static let cores = ProcessInfo.processInfo.activeProcessorCount
    static let physicalMemory = Int64(ProcessInfo.processInfo.physicalMemory)
    static let osVersion: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    }()

    static let bootTime: Date? = {
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec))
    }()

    // MARK: Readings

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks   // user, system, idle, nice
        return CPUTicks(user: t.0, system: t.1, idle: t.2, nice: t.3)
    }

    static func memory() -> MemoryStats? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = Int64(vm_kernel_page_size)
        let app = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
        let used = (max(app, 0) + Int64(stats.wire_count) + Int64(stats.compressor_page_count)) * page

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.stride
        let swapUsed = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 ? Int64(swap.xsu_used) : 0

        // kern.memorystatus_level is the percentage of memory still available.
        let available = sysctlInt("kern.memorystatus_level") ?? 100
        return MemoryStats(
            total: physicalMemory, used: min(used, physicalMemory), swapUsed: swapUsed,
            pressure: max(0, min(100, 100 - available)),
            level: sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1)
    }

    /// Busiest GPU, 0…100. Nil when the driver does not report it.
    static func gpuUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(
                service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue
            else { continue }
            best = max(best ?? 0, min(100, value))
        }
        return best
    }

    /// Nil on Macs without a battery.
    static func battery() -> BatteryStats? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }
            let current = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = max(d[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            let onAC = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let minutes = (charging ? d[kIOPSTimeToFullChargeKey] : d[kIOPSTimeToEmptyKey]) as? Int
            var stats = BatteryStats(
                percent: min(100, current * 100 / maximum), charging: charging, onAC: onAC,
                minutesLeft: minutes.flatMap { $0 > 0 ? $0 : nil })
            if onAC, let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
                stats.adapterWatts = adapter[kIOPSPowerAdapterWattsKey] as? Int
            }

            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            if service != 0 {
                defer { IOObjectRelease(service) }
                func number(_ key: String) -> Int? {
                    (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? NSNumber)?.intValue
                }
                stats.cycles = number("CycleCount")
                if let full = number("AppleRawMaxCapacity"), let design = number("DesignCapacity"), design > 0 {
                    stats.health = min(100, Int((Double(full) / Double(design) * 100).rounded()))
                }
                // Hundredths of a degree Celsius.
                if let t = number("Temperature"), t > 0 { stats.temperature = Double(t) / 100 }
            }
            return stats
        }
        return nil
    }

    /// Wi-Fi, Ethernet and cellular interfaces. Tunnels are left out: their traffic is
    /// already counted on the interface that carries it.
    static func netCounters() -> NetCounters {
        var counters = NetCounters()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return counters }
        defer { freeifaddrs(list) }
        var cursor = list
        while let entry = cursor {
            cursor = entry.pointee.ifa_next
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.pointee.ifa_data
            else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            counters.interfaces[name] = .init(received: d.ifi_ibytes, sent: d.ifi_obytes)
        }
        return counters
    }

    // MARK: sysctl

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.stride
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let s = String(cString: buffer)
        return s.isEmpty ? nil : s
    }
}
