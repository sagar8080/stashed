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

    // MARK: Opening

    /// Opens the ledger with the owner's authentication. A missing ledger is created,
    /// and a ledger from an earlier release gets its keyring.
    public func open(authentication: OwnerAuthentication) throws -> Opening {
        try open(authentication: authentication, retry: true)
    }

    private func open(authentication: OwnerAuthentication, retry: Bool) throws -> Opening {
        try prepareFolder()
        if let keyring = try KeyringFile.read(location.keyring) {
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
        guard lstat(source.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw KeyringError.invalidBackup }
        try files.copyItem(at: source, to: staged)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        do { _ = try LedgerStore(url: staged, key: key) } catch { throw KeyringError.invalidBackup }

        let wrap = try device.protect(key, ledgerID: keyring.ledgerID)
        do {
            try setAsideCurrentLedger(now: now)
            guard rename(staged.path, location.ledger.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            keyring.device = wrap
            keyring.recoveryConfirmed = true
            keyring.exportedAt = nil
            try KeyringFile.replace(keyring, at: location.keyring)
        } catch {
            device.discard(wrap, ledgerID: keyring.ledgerID)
            throw error
        }
        return Opening(store: try LedgerStore(url: location.ledger, key: key), newRecoveryKey: nil,
                       recoveryConfirmed: true, protection: wrap.protection)
    }

    private func setAsideCurrentLedger(now: Date) throws {
        let files = FileManager.default
        let current = [location.ledger.path, location.ledger.path + "-journal", location.ledger.path + "-wal",
                       location.ledger.path + "-shm", location.keyring.path].filter { files.fileExists(atPath: $0) }
        guard !current.isEmpty else { return }
        let stamp = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let folder = location.folder.appendingPathComponent("Replaced \(stamp)-\(UUID().uuidString.prefix(4))", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for path in current {
            let name = (path as NSString).lastPathComponent
            guard rename(path, folder.appendingPathComponent(name).path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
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
    }

    private func exists(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return false
    }
}
