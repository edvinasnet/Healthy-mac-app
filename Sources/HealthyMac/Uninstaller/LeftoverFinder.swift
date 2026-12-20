import Foundation
import Security

enum Confidence: Int, Comparable, Hashable {
    case exact = 0   // bundle id match or launchd job pointing into the app
    case likely = 1  // folder named like the app
    case vendor = 2  // same developer — may be shared with other apps

    static func < (a: Confidence, b: Confidence) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .exact: "Exact"
        case .likely: "Name match"
        case .vendor: "Same vendor"
        }
    }
}

struct Leftover: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let kind: String
    let confidence: Confidence
    let needsAdmin: Bool
    var size: Int64?

    var displayPath: String { url.path.abbreviatingHome }
}

struct SearchRoot {
    let url: URL
    let kind: String
    let system: Bool
}

enum LeftoverFinder {
    static let searchRoots: [SearchRoot] = {
        let home = NSHomeDirectory()
        var roots: [SearchRoot] = []
        let user: [(String, String)] = [
            ("Library/Application Support", "Application Support"),
            (".config", "Configuration"),
            ("Library/Caches", "Caches"),
            ("Library/Preferences", "Preferences"),
            ("Library/Preferences/ByHost", "Preferences"),
            ("Library/Containers", "Containers"),
            ("Library/Group Containers", "Group Containers"),
            ("Library/Saved Application State", "Saved State"),
            ("Library/Logs", "Logs"),
            ("Library/Logs/DiagnosticReports", "Crash Reports"),
            ("Library/HTTPStorages", "HTTP Storage"),
            ("Library/WebKit", "WebKit"),
            ("Library/Cookies", "Cookies"),
            ("Library/LaunchAgents", "Launch Agents"),
            ("Library/Application Scripts", "Scripts"),
            ("Library/Internet Plug-Ins", "Plug-Ins"),
            ("Library/Services", "Services"),
            ("Library/PreferencePanes", "Preference Panes"),
            ("Library/QuickLook", "QuickLook"),
            ("Library/Spotlight", "Spotlight"),
            ("Library/Screen Savers", "Screen Savers"),
            ("Library/Input Methods", "Input Methods"),
        ]
        for (path, kind) in user {
            roots.append(SearchRoot(url: URL(fileURLWithPath: home + "/" + path), kind: kind, system: false))
        }
        let system: [(String, String)] = [
            ("/Library/Application Support", "Application Support"),
            ("/Library/Caches", "Caches"),
            ("/Library/Preferences", "Preferences"),
            ("/Library/LaunchAgents", "Launch Agents"),
            ("/Library/LaunchDaemons", "Launch Daemons"),
            ("/Library/PrivilegedHelperTools", "Helper Tools"),
            ("/Library/Logs", "Logs"),
            ("/Library/Logs/DiagnosticReports", "Crash Reports"),
            ("/Library/Internet Plug-Ins", "Plug-Ins"),
            ("/Library/Extensions", "Kernel Extensions"),
            ("/Library/Audio/Plug-Ins/HAL", "Audio Plug-Ins"),
            ("/Library/Audio/Plug-Ins/Components", "Audio Plug-Ins"),
            ("/Library/PreferencePanes", "Preference Panes"),
            ("/Library/QuickLook", "QuickLook"),
            ("/Library/Spotlight", "Spotlight"),
            ("/Library/Screen Savers", "Screen Savers"),
            ("/Library/Input Methods", "Input Methods"),
            ("/private/var/db/receipts", "Installer Receipts"),
        ]
        for (path, kind) in system {
            roots.append(SearchRoot(url: URL(fileURLWithPath: path), kind: kind, system: true))
        }
        // Per-user temp & cache dirs under /var/folders.
        for name in [_CS_DARWIN_USER_CACHE_DIR, _CS_DARWIN_USER_TEMP_DIR] {
            if let dir = confstrString(name) {
                roots.append(SearchRoot(url: URL(fileURLWithPath: dir), kind: "Temporary", system: false))
            }
        }
        return roots
    }()

    // Only descend one level inside recognizable vendor containers. Never offer the
    // container itself: it can hold several products and shared sign-in/settings.
    static let knownVendorNames: Set<String> = [
        "nvidia", "microsoft", "google", "adobe", "jetbrains", "mozilla", "fortinet", "garmin",
    ]
    static let configurationAppIDs = ["iterm2": "com.googlecode.iterm2"]
    private static let nestedKinds: Set<String> = ["Application Support", "Caches", "Logs", "Configuration"]

    static func entries(in root: SearchRoot, vendorNames: Set<String>) -> [(url: URL, nested: Bool)] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root.url, includingPropertiesForKeys: nil)
        else { return [] }
        var result: [(url: URL, nested: Bool)] = []
        for url in entries where ![".DS_Store", ".localized"].contains(url.lastPathComponent) {
            if nestedKinds.contains(root.kind), vendorNames.contains(normalize(url.lastPathComponent)) {
                // Do not follow a vendor symlink, including a symlink in the root path.
                guard SafetyGuard.canonical(root.url.resolvingSymlinksInPath().path) == SafetyGuard.canonical(root.url.standardizedFileURL.path),
                      let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true,
                      let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                else { continue }
                result += children.filter { !$0.lastPathComponent.hasPrefix(".") }.map { ($0, true) }
            } else {
                result.append((url, false))
            }
        }
        return result
    }

    private static func confstrString(_ name: Int32) -> String? {
        let len = confstr(name, nil, 0)
        guard len > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: len)
        guard confstr(name, &buffer, len) > 0 else { return nil }
        let s = String(cString: buffer)
        return s.hasSuffix("/") ? String(s.dropLast()) : s
    }

    // MARK: - Matching

    /// What is known about the app being uninstalled (internal for tests).
    struct Context {
        let bundleID: String
        /// Bundle id has 3+ parts, so "<id>.something" entries can be trusted to belong to it.
        let bundleIDIsSpecific: Bool
        /// Names that identify the app: folders named like this are ticked.
        let names: Set<String>
        /// Names only the app's Info.plist claims, or that other software also uses: listed, not ticked.
        let weakNames: Set<String>
        let crashPrefixes: [String]
        let vendorPrefix: String?
        let teamID: String?
        let appPath: String
    }

    private static let genericExecutables: Set<String> = [
        "electron", "app", "main", "run", "launcher", "helper", "java", "python", "node", "stub",
        "applet", "wrapper", "start",
    ]
    private static let genericVendors: Set<String> = [
        "com.github.", "io.github.", "com.electron.", "org.chromium.", "com.apple.", "org.gnu.",
        "com.example.", "org.python.", "org.nodejs.",
    ]

    /// Developer prefix of a bundle id ("com.microsoft.vscode" → "com.microsoft."),
    /// nil for short ids and generic prefixes shared by unrelated developers.
    static func vendorPrefix(of bundleID: String) -> String? {
        let parts = bundleID.lowercased().split(separator: ".")
        guard parts.count >= 3 else { return nil }
        let v = parts.prefix(2).joined(separator: ".") + "."
        return genericVendors.contains(v) ? nil : v
    }

    /// Folders in the search roots that belong to macOS or to several apps at once. An app
    /// calling itself one of these must not get the folder ticked.
    private static let reservedNames: Set<String> = [
        "addressbook", "mobilesync", "clouddocs", "knowledge", "callhistorydb", "callhistorytransactions",
        "icloud", "syncservices", "dock", "accounts", "fileprovider", "crashreporter", "apple", "google",
        "microsoft", "adobe", "mozilla", "jetbrains", "homebrew", "caches", "logs", "preferences",
        "diagnosticreports", "byhost", "metadata", "networkserviceproxy", "differentialprivacy",
        "animoji", "quicklook", "icdd", "contactssync", "default", "system", "library", "user", "data",
    ]

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func strip(_ name: String) -> String {
        var n = name
        let exts = [".plist", ".savedstate", ".binarycookies", ".bom", ".log", ".ips", ".crash", ".diag", ".lockfile", ".sfl2", ".sfl3"]
        for ext in exts where n.lowercased().hasSuffix(ext) {
            n = String(n.dropLast(ext.count))
        }
        return n
    }

    /// Names other installed apps go by: their own names plus the company and product parts
    /// of their bundle ids ("com.google.Chrome" → "google", "chrome").
    private static func foreignNames(for app: InstalledApp, among others: [InstalledApp]) -> Set<String> {
        var set = Set<String>()
        for other in others where other.id != app.id {
            for candidate in [other.name, other.bundleName, other.executableName].compactMap({ $0 }) {
                set.insert(normalize(candidate))
            }
            let parts = other.bundleID.lowercased().split(separator: ".")
            if parts.count >= 2 { set.insert(normalize(String(parts[1]))) }
            if let last = parts.last { set.insert(normalize(String(last))) }
        }
        return set
    }

    static func context(for app: InstalledApp, otherApps: [InstalledApp]) -> Context {
        let bid = app.bundleID.lowercased()
        var names = Set<String>()
        var weak = Set<String>()
        var crash: [String] = []
        // Everything in Info.plist is chosen by the app's author. A name is only trusted when
        // it also shows in the bundle's file name or bundle id, and nobody else goes by it.
        let foreign = foreignNames(for: app, among: otherApps)
        let fileName = normalize(app.url.deletingPathExtension().lastPathComponent)
        let normalizedID = normalize(bid)
        for candidate in [app.name, app.bundleName, app.executableName].compactMap({ $0 }) {
            let n = normalize(candidate)
            guard n.count >= 3, !genericExecutables.contains(n) else { continue }
            let corroborated = n == fileName || normalizedID.contains(n)
            if corroborated, !foreign.contains(n), !reservedNames.contains(n) {
                names.insert(n)
            } else {
                weak.insert(n)
            }
        }
        if let vendor = vendorPrefix(of: bid)?.split(separator: ".").last.map(String.init) {
            for name in Array(names) where name.hasPrefix(vendor) {
                let product = String(name.dropFirst(vendor.count))
                if product.count >= 3, !foreign.contains(product), !reservedNames.contains(product),
                   !genericExecutables.contains(product) {
                    names.insert(product)
                }
            }
        }
        if let exec = app.executableName?.lowercased(), !genericExecutables.contains(exec) {
            crash.append(exec)
        }
        crash.append(app.name.lowercased())

        return Context(
            bundleID: bid, bundleIDIsSpecific: bid.split(separator: ".").count >= 3,
            names: names, weakNames: weak.subtracting(names), crashPrefixes: crash, vendorPrefix: vendorPrefix(of: bid),
            teamID: teamIdentifier(for: app.url)?.lowercased(),
            appPath: app.url.standardizedFileURL.path)
    }

    static func match(_ entry: String, root: SearchRoot, ctx: Context) -> Confidence? {
        let base = strip(entry).lowercased()
        let bid = ctx.bundleID
        if root.kind == "Configuration", !bid.isEmpty, configurationAppIDs[base] == bid { return .exact }
        if !bid.isEmpty {
            if base == bid { return .exact }
            // Short ids ("com", "com.apple") are prefixes of other developers' data.
            if ctx.bundleIDIsSpecific,
               base.hasPrefix(bid + ".") || base.hasPrefix(bid + "-") || base.hasPrefix(bid + "_")
                || base.hasSuffix("." + bid) || base.contains("." + bid + ".") {
                return .exact
            }
        }
        if root.kind == "Crash Reports" {
            for p in ctx.crashPrefixes where base.hasPrefix(p + "-") || base.hasPrefix(p + "_") {
                return .likely
            }
            return nil
        }
        let nb = normalize(base)
        // ~/.config holds hand-written settings of command-line tools (git, gcloud, ssh
        // helpers…). A matching name alone is not enough to tick one for deletion.
        if nb.count >= 3, ctx.names.contains(nb) { return root.kind == "Configuration" ? .vendor : .likely }
        if nb.count >= 3, ctx.weakNames.contains(nb) { return .vendor }
        if root.kind == "Group Containers", let team = ctx.teamID, base.hasPrefix(team + ".") { return .vendor }
        if let v = ctx.vendorPrefix, base.hasPrefix(v) { return .vendor }
        return nil
    }

    /// Inspects a launchd plist: does it run something inside the app, or declare the app as owner?
    static func launchdMatch(_ url: URL, ctx: Context, helpers: inout Set<String>) -> Confidence? {
        guard url.pathExtension == "plist",
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }

        // Standardized: a raw "…/../…" string must not pass the prefix checks below.
        let program = ((plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first)
            .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0).standardizedFileURL.path : nil }
        var associated: [String] = []
        if let s = plist["AssociatedBundleIdentifiers"] as? String { associated = [s] }
        if let a = plist["AssociatedBundleIdentifiers"] as? [String] { associated = a }

        let pointsIntoApp = program.map { $0.hasPrefix(ctx.appPath + "/") } ?? false
        let ownedByApp = !ctx.bundleID.isEmpty && associated.contains { $0.lowercased() == ctx.bundleID }
        guard pointsIntoApp || ownedByApp else { return nil }

        // Only a tool directly inside the helper folder counts as this job's helper.
        if let program, (program as NSString).deletingLastPathComponent == "/Library/PrivilegedHelperTools" {
            helpers.insert(program)
        }
        return .exact
    }

    /// - Parameters:
    ///   - otherApps: other installed apps; vendor matches are upgraded to `.likely`
    ///     when no other installed app shares the vendor prefix.
    ///   - appListComplete: false while the app list is missing or still loading. Without the
    ///     full list nobody can tell whether vendor data is shared, so nothing is upgraded.
    static func find(for app: InstalledApp, otherApps: [InstalledApp] = [], appListComplete: Bool = false,
                     roots: [SearchRoot] = searchRoots) -> [Leftover] {
        let ctx = context(for: app, otherApps: otherApps)
        let vendorShared = !appListComplete || ctx.vendorPrefix.map { vp in
            otherApps.contains { $0.id != app.id && $0.bundleID.lowercased().hasPrefix(vp) }
        } ?? true
        // Another copy of the app (or something posing as it) uses the same bundle id: the
        // data belongs to both, so it is listed but never ticked.
        let sharedID = !ctx.bundleID.isEmpty
            && otherApps.contains { $0.id != app.id && $0.bundleID.lowercased() == ctx.bundleID }
        let fm = FileManager.default
        var results: [String: Leftover] = [:]
        var helpers = Set<String>()

        func add(_ url: URL, kind: String, confidence: Confidence) {
            let path = url.standardizedFileURL.path
            guard path != ctx.appPath, SafetyGuard.isSafe(url) else { return }
            let confidence = sharedID ? Confidence.vendor : confidence
            if let existing = results[path], existing.confidence <= confidence { return }
            results[path] = Leftover(
                url: url, kind: kind, confidence: confidence,
                needsAdmin: !fm.isDeletableFile(atPath: path))
        }

        let company = ctx.vendorPrefix?.split(separator: ".").last.map { normalize(String($0)) }
        var vendorNames = knownVendorNames
        if let company { vendorNames.insert(company) }
        for root in roots {
            for candidate in entries(in: root, vendorNames: vendorNames) {
                let url = candidate.url
                // A product name under another company's folder is not ownership evidence.
                if candidate.nested, normalize(url.deletingLastPathComponent().lastPathComponent) != company { continue }
                let entry = url.lastPathComponent
                var confidence = match(entry, root: root, ctx: ctx)
                if root.kind.hasPrefix("Launch") {
                    if let c = launchdMatch(url, ctx: ctx, helpers: &helpers) {
                        confidence = min(confidence ?? c, c)
                    }
                }
                if var confidence {
                    if confidence == .vendor, !candidate.nested, !vendorShared, let vp = ctx.vendorPrefix, entry.lowercased().hasPrefix(vp) {
                        confidence = .likely
                    }
                    add(url, kind: root.kind, confidence: confidence)
                }
            }
        }
        for helper in helpers where fm.fileExists(atPath: helper) {
            add(URL(fileURLWithPath: helper), kind: "Helper Tools", confidence: .exact)
        }

        return results.values.sorted {
            if $0.confidence != $1.confidence { return $0.confidence < $1.confidence }
            return $0.url.path.localizedCaseInsensitiveCompare($1.url.path) == .orderedAscending
        }
    }

    static func teamIdentifier(for url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any]
        else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
