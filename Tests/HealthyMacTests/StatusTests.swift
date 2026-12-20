import XCTest
@testable import HealthyMac

final class StatusTests: XCTestCase {
    // MARK: Rates

    func testCPUUsageFromTicks() {
        let a = CPUTicks(user: 100, system: 50, idle: 850, nice: 0)
        let b = CPUTicks(user: 130, system: 60, idle: 910, nice: 0)
        XCTAssertEqual(CPUTicks.usage(from: a, to: b), 40, accuracy: 1e-9)   // 40 busy of 100
        XCTAssertEqual(CPUTicks.usage(from: a, to: a), 0)
    }

    func testCPUUsageSurvivesCounterWrap() {
        let a = CPUTicks(user: .max - 9, system: 0, idle: .max - 29, nice: 0)
        let b = CPUTicks(user: 10, system: 0, idle: 50, nice: 0)   // +20 busy, +80 idle
        XCTAssertEqual(CPUTicks.usage(from: a, to: b), 20, accuracy: 1e-9)
    }

    func testNetworkDelta() {
        let old = NetCounters(interfaces: ["en0": .init(received: 1000, sent: 500), "en1": .init(received: .max - 99, sent: 0)])
        let new = NetCounters(interfaces: [
            "en0": .init(received: 4000, sent: 700),
            "en1": .init(received: 100, sent: 0),          // wrapped: +200
            "en5": .init(received: 9_999_999, sent: 9_999),   // just appeared: not a burst of traffic
        ])
        let moved = NetCounters.delta(from: old, to: new)
        XCTAssertEqual(moved.received, 3200)
        XCTAssertEqual(moved.sent, 200)
    }

    // MARK: Health

    private let gb: Int64 = 1 << 30

    func testHealthyMacScoresFull() {
        let report = HealthCheck.evaluate(.init(
            diskTotal: 1000 * gb, diskFree: 400 * gb, memoryLevel: 1, swapUsed: 0, memoryTotal: 32 * gb,
            thermal: .nominal, batteryHealth: 97, loadPerCore: 0.3))
        XCTAssertEqual(report.score, 100)
        XCTAssertTrue(report.issues.isEmpty)
        XCTAssertEqual(report.label, "Excellent")
    }

    func testEachProblemIsNamedAndCosts() {
        func issues(_ input: HealthCheck.Input) -> HealthReport { HealthCheck.evaluate(input) }
        XCTAssertEqual(issues(.init(diskTotal: 1000 * gb, diskFree: 150 * gb)).score, 92)
        XCTAssertEqual(issues(.init(diskTotal: 1000 * gb, diskFree: 80 * gb)).score, 80)
        XCTAssertEqual(issues(.init(diskTotal: 1000 * gb, diskFree: 20 * gb)).score, 70)
        XCTAssertEqual(issues(.init(memoryLevel: 2)).score, 85)
        XCTAssertEqual(issues(.init(memoryLevel: 4)).score, 70)
        XCTAssertEqual(issues(.init(swapUsed: 20 * gb, memoryTotal: 32 * gb)).score, 92)
        XCTAssertEqual(issues(.init(thermal: .serious)).score, 80)
        XCTAssertEqual(issues(.init(batteryHealth: 75)).score, 92)
        XCTAssertEqual(issues(.init(batteryHealth: 60)).score, 85)
        XCTAssertEqual(issues(.init(loadPerCore: 1.5)).score, 92)
        for input in [HealthCheck.Input(memoryLevel: 4), .init(thermal: .critical), .init(batteryHealth: 60)] {
            XCTAssertEqual(issues(input).issues.count, 1)
        }
        // Unknown disk size and no battery are not problems.
        XCTAssertEqual(issues(.init()).score, 100)
    }

    func testScoreNeverGoesBelowZeroAndLabelsFollow() {
        let report = HealthCheck.evaluate(.init(
            diskTotal: 1000 * gb, diskFree: 1 * gb, memoryLevel: 4, swapUsed: 40 * gb, memoryTotal: 32 * gb,
            thermal: .critical, batteryHealth: 50, loadPerCore: 5))
        XCTAssertEqual(report.score, 0)
        XCTAssertEqual(report.label, "Poor")
        XCTAssertEqual(report.issues.count, 6)
        XCTAssertEqual(HealthReport(score: 85, issues: []).label, "Good")
        XCTAssertEqual(HealthReport(score: 60, issues: []).label, "Fair")
    }

    // MARK: Process groups

    func testProcessesAreGroupedByApp() throws {
        let ps = """
          501  12.5 1048576 /Applications/Parallels Desktop.app/Contents/MacOS/prl_client_app
          502  70.0 2097152 /Applications/Parallels Desktop.app/Contents/MacOS/Parallels VM.app/Contents/MacOS/prl_vm_app
          600   1.0  102400 /usr/local/bin/node
          601   2.0  204800 /opt/homebrew/bin/node
            1   0.1   20480 /sbin/launchd
        garbage line
        """
        let groups = Dictionary(uniqueKeysWithValues: ProcessGroups.parse(ps).map { ($0.name, $0) })
        XCTAssertEqual(groups.count, 3)

        let parallels = try XCTUnwrap(groups["Parallels Desktop"])
        XCTAssertEqual(parallels.count, 2)
        XCTAssertEqual(parallels.memBytes, 3 * 1024 * 1024 * 1024)
        XCTAssertEqual(parallels.cpu, 82.5, accuracy: 1e-9)
        XCTAssertEqual(parallels.appPath, "/Applications/Parallels Desktop.app")

        let node = try XCTUnwrap(groups["node"])
        XCTAssertEqual(node.count, 2)
        XCTAssertNil(node.appPath)
        XCTAssertEqual(groups["launchd"]?.count, 1)
    }

    func testOwningApp() {
        XCTAssertEqual(ProcessGroups.owningApp(of: "/Applications/X.app/Contents/Frameworks/Y Helper.app/Contents/MacOS/Y"), "/Applications/X.app")
        XCTAssertNil(ProcessGroups.owningApp(of: "/usr/bin/ssh"))
        XCTAssertNil(ProcessGroups.owningApp(of: "relative.app/x"))
    }

    // MARK: Formatting and drawing

    func testFormatting() {
        XCTAssertTrue(StatusFormat.rate(8 * 1024).hasSuffix("KB/s"))
        XCTAssertTrue(StatusFormat.rate(3 * 1024 * 1024).hasSuffix("MB/s"))
        XCTAssertTrue(StatusFormat.rate(-5).hasSuffix("/s"))
        XCTAssertEqual(StatusFormat.thermal(.nominal).label, "Normal")
        XCTAssertFalse(StatusFormat.duration(13 * 3600).isEmpty)
    }

    func testSparklinePoints() {
        let size = CGSize(width: 90, height: 30)
        let points = Sparkline.points([0, 50, 100, 500], top: 100, size: size, slots: 10)
        XCTAssertEqual(points.count, 4)
        XCTAssertEqual(points.last!.x, 90, accuracy: 1e-9, "newest value sits at the right edge")
        XCTAssertEqual(points[0].x, 60, accuracy: 1e-9)
        XCTAssertGreaterThan(points[0].y, points[1].y, "higher values are drawn higher")
        XCTAssertEqual(points[2].y, points[3].y, "values above the scale are clamped")
        for p in points { XCTAssertTrue((0...30).contains(p.y)) }
        XCTAssertTrue(Sparkline.points([1], top: 0, size: size, slots: 10).isEmpty)
    }

    // MARK: Live readings

    func testLiveReadingsAreSane() throws {
        let s = SystemSampler.snapshot()
        XCTAssertNotNil(s.cpu)
        let memory = try XCTUnwrap(s.memory)
        XCTAssertEqual(memory.total, Int64(ProcessInfo.processInfo.physicalMemory))
        XCTAssertGreaterThan(memory.used, 0)
        XCTAssertLessThanOrEqual(memory.used, memory.total)
        XCTAssertTrue((0...100).contains(memory.pressure))
        XCTAssertTrue([1, 2, 4].contains(memory.level))
        let disk = try XCTUnwrap(s.disk)
        XCTAssertGreaterThan(disk.total, disk.free)
        if let gpu = s.gpu { XCTAssertTrue((0...100).contains(gpu)) }
        if let battery = s.battery { XCTAssertTrue((0...100).contains(battery.percent)) }
        XCTAssertGreaterThan(SystemSampler.cores, 0)
        XCTAssertNotNil(SystemSampler.bootTime)
        XCTAssertFalse(ProcessGroups.scan().isEmpty)
    }
}
