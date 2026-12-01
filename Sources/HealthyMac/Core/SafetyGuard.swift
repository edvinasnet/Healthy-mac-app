import Darwin
import Foundation

/// Last line of defence: refuses to delete system locations or well-known parent folders.
///
/// Every rule is checked twice: against the path as given and against the path with symlinks
/// in its parent folders resolved, so a link cannot smuggle a protected location past the
/// guard. Comparisons ignore case because the default macOS file system does.
enum SafetyGuard {
    static let home = NSHomeDirectory()

    /// Lowercased, with `/var`, `/tmp` and `/etc` spelled as `/private/…`.
    static func canonical(_ path: String) -> String {
        var p = path.precomposedStringWithCanonicalMapping.lowercased()
        for alias in ["/var", "/tmp", "/etc"] where p == alias || p.hasPrefix(alias + "/") {
            p = "/private" + p
        }
        return p
    }

    /// The path with symlinks in its *parent* folders resolved. The last component is kept as
    /// is: deleting a symlink removes the link, not its target. Nil when the parent is missing.
    static func resolvingParent(_ url: URL) -> String? {
        let std = url.standardizedFileURL
        guard let real = realpath(std.deletingLastPathComponent().path, nil) else { return nil }
        defer { free(real) }
        let parent = String(cString: real)
        return (parent == "/" ? "" : parent) + "/" + std.lastPathComponent
    }

    private static let canonicalHome = canonical(home)

    static let protectedPaths: Set<String> = {
        var set: Set<String> = [
            "/", "/System", "/Library", "/Applications", "/Applications/Utilities", "/Users",
            "/Users/Shared", "/usr", "/usr/local", "/bin", "/sbin", "/etc", "/var", "/tmp", "/opt",
            "/private", "/private/var", "/private/etc", "/private/tmp", "/private/var/db",
            "/private/var/db/receipts", "/private/var/folders", "/var/folders", "/Volumes", "/cores",
            "/opt/homebrew", "/Library/Keychains", "/private/var/root",
            home,
        ]
        for sub in [
            "Library", "Documents", "Desktop", "Downloads", "Applications", "Movies", "Music",
            "Pictures", "Public", ".Trash", "Library/Mobile Documents", "Library/CloudStorage",
            "Library/Keychains", ".ssh", ".gnupg",
        ] {
            set.insert(home + "/" + sub)
        }
        for root in LeftoverFinder.searchRoots {
            set.insert(root.url.standardizedFileURL.path)
        }
        return Set(set.map(canonical))
    }()

    /// Nothing inside these may be removed.
    private static let forbiddenPrefixes: [String] = [
        "/system/", "/bin/", "/sbin/", "/private/etc/", "/library/keychains/", "/private/var/root/",
        canonicalHome + "/library/keychains/", canonicalHome + "/.ssh/", canonicalHome + "/.gnupg/",
    ]

    static func isSafe(_ url: URL) -> Bool {
        let std = url.standardizedFileURL
        guard check(std.path) else { return false }
        if let resolved = resolvingParent(url), !check(resolved) { return false }
        return true
    }

    private static func check(_ raw: String) -> Bool {
        guard raw.hasPrefix("/") else { return false }
        let path = canonical(raw)
        let parts = path.split(separator: "/")
        guard parts.count >= 2 else { return false }
        if protectedPaths.contains(path) { return false }
        if canonicalHome.hasPrefix(path + "/") { return false }
        if forbiddenPrefixes.contains(where: { path.hasPrefix($0) }) { return false }
        if path.hasPrefix("/usr/") && !path.hasPrefix("/usr/local/") { return false }
        // System databases (users, TCC, …); installer receipts are the one removable part.
        if path.hasPrefix("/private/var/db/") && !path.hasPrefix("/private/var/db/receipts/") { return false }
        // Other users' home folders.
        if path.hasPrefix("/users/"), !path.hasPrefix("/users/shared/"), !path.hasPrefix(canonicalHome + "/") {
            return false
        }
        // A whole mounted volume.
        if parts.count == 2, parts[0] == "volumes" { return false }
        // Never delete ourselves (or a folder that contains us).
        let own = canonical(Bundle.main.bundleURL.standardizedFileURL.path)
        if path == own || own.hasPrefix(path + "/") { return false }
        return true
    }
}
