import Foundation

/// One maintenance job the user can tick on the Optimize screen.
struct OptimizeTask: Identifiable {
    enum Work {
        /// Tools run as the current user, one after another.
        case tools([(path: String, args: [String])])
        /// One shell command run as root. All ticked root jobs share a single password prompt.
        case admin(String)
        /// Everything inside these folders is removed (through `Remover`, so the safety
        /// guard and the Trash setting apply).
        case emptyFolders([URL])
    }

    let id: String
    let title: String
    /// What it does and when it helps.
    let detail: String
    /// What the user will notice; shown before running. Nil when nothing visible happens.
    let sideEffect: String?
    let symbol: String
    let work: Work
    /// Ticked when the screen opens: safe, quick, nothing visibly interrupted.
    let recommended: Bool

    var needsAdmin: Bool {
        if case .admin = work { return true }
        return false
    }
}

enum OptimizeTasks {
    private static let lsregister =
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    static let crashReportFolders: [URL] = [
        URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/DiagnosticReports"),
    ]

    /// Fixed commands only: nothing here is built from user input or from file names.
    static let all: [OptimizeTask] = [
        OptimizeTask(
            id: "dns", title: "Flush DNS cache",
            detail: "Forgets remembered website addresses. Helps when a site doesn't load, or still opens an old server after a change.",
            sideEffect: nil, symbol: "network",
            work: .admin("/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"),
            recommended: true),
        OptimizeTask(
            id: "launchservices", title: "Rebuild app database",
            detail: "Re-registers installed apps with macOS. Fixes duplicate or missing entries in “Open With” and wrong default apps.",
            sideEffect: nil, symbol: "square.grid.3x3",
            work: .tools([
                (lsregister, ["-gc"]),
                (lsregister, ["-r", "-f", "-all", "local,system,user"]),
            ]),
            recommended: true),
        OptimizeTask(
            id: "quicklook", title: "Clear Quick Look cache",
            detail: "Removes stored file previews and thumbnails. They are recreated when needed. Fixes wrong or blank previews.",
            sideEffect: nil, symbol: "eye",
            work: .tools([
                ("/usr/bin/qlmanage", ["-r", "cache"]),
                ("/usr/bin/qlmanage", ["-r"]),
            ]),
            recommended: true),
        OptimizeTask(
            id: "crashreports", title: "Remove crash reports",
            detail: "Deletes your saved crash and diagnostic reports. Keep them if you are still investigating a crash.",
            sideEffect: nil, symbol: "doc.text.magnifyingglass",
            work: .emptyFolders(crashReportFolders),
            recommended: true),
        OptimizeTask(
            id: "finder", title: "Restart Finder and Dock",
            detail: "Fixes a stuck Dock, missing desktop icons or a Finder that shows outdated folder contents.",
            sideEffect: "Finder windows close and the Dock disappears for a moment.",
            symbol: "macwindow",
            work: .tools([
                ("/usr/bin/killall", ["Finder"]),
                ("/usr/bin/killall", ["Dock"]),
            ]),
            recommended: false),
        OptimizeTask(
            id: "memory", title: "Free inactive memory",
            detail: "Asks macOS to drop cached file data from memory. macOS does this by itself when needed, so the gain is short-lived.",
            sideEffect: "The Mac may feel slower for a minute while caches refill.",
            symbol: "memorychip",
            work: .admin("/usr/sbin/purge"),
            recommended: false),
        OptimizeTask(
            id: "spotlight", title: "Rebuild Spotlight index",
            detail: "Erases the search index and builds it again. Fixes search that misses files or shows deleted ones.",
            sideEffect: "Search is incomplete and the Mac is busier until indexing finishes, which can take hours.",
            symbol: "magnifyingglass",
            work: .admin("/usr/bin/mdutil -E /"),
            recommended: false),
        OptimizeTask(
            id: "snapshots", title: "Delete local Time Machine snapshots",
            detail: "Removes the hourly snapshots macOS keeps on this disk. Frees “purgeable” space at once. Backups on your backup disk are not touched.",
            sideEffect: "You can no longer restore files from the last day's local snapshots.",
            symbol: "clock.arrow.circlepath",
            work: .admin("/usr/bin/tmutil deletelocalsnapshots /"),
            recommended: false),
    ]

    // MARK: Root jobs: one script, one prompt

    private static let marker = "healthymac-result"

    /// A script that runs every root job and prints one result line per job, so a failing
    /// job neither stops the others nor hides which one failed.
    static func adminScript(for tasks: [OptimizeTask]) -> String {
        tasks.compactMap { task -> String? in
            guard case .admin(let command) = task.work else { return nil }
            return "( \(command) ) >/dev/null 2>&1; echo \(marker) \(task.id) $?"
        }
        .joined(separator: "; ")
    }

    /// Job id → exit status, from the output of `adminScript`.
    static func parseAdminOutput(_ output: String) -> [String: Int32] {
        var result: [String: Int32] = [:]
        // `do shell script` hands back classic Mac line endings.
        for line in output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let parts = line.split(separator: " ")
            guard parts.count == 3, parts[0] == marker, let status = Int32(parts[2]) else { continue }
            result[String(parts[1])] = status
        }
        return result
    }

    /// Direct contents of the folders (the folders themselves stay).
    static func contents(of folders: [URL]) -> [URL] {
        folders.flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
    }
}
