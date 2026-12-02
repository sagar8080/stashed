import Darwin
import Foundation
import FinanceServices
import FinanceStorage

enum PersonalLedger {
    static func open() throws -> LedgerStore {
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("Stashed", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let directory = Darwin.open(folder.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw AppIssue.workspaceUnavailable }
        defer { close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_uid == geteuid(),
              fchmod(directory, 0o700) == 0 else { throw AppIssue.workspaceUnavailable }

        let name = "ledger.sqlite"
        let exists = fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0
        guard exists || errno == ENOENT else { throw AppIssue.workspaceUnavailable }
        let key = try KeychainVault.databaseKey(createIfMissing: !exists)
        return try LedgerStore(url: folder.appendingPathComponent(name), key: key)
    }
}
