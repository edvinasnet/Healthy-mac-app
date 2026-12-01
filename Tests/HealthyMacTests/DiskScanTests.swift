import XCTest
@testable import HealthyMac

final class DiskScanTests: XCTestCase {
    private func scan(_ tmp: TempDir) -> ScanResult {
        DiskScanner.scan(root: tmp.path, alias: tmp.path, cancel: ScanCancel()) { _ in }
    }

    private let mb = 1 << 20

    func testJunkRulesNeedTheirMarkerFiles() throws {
        let tmp = try TempDir()
        try tmp.dir("a/node_modules")
        try tmp.file("a/package.json")
        try tmp.dir("b/node_modules")
        try tmp.dir("c/target")
        try tmp.file("c/Cargo.toml")
        try tmp.dir("d/target")
        try tmp.file("e/.venv/pyvenv.cfg")
        try tmp.dir("f/.venv")
        try tmp.dir("g/DerivedData")

        func kind(_ rel: String) -> String? {
            JunkRules.match(name: (rel as NSString).lastPathComponent, path: tmp.path + "/" + rel)?.kind
        }
        XCTAssertEqual(kind("a/node_modules"), "node_modules")
        XCTAssertNil(kind("b/node_modules"), "no package.json next to it")
        XCTAssertEqual(kind("c/target"), "Rust build")
        XCTAssertNil(kind("d/target"), "a folder that just happens to be called target")
        XCTAssertEqual(kind("e/.venv"), "Python virtualenv")
        XCTAssertNil(kind("f/.venv"))
        XCTAssertEqual(kind("g/DerivedData"), "Xcode DerivedData")
        XCTAssertNil(kind("a"))
    }

    func testPreciousCachesAreMarked() {
        let home = NSHomeDirectory()
        XCTAssertEqual(JunkRules.pathRules[home + "/Library/Developer/Xcode/Archives"]?.precious, true)
        XCTAssertEqual(JunkRules.pathRules[home + "/.ollama/models"]?.precious, true)
        XCTAssertEqual(JunkRules.pathRules[home + "/.npm/_cacache"]?.precious, false)
    }

    func testScanSizesAndJunk() throws {
        let tmp = try TempDir()
        try tmp.file("proj/package.json")
        try tmp.file("proj/node_modules/big/a.bin", bytes: 2 * mb)
        try tmp.file("proj/node_modules/big/deep/b.bin", bytes: mb)
        try tmp.file("proj/src/main.js", bytes: 10)
        try tmp.file("media/movie.bin", bytes: 30 * mb)
        try tmp.file("small/node_modules/x.js", bytes: 10)   // under 1 MB, and no package.json

        let res = scan(tmp)
        XCTAssertFalse(res.cancelled)
        XCTAssertEqual(res.files, 6)
        XCTAssertGreaterThanOrEqual(res.root.size, Int64(33 * mb))

        XCTAssertEqual(res.junk.map(\.path), [tmp.path + "/proj/node_modules"])
        let junk = try XCTUnwrap(res.junk.first)
        XCTAssertGreaterThanOrEqual(junk.node.size, Int64(3 * mb))
        XCTAssertTrue(junk.node.children.isEmpty, "generated folders are not expanded")

        // 30 MB file: kept in the tree (≥ 25 MB) but not a "large file" (< 100 MB).
        let media = try XCTUnwrap(res.root.children.first { $0.name == "media" })
        XCTAssertEqual(media.children.map(\.name), ["movie.bin"])
        XCTAssertTrue(res.largeFiles.isEmpty)
        XCTAssertEqual(media.children.first?.path, tmp.path + "/media/movie.bin")
    }

    func testGeneratedFolderAgeIsItsNewestFile() throws {
        let tmp = try TempDir()
        let old = Date(timeIntervalSinceNow: -90 * 86400)
        let recent = Date(timeIntervalSinceNow: -2 * 86400)
        try tmp.file("active/package.json")
        try tmp.file("active/node_modules/pkg/old.bin", bytes: 2 * mb, modified: old)
        try tmp.file("active/node_modules/pkg/deep/new.js", modified: recent)
        try tmp.file("stale/package.json")
        try tmp.file("stale/node_modules/pkg/old.bin", bytes: 2 * mb, modified: old)
        // The folders themselves look old in both projects.
        for rel in ["active/node_modules/pkg/deep", "active/node_modules/pkg", "active/node_modules",
                    "stale/node_modules/pkg", "stale/node_modules"] {
            try tmp.setModified(tmp.url.appendingPathComponent(rel), old)
        }

        let res = scan(tmp)
        let cutoff = Date(timeIntervalSinceNow: -30 * 86400)
        let active = try XCTUnwrap(res.junk.first { $0.path.contains("/active/") }?.node.modified)
        let stale = try XCTUnwrap(res.junk.first { $0.path.contains("/stale/") }?.node.modified)
        XCTAssertGreaterThan(active, cutoff, "a file inside changed 2 days ago")
        XCTAssertLessThan(stale, cutoff)
    }

    func testSymlinksAreNotFollowedAndHardLinksCountOnce() throws {
        let tmp = try TempDir()
        let outside = try TempDir()
        try outside.file("huge.bin", bytes: 40 * mb)
        try tmp.file("data/a.bin", bytes: 30 * mb)
        try FileManager.default.createSymbolicLink(atPath: tmp.path + "/link", withDestinationPath: outside.path)
        try FileManager.default.linkItem(atPath: tmp.path + "/data/a.bin", toPath: tmp.path + "/data/b.bin")

        let res = scan(tmp)
        XCTAssertLessThan(res.root.size, Int64(35 * mb))
        XCTAssertGreaterThanOrEqual(res.root.size, Int64(30 * mb))
    }

    func testCancelledScanStillAddsUp() throws {
        let tmp = try TempDir()
        try tmp.file("a/x.bin", bytes: mb)
        let cancel = ScanCancel()
        cancel.cancel()
        let res = DiskScanner.scan(root: tmp.path, alias: tmp.path, cancel: cancel) { _ in }
        XCTAssertEqual(res.root.path, tmp.path)   // too few entries to hit the cancel check: full result
        XCTAssertGreaterThanOrEqual(res.root.size, Int64(mb))
    }
}
