import XCTest
@testable import HealthyMac

final class LeftoverDiscoveryTests: XCTestCase {
    private func root(_ tmp: TempDir, _ path: String, kind: String = "Application Support") throws -> SearchRoot {
        SearchRoot(url: try tmp.dir(path), kind: kind, system: false)
    }

    private func path(_ url: URL) -> String { SafetyGuard.canonical(url.standardizedFileURL.path) }

    private let workbench = makeApp("/Applications/NVIDIA AI Workbench.app", id: "com.nvidia.workbench")

    func testNestedProductIsFoundWithoutSelectingVendorOrSibling() throws {
        let tmp = try TempDir()
        let r = try root(tmp, "Support")
        let product = try tmp.dir("Support/NVIDIA/AI Workbench")
        let shared = try tmp.dir("Support/NVIDIA/Shared")
        let sibling = try tmp.dir("Support/NVIDIA/Other Product")
        try tmp.dir("Support/Microsoft/AI Workbench") // Same name, different owner.
        let found = LeftoverFinder.find(for: workbench, otherApps: [workbench], appListComplete: true, roots: [r])
        XCTAssertEqual(Set(found.map { path($0.url) }), [path(product)])
        XCTAssertEqual(found.first?.confidence, .likely)
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path))
    }

    func testNestedSharedDataIsNotPreselectedWithOtherVendorAppOrDuplicate() throws {
        let tmp = try TempDir()
        let r = try root(tmp, "Support")
        try tmp.dir("Support/NVIDIA/AI Workbench")
        let shared = try tmp.dir("Support/NVIDIA/com.nvidia.shared")
        let other = makeApp("/Applications/Other.app", id: "com.nvidia.other")
        let found = LeftoverFinder.find(for: workbench, otherApps: [workbench, other], appListComplete: true, roots: [r])
        XCTAssertEqual(found.first { path($0.url) == path(shared) }?.confidence, .vendor)
        let alone = LeftoverFinder.find(for: workbench, otherApps: [workbench], appListComplete: true, roots: [r])
        XCTAssertEqual(alone.first { path($0.url) == path(shared) }?.confidence, .vendor)
        let duplicate = makeApp("/Users/Shared/Workbench.app", id: workbench.bundleID)
        let duplicateResults = LeftoverFinder.find(for: workbench, otherApps: [workbench, duplicate], appListComplete: true, roots: [r])
        XCTAssertFalse(duplicateResults.isEmpty)
        XCTAssertTrue(duplicateResults.allSatisfy { $0.confidence == .vendor })
    }

    func testProductAliasCannotSelectAnotherAppsName() throws {
        let tmp = try TempDir()
        let r = try root(tmp, "Support")
        try tmp.dir("Support/NVIDIA/AI Workbench")
        let other = makeApp("/Applications/AI Workbench.app", id: "com.other.workbench")
        XCTAssertTrue(LeftoverFinder.find(for: workbench, otherApps: [workbench, other], roots: [r]).isEmpty)
    }

    func testVendorTraversalDoesNotFollowSymlinksOrSearchDeeper() throws {
        let tmp = try TempDir()
        let r = try root(tmp, "Support")
        let target = try tmp.dir("Outside/AI Workbench")
        try FileManager.default.createSymbolicLink(at: r.url.appendingPathComponent("NVIDIA"), withDestinationURL: target.deletingLastPathComponent())
        XCTAssertTrue(LeftoverFinder.find(for: workbench, roots: [r]).isEmpty)
        XCTAssertTrue(OrphanFinder.find(installed: [], roots: [r], applicationExists: { _ in false }).isEmpty)
        let otherRoot = try root(tmp, "Other")
        try tmp.dir("Other/NVIDIA/Wrapper/AI Workbench")
        XCTAssertTrue(LeftoverFinder.find(for: workbench, roots: [otherRoot]).isEmpty)
    }

    func testConfigurationDetectionAndInstalledAppProtection() throws {
        let tmp = try TempDir()
        let r = try root(tmp, ".config", kind: "Configuration")
        let tolaria = try tmp.dir(".config/com.tolaria.app")
        let iterm = try tmp.dir(".config/iterm2")
        try tmp.dir(".config/gh") // Cannot infer ownership of arbitrary CLI settings.
        let app = makeApp("/Applications/Tolaria.app", id: "com.tolaria.app")
        let terminal = makeApp("/Applications/iTerm.app", id: "com.googlecode.iterm2")
        XCTAssertEqual(LeftoverFinder.find(for: app, roots: [r]).map { path($0.url) }, [path(tolaria)])
        XCTAssertEqual(LeftoverFinder.find(for: terminal, roots: [r]).map { path($0.url) }, [path(iterm)])
        let found = OrphanFinder.find(installed: [], roots: [r], applicationExists: { _ in false })
        XCTAssertEqual(Set(found.flatMap(\.items).map { path($0.url) }), [path(tolaria), path(iterm)])
        XCTAssertTrue(OrphanFinder.find(installed: [app, terminal], roots: [r], applicationExists: { _ in false }).isEmpty)
        XCTAssertTrue(OrphanFinder.find(installed: [], roots: [r], applicationExists: { _ in true }).isEmpty)
        XCTAssertTrue(LeftoverFinder.searchRoots.contains { $0.url.path == NSHomeDirectory() + "/.config" })
        XCTAssertFalse(SafetyGuard.isSafe(URL(fileURLWithPath: NSHomeDirectory() + "/.config")))
    }

    func testNestedOrphansAreReviewOnlyAndInstalledDeveloperIsProtected() throws {
        let tmp = try TempDir()
        let r = try root(tmp, "Support")
        let product = try tmp.dir("Support/NVIDIA/AI Workbench")
        try tmp.dir("Support/NVIDIA/Shared")
        let found = OrphanFinder.find(installed: [], roots: [r], applicationExists: { _ in false }).flatMap(\.items)
        XCTAssertEqual(found.map { path($0.url) }, [path(product)])
        XCTAssertEqual(found.first?.confidence, .vendor)
        XCTAssertTrue(OrphanFinder.find(installed: [workbench], roots: [r], applicationExists: { _ in false }).isEmpty)
        let other = makeApp("/Applications/Other.app", id: "com.nvidia.other")
        XCTAssertTrue(OrphanFinder.find(installed: [other], roots: [r], applicationExists: { _ in false }).isEmpty)
        let outsideVendor = makeApp("/Applications/AI Workbench.app", id: "com.other.workbench")
        XCTAssertTrue(OrphanFinder.find(installed: [outsideVendor], roots: [r], applicationExists: { _ in false }).isEmpty)
    }

    func testEmptyStartupFilesWithoutFlaggingValidJobsOrMalformedFiles() throws {
        let tmp = try TempDir()
        let r = try root(tmp, "LaunchAgents", kind: "Launch Agents")
        @discardableResult
        func plist(_ name: String, _ d: [String: Any]) throws -> URL {
            let url = r.url.appendingPathComponent(name)
            try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0).write(to: url)
            return url
        }
        let empty = try plist("com.google.keystone.agent.plist", [:])
        let zero = try tmp.file("LaunchAgents/com.example.zero.plist", bytes: 0)
        let missing = try plist("com.example.missing.plist", ["Program": tmp.path + "/missing"])
        let existing = try tmp.file("existing-program")
        try plist("com.example.valid.plist", ["ProgramArguments": [existing.path]])
        try plist("com.example.service.plist", ["Label": "valid.service"])
        try plist("com.apple.empty.plist", [:])
        try tmp.file("LaunchAgents/com.example.malformed.plist")
        try FileManager.default.createSymbolicLink(at: r.url.appendingPathComponent("com.example.link.plist"), withDestinationURL: empty)
        let found = OrphanFinder.find(installed: [], roots: [r], applicationExists: { _ in false }).flatMap(\.items)
        XCTAssertEqual(Set(found.map { path($0.url) }), [path(empty), path(zero), path(missing)])
    }
}
