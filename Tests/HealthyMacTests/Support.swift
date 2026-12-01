import Foundation
import XCTest
@testable import HealthyMac

/// A scratch folder under the user's temp directory, removed when the test ends.
final class TempDir {
    let url: URL

    init() throws {
        // Resolved (/private/var/…) so paths match what the file system reports.
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        url = base.appendingPathComponent("HealthyMacTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var path: String { url.path }

    @discardableResult
    func dir(_ rel: String) throws -> URL {
        let u = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @discardableResult
    func file(_ rel: String, bytes: Int = 1, modified: Date? = nil) throws -> URL {
        let u = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x61, count: bytes).write(to: u)
        if let modified { try setModified(u, modified) }
        return u
    }

    func setModified(_ u: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: u.path)
    }
}

func makeApp(
    _ path: String, id: String, name: String? = nil, bundleName: String? = nil, executable: String? = nil
) -> InstalledApp {
    let url = URL(fileURLWithPath: path)
    return InstalledApp(
        url: url, name: name ?? url.deletingPathExtension().lastPathComponent, bundleName: bundleName,
        bundleID: id, version: "1.0", executableName: executable, isAppStore: false, isSystem: false)
}

let supportRoot = SearchRoot(
    url: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support"), kind: "Application Support", system: false)
let crashRoot = SearchRoot(
    url: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/DiagnosticReports"), kind: "Crash Reports", system: false)
