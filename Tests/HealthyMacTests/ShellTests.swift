import XCTest
@testable import HealthyMac

final class ShellTests: XCTestCase {
    func testQuote() {
        XCTAssertEqual(Shell.quote("plain"), "'plain'")
        XCTAssertEqual(Shell.quote("it's"), "'it'\\''s'")
        // Round trip through a real shell, with every character that could break out.
        let nasty = "a b'c\"d$e`f\\g;h\ni"
        let out = Shell.run("/bin/sh", ["-c", "printf %s " + Shell.quote(nasty)])
        XCTAssertEqual(out.stdout, nasty)
    }

    func testOutputAndStatus() {
        let out = Shell.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"])
        XCTAssertEqual(out.status, 3)
        XCTAssertFalse(out.ok)
        XCTAssertEqual(out.stdout, "out\n")
        XCTAssertEqual(out.stderr, "err\n")
    }

    func testLargeOutputIsComplete() {
        let out = Shell.run("/bin/sh", ["-c", "head -c 400000 /dev/zero | tr '\\0' a"])
        XCTAssertTrue(out.ok)
        XCTAssertEqual(out.stdout.count, 400_000)
    }

    func testMissingToolFailsCleanly() {
        let out = Shell.run("/nonexistent/tool", [])
        XCTAssertEqual(out.status, -1)
        XCTAssertFalse(out.stderr.isEmpty)
    }

    func testTimeoutStopsTheTool() {
        let start = Date()
        let out = Shell.run("/bin/sleep", ["30"], timeout: 1)
        XCTAssertFalse(out.ok)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testTimeoutKillsAToolThatIgnoresSIGTERM() {
        let start = Date()
        let out = Shell.run("/bin/sh", ["-c", "trap '' TERM; while :; do /bin/sleep 1; done"], timeout: 1)
        XCTAssertFalse(out.ok)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testGrandchildHoldingThePipeDoesNotHang() {
        let start = Date()
        let out = Shell.run("/bin/sh", ["-c", "echo hi; /bin/sleep 20 & exit 0"], timeout: 5)
        XCTAssertEqual(out.stdout, "hi\n")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testChildToolsUseDotDecimals() {
        XCTAssertEqual(Shell.environment["LC_NUMERIC"], "C")
        XCTAssertNil(Shell.environment["LC_ALL"])
        let out = Shell.run("/bin/ps", ["-o", "%cpu=", "-p", "1"])
        XCTAssertNotNil(Double(out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}
