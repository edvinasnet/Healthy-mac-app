import Foundation

enum FileSize {
    /// On-disk size of a file or directory tree (symlinks are not followed, hard links
    /// count once).
    static func of(_ url: URL) -> Int64 {
        DiskScanner.allocatedSize(of: url.path)
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

extension String {
    /// Replaces the home directory prefix with `~`.
    var abbreviatingHome: String {
        let home = NSHomeDirectory()
        return hasPrefix(home) ? "~" + dropFirst(home.count) : self
    }
}
