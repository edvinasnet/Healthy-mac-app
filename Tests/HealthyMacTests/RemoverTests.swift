import XCTest
@testable import HealthyMac

/// Only permanent deletes inside a scratch folder: nothing goes to the Trash and nothing
/// here can reach the administrator prompt.
@MainActor
final class RemoverTests: XCTestCase {
    func testRemovesFilesFoldersAndLinks() async throws {
        let tmp = try TempDir()
        let outside = try TempDir()
        let keep = try outside.file("keep.txt")
        let file = try tmp.file("file.txt")
        let folder = try tmp.dir("folder/sub")
        try tmp.file("folder/sub/x.txt")
        let link = tmp.url.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.url)

        let res = await Remover.remove([file, folder.deletingLastPathComponent(), link], useTrash: false)
        XCTAssertEqual(res.removed.count, 3)
        XCTAssertTrue(res.failed.isEmpty)
        XCTAssertEqual(res.permanent, 0)
        XCTAssertFalse(Remover.exists(file))
        XCTAssertFalse(Remover.exists(link))
        XCTAssertTrue(Remover.exists(keep), "the link's target is untouched")
    }

    func testMissingPathIsNotReportedAsRemoved() async throws {
        let tmp = try TempDir()
        let ghost = tmp.url.appendingPathComponent("never-existed")
        let res = await Remover.remove([ghost], useTrash: false)
        XCTAssertTrue(res.removed.isEmpty)
        XCTAssertEqual(res.missing, [ghost.path])
        XCTAssertEqual(res.gone, [ghost.path])
        XCTAssertTrue(res.summary.contains("already gone"))
    }

    func testProtectedPathsAreBlocked() async {
        let urls = [NSHomeDirectory() + "/Documents", NSHomeDirectory() + "/.ssh/id_ed25519", "/System/Library/x"]
            .map { URL(fileURLWithPath: $0) }
        let res = await Remover.remove(urls, useTrash: false)
        XCTAssertTrue(res.removed.isEmpty)
        XCTAssertTrue(res.missing.isEmpty)
        XCTAssertEqual(res.failed.map(\.reason), Array(repeating: "Blocked by safety guard", count: 3))
    }

    func testBrokenSymlinkCountsAsExisting() throws {
        let tmp = try TempDir()
        let link = tmp.path + "/dangling"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: tmp.path + "/nowhere")
        XCTAssertTrue(Remover.exists(URL(fileURLWithPath: link)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: link))
    }
}
