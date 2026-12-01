import XCTest
@testable import HealthyMac

final class SafetyGuardTests: XCTestCase {
    private let home = NSHomeDirectory()

    private func safe(_ path: String) -> Bool { SafetyGuard.isSafe(URL(fileURLWithPath: path)) }

    func testOrdinaryLeftoversAreAllowed() {
        XCTAssertTrue(safe(home + "/Library/Caches/com.example.foo"))
        XCTAssertTrue(safe(home + "/Documents/project/node_modules"))
        XCTAssertTrue(safe("/Applications/Foo.app"))
        XCTAssertTrue(safe("/Library/PrivilegedHelperTools/com.example.helper"))
        XCTAssertTrue(safe("/Users/Shared/foo"))
        XCTAssertTrue(safe("/opt/homebrew/Cellar/foo"))
        XCTAssertTrue(safe("/Volumes/Backup/old"))
    }

    func testTopLevelAndStandardFoldersAreProtected() {
        for path in ["/", "/Users", "/Library", "/Applications", "/opt/homebrew", "/Volumes/Backup",
                     home, home + "/Library", home + "/Documents", home + "/Library/Caches"] {
            XCTAssertFalse(safe(path), path)
        }
    }

    func testSystemLocationsAreProtected() {
        for path in ["/System/Library/x", "/usr/bin/x", "/bin/x", "/etc/hosts", "/private/etc/hosts"] {
            XCTAssertFalse(safe(path), path)
        }
        XCTAssertTrue(safe("/usr/local/bin/x"))
    }

    func testSystemDatabasesAreProtectedExceptReceipts() {
        XCTAssertFalse(safe("/private/var/db/dslocal"))
        XCTAssertFalse(safe("/var/db/dslocal/nodes"))
        XCTAssertTrue(safe("/private/var/db/receipts/com.example.bom"))
        XCTAssertTrue(safe("/var/db/receipts/com.example.bom"))
    }

    func testKeysAndKeychainsAreProtected() {
        for path in [home + "/.ssh", home + "/.ssh/id_ed25519", home + "/.gnupg/pubring.kbx",
                     home + "/Library/Keychains/login.keychain-db", "/Library/Keychains/System.keychain"] {
            XCTAssertFalse(safe(path), path)
        }
    }

    func testOtherUsersHomesAreProtected() {
        XCTAssertFalse(safe("/Users/someone-else-\(UUID().uuidString)/Documents/x"))
    }

    func testCaseDoesNotBypassTheGuard() {
        XCTAssertFalse(safe("/SYSTEM/Library/x"))
        XCTAssertFalse(safe(home.lowercased() + "/documents"))
        XCTAssertFalse(safe(home.uppercased() + "/.SSH/id_ed25519"))
    }

    func testDotDotIsResolvedBeforeChecking() {
        XCTAssertFalse(safe("/Library/PrivilegedHelperTools/../../System/Library/x"))
        XCTAssertFalse(safe("/Library/PrivilegedHelperTools/../../Users/someone-else/Documents/x"))
        XCTAssertFalse(safe(home + "/Library/Caches/../../.ssh/id_ed25519"))
    }

    func testSymlinkedParentCannotReachProtectedPlace() throws {
        let tmp = try TempDir()
        let link = tmp.path + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: home + "/.ssh")
        XCTAssertFalse(safe(link + "/known_hosts"), "entry behind a symlink into ~/.ssh")
        XCTAssertTrue(safe(link), "the link itself may be removed")
    }

    func testOwnBundleIsProtected() {
        XCTAssertFalse(SafetyGuard.isSafe(Bundle.main.bundleURL))
    }

    func testCanonicalSpelling() {
        XCTAssertEqual(SafetyGuard.canonical("/var/DB/x"), "/private/var/db/x")
        XCTAssertEqual(SafetyGuard.canonical("/tmp"), "/private/tmp")
        XCTAssertEqual(SafetyGuard.canonical("/variable/x"), "/variable/x")
    }
}
