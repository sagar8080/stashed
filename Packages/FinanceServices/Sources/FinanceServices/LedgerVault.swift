import Darwin
import Foundation
import FinanceStorage

/// Creates, opens, migrates, recovers, backs up and restores the personal ledger.
///
/// The ledger's random 256-bit database key never rests in plain form. The keyring beside the
/// ledger seals one copy for this Mac's Secure Enclave and one for the person's recovery key.
public struct LedgerVault: Sendable {
    public struct Location: Sendable {
        public let folder: URL
        public var ledger: URL { folder.appendingPathComponent("ledger.sqlite") }
        public var keyring: URL { folder.appendingPathComponent("keyring.json") }
        public init(folder: URL) { self.folder = folder }
    }

    /// The key that releases before the keyring stored directly in the login Keychain.
    public struct LegacyKey: Sendable {
        let read: @Sendable () throws -> Data?
        let delete: @Sendable () throws -> Void
        public init(read: @escaping @Sendable () throws -> Data?, delete: @escaping @Sendable () throws -> Void) {
            self.read = read
            self.delete = delete
        }
        public static let keychain = LegacyKey(read: { try KeychainVault.legacyDatabaseKey() },
                                               delete: { try KeychainVault.deleteLegacyDatabaseKey() })
        public static let none = LegacyKey(read: { nil }, delete: {})
    }

    public struct Opening: Sendable {
        public let store: LedgerStore
        /// Present only when this opening created the recovery key. Show it to the person once.
        public let newRecoveryKey: RecoveryKey?
        public let recoveryConfirmed: Bool
        public let protection: DeviceWrap.Protection
    }

    public enum Status: Sendable, Equatable {
        /// No ledger on this Mac yet. Opening creates one.
        case empty
        /// A keyring exists. `deviceUsable` is false for a keyring restored from another Mac.
        case keyring(deviceUsable: Bool)
        /// A ledger from an earlier release, opened once with its Keychain key to migrate it.
        case legacy
    }

    public static let backupExtension = "stashedbackup"
    private static let backupLedger = "ledger.sqlite"
    private static let backupKeyring = "keyring.json"

    public let location: Location
    let device: any DeviceKeyProtector
    let legacy: LegacyKey

    public init(location: Location, device: any DeviceKeyProtector = DeviceKeys.standard(), legacy: LegacyKey = .keychain) {
        self.location = location
        self.device = device
        self.legacy = legacy
    }

    /// The sandbox container's `Application Support/Stashed` folder. Opening creates it when needed.
    public static func standard() -> LedgerVault {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return LedgerVault(location: Location(folder: support.appendingPathComponent("Stashed", isDirectory: true)))
    }

    public func status() throws -> Status {
        try prepareFolder()
        if let keyring = try KeyringFile.read(location.keyring) { return .keyring(deviceUsable: keyring.device != nil) }
        return try exists(location.ledger) ? .legacy : .empty
    }

    #if DEBUG
    /// The standard device protector and owner authentication are still required.
    /// No new vault, legacy migration, enrollment, or writes to the original.
    public func checkingCopy(authentication: OwnerAuthentication) throws -> LedgerStore {
        guard let ring = try KeyringFile.read(location.keyring), let wrap = ring.device else {
            throw KeyringError.recoveryRequired
        }
        var info = stat()
        guard lstat(location.ledger.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_size > 0 else { throw KeyringError.unsafeFile }
        let key = try device.reveal(wrap, ledgerID: ring.ledgerID, authentication: authentication)
        return try LedgerStore(checkingCopyOf: location.ledger, key: key)
    }
    #endif

    // MARK: Opening

    /// Create a ledger only for a new vault. An existing keyring with a missing
    /// database is a recovery condition, never a request for an empty ledger.
    public func open(authentication: OwnerAuthentication) throws -> Opening {
        try open(authentication: authentication, retry: true)
    }

    private func open(authentication: OwnerAuthentication, retry: Bool) throws -> Opening {
        try prepareFolder()
        if let keyring = try KeyringFile.read(location.keyring) {
            try requireLedger()
            guard let wrap = keyring.device else { throw KeyringError.recoveryRequired }
            let key = try device.reveal(wrap, ledgerID: keyring.ledgerID, authentication: authentication)
            return Opening(store: try LedgerStore(url: location.ledger, key: key), newRecoveryKey: nil,
                           recoveryConfirmed: keyring.recoveryConfirmed, protection: wrap.protection)
        }
        // Create the keyring. An existing ledger keeps the key it was encrypted with.
        let key: Data
        if try exists(location.ledger) {
            guard let existing = try legacy.read() else { throw KeyringError.missingLedgerKey }
            key = existing
        } else {
            key = try KeyMaterial.random(32)
        }
        let recovery = try RecoveryKey.generate()
        let ledgerID = UUID()
        let wrap = try device.protect(key, ledgerID: ledgerID)
        let created: Bool
        do {
            // Prove that this Mac can open the new wrap before the ledger depends on it.
            guard try device.reveal(wrap, ledgerID: ledgerID, authentication: authentication) == key else {
                throw KeyringError.recoveryRequired
            }
            let keyring = LedgerKeyring(ledgerID: ledgerID, device: wrap,
                                        recovery: try KeyWrap.sealRecovery(key, recovery: recovery, ledgerID: ledgerID),
                                        recoveryConfirmed: false)
            created = try KeyringFile.create(keyring, at: location.keyring)
        } catch {
            device.discard(wrap, ledgerID: ledgerID)
            throw error
        }
        guard created else {
            // Another instance created the keyring first. Use that one.
            device.discard(wrap, ledgerID: ledgerID)
            guard retry else { throw KeyringError.unsupportedKeyring }
            return try open(authentication: authentication, retry: false)
        }
        return Opening(store: try LedgerStore(url: location.ledger, key: key), newRecoveryKey: recovery,
                       recoveryConfirmed: false, protection: wrap.protection)
    }

    /// Opens the ledger with its recovery key, for example on a replacement Mac,
    /// and seals a new copy of its key for this Mac.
    public func open(recoveryKey: RecoveryKey) throws -> Opening {
        try prepareFolder()
        guard var keyring = try KeyringFile.read(location.keyring) else { throw KeyringError.missingLedgerKey }
        let key = try KeyWrap.openRecovery(keyring, recovery: recoveryKey)
        try requireLedger()
        let store = try LedgerStore(url: location.ledger, key: key)
        let previous = keyring.device
        let wrap = try device.protect(key, ledgerID: keyring.ledgerID)
        keyring.device = wrap
        keyring.recoveryConfirmed = true
        do { try KeyringFile.replace(keyring, at: location.keyring) }
        catch { device.discard(wrap, ledgerID: keyring.ledgerID); throw error }
        if let previous { device.discard(previous, ledgerID: keyring.ledgerID) }
        return Opening(store: store, newRecoveryKey: nil, recoveryConfirmed: true, protection: wrap.protection)
    }

    // MARK: Recovery key

    /// Records that the person stored the recovery key, then removes the key that an
    /// earlier release kept in the login Keychain.
    public func confirmRecoveryKey() throws {
        guard var keyring = try KeyringFile.read(location.keyring) else { throw KeyringError.missingLedgerKey }
        if !keyring.recoveryConfirmed {
            keyring.recoveryConfirmed = true
            try KeyringFile.replace(keyring, at: location.keyring)
        }
        try legacy.delete()
    }

    /// Checks a recovery key without opening the ledger.
    public func verify(recoveryKey: RecoveryKey) throws -> Bool {
        guard let keyring = try KeyringFile.read(location.keyring) else { throw KeyringError.missingLedgerKey }
        do { _ = try KeyWrap.openRecovery(keyring, recovery: recoveryKey); return true }
        catch KeyringError.wrongRecoveryKey { return false }
    }

    /// Replaces the recovery key. The previous key stops working, except for backups made with it.
    public func replaceRecoveryKey(authentication: OwnerAuthentication) throws -> RecoveryKey {
        guard var keyring = try KeyringFile.read(location.keyring) else { throw KeyringError.missingLedgerKey }
        guard let wrap = keyring.device else { throw KeyringError.recoveryRequired }
        let key = try device.reveal(wrap, ledgerID: keyring.ledgerID, authentication: authentication)
        let recovery = try RecoveryKey.generate()
        keyring.recovery = try KeyWrap.sealRecovery(key, recovery: recovery, ledgerID: keyring.ledgerID)
        keyring.recoveryConfirmed = false
        try Task.checkCancellation()
        try KeyringFile.replace(keyring, at: location.keyring)
        return recovery
    }

    // MARK: Backup

    /// Writes a `.stashedbackup` package: an encrypted copy of the ledger and its recovery-sealed key.
    /// Only the recovery key that is current now can open the backup.
    public func exportBackup(from store: LedgerStore, to destination: URL, now: Date = .now) throws {
        guard var keyring = try KeyringFile.read(location.keyring) else { throw KeyringError.missingLedgerKey }
        keyring.device = nil
        keyring.recoveryConfirmed = true
        keyring.exportedAt = now
        let files = FileManager.default
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: staging) }
        let package = staging.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        try files.createDirectory(at: package, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try store.backup(to: package.appendingPathComponent(Self.backupLedger))
        guard files.createFile(atPath: package.appendingPathComponent(Self.backupKeyring).path,
                               contents: try KeyringFile.encode(keyring), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: package)
        } else {
            try files.moveItem(at: package, to: destination)
        }
    }

    /// The backup's creation date, read without the recovery key.
    public static func backupDate(_ backup: URL) throws -> Date? {
        try readBackupKeyring(backup).exportedAt
    }

    /// Replaces this Mac's ledger with a backup. The current ledger and keyring, if any, move to
    /// a dated `Replaced` folder beside it rather than being deleted.
    public func restore(backup: URL, recoveryKey: RecoveryKey, now: Date = .now) throws -> Opening {
        try prepareFolder()
        let files = FileManager.default
        var keyring = try Self.readBackupKeyring(backup)
        let key = try KeyWrap.openRecovery(keyring, recovery: recoveryKey)

        // Check the backup's ledger in a private copy, which also applies any newer schema.
        let staged = location.folder.appendingPathComponent(".restore-\(UUID().uuidString).sqlite")
        defer { try? files.removeItem(at: staged) }
        let source = backup.appendingPathComponent(Self.backupLedger)
        var info = stat()
        guard lstat(source.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else {
            throw KeyringError.invalidBackup
        }
        try files.copyItem(at: source, to: staged)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        do {
            // Inspect before moving even one live file. A zero-byte database would
            // otherwise be initialized as a valid, empty encrypted ledger.
            guard try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(info.st_size) else {
                throw KeyringError.invalidBackup
            }
            let candidate = try LedgerStore(url: staged, key: key)
            defer { candidate.close() }
            try candidate.verifyIntegrity()
            _ = try candidate.snapshot()
            _ = try candidate.overlay()
        } catch { throw KeyringError.invalidBackup }

        return try exclusively {
            let wrap = try device.protect(key, ledgerID: keyring.ledgerID)
            do {
                keyring.device = wrap
                keyring.recoveryConfirmed = true
                keyring.exportedAt = nil
                return try install(staged, keyring: keyring, now: now) {
                    Opening(store: try LedgerStore(url: location.ledger, key: key), newRecoveryKey: nil,
                            recoveryConfirmed: true, protection: wrap.protection)
                }
            } catch {
                device.discard(wrap, ledgerID: keyring.ledgerID)
                throw error
            }
        }
    }

    private var pending: URL { location.folder.appendingPathComponent(".restore-pending", isDirectory: true) }
    private var previous: URL { pending.appendingPathComponent("previous", isDirectory: true) }
    private static let members = ["ledger.sqlite", "ledger.sqlite-journal", "ledger.sqlite-wal", "ledger.sqlite-shm", "keyring.json"]

    private func move(_ source: URL, _ target: URL) throws {
        guard rename(source.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// The final rename of "previous" is the commit point. Until then every
    /// move can be reversed, even on the next launch after a process exit.
    private func install(_ staged: URL, keyring: LedgerKeyring, now: Date, open: () throws -> Opening) throws -> Opening {
        let files = FileManager.default
        guard try !exists(pending) else { throw KeyringError.unsafeFile }
        try files.createDirectory(at: previous, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            var hasOriginal = false
            for name in Self.members {
                let url = location.folder.appendingPathComponent(name)
                if try exists(url) {
                    try move(url, previous.appendingPathComponent(name))
                    hasOriginal = true
                } else {
                    // A missing member is distinct from one we have already put back.
                    try Data().write(to: pending.appendingPathComponent("absent-" + name), options: .withoutOverwriting)
                }
            }
            try move(staged, location.ledger)
            try KeyringFile.replace(keyring, at: location.keyring)
            let result = try open()
            let stamp = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
            if hasOriginal {
                try move(previous, location.folder.appendingPathComponent("Replaced \(stamp)-\(UUID().uuidString)"))
            } else {
                guard rmdir(previous.path) == 0 else { throw KeyringError.unsafeFile }
            }
            try? files.removeItem(at: pending)
            return result
        } catch {
            try rollbackInterruptedRestore()
            throw error
        }
    }

    private func rollbackInterruptedRestore() throws {
        guard try exists(pending) else { return }
        for folder in [pending, previous] where try exists(folder) {
            var info = stat()
            guard lstat(folder.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == geteuid(),
                  info.st_mode & 0o077 == 0 else { throw KeyringError.unsafeFile }
        }
        if try exists(previous) {
            for name in Self.members {
                let old = previous.appendingPathComponent(name)
                let target = location.folder.appendingPathComponent(name)
                if try exists(old) {
                    try move(old, target)
                } else if try exists(pending.appendingPathComponent("absent-" + name)), try exists(target) {
                    guard unlink(target.path) == 0 else { throw KeyringError.unsafeFile }
                }
            }
            guard rmdir(previous.path) == 0 else { throw KeyringError.unsafeFile }
        }
        try FileManager.default.removeItem(at: pending)
    }

    private func requireLedger() throws {
        var info = stat()
        guard lstat(location.ledger.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else {
            throw LedgerStoreError.corruptLedger
        }
    }

    private func exclusively<T>(_ action: () throws -> T) throws -> T {
        let descriptor = Darwin.open(location.folder.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw KeyringError.unsafeFile }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EBUSY) }
        return try action()
    }

    private static func readBackupKeyring(_ backup: URL) throws -> LedgerKeyring {
        let url = backup.appendingPathComponent(backupKeyring)
        // A backup may come from another Mac or user, so ownership isn't checked here.
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 64 * 1024,
              let data = try? Data(contentsOf: url, options: .uncached),
              let keyring = try? JSONDecoder().decode(LedgerKeyring.self, from: data) else { throw KeyringError.invalidBackup }
        return try keyring.validated()
    }

    // MARK: Erasing

    /// Deletes the ledger, its keyring and this Mac's key for it, so the next opening starts a new, empty ledger.
    /// The caller closes the store first. Backups made earlier are separate files and stay usable with their recovery key.
    public func erase() throws {
        try prepareFolder()
        let keyring = try? KeyringFile.read(location.keyring)
        for name in ["ledger.sqlite", "ledger.sqlite-wal", "ledger.sqlite-shm", "ledger.sqlite-journal", "keyring.json"] {
            let url = location.folder.appendingPathComponent(name)
            if try exists(url) { try FileManager.default.removeItem(at: url) }
        }
        // Only once the files are gone: a failed delete must leave a ledger that can still be opened.
        if let keyring, let wrap = keyring.device { device.discard(wrap, ledgerID: keyring.ledgerID) }
        try? legacy.delete()
    }

    // MARK: Files

    /// The ledger folder must be a real directory owned by this user and private to them.
    private func prepareFolder() throws {
        let path = location.folder.path
        try FileManager.default.createDirectory(at: location.folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let directory = Darwin.open(path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw KeyringError.unsafeFile }
        defer { close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_uid == geteuid(), fchmod(directory, 0o700) == 0 else {
            throw KeyringError.unsafeFile
        }
        try exclusively { try rollbackInterruptedRestore() }
    }

    private func exists(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return false
    }
}
