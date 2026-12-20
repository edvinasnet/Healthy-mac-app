import Foundation

/// Processes that belong together: an app with its helpers, or all copies of one tool.
struct ProcGroup: Identifiable, Hashable {
    /// App bundle path, or the tool's name.
    let id: String
    let name: String
    /// Set for apps; used for the icon.
    let appPath: String?
    var memBytes: Int64
    var cpu: Double
    var count: Int
}

enum ProcessGroups {
    /// One `ps` call for every process; much lighter than the Processes screen's scan.
    static func scan() -> [ProcGroup] {
        parse(Shell.run("/bin/ps", ["-axww", "-o", "pid=,%cpu=,rss=,comm="], timeout: 8).stdout)
    }

    /// - Parameter output: lines of `pid %cpu rss(KB) executable-path`.
    static func parse(_ output: String) -> [ProcGroup] {
        var groups: [String: ProcGroup] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, Int32(parts[0]) != nil else { continue }
            let cpu = Double(parts[1]) ?? 0
            let mem = (Int64(parts[2]) ?? 0) * 1024
            let path = String(parts[3])

            let key: String, name: String, appPath: String?
            if let app = owningApp(of: path) {
                key = app
                name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
                appPath = app
            } else {
                name = (path as NSString).lastPathComponent
                key = name
                appPath = nil
            }
            groups[key, default: ProcGroup(id: key, name: name, appPath: appPath, memBytes: 0, cpu: 0, count: 0)].memBytes += mem
            groups[key]!.cpu += cpu
            groups[key]!.count += 1
        }
        return Array(groups.values)
    }

    /// Outermost `.app` bundle the executable lives in ("/Applications/X.app/…/Helper.app/…" → X.app).
    static func owningApp(of path: String) -> String? {
        guard path.hasPrefix("/"), let range = path.range(of: ".app/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }
}
