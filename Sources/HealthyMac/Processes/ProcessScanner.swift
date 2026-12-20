import Darwin
import Foundation
import SwiftUI

enum ProcCategory: String, CaseIterable, Identifiable {
    case ai = "AI Agents"
    case docker = "Docker / VMs"
    case node = "Node / JS"
    case python = "Python"
    case server = "Servers"
    case other = "Other"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .ai: "sparkles"
        case .docker: "shippingbox.fill"
        case .node: "curlybraces"
        case .python: "chevron.left.forwardslash.chevron.right"
        case .server: "network"
        case .other: "gearshape"
        }
    }

    var color: Color {
        switch self {
        case .ai: .purple
        case .docker: .blue
        case .node: .green
        case .python: .yellow
        case .server: .orange
        case .other: .secondary
        }
    }
}

struct ProcInfo: Identifiable, Hashable {
    let pid: Int32
    let ppid: Int32
    let user: String
    let cpu: Double
    let rssKB: Int64
    let uptime: Int
    let command: String
    let name: String
    let executablePath: String?
    /// Kernel start time (seconds since 1970). Together with the pid it identifies one
    /// process: a recycled pid has a different start time. 0 when unknown.
    var startTime: Int = 0
    var category: ProcCategory = .other
    var ports: [Int] = []
    var cwd: String?

    var id: Int32 { pid }
    var memBytes: Int64 { rssKB * 1024 }
    var portsText: String { ports.map(String.init).joined(separator: ", ") }
    var cwdDisplay: String { cwd?.abbreviatingHome ?? "" }

    var uptimeText: String {
        let d = uptime / 86400, h = (uptime % 86400) / 3600, m = (uptime % 3600) / 60, s = uptime % 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m \(s)s" }
        return "\(s)s"
    }
}

enum ProcessScanner {
    private static let aiTokens: Set<String> = [
        "claude", "codex", "aider", "ollama", "gemini", "opencode", "goose", "openhands", "cursor-agent",
        "copilot-language-server", "llama-server", "lmstudio", "crush", "qwen", "chatgpt", "vllm",
        "mlx_lm", "cline", "kiro", "windsurf", "amazon-q", "q-agent", "devin", "plandex",
    ]
    private static let aiSubstrings = [
        "modelcontextprotocol", "mcp-server", "mcp_server", "@anthropic-ai", "@openai/codex", "claude-code",
        "lm studio", "@google/gemini-cli", "fastmcp", "mcp-remote", "@playwright/mcp", "langchain", "langgraph",
        "crewai", "autogen",
    ]
    private static let dockerTokens: Set<String> = [
        "docker", "dockerd", "containerd", "containerd-shim", "vpnkit", "colima", "limactl", "lima", "orbstack",
        "podman", "qemu-system-aarch64", "qemu-system-x86_64", "krunvm", "rancher", "nerdctl", "buildkitd",
        "utm", "multipass", "vfkit", "gvproxy",
    ]
    private static let nodeExecs: Set<String> = [
        "node", "bun", "deno", "npm", "npx", "pnpm", "yarn", "tsx", "ts-node", "nodemon", "pm2", "esbuild",
        "turbo", "vite", "next-server",
    ]
    private static let pythonExecs: Set<String> = ["uvicorn", "gunicorn", "jupyter", "celery", "flask", "hypercorn", "uv"]

    static func scan() -> [ProcInfo] {
        let output = Shell.run("/bin/ps", ["-axww", "-o", "pid=,ppid=,user=,%cpu=,rss=,etime=,command="])
        let me = getpid()
        var procs: [ProcInfo] = []

        for line in output.stdout.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: true)
            guard parts.count == 7, let pid = Int32(parts[0]), let ppid = Int32(parts[1]), pid != me else { continue }
            let command = String(parts[6])
            let execPath = executablePath(pid)
            let name = execPath.map { ($0 as NSString).lastPathComponent }
                ?? (String(command.split(separator: " ").first ?? "") as NSString).lastPathComponent
            procs.append(ProcInfo(
                pid: pid, ppid: ppid, user: String(parts[2]),
                cpu: Double(parts[3]) ?? 0, rssKB: Int64(parts[4]) ?? 0,
                uptime: parseElapsed(String(parts[5])), command: command, name: name,
                executablePath: execPath, startTime: startTime(pid) ?? 0))
        }

        let ports = listeningPorts(procs.map(\.pid))
        for i in procs.indices {
            procs[i].ports = ports[procs[i].pid] ?? []
            procs[i].category = categorize(procs[i])
        }

        let interesting = procs.filter { $0.category != .other }.map(\.pid)
        let cwds = workingDirectories(interesting)
        for i in procs.indices { procs[i].cwd = cwds[procs[i].pid] }
        return procs
    }

    static func categorize(_ p: ProcInfo) -> ProcCategory {
        let cmd = p.command.lowercased()
        let name = p.name.lowercased()
        let tokens = Set(cmd.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }).map(String.init))

        if aiTokens.contains(name) || !aiTokens.isDisjoint(with: tokens) || aiSubstrings.contains(where: cmd.contains) {
            return .ai
        }
        if dockerTokens.contains(name) || !dockerTokens.isDisjoint(with: tokens) || cmd.contains("com.docker.") {
            return .docker
        }
        if nodeExecs.contains(name) || cmd.contains("/node_modules/") { return .node }
        if name.hasPrefix("python") || pythonExecs.contains(name) { return .python }
        if !p.ports.isEmpty { return .server }
        return .other
    }

    /// `[[dd-]hh:]mm:ss` → seconds
    static func parseElapsed(_ s: String) -> Int {
        var days = 0
        var rest = Substring(s)
        if let dash = s.firstIndex(of: "-") {
            days = Int(s[..<dash]) ?? 0
            rest = s[s.index(after: dash)...]
        }
        let comps = rest.split(separator: ":").compactMap { Int($0) }
        var secs = 0
        for c in comps { secs = secs * 60 + c }
        return days * 86400 + secs
    }

    /// Start time of a live process; works for every user's processes. Nil when it is gone.
    static func startTime(_ pid: Int32) -> Int? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else {
            return nil
        }
        return Int(info.kp_proc.p_starttime.tv_sec)
    }

    private static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return len > 0 ? String(cString: buffer) : nil
    }

    // <sys/proc_info.h>
    private static let pidListFDs: Int32 = 1          // PROC_PIDLISTFDS
    private static let fdTypeSocket: UInt32 = 2       // PROX_FDTYPE_SOCKET
    private static let fdSocketInfo: Int32 = 3        // PROC_PIDFDSOCKETINFO
    private static let socketKindTCP: Int32 = 2       // SOCKINFO_TCP
    private static let tcpStateListen: Int32 = 1      // TSI_S_LISTEN
    private static let pidVnodePathInfo: Int32 = 9    // PROC_PIDVNODEPATHINFO

    /// pid → listening TCP ports, read straight from the kernel (what `lsof -iTCP -sTCP:LISTEN`
    /// does, without starting it). Only the current user's processes can be inspected.
    static func listeningPorts(_ pids: [Int32]) -> [Int32: [Int]] {
        var result: [Int32: [Int]] = [:]
        let fdStride = MemoryLayout<proc_fdinfo>.stride
        let socketSize = Int32(MemoryLayout<socket_fdinfo>.stride)
        var fds: [proc_fdinfo] = []
        for pid in pids {
            let needed = proc_pidinfo(pid, pidListFDs, 0, nil, 0)
            guard needed > 0 else { continue }   // gone, or another user's process
            // Room for descriptors opened between the two calls.
            let capacity = Int(needed) / fdStride + 16
            if fds.count < capacity { fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity) }
            let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, pidListFDs, 0, $0.baseAddress, Int32($0.count)) }
            guard got > 0 else { continue }
            var ports = Set<Int>()
            for fd in fds.prefix(Int(got) / fdStride) where fd.proc_fdtype == fdTypeSocket {
                var info = socket_fdinfo()
                guard proc_pidfdinfo(pid, fd.proc_fd, fdSocketInfo, &info, socketSize) == socketSize,
                      info.psi.soi_kind == socketKindTCP,
                      info.psi.soi_proto.pri_tcp.tcpsi_state == tcpStateListen
                else { continue }
                // The port is stored in network byte order in the low 16 bits.
                let port = Int(UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport).bigEndian)
                if port > 0 { ports.insert(port) }
            }
            if !ports.isEmpty { result[pid] = ports.sorted() }
        }
        return result
    }

    /// pid → current folder, from the kernel (current user's processes only).
    static func workingDirectories(_ pids: [Int32]) -> [Int32: String] {
        var result: [Int32: String] = [:]
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        for pid in pids {
            var info = proc_vnodepathinfo()
            guard proc_pidinfo(pid, pidVnodePathInfo, 0, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
                String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            if !path.isEmpty { result[pid] = path }
        }
        return result
    }
}

enum ProcessKiller {
    private static let critical: Set<String> = [
        "launchd", "kernel_task", "WindowServer", "loginwindow", "logind", "opendirectoryd", "securityd",
        "coreservicesd", "Finder", "Dock", "SystemUIServer", "configd", "notifyd", "syslogd", "mds",
    ]

    /// A pid that is not in the list is never killable: its name could not be checked.
    static func isKillable(_ pid: Int32, in procs: [ProcInfo]) -> Bool {
        guard pid > 1, pid != getpid(), let p = procs.first(where: { $0.pid == pid }) else { return false }
        return !critical.contains(p.name)
    }

    /// True while `pid` is still the process that was listed (not ended, pid not reused).
    static func isSame(_ p: ProcInfo) -> Bool {
        guard p.startTime != 0, let now = ProcessScanner.startTime(p.pid) else { return false }
        return now == p.startTime
    }

    /// Returns pids plus all descendants, children ordered before parents.
    static func withDescendants(_ roots: [Int32], in procs: [ProcInfo]) -> [Int32] {
        var children: [Int32: [Int32]] = [:]
        for p in procs { children[p.ppid, default: []].append(p.pid) }
        var ordered: [Int32] = []
        var visited = Set<Int32>()
        func visit(_ pid: Int32) {
            guard visited.insert(pid).inserted else { return }
            for c in children[pid] ?? [] { visit(c) }
            ordered.append(pid)
        }
        roots.forEach(visit)
        return ordered
    }

    /// Sends a signal; returns pids that need root.
    static func send(_ sig: Int32, to pids: [Int32]) -> [Int32] {
        var denied: [Int32] = []
        for pid in pids where Darwin.kill(pid, sig) != 0 && errno == EPERM {
            denied.append(pid)
        }
        return denied
    }

    static func isAlive(_ pid: Int32) -> Bool {
        Darwin.kill(pid, 0) == 0 || errno == EPERM
    }
}
