import Darwin

/// Reads a directory together with the size, type and dates of everything in it, using
/// `getattrlistbulk`: one system call returns hundreds of entries, where the classic way
/// needs one `stat` per file. This is what makes the disk scan fast.
enum BulkDir {
    struct Entry {
        /// Valid only inside the `body` call.
        let name: UnsafePointer<CChar>
        let isDirectory: Bool
        /// Another volume is mounted here.
        let isMountPoint: Bool
        let device: Int32
        /// Modification time, seconds since 1970.
        let modified: Int
        let fileID: UInt64
        let linkCount: UInt32
        /// Space taken on disk in bytes (0 for directories).
        let allocated: Int64
        /// Non-zero when the attributes of this entry could not be read.
        let error: UInt32
    }

    static let bufferSize = 256 * 1024

    // <sys/attr.h>, <sys/vnode.h>. Spelled out because the C macros do not all import.
    private static let cmnName: UInt32 = 0x0000_0001
    private static let cmnDevID: UInt32 = 0x0000_0002
    private static let cmnObjType: UInt32 = 0x0000_0008
    private static let cmnModTime: UInt32 = 0x0000_0400
    private static let cmnFileID: UInt32 = 0x0200_0000
    private static let cmnError: UInt32 = 0x2000_0000
    private static let cmnReturnedAttrs: UInt32 = 0x8000_0000
    private static let dirMountStatus: UInt32 = 0x0000_0004
    private static let fileLinkCount: UInt32 = 0x0000_0001
    private static let fileAllocSize: UInt32 = 0x0000_0004
    private static let typeDirectory: UInt32 = 2      // VDIR
    private static let mountPointFlag: UInt32 = 0x1   // DIR_MNTSTATUS_MNTPOINT

    /// Calls `body` for every entry of the open directory `fd` ("." and ".." are not included).
    /// - Parameter buffer: scratch space of `bufferSize` bytes, reusable between calls.
    /// - Returns: false when the directory could not be read (completely or partly).
    @discardableResult
    static func read(fd: Int32, buffer: UnsafeMutableRawPointer, body: (Entry) -> Void) -> Bool {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = cmnReturnedAttrs | cmnError | cmnName | cmnDevID | cmnObjType | cmnModTime | cmnFileID
        list.dirattr = dirMountStatus
        list.fileattr = fileLinkCount | fileAllocSize

        while true {
            let count = getattrlistbulk(fd, &list, buffer, bufferSize, 0)
            if count == 0 { return true }
            if count < 0 {
                if errno == EINTR { continue }
                return false
            }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                // Layout: length, the set of attributes actually returned, then the attributes
                // in a fixed order, each present only if its bit is set. Fields are 4-byte aligned.
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                // A zero length would loop forever; treat a malformed reply as unreadable.
                guard length >= 4 + MemoryLayout<attribute_set_t>.size else { return false }
                var field = entry + 4
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field += MemoryLayout<attribute_set_t>.size

                var error: UInt32 = 0
                if returned.commonattr & cmnError != 0 {
                    error = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                var name: UnsafePointer<CChar>?
                if returned.commonattr & cmnName != 0 {
                    let ref = field.loadUnaligned(as: attrreference_t.self)
                    name = (field + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                    field += MemoryLayout<attrreference_t>.size
                }
                var device: Int32 = 0
                if returned.commonattr & cmnDevID != 0 {
                    device = field.loadUnaligned(as: Int32.self)
                    field += 4
                }
                var type: UInt32 = 0
                if returned.commonattr & cmnObjType != 0 {
                    type = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                var modified = 0
                if returned.commonattr & cmnModTime != 0 {
                    modified = field.loadUnaligned(as: Int.self)   // timespec.tv_sec
                    field += MemoryLayout<timespec>.size
                }
                var fileID: UInt64 = 0
                if returned.commonattr & cmnFileID != 0 {
                    fileID = field.loadUnaligned(as: UInt64.self)
                    field += 8
                }
                var mount: UInt32 = 0
                var links: UInt32 = 1
                var allocated: Int64 = 0
                if type == typeDirectory {
                    if returned.dirattr & dirMountStatus != 0 { mount = field.loadUnaligned(as: UInt32.self) }
                } else {
                    if returned.fileattr & fileLinkCount != 0 {
                        links = field.loadUnaligned(as: UInt32.self)
                        field += 4
                    }
                    if returned.fileattr & fileAllocSize != 0 { allocated = field.loadUnaligned(as: Int64.self) }
                }

                if let name {
                    body(Entry(
                        name: name, isDirectory: type == typeDirectory, isMountPoint: mount & mountPointFlag != 0,
                        device: device, modified: modified, fileID: fileID, linkCount: links,
                        allocated: max(0, allocated), error: error))
                }
                entry += length
            }
        }
    }
}
