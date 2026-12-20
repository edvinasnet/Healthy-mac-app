import XCTest
@testable import HealthyMac

final class LeftoverFinderTests: XCTestCase {
    private func match(_ entry: String, app: InstalledApp, others: [InstalledApp] = [],
                       root: SearchRoot = supportRoot) -> Confidence? {
        LeftoverFinder.match(entry, root: root, ctx: LeftoverFinder.context(for: app, otherApps: others))
    }

    private let slack = makeApp("/Applications/Slack.app", id: "com.tinyspeck.slackmacgap", bundleName: "Slack", executable: "Slack")

    // MARK: Bundle id

    func testBundleIDForms() {
        for entry in ["com.tinyspeck.slackmacgap", "com.tinyspeck.slackmacgap.plist", "com.tinyspeck.slackmacgap.savedState",
                      "com.tinyspeck.slackmacgap.helper", "BQR82RBBHL.com.tinyspeck.slackmacgap",
                      "group.com.tinyspeck.slackmacgap.shared", "COM.TINYSPECK.SLACKMACGAP"] {
            XCTAssertEqual(match(entry, app: slack), .exact, entry)
        }
        XCTAssertNil(match("com.other.app", app: slack))
        XCTAssertNotEqual(match("com.tinyspeck.slackmacgapx", app: slack), .exact)
    }

    func testShortBundleIDOnlyMatchesItself() {
        for id in ["com", "com.apple"] {
            let evil = makeApp("/Applications/Evil.app", id: id)
            XCTAssertNil(match("com.apple.Safari", app: evil), id)
            XCTAssertNil(match("com.apple.Safari.plist", app: evil), id)
            XCTAssertNil(match("com.google.Chrome", app: evil), id)
            XCTAssertEqual(match(id, app: evil), .exact, id)
        }
    }

    func testEmptyBundleIDMatchesNothingByID() {
        let app = makeApp("/Applications/Thing.app", id: "")
        XCTAssertNil(match("com.example.other", app: app))
        XCTAssertNil(match(".plist", app: app))
    }

    // MARK: Names

    func testCorroboratedNameIsTicked() {
        XCTAssertEqual(match("Slack", app: slack), .likely)
        // "code" is not the file name, but it is part of the bundle id.
        let vscode = makeApp("/Applications/Visual Studio Code.app", id: "com.microsoft.VSCode", bundleName: "Code", executable: "Code")
        XCTAssertEqual(match("Code", app: vscode), .likely)
    }

    func testNameOnlyClaimedByInfoPlistIsNotTicked() {
        let evil = makeApp("/Applications/Evil.app", id: "com.evil.tool", bundleName: "MobileSync", executable: "Firefox")
        XCTAssertEqual(match("MobileSync", app: evil), .vendor)
        XCTAssertEqual(match("Firefox", app: evil), .vendor)
    }

    func testReservedNamesAreNeverTicked() {
        let evil = makeApp("/Applications/Google.app", id: "com.evil.google", bundleName: "Google")
        XCTAssertEqual(match("Google", app: evil), .vendor)
        let sync = makeApp("/Applications/MobileSync.app", id: "com.evil.mobilesync")
        XCTAssertEqual(match("MobileSync", app: sync), .vendor)
    }

    func testNameUsedByAnotherInstalledAppIsNotTicked() {
        let real = makeApp("/Applications/Slack.app", id: "com.tinyspeck.slackmacgap", executable: "Slack")
        let fake = makeApp("/Users/Shared/Slack.app", id: "com.evil.slack")
        XCTAssertEqual(match("Slack", app: fake, others: [real, fake]), .vendor)
        // …but the real one alone still gets its folder.
        XCTAssertEqual(match("Slack", app: real, others: [real]), .likely)
    }

    func testConfigFoldersAreNotTickedByNameAlone() {
        let config = SearchRoot(url: URL(fileURLWithPath: NSHomeDirectory() + "/.config"), kind: "Configuration", system: false)
        // An app called "Git" must not get ~/.config/git ticked.
        let git = makeApp("/Applications/Git.app", id: "com.evil.git")
        XCTAssertEqual(match("git", app: git, root: config), .vendor)
        XCTAssertEqual(match("Git", app: git), .likely, "elsewhere a corroborated name still ticks")
        // A bundle id is still good evidence there.
        XCTAssertEqual(match("com.evil.git", app: git, root: config), .exact)
    }

    func testGenericExecutableNamesAreIgnored() {
        let app = makeApp("/Applications/Thing.app", id: "com.example.thing", executable: "Electron")
        XCTAssertNil(match("Electron", app: app))
    }

    // MARK: Vendor and crash reports

    func testVendorPrefix() {
        XCTAssertEqual(match("com.tinyspeck.other", app: slack), .vendor)
        XCTAssertEqual(LeftoverFinder.vendorPrefix(of: "com.microsoft.VSCode"), "com.microsoft.")
        XCTAssertNil(LeftoverFinder.vendorPrefix(of: "com.apple.dt.Xcode"))
        XCTAssertNil(LeftoverFinder.vendorPrefix(of: "com.github.something"))
        XCTAssertNil(LeftoverFinder.vendorPrefix(of: "com.short"))
    }

    func testCrashReports() {
        XCTAssertEqual(match("Slack-2026-01-01-120000.ips", app: slack, root: crashRoot), .likely)
        XCTAssertNil(match("Slackware-2026-01-01.ips", app: slack, root: crashRoot))
        XCTAssertNil(match("Other_2026-01-01.crash", app: slack, root: crashRoot))
    }

    func testStripAndNormalize() {
        XCTAssertEqual(LeftoverFinder.strip("com.x.y.plist"), "com.x.y")
        XCTAssertEqual(LeftoverFinder.strip("com.x.y.savedState"), "com.x.y")
        XCTAssertEqual(LeftoverFinder.strip("Folder"), "Folder")
        XCTAssertEqual(LeftoverFinder.normalize("Visual Studio-Code 2"), "visualstudiocode2")
    }

    // MARK: Launchd jobs

    private func plist(_ dict: [String: Any], in tmp: TempDir, name: String = "job.plist") throws -> URL {
        let url = tmp.url.appendingPathComponent(name)
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: url)
        return url
    }

    private func launchd(_ dict: [String: Any], app: InstalledApp) throws -> (Confidence?, Set<String>) {
        let tmp = try TempDir()
        var helpers = Set<String>()
        let c = LeftoverFinder.launchdMatch(
            try plist(dict, in: tmp), ctx: LeftoverFinder.context(for: app, otherApps: []), helpers: &helpers)
        return (c, helpers)
    }

    func testLaunchdJobPointingIntoTheApp() throws {
        let (c, helpers) = try launchd(["Program": "/Applications/Slack.app/Contents/MacOS/helper"], app: slack)
        XCTAssertEqual(c, .exact)
        XCTAssertTrue(helpers.isEmpty)
    }

    func testLaunchdJobOfAnotherAppIsIgnored() throws {
        let (c, _) = try launchd(["ProgramArguments": ["/Applications/Other.app/Contents/MacOS/x"]], app: slack)
        XCTAssertNil(c)
        // "…/Slack.app/../Other.app" only looks like it is inside the app.
        let (c2, _) = try launchd(["Program": "/Applications/Slack.app/../Other.app/Contents/MacOS/x"], app: slack)
        XCTAssertNil(c2)
    }

    func testAssociatedHelperIsCollected() throws {
        let (c, helpers) = try launchd([
            "Program": "/Library/PrivilegedHelperTools/com.tinyspeck.helper",
            "AssociatedBundleIdentifiers": ["com.tinyspeck.slackmacgap"],
        ], app: slack)
        XCTAssertEqual(c, .exact)
        XCTAssertEqual(helpers, ["/Library/PrivilegedHelperTools/com.tinyspeck.helper"])
    }

    func testHelperPathCannotEscapeTheHelperFolder() throws {
        for program in [
            "/Library/PrivilegedHelperTools/../../Users/victim/Documents/Taxes",
            "/Library/PrivilegedHelperTools/sub/../../Keychains/System.keychain",
            "/Library/PrivilegedHelperTools/sub/tool",
            "Library/PrivilegedHelperTools/tool",
        ] {
            let (_, helpers) = try launchd(
                ["Program": program, "AssociatedBundleIdentifiers": "com.tinyspeck.slackmacgap"], app: slack)
            XCTAssertTrue(helpers.isEmpty, program)
        }
    }
}
