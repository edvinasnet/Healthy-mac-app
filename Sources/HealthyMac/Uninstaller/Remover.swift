import AppKit

enum Remover {
    struct Result {
        var removed: [String] = []
        /// Paths that no longer existed when removal started (nothing was freed).
        var missing: [String] = []
        /// Removed through the admin prompt although Trash was requested: gone for good.
        var permanent = 0
        var failed: [(path: String, reason: String)] = []

        /// Everything that is no longer on disk.
        var gone: [String] { removed + missing }

        var summary: String {
            var lines = ["Removed \(removed.count) item(s)."]
            if permanent > 0 {
                lines.append("\(permanent) admin-owned item(s) were deleted permanently, not moved to Trash.")
            }
            if !missing.isEmpty { lines.append("\(missing.count) item(s) were already gone.") }
            if !failed.isEmpty {
                lines.append("Failed \(failed.count):")
                lines += failed.prefix(12).map { "• \($0.path.abbreviatingHome) — \($0.reason)" }
                if failed.count > 12 { lines.append("…and \(failed.count - 12) more") }
                if failed.contains(where: { $0.reason.localizedCaseInsensitiveContains("not permitted") }) {
                    lines.append("\nTip: grant HealthyMac Full Disk Access and App Management in System Settings → Privacy & Security.")
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    /// Shown in confirmation dialogs while "Move to Trash" is on.
    static let trashCaveat = "Items that need administrator rights are deleted permanently, not moved to Trash."

    /// Quits a running app politely, then forcefully.
    @MainActor
    static func quitRunning(bundleID: String) async {
        guard !bundleID.isEmpty else { return }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard !running.isEmpty else { return }
        running.forEach { $0.terminate() }
        for _ in 0..<20 {
            if running.allSatisfy(\.isTerminated) { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
        running.forEach { $0.forceTerminate() }
        try? await Task.sleep(for: .milliseconds(300))
    }

    @MainActor
    static func remove(_ urls: [URL], useTrash: Bool) async -> Result {
        var result = Result()
        var candidates: [URL] = []
        for url in urls {
            if SafetyGuard.isSafe(url) { candidates.append(url) } else { result.failed.append((url.path, "Blocked by safety guard")) }
        }

        let pass = await Task.detached { userPass(candidates, useTrash: useTrash) }.value
        result.removed += pass.removed
        result.missing += pass.missing
        result.failed += pass.failed

        // Root follows symlinks in parent folders, so only paths whose parents are real
        // folders (unchanged since the scan) go into the admin command.
        var targets: [AdminTarget] = []
        for url in pass.needAdmin {
            if let target = adminTarget(for: url) {
                targets.append(target)
            } else {
                result.failed.append((url.path, "Not removed as administrator: a parent folder is a symbolic link"))
            }
        }

        if !targets.isEmpty {
            var adminError: String?
            do {
                try Shell.runAsAdmin(adminCommand(for: targets))
            } catch {
                adminError = error.localizedDescription
            }
            for target in targets {
                if exists(target.url) {
                    result.failed.append((target.url.path, adminError ?? "Operation not permitted"))
                } else {
                    result.removed.append(target.url.path)
                    if useTrash { result.permanent += 1 }
                }
            }
        }
        return result
    }

    private static func userPass(_ urls: [URL], useTrash: Bool)
        -> (removed: [String], missing: [String], needAdmin: [URL], failed: [(String, String)]) {
        let fm = FileManager.default
        let uid = getuid()
        var removed: [String] = []
        var missing: [String] = []
        var needAdmin: [URL] = []
        var failed: [(String, String)] = []

        for url in urls {
            guard exists(url) else { missing.append(url.path); continue }
            if (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true {
                failed.append((url.path, "Read-only (system) volume"))
                continue
            }
            if isLaunchdPlist(url), !url.path.hasPrefix("/Library/LaunchDaemons/") {
                _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)", url.path], timeout: 5)
            }
            guard fm.isDeletableFile(atPath: url.path) else { needAdmin.append(url); continue }
            do {
                if useTrash {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                } else {
                    try fm.removeItem(at: url)
                }
                removed.append(url.path)
            } catch {
                let ns = error as NSError
                if !exists(url) {
                    removed.append(url.path)
                } else if ns.code == NSFileWriteVolumeReadOnlyError {
                    failed.append((url.path, "Read-only (system) volume"))
                } else if isPermissionError(ns) {
                    // Root-owned items and partially deleted trees with root-owned contents.
                    needAdmin.append(url)
                } else if useTrash, ns.domain == NSCocoaErrorDomain, ns.code == NSFeatureUnsupportedError {
                    failed.append((url.path, "This volume has no Trash — turn off Move to Trash to delete it"))
                } else {
                    // Busy file, name too long, …: administrator rights would not help, and
                    // escalating would turn "Move to Trash" into a permanent delete.
                    failed.append((url.path, ns.localizedDescription))
                }
            }
        }
        return (removed, missing, needAdmin, failed)
    }

    /// Only "you lack the rights" justifies the administrator prompt.
    private static func isPermissionError(_ error: NSError) -> Bool {
        var current: NSError? = error
        while let e = current {
            if e.domain == NSCocoaErrorDomain,
               e.code == NSFileWriteNoPermissionError || e.code == NSFileReadNoPermissionError {
                return true
            }
            if e.domain == NSPOSIXErrorDomain, e.code == Int(EPERM) || e.code == Int(EACCES) { return true }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    // MARK: - Administrator removal

    private struct AdminTarget {
        let url: URL
        /// Real (symlink-free) parent folder and the entry inside it.
        let parent: String
        let name: String
    }

    /// Nil when a parent folder of `url` is (now) a symlink: as root, `rm` would follow it to
    /// wherever it points.
    private static func adminTarget(for url: URL) -> AdminTarget? {
        let std = url.standardizedFileURL
        guard let resolved = SafetyGuard.resolvingParent(url),
              SafetyGuard.canonical(resolved) == SafetyGuard.canonical(std.path)
        else { return nil }
        return AdminTarget(
            url: url, parent: (resolved as NSString).deletingLastPathComponent, name: std.lastPathComponent)
    }

    private static func adminCommand(for targets: [AdminTarget]) -> String {
        var parts: [String] = []
        for target in targets where target.url.path.hasPrefix("/Library/LaunchDaemons/") {
            parts.append("/bin/launchctl bootout system \(Shell.quote(target.url.path)) 2>/dev/null")
        }
        // The parent folder is checked again by the root shell right before each delete, so
        // swapping it for a symlink after the check above does not work either.
        for target in targets {
            let dir = Shell.quote(target.parent)
            parts.append(
                "d=\(dir); if [ \"$(cd \"$d\" 2>/dev/null && /bin/pwd -P)\" = \"$d\" ]; then "
                    + "/bin/rm -rf \"$d\"/\(Shell.quote(target.name)); fi")
        }
        return parts.joined(separator: "; ")
    }

    private static func isLaunchdPlist(_ url: URL) -> Bool {
        url.pathExtension == "plist" && url.deletingLastPathComponent().lastPathComponent.hasPrefix("Launch")
    }

    /// lstat-based existence (true for broken symlinks too).
    static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }
}
