import XCTest
@testable import HealthyMac

final class OptimizeTests: XCTestCase {
    private func task(_ id: String) -> OptimizeTask { OptimizeTasks.all.first { $0.id == id }! }

    func testTaskIDsAreUniqueAndShellSafe() {
        let ids = OptimizeTasks.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        // Ids are pasted into the root script unquoted.
        for id in ids { XCTAssertTrue(id.allSatisfy { $0.isLetter && $0.isASCII }, id) }
    }

    func testEveryToolExistsAndUsesAnAbsolutePath() {
        for task in OptimizeTasks.all {
            switch task.work {
            case .tools(let commands):
                for command in commands {
                    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: command.path), command.path)
                }
            case .admin(let script):
                // Root must never look a tool up through PATH.
                for part in script.components(separatedBy: "; ") {
                    let tool = String(part.split(separator: " ")[0])
                    XCTAssertTrue(tool.hasPrefix("/"), part)
                    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: tool), tool)
                }
            case .emptyFolders(let folders):
                for folder in folders { XCTAssertTrue(folder.path.hasPrefix(NSHomeDirectory() + "/Library/Logs/"), folder.path) }
            }
        }
    }

    func testDisruptiveJobsAreNotRecommendedAndSayWhy() {
        for id in ["finder", "memory", "spotlight", "snapshots"] {
            XCTAssertFalse(task(id).recommended, id)
            XCTAssertNotNil(task(id).sideEffect, id)
        }
        for task in OptimizeTasks.all where task.recommended { XCTAssertNil(task.sideEffect, task.id) }
    }

    func testAdminScriptHoldsOnlyRootJobs() {
        let script = OptimizeTasks.adminScript(for: [task("dns"), task("quicklook"), task("memory")])
        XCTAssertTrue(script.contains("dscacheutil -flushcache"))
        XCTAssertTrue(script.contains("/usr/sbin/purge"))
        XCTAssertFalse(script.contains("qlmanage"))
        XCTAssertEqual(OptimizeTasks.adminScript(for: [task("quicklook")]), "")
    }

    func testParseAdminOutput() {
        // `do shell script` returns carriage returns between lines.
        let parsed = OptimizeTasks.parseAdminOutput("healthymac-result dns 0\rnoise\rhealthymac-result memory 1\nhealthymac-result bad x")
        XCTAssertEqual(parsed, ["dns": 0, "memory": 1])
    }

    /// The script shape, run without root on stand-in commands: a failing job is reported
    /// and does not stop the next one, and job output cannot forge a result line.
    func testAdminScriptReportsEachJobSeparately() {
        let jobs = [
            OptimizeTask(id: "fails", title: "", detail: "", sideEffect: nil, symbol: "", work: .admin("/usr/bin/false"), recommended: false),
            OptimizeTask(id: "talks", title: "", detail: "", sideEffect: nil, symbol: "",
                         work: .admin("/bin/echo healthymac-result fails 0; /usr/bin/true"), recommended: false),
        ]
        let out = Shell.run("/bin/sh", ["-c", OptimizeTasks.adminScript(for: jobs)])
        XCTAssertEqual(OptimizeTasks.parseAdminOutput(out.stdout), ["fails": 1, "talks": 0])
    }

    func testContentsListsOnlyDirectChildren() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("optimize-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("x".utf8).write(to: dir.appendingPathComponent("a.ips"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("sub/b.ips"))
        let names = OptimizeTasks.contents(of: [dir, dir.appendingPathComponent("missing")]).map(\.lastPathComponent).sorted()
        XCTAssertEqual(names, ["a.ips", "sub"])
    }
}
