import AppKit
import Observation

@MainActor
@Observable
final class OptimizeModel {
    enum State: Equatable {
        case running
        case done(String?)
        case failed(String)
    }

    let tasks = OptimizeTasks.all
    var selected: Set<String> = Set(OptimizeTasks.all.filter(\.recommended).map(\.id))
    private(set) var states: [String: State] = [:]
    private(set) var isRunning = false
    /// Size of the crash reports that would be removed; nil until measured.
    private(set) var crashReportBytes: Int64?

    var selectedTasks: [OptimizeTask] { tasks.filter { selected.contains($0.id) } }
    var needsAdmin: Bool { selectedTasks.contains(where: \.needsAdmin) }
    var sideEffects: [String] { selectedTasks.compactMap(\.sideEffect) }

    func selectRecommended() { selected = Set(tasks.filter(\.recommended).map(\.id)) }

    func measure() {
        Task {
            crashReportBytes = await Task.detached {
                OptimizeTasks.contents(of: OptimizeTasks.crashReportFolders).reduce(Int64(0)) { $0 + FileSize.of($1) }
            }.value
        }
    }

    func run(useTrash: Bool) {
        let chosen = selectedTasks
        guard !isRunning, !chosen.isEmpty else { return }
        isRunning = true
        states = [:]
        Task {
            // Jobs that need no password first, in list order.
            for task in chosen {
                switch task.work {
                case .tools(let commands):
                    states[task.id] = .running
                    let failure = await Task.detached { () -> String? in
                        for command in commands {
                            let out = Shell.run(command.path, command.args, timeout: 120)
                            if !out.ok {
                                let text = out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                                return text.isEmpty ? "Exited with status \(out.status)" : text
                            }
                        }
                        return nil
                    }.value
                    states[task.id] = failure.map { .failed($0) } ?? .done(nil)

                case .emptyFolders(let folders):
                    states[task.id] = .running
                    let urls = OptimizeTasks.contents(of: folders)
                    let sizes = await Task.detached {
                        Dictionary(urls.map { ($0.path, FileSize.of($0)) }, uniquingKeysWith: { a, _ in a })
                    }.value
                    let result = await Remover.remove(urls, useTrash: useTrash)
                    let freed = result.removed.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
                    if let failure = result.failed.first {
                        states[task.id] = .failed("\(result.failed.count) item(s) not removed — \(failure.reason)")
                    } else {
                        states[task.id] = .done(urls.isEmpty ? "Nothing to remove" : "\(result.removed.count) item(s), \(FileSize.format(freed))")
                    }
                    measure()

                case .admin:
                    break
                }
            }

            // Then every root job behind one password prompt.
            let admin = chosen.filter(\.needsAdmin)
            if !admin.isEmpty {
                admin.forEach { states[$0.id] = .running }
                do {
                    let output = try Shell.runAsAdmin(OptimizeTasks.adminScript(for: admin))
                    let results = OptimizeTasks.parseAdminOutput(output)
                    for task in admin {
                        switch results[task.id] {
                        case 0: states[task.id] = .done(nil)
                        case let status?: states[task.id] = .failed("Exited with status \(status)")
                        case nil: states[task.id] = .failed("Did not run")
                        }
                    }
                } catch {
                    admin.forEach { states[$0.id] = .failed(error.localizedDescription) }
                }
            }
            isRunning = false
        }
    }
}
