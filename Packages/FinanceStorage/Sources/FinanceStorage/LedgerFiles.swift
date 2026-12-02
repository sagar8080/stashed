import Darwin
import Foundation

enum LedgerFiles {
    static func prepare(_ url: URL) throws {
        guard url.isFileURL else { throw LedgerStoreError.unsafeFile }
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        if try !restrictExistingFile(at: url.path) {
            // Close before publishing the inode: closing another descriptor on a live SQLite
            // database can release this process's POSIX locks on it.
            let temporary = directory.appendingPathComponent(".stashed-" + UUID().uuidString).path
            let fd = open(temporary, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw systemError() }
            defer { _ = unlink(temporary) }
            guard close(fd) == 0 else { throw systemError() }
            if renamex_np(temporary, url.path, UInt32(RENAME_EXCL)) != 0 {
                guard errno == EEXIST else { throw systemError() }
                guard try restrictExistingFile(at: url.path) else { throw LedgerStoreError.unsafeFile }
            }
        }
        // SQLite inherits the database mode for new journals. Restrict old ones before recovery.
        for suffix in ["-journal", "-wal", "-shm"] {
            _ = try restrictExistingFile(at: url.path + suffix)
        }
    }

    private static func restrictExistingFile(at path: String) throws -> Bool {
        var info = stat()
        if lstat(path, &info) != 0 {
            if errno == ENOENT { return false }
            throw systemError()
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else {
            throw LedgerStoreError.unsafeFile
        }
        if (info.st_mode & 0o7777) != 0o600,
           fchmodat(AT_FDCWD, path, 0o600, AT_SYMLINK_NOFOLLOW) != 0 {
            // A different connection may have just committed and removed its rollback journal.
            if errno == ENOENT { return false }
            throw systemError()
        }
        return true
    }

    private static func systemError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
