import AppKit
import Foundation

/// Runs command-line tools. No helper tool is installed: privileged work goes through
/// a one-off macOS administrator prompt (AppleScript `with administrator privileges`).
enum Shell {
    struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
        var ok: Bool { status == 0 }
    }

    struct AdminError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let extendedPATH: String = {
        let home = NSHomeDirectory()
        return [
            "/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
            "\(home)/.orbstack/bin", "\(home)/.docker/bin", "\(home)/.rd/bin",
            "/Applications/Docker.app/Contents/Resources/bin",
        ].joined(separator: ":")
    }()

    /// Environment for child tools: extended PATH and "." as the decimal separator, so numeric
    /// output (`ps %cpu`) parses the same under every locale.
    static let environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = extendedPATH
        // LC_ALL would override LC_NUMERIC; keep its language through LANG instead.
        if let all = env.removeValue(forKey: "LC_ALL") {
            for key in env.keys where key.hasPrefix("LC_") { env.removeValue(forKey: key) }
            env["LANG"] = all
        }
        env["LC_NUMERIC"] = "C"
        return env
    }()

    /// Collects a pipe's output without blocking, so a grandchild that keeps the pipe open
    /// cannot hang the caller.
    private final class PipeReader: @unchecked Sendable {
        let pipe = Pipe()
        private let lock = NSLock()
        private var data = Data()
        private let eof = DispatchSemaphore(value: 0)

        func start() {
            pipe.fileHandleForReading.readabilityHandler = { [self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    eof.signal()
                } else {
                    lock.withLock { data.append(chunk) }
                }
            }
        }

        func stop() { pipe.fileHandleForReading.readabilityHandler = nil }

        /// Output so far; waits up to `wait` seconds for end-of-file.
        func finish(wait: TimeInterval) -> Data {
            if eof.wait(timeout: .now() + wait) == .timedOut { stop() }
            return lock.withLock { data }
        }
    }

    /// Runs a tool and waits for it. After `timeout` the tool gets SIGTERM, then SIGKILL.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 15) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.environment = environment

        let out = PipeReader()
        let err = PipeReader()
        process.standardOutput = out.pipe
        process.standardError = err.pipe
        process.standardInput = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        out.start()
        err.start()

        do {
            try process.run()
        } catch {
            out.stop()
            err.stop()
            return Output(status: -1, stdout: "", stderr: error.localizedDescription)
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 5)
            }
        }

        // The tool is gone; anything still holding the pipes open gets a short grace period.
        let outData = out.finish(wait: 2)
        let errData = err.finish(wait: 0.5)
        var stderr = String(decoding: errData, as: UTF8.self)
        if timedOut, stderr.isEmpty { stderr = "Timed out after \(Int(timeout)) s" }

        return Output(
            status: process.isRunning ? -1 : (timedOut && process.terminationStatus == 0 ? -1 : process.terminationStatus),
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: stderr
        )
    }

    /// Single-quote a string for /bin/sh.
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs a shell command as root after the standard macOS password prompt.
    @MainActor
    @discardableResult
    static func runAsAdmin(_ command: String) throws -> String {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"
        guard let script = NSAppleScript(source: source) else {
            throw AdminError(message: "Could not build AppleScript")
        }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "Unknown error"
            throw AdminError(message: message)
        }
        return result.stringValue ?? ""
    }
}
