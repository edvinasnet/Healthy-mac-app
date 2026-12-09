import AppKit

/// Data left behind by apps that are no longer installed.
struct OrphanGroup: Identifiable, Hashable {
    let id: String
    let reason: String
    var items: [Leftover]
    var size: Int64 { items.reduce(0) { $0 + ($1.size ?? 0) } }
}

enum OrphanFinder {
    private static let kinds: Set<String> = [
        "Application Support", "Caches", "Preferences", "Containers", "Group Containers",
        "Saved State", "HTTP Storage", "WebKit", "Cookies", "Logs", "Scripts", "Configuration",
    ]
    private static let ignoredPrefixes = [
        "com.apple.", "apple.", "group.com.apple.", "systemgroup.", "com.crashlytics",
        "org.swift.", "com.google.keystone", "com.microsoft.autoupdate",
        "is.workflow.",   // Apple Shortcuts
        "org.cups.",      // macOS printing
    ]
    private static let reverseDNS = try! NSRegularExpression(
        pattern: #"^[a-z0-9][a-z0-9-]*(\.[a-z0-9][a-z0-9_-]*){2,}$"#, options: [.caseInsensitive])
    private static let uuidSuffix = try! NSRegularExpression(
        pattern: #"\.[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: [.caseInsensitive])

    static func find(installed: [InstalledApp], roots: [SearchRoot] = LeftoverFinder.searchRoots,
                     applicationExists: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }) -> [OrphanGroup] {
        let installedIDs = Set(installed.map { $0.bundleID.lowercased() }.filter { !$0.isEmpty })
        let fm = FileManager.default
        var groups: [String: OrphanGroup] = [:]
        var lsCache: [String: Bool] = [:]

        // Data shared by a developer's apps (sign-in, shared settings) stays while any app from
        // that developer is installed: same code-signing Team ID or same bundle id vendor prefix.
        let installedTeams = Set(installed.compactMap { LeftoverFinder.teamIdentifier(for: $0.url)?.lowercased() })
        let installedVendors = Set(installed.compactMap { LeftoverFinder.vendorPrefix(of: $0.bundleID) })
        // Company names ("microsoft", "jetbrains"): some apps store data as "jetbrains.x" while
        // their bundle id is "com.jetbrains.x".
        let installedCompanies = Set(installedVendors.compactMap { v -> String? in
            let name = v.split(separator: ".").last.map(String.init) ?? ""
            return name.count >= 4 ? name : nil
        })
        func fromInstalledDeveloper(_ ident: String) -> Bool {
            if let v = LeftoverFinder.vendorPrefix(of: ident), installedVendors.contains(v) { return true }
            let parts = ident.split(separator: ".").prefix(2).map(String.init)
            return parts.contains(where: installedCompanies.contains)
        }

        func isInstalled(_ ident: String) -> Bool {
            if installedIDs.contains(ident) { return true }
            for iid in installedIDs where ident.hasPrefix(iid + ".") || iid.hasPrefix(ident + ".") {
                return true
            }
            var comps = ident.split(separator: ".").map(String.init)
            while comps.count >= 3 {
                let candidate = comps.joined(separator: ".")
                if let cached = lsCache[candidate] {
                    if cached { return true }
                } else {
                    let found = applicationExists(candidate)
                    lsCache[candidate] = found
                    if found { return true }
                }
                comps.removeLast()
            }
            return false
        }

        func add(_ url: URL, ident: String, kind: String, reason: String, confidence: Confidence) {
            guard SafetyGuard.isSafe(url) else { return }
            let item = Leftover(url: url, kind: kind, confidence: confidence,
                                needsAdmin: !fm.isDeletableFile(atPath: url.path))
            groups[ident, default: OrphanGroup(id: ident, reason: reason, items: [])].items.append(item)
        }

        // 1. Bundle-id-named folders whose app is gone.
        let installedNames = Set(installed.flatMap { app in
            [app.name, app.bundleName, app.executableName, app.bundleID.split(separator: ".").last.map(String.init)]
                .compactMap { $0 }.map(LeftoverFinder.normalize)
        })
        // Plain names cannot generally be attributed to apps: many are command-line tools.
        for root in roots where !root.system && kinds.contains(root.kind) {
            for candidate in LeftoverFinder.entries(in: root, vendorNames: LeftoverFinder.knownVendorNames) {
                let url = candidate.url
                let entry = url.lastPathComponent
                if candidate.nested {
                    let vendor = LeftoverFinder.normalize(url.deletingLastPathComponent().lastPathComponent)
                    // Without the removed app's identity we cannot establish whether a child
                    // is shared. Keep the entire vendor's data while any of its apps remains.
                    if installedCompanies.contains(vendor) { continue }
                    if !matches(reverseDNS, LeftoverFinder.strip(entry).lowercased()) {
                        let name = LeftoverFinder.normalize(entry)
                        let sharedNames: Set<String> = ["shared", "common", "updater", "updates", "installer"]
                        guard !installedNames.contains(name), !sharedNames.contains(name),
                              !entry.hasPrefix("."),
                              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                              values.isDirectory == true, values.isSymbolicLink != true else { continue }
                        add(url, ident: url.deletingLastPathComponent().lastPathComponent + "/" + entry,
                            kind: root.kind, reason: "Vendor product data; no installed app from this developer. Review before removing.",
                            confidence: .vendor)
                        continue
                    }
                }
                var ident = LeftoverFinder.strip(entry).lowercased()
                if root.kind == "Configuration", let alias = LeftoverFinder.configurationAppIDs[ident] { ident = alias }
                ident = replace(uuidSuffix, in: ident)
                if root.kind == "Group Containers" || root.kind == "Scripts" {
                    // Forms: TEAMID.id, group.id, group.TEAMID.id, TEAMID.group.id
                    var sharedByInstalledTeam = false
                    for _ in 0..<2 {
                        for prefix in ["group.", "groups."] where ident.hasPrefix(prefix) { ident.removeFirst(prefix.count) }
                        if let r = ident.range(of: #"^[a-z0-9]{10}\."#, options: .regularExpression) {
                            if installedTeams.contains(String(ident[r].dropLast())) { sharedByInstalledTeam = true }
                            ident.removeSubrange(r)
                        }
                    }
                    if sharedByInstalledTeam { continue }
                }
                guard matches(reverseDNS, ident),
                      !ignoredPrefixes.contains(where: { ident.hasPrefix($0) }),
                      !isInstalled(ident),
                      !fromInstalledDeveloper(ident)
                else { continue }
                add(url, ident: ident, kind: root.kind,
                    reason: "No installed app with this bundle identifier", confidence: .likely)
            }
        }

        // 2. Empty stubs and jobs whose program no longer exists. Malformed files and
        // nonempty jobs without Program are not assumed unused (e.g. service definitions).
        for root in roots where root.kind.hasPrefix("Launch") {
            guard let entries = try? fm.contentsOfDirectory(atPath: root.url.path) else { continue }
            for entry in entries where entry.hasSuffix(".plist") {
                let url = root.url.appendingPathComponent(entry)
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let data = try? Data(contentsOf: url) else { continue }
                let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
                let ident = LeftoverFinder.strip(entry).lowercased()
                if data.isEmpty || plist?.isEmpty == true {
                    // Empty third-party updater stubs are harmless even if the vendor still
                    // has apps installed. Never include Apple/system jobs.
                    guard !["com.apple.", "apple.", "systemgroup."].contains(where: { ident.hasPrefix($0) }) else { continue }
                    add(url, ident: ident, kind: root.kind, reason: "Empty startup file (no launch job)", confidence: .likely)
                    continue
                }
                guard let plist,
                      let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first,
                      program.hasPrefix("/"), !fm.fileExists(atPath: program),
                      !ignoredPrefixes.contains(where: { ident.hasPrefix($0) }) else { continue }
                add(url, ident: ident, kind: root.kind,
                    reason: "Launch job points to missing program \(program.abbreviatingHome)", confidence: .exact)
            }
        }

        return groups.values.sorted { $0.id < $1.id }
    }

    private static func matches(_ regex: NSRegularExpression, _ s: String) -> Bool {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func replace(_ regex: NSRegularExpression, in s: String) -> String {
        regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
    }
}
