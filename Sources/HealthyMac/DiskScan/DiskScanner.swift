import Darwin
import Foundation

/// A folder (or large file) in the size tree. Small children are merged into
/// `hiddenCount` / `hiddenSize` during the scan to keep memory bounded.
/// Built by one task at a time during a scan and only read afterwards, hence `@unchecked Sendable`.
final class DirNode: Identifiable, @unchecked Sendable {
    let name: String
    weak var parent: DirNode?
    let isFile: Bool
    var size: Int64 = 0
    /// Folders: own modification date. Generated folders: newest date of anything inside.
    var modified: Date?
    var children: [DirNode] = []
    var hiddenCount = 0
    var hiddenSize: Int64 = 0
    var junk: JunkRule?

    init(name: String, parent: DirNode?, isFile: Bool = false) {
        self.name = name
        self.parent = parent
        self.isFile = isFile
    }

    var path: String {
        guard let parent else { return name }
        let base = parent.path
        return base == "/" ? "/" + name : base + "/" + name
    }
}

struct JunkItem: Identifiable, Hashable {
    let node: DirNode
    let path: String
    var id: String { path }
    var kind: String { node.junk?.kind ?? "" }
    var note: String { node.junk?.note ?? "" }

    static func == (a: JunkItem, b: JunkItem) -> Bool { a.path == b.path }
    func hash(into h: inout Hasher) { h.combine(path) }
}

struct ScanProgress {
    var files = 0
    var bytes: Int64 = 0
    var path = ""
}

struct ScanResult {
    let root: DirNode
    let junk: [JunkItem]
    let largeFiles: [DirNode]
    let files: Int
    let inaccessible: Int
    let duration: TimeInterval
    let cancelled: Bool
}

final class ScanCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isCancelled: Bool { lock.withLock { flag } }
    func cancel() { lock.withLock { flag = true } }
}

enum DiskScanner {
    static let keepDirMin: Int64 = 1 << 20          // keep folders ≥ 1 MB in the tree
    static let keepFileMin: Int64 = 25 << 20        // keep files ≥ 25 MB in the tree
    static let largeFileMin: Int64 = 100 << 20      // "Large Files" list
    static let junkMin: Int64 = 1 << 20             // report generated folders ≥ 1 MB

    /// Walks `root` on a single volume, never following symlinks. Subfolders near the top are
    /// walked by several tasks at once: reading file metadata is what takes the time, and
    /// the disk answers many readers faster than one.
    /// - Parameters:
    ///   - root: real path to walk (e.g. /System/Volumes/Data).
    ///   - alias: how `root` should appear in results (e.g. "" so paths become /Users/…).
    static func scan(root: String, alias: String, cancel: ScanCancel,
                     progress: @escaping (ScanProgress) -> Void) async -> ScanResult {
        let start = Date()
        let rootNode = DirNode(name: alias.isEmpty ? "/" : alias, parent: nil)
        var info = stat()
        guard stat(root, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            return ScanResult(root: rootNode, junk: [], largeFiles: [], files: 0, inaccessible: 1, duration: 0, cancelled: false)
        }
        rootNode.modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))

        let shared = Shared(root: root, alias: alias, device: info.st_dev, cancel: cancel, progress: progress)
        let worker = Worker(shared)
        await worker.walkConcurrently(path: root, node: rootNode, collapsed: false, depth: 0, isRoot: true)
        worker.close(rootNode, parent: nil)
        worker.finish()

        return ScanResult(
            root: rootNode,
            junk: shared.junk.sorted { $0.node.size > $1.node.size },
            largeFiles: shared.large.sorted { $0.size > $1.size },
            files: shared.files, inaccessible: shared.inaccessible,
            duration: Date().timeIntervalSince(start), cancelled: cancel.isCancelled)
    }

    /// On-disk size of a folder tree on one volume: symlinks are not followed and hard links
    /// count once. Runs on the calling thread.
    static func allocatedSize(of path: String) -> Int64 {
        var info = stat()
        guard lstat(path, &info) == 0 else { return 0 }
        guard info.st_mode & S_IFMT == S_IFDIR else { return Int64(info.st_blocks) * 512 }
        let shared = Shared(root: path, alias: path, device: info.st_dev, cancel: ScanCancel(), progress: { _ in })
        let worker = Worker(shared)
        let node = DirNode(name: path, parent: nil)
        worker.walk(path: path, node: node, collapsed: true, isRoot: true)
        worker.finish()
        return node.size
    }

    /// How many folder levels (from the start, and again from the top of each generated
    /// folder) are split into separate tasks. Deeper levels run in the task that reached them.
    private static let parallelDepth = 4

    /// State of one scan that every thread uses. Everything mutable is behind a lock.
    private final class Shared: @unchecked Sendable {
        let root: String
        let alias: String
        let device: dev_t
        let cancel: ScanCancel
        let progress: (ScanProgress) -> Void

        private let lock = NSLock()
        private(set) var junk: [JunkItem] = []
        private(set) var large: [DirNode] = []
        private(set) var files = 0
        private(set) var bytes: Int64 = 0
        private(set) var inaccessible = 0
        private var lastReport = Date()
        private var buffers: [UnsafeMutableRawPointer] = []

        // Hard links are counted once. Split over several sets so threads rarely wait for
        // each other (package stores hard-link every file).
        private static let shards = 64
        private let inodeLocks = (0..<shards).map { _ in NSLock() }
        private var inodes = [Set<UInt64>](repeating: [], count: shards)

        init(root: String, alias: String, device: dev_t, cancel: ScanCancel, progress: @escaping (ScanProgress) -> Void) {
            self.root = root
            self.alias = alias
            self.device = device
            self.cancel = cancel
            self.progress = progress
        }

        deinit { buffers.forEach { $0.deallocate() } }

        /// True the first time a file id is seen.
        func firstSighting(of fileID: UInt64) -> Bool {
            let shard = Int(truncatingIfNeeded: fileID ^ (fileID >> 17)) & (Self.shards - 1)
            return inodeLocks[shard].withLock { inodes[shard].insert(fileID).inserted }
        }

        func borrowBuffer() -> UnsafeMutableRawPointer {
            lock.withLock { buffers.popLast() }
                ?? UnsafeMutableRawPointer.allocate(byteCount: BulkDir.bufferSize, alignment: 16)
        }

        func returnBuffer(_ buffer: UnsafeMutableRawPointer) {
            lock.withLock { buffers.append(buffer) }
        }

        /// Adds a thread's counts to the totals and reports progress now and then.
        func add(files f: Int, bytes b: Int64, inaccessible i: Int, junk j: [JunkItem], large l: [DirNode], at node: DirNode?) {
            var report: ScanProgress?
            lock.withLock {
                files += f
                bytes += b
                inaccessible += i
                junk += j
                large += l
                if let node, Date().timeIntervalSince(lastReport) > 0.15 {
                    lastReport = Date()
                    report = ScanProgress(files: files, bytes: bytes, path: node.path)
                }
            }
            if let report { progress(report) }
        }

        func display(_ raw: String) -> String {
            let p = alias + raw.dropFirst(root.count)
            return p.isEmpty ? "/" : p
        }
    }

    /// One task's part of a scan. Depth-first: a folder's files are added up first, then
    /// each subfolder is walked and closed.
    private final class Worker {
        private typealias Subfolder = (name: String, modified: Int)

        private let shared: Shared
        private var buffer: UnsafeMutableRawPointer?
        // Counted here and handed to `shared` in batches, so tasks do not fight over a lock.
        private var files = 0
        private var bytes: Int64 = 0
        private var inaccessible = 0
        private var junk: [JunkItem] = []
        private var large: [DirNode] = []
        private var entries = 0

        init(_ shared: Shared) { self.shared = shared }

        /// Hands the remaining counts and the buffer back. Call once when the task's part is done.
        func finish() {
            flush(at: nil)
            releaseBuffer()
        }

        private func releaseBuffer() {
            if let buffer { shared.returnBuffer(buffer) }
            buffer = nil
        }

        private func flush(at node: DirNode?) {
            shared.add(files: files, bytes: bytes, inaccessible: inaccessible, junk: junk, large: large, at: node)
            files = 0
            bytes = 0
            inaccessible = 0
            junk.removeAll(keepingCapacity: true)
            large.removeAll(keepingCapacity: true)
        }

        private func touch(_ node: DirNode, _ date: Date?) {
            guard let date else { return }
            if node.modified.map({ date > $0 }) ?? true { node.modified = date }
        }

        private func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }

        /// Adds up the files directly in `path` and returns its subfolders.
        /// - Parameter node: where sizes go. Inside a generated folder (`collapsed`) that is the
        ///   generated folder itself: its contents are added up but get no nodes.
        private func readFolder(path: String, node: DirNode, collapsed: Bool, isRoot: Bool) -> [Subfolder] {
            if shared.cancel.isCancelled { return [] }
            // O_NOFOLLOW: a folder swapped for a symlink while we walk is not entered.
            let fd = open(path, O_RDONLY | O_DIRECTORY | (isRoot ? 0 : O_NOFOLLOW))
            guard fd >= 0 else {
                inaccessible += 1
                return []
            }
            if buffer == nil { buffer = shared.borrowBuffer() }
            var subfolders: [Subfolder] = []
            let complete = BulkDir.read(fd: fd, buffer: buffer!) { entry in
                entries += 1
                if entries % 4000 == 0 { flush(at: node) }
                if entry.error != 0 {
                    inaccessible += 1
                    return
                }
                if entry.isDirectory {
                    // Stay on the starting volume.
                    if entry.isMountPoint || entry.device != shared.device { return }
                    subfolders.append((String(cString: entry.name), entry.modified))
                    return
                }
                if entry.linkCount > 1, !shared.firstSighting(of: entry.fileID) { return }
                let size = entry.allocated
                files += 1
                bytes += size
                node.size += size
                if collapsed {
                    // A folder's own date only changes when its direct entries do; "last used"
                    // for a generated folder is the newest file anywhere inside it.
                    touch(node, date(entry.modified))
                } else if size >= DiskScanner.keepFileMin {
                    let file = DirNode(name: String(cString: entry.name), parent: node, isFile: true)
                    file.size = size
                    file.modified = date(entry.modified)
                    node.children.append(file)
                    if size >= DiskScanner.largeFileMin { large.append(file) }
                } else {
                    node.hiddenCount += 1
                    node.hiddenSize += size
                }
            }
            Darwin.close(fd)
            if !complete { inaccessible += 1 }
            return subfolders
        }

        /// Where one subfolder's sizes go, and whether it is a generated folder.
        /// - Parameter detached: walked beside its siblings, so inside a generated folder the
        ///   sizes need a private total instead of going straight into `parent`.
        private func target(for sub: Subfolder, path: String, parent: DirNode, collapsed: Bool, detached: Bool)
            -> (node: DirNode, generated: Bool) {
            if collapsed {
                let node = detached ? DirNode(name: "", parent: nil) : parent
                touch(node, date(sub.modified))
                return (node, true)
            }
            let child = DirNode(name: sub.name, parent: parent)
            child.modified = date(sub.modified)
            // Building the display path and asking the file system is only worth it for names a
            // rule could match; nearly all folders skip this.
            if JunkRules.candidateNames.contains(sub.name),
               let rule = JunkRules.match(name: sub.name, path: shared.display(path)) {
                child.junk = rule
                return (child, true)
            }
            return (child, false)
        }

        private func join(_ parent: String, _ name: String) -> String {
            parent.hasSuffix("/") ? parent + name : parent + "/" + name
        }

        /// Walks a whole subtree in the current task.
        func walk(path: String, node: DirNode, collapsed: Bool, isRoot: Bool = false) {
            for sub in readFolder(path: path, node: node, collapsed: collapsed, isRoot: isRoot) {
                let childPath = join(path, sub.name)
                let child = target(for: sub, path: childPath, parent: node, collapsed: collapsed, detached: false)
                walk(path: childPath, node: child.node, collapsed: child.generated)
                if !collapsed { close(child.node, parent: node) }
            }
        }

        /// Walks a subtree, giving each subfolder of the top levels its own task.
        /// - Parameter depth: levels below the scan root or below the top of the generated folder.
        func walkConcurrently(path: String, node: DirNode, collapsed: Bool, depth: Int, isRoot: Bool = false) async {
            let subfolders = readFolder(path: path, node: node, collapsed: collapsed, isRoot: isRoot)
            guard !subfolders.isEmpty else { return }
            // Nothing is read while the subfolders run; let another task use the buffer.
            releaseBuffer()

            if subfolders.count == 1 {
                let childPath = join(path, subfolders[0].name)
                let child = target(for: subfolders[0], path: childPath, parent: node, collapsed: collapsed, detached: false)
                await descend(path: childPath, child: child, enteredGenerated: !collapsed && child.generated, depth: depth)
                if !collapsed { close(child.node, parent: node) }
                return
            }

            let shared = shared
            await withTaskGroup(of: DirNode.self) { group in
                for sub in subfolders {
                    group.addTask {
                        let worker = Worker(shared)
                        let childPath = worker.join(path, sub.name)
                        let child = worker.target(for: sub, path: childPath, parent: node, collapsed: collapsed, detached: true)
                        await worker.descend(path: childPath, child: child, enteredGenerated: !collapsed && child.generated, depth: depth)
                        worker.finish()
                        return child.node
                    }
                }
                // Results are put together here, by this task alone.
                for await result in group {
                    if collapsed {
                        node.size += result.size
                        touch(node, result.modified)
                    } else {
                        close(result, parent: node)
                    }
                }
            }
        }

        private func descend(path: String, child: (node: DirNode, generated: Bool), enteredGenerated: Bool, depth: Int) async {
            // A generated folder starts its own fan-out: it is often the biggest thing around.
            let next = enteredGenerated ? 0 : depth + 1
            if next < DiskScanner.parallelDepth {
                await walkConcurrently(path: path, node: child.node, collapsed: child.generated, depth: next)
            } else {
                walk(path: path, node: child.node, collapsed: child.generated)
            }
        }

        /// Folds small children into the "smaller items" totals and hands the folder to its parent.
        func close(_ node: DirNode, parent: DirNode?) {
            var kept: [DirNode] = []
            for child in node.children {
                let keep = child.isFile || child.size >= DiskScanner.keepDirMin
                    || (child.junk != nil && child.size >= DiskScanner.junkMin)
                if keep {
                    kept.append(child)
                } else {
                    node.hiddenCount += 1
                    node.hiddenSize += child.size
                }
            }
            node.children = kept.sorted { $0.size > $1.size }
            if let parent {
                parent.size += node.size
                parent.children.append(node)
            }
            if node.junk != nil, node.size >= DiskScanner.junkMin {
                junk.append(JunkItem(node: node, path: node.path))
            }
        }
    }

    static func volumeInfo(for path: String) -> (total: Int64, free: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage
        else { return nil }
        return (Int64(total), free)
    }
}
