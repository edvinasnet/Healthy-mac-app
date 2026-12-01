import XCTest
@testable import HealthyMac

final class ProcessTests: XCTestCase {
    private func proc(_ pid: Int32, parent: Int32 = 1, name: String = "node", command: String? = nil,
                      ports: [Int] = [], start: Int = 0) -> ProcInfo {
        var p = ProcInfo(pid: pid, ppid: parent, user: "me", cpu: 0, rssKB: 0, uptime: 0,
                         command: command ?? name, name: name, executablePath: nil, startTime: start)
        p.ports = ports
        return p
    }

    func testParseElapsed() {
        XCTAssertEqual(ProcessScanner.parseElapsed("00:07"), 7)
        XCTAssertEqual(ProcessScanner.parseElapsed("12:34"), 754)
        XCTAssertEqual(ProcessScanner.parseElapsed("01:02:03"), 3723)
        XCTAssertEqual(ProcessScanner.parseElapsed("2-01:02:03"), 2 * 86400 + 3723)
        XCTAssertEqual(ProcessScanner.parseElapsed(""), 0)
    }

    func testCategorize() {
        XCTAssertEqual(ProcessScanner.categorize(proc(10, name: "claude")), .ai)
        XCTAssertEqual(ProcessScanner.categorize(proc(10, name: "node", command: "node /x/node_modules/@anthropic-ai/y")), .ai)
        XCTAssertEqual(ProcessScanner.categorize(proc(10, name: "com.docker.backend", command: "/x/com.docker.backend")), .docker)
        XCTAssertEqual(ProcessScanner.categorize(proc(10, name: "node", command: "node server.js")), .node)
        XCTAssertEqual(ProcessScanner.categorize(proc(10, name: "python3.12", command: "python3.12 app.py")), .python)
        XCTAssertEqual(ProcessScanner.categorize(proc(10, name: "nginx", ports: [8080])), .server)
        XCTAssertEqual(ProcessScanner.categorize(proc(10, name: "zsh", command: "-zsh")), .other)
    }

    func testDescendantsComeBeforeParents() {
        let procs = [proc(10), proc(11, parent: 10), proc(12, parent: 11), proc(13, parent: 10), proc(20)]
        let order = ProcessKiller.withDescendants([10], in: procs)
        XCTAssertEqual(Set(order), [10, 11, 12, 13])
        XCTAssertEqual(order.last, 10)
        XCTAssertLessThan(order.firstIndex(of: 12)!, order.firstIndex(of: 11)!)
        // Selecting parent and child together lists each pid once.
        XCTAssertEqual(ProcessKiller.withDescendants([10, 11], in: procs).count, 4)
    }

    func testKillableRules() {
        let procs = [proc(10), proc(50, name: "WindowServer"), proc(1, parent: 0, name: "launchd")]
        XCTAssertTrue(ProcessKiller.isKillable(10, in: procs))
        XCTAssertFalse(ProcessKiller.isKillable(50, in: procs), "critical system process")
        XCTAssertFalse(ProcessKiller.isKillable(1, in: procs))
        XCTAssertFalse(ProcessKiller.isKillable(getpid(), in: procs + [proc(getpid())]), "ourselves")
        XCTAssertFalse(ProcessKiller.isKillable(999, in: procs), "not in the list")
    }

    func testIdentityFollowsStartTime() throws {
        let me = getpid()
        let start = try XCTUnwrap(ProcessScanner.startTime(me))
        XCTAssertTrue(ProcessKiller.isSame(proc(me, start: start)))
        XCTAssertFalse(ProcessKiller.isSame(proc(me, start: start - 100)), "same pid, different process")
        XCTAssertFalse(ProcessKiller.isSame(proc(me, start: 0)), "unknown start time")
        XCTAssertNil(ProcessScanner.startTime(99_999_999))
    }

    func testScanFindsRealProcessesWithStartTimes() {
        let procs = ProcessScanner.scan()
        XCTAssertGreaterThan(procs.count, 10)
        XCTAssertFalse(procs.contains { $0.pid == getpid() }, "own process is hidden")
        let launchd = procs.first { $0.pid == 1 }
        XCTAssertEqual(launchd?.name, "launchd")
        XCTAssertGreaterThan(launchd?.startTime ?? 0, 0)
    }
}
