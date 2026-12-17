import CryptoKit
import Foundation
import LocalAuthentication
import Synchronization
import Testing
import FinanceCore
import FinanceStorage
@testable import FinanceServices

/// Stands in for one Mac's Secure Enclave. A different instance behaves like another Mac.
private final class SoftwareDevice: DeviceKeyProtector, Sendable {
    let protection = DeviceWrap.Protection.secureEnclave
    private let secret = SymmetricKey(size: .bits256)
    let denies = Mutex(false)

    func protect(_ databaseKey: Data, ledgerID: UUID) throws -> DeviceWrap {
        let sealed = try KeyWrap.seal(databaseKey, with: secret, purpose: "device", ledgerID: ledgerID)
        return DeviceWrap(protection: protection, privateKey: Data("software".utf8), ephemeralPublicKey: nil, sealed: sealed)
    }

    func reveal(_ wrap: DeviceWrap, ledgerID: UUID, authentication: OwnerAuthentication) throws -> Data {
        if denies.withLock({ $0 }) { throw LAError(.authenticationFailed) }
        do { return try KeyWrap.open(wrap.sealed, with: secret, purpose: "device", ledgerID: ledgerID) }
        catch { throw KeyringError.recoveryRequired }
    }

    func discard(_ wrap: DeviceWrap, ledgerID: UUID) {}
}

private final class LegacyItem: Sendable {
    let value: Mutex<Data?>
    init(_ value: Data?) { self.value = Mutex(value) }
    var source: LedgerVault.LegacyKey {
        LedgerVault.LegacyKey(read: { self.value.withLock { $0 } }, delete: { self.value.withLock { $0 = nil } })
    }
}

private struct Folder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("vault-" + UUID().uuidString, isDirectory: true)
    func remove() { try? FileManager.default.removeItem(at: url) }
}

private let owner = OwnerAuthentication(LAContext())
private let account = FinancialAccount(id: "checking", name: "Vault Checking", institution: "Fixture Bank", kind: .checking,
                                       currency: "USD", balance: 1200, asOf: Date(timeIntervalSinceReferenceDate: 810_000_000))
private let sample = LedgerSnapshot(accounts: [account], transactions: [
    LedgerTransaction(id: "t1", accountID: "checking", date: account.asOf, merchant: "Canary Market", amount: -42, category: "Groceries")
])

@Test func recoveryKeyTextRoundTripsAndCatchesTypingMistakes() throws {
    let key = try RecoveryKey.generate()
    let text = key.text
    #expect(text.count == 56 + 13)
    #expect(text.split(separator: "-").allSatisfy { $0.count == 4 })
    #expect(try RecoveryKey(text: text) == key)
    // Lowercase, spaces and the O/I/L substitutions are accepted.
    let relaxed = text.lowercased().replacingOccurrences(of: "-", with: " ")
        .replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l")
    #expect(try RecoveryKey(text: relaxed) == key)
    var characters = Array(text)
    let index = characters.firstIndex { $0 != "-" }!
    characters[index] = characters[index] == "A" ? "B" : "A"
    #expect(throws: KeyringError.mistypedRecoveryKey) { try RecoveryKey(text: String(characters)) }
    #expect(throws: KeyringError.invalidRecoveryKey) { try RecoveryKey(text: String(text.dropLast(5))) }
    #expect(throws: KeyringError.invalidRecoveryKey) { try RecoveryKey(text: text.replacingOccurrences(of: "-", with: "!")) }
    #expect("\(key)" == "RecoveryKey(redacted)")
    #expect(!String(reflecting: key).contains(text.prefix(4)))
}

@Test func firstOpenCreatesAKeyringThatNeverStoresThePlainKey() throws {
    let folder = Folder(); defer { folder.remove() }
    let vault = LedgerVault(location: .init(folder: folder.url), device: SoftwareDevice(), legacy: .none)
    #expect(try vault.status() == .empty)
    let first = try vault.open(authentication: owner)
    let recovery = try #require(first.newRecoveryKey)
    #expect(!first.recoveryConfirmed)
    try first.store.merge(sample)

    let keyringBytes = try Data(contentsOf: vault.location.keyring)
    let attributes = try FileManager.default.attributesOfItem(atPath: vault.location.keyring.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect(keyringBytes.range(of: recovery.bytes) == nil)
    #expect(try vault.status() == .keyring(deviceUsable: true))

    let second = try vault.open(authentication: owner)
    #expect(second.newRecoveryKey == nil)
    #expect(try second.store.snapshot() == sample)
    #expect(try vault.verify(recoveryKey: recovery))
    #expect(try !vault.verify(recoveryKey: RecoveryKey.generate()))
}

@Test func deniedAuthenticationNeverOpensTheLedger() throws {
    let folder = Folder(); defer { folder.remove() }
    let device = SoftwareDevice()
    let vault = LedgerVault(location: .init(folder: folder.url), device: device, legacy: .none)
    _ = try vault.open(authentication: owner)
    device.denies.withLock { $0 = true }
    #expect(throws: LAError.self) { try vault.open(authentication: owner) }
    #expect(throws: LAError.self) { try vault.replaceRecoveryKey(authentication: owner) }
}

@Test func earlierLedgerMigratesAndKeepsItsKeychainKeyUntilRecoveryIsConfirmed() throws {
    let folder = Folder(); defer { folder.remove() }
    let location = LedgerVault.Location(folder: folder.url)
    let original = Data(repeating: 77, count: 32)
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    try LedgerStore(url: location.ledger, key: original).merge(sample)
    let legacy = LegacyItem(original)
    let vault = LedgerVault(location: location, device: SoftwareDevice(), legacy: legacy.source)
    #expect(try vault.status() == .legacy)

    let opening = try vault.open(authentication: owner)
    #expect(try opening.store.snapshot() == sample)
    let recovery = try #require(opening.newRecoveryKey)
    #expect(legacy.value.withLock { $0 } == original)

    try vault.confirmRecoveryKey()
    #expect(legacy.value.withLock { $0 } == nil)
    let reopened = try vault.open(authentication: owner)
    #expect(reopened.recoveryConfirmed)
    #expect(try reopened.store.snapshot() == sample)
    #expect(try vault.verify(recoveryKey: recovery))
}

@Test func anExistingLedgerWithoutItsKeyIsNeverGivenANewOne() throws {
    let folder = Folder(); defer { folder.remove() }
    let location = LedgerVault.Location(folder: folder.url)
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    try LedgerStore(url: location.ledger, key: Data(repeating: 5, count: 32)).merge(sample)
    let vault = LedgerVault(location: location, device: SoftwareDevice(), legacy: .none)
    #expect(throws: KeyringError.missingLedgerKey) { try vault.open(authentication: owner) }
    #expect(!FileManager.default.fileExists(atPath: location.keyring.path))
}

@Test func anotherMacNeedsTheRecoveryKeyAndThenOpensWithItsOwnDeviceKey() throws {
    let folder = Folder(); defer { folder.remove() }
    let location = LedgerVault.Location(folder: folder.url)
    let original = LedgerVault(location: location, device: SoftwareDevice(), legacy: .none)
    let first = try original.open(authentication: owner)
    let recovery = try #require(first.newRecoveryKey)
    try first.store.merge(sample)

    let replacement = LedgerVault(location: location, device: SoftwareDevice(), legacy: .none)
    #expect(throws: KeyringError.recoveryRequired) { try replacement.open(authentication: owner) }
    #expect(throws: KeyringError.wrongRecoveryKey) { try replacement.open(recoveryKey: RecoveryKey.generate()) }
    let recovered = try replacement.open(recoveryKey: recovery)
    #expect(recovered.recoveryConfirmed)
    #expect(try recovered.store.snapshot() == sample)
    #expect(try replacement.open(authentication: owner).store.snapshot() == sample)
}

@Test func replacingTheRecoveryKeyRetiresThePreviousOne() throws {
    let folder = Folder(); defer { folder.remove() }
    let vault = LedgerVault(location: .init(folder: folder.url), device: SoftwareDevice(), legacy: .none)
    let old = try #require(try vault.open(authentication: owner).newRecoveryKey)
    try vault.confirmRecoveryKey()
    let new = try vault.replaceRecoveryKey(authentication: owner)
    #expect(try !vault.verify(recoveryKey: old))
    #expect(try vault.verify(recoveryKey: new))
    #expect(try !vault.open(authentication: owner).recoveryConfirmed)
}

@Test func backupRestoresOnAnotherMacAndSetsAsideTheLedgerItReplaces() throws {
    let source = Folder(), target = Folder(), exports = Folder()
    defer { source.remove(); target.remove(); exports.remove() }
    let vault = LedgerVault(location: .init(folder: source.url), device: SoftwareDevice(), legacy: .none)
    let opening = try vault.open(authentication: owner)
    let recovery = try #require(opening.newRecoveryKey)
    try opening.store.merge(sample)

    try FileManager.default.createDirectory(at: exports.url, withIntermediateDirectories: true)
    let backup = exports.url.appendingPathComponent("Stashed.\(LedgerVault.backupExtension)", isDirectory: true)
    let date = Date(timeIntervalSinceReferenceDate: 815_000_000)
    try vault.exportBackup(from: opening.store, to: backup, now: date)
    #expect(try LedgerVault.backupDate(backup) == date)
    let backupKeyring = try Data(contentsOf: backup.appendingPathComponent("keyring.json"))
    #expect(backupKeyring.range(of: Data("\"device\"".utf8)) == nil)
    let backupLedger = try Data(contentsOf: backup.appendingPathComponent("ledger.sqlite"))
    #expect(backupLedger.range(of: Data("Canary Market".utf8)) == nil)
    // Exporting again replaces the earlier package.
    try vault.exportBackup(from: opening.store, to: backup, now: date)

    // The target Mac already has a different ledger, which must survive the restore.
    let other = LedgerVault(location: .init(folder: target.url), device: SoftwareDevice(), legacy: .none)
    _ = try other.open(authentication: owner)
    #expect(throws: KeyringError.wrongRecoveryKey) { try other.restore(backup: backup, recoveryKey: RecoveryKey.generate()) }
    let restored = try other.restore(backup: backup, recoveryKey: recovery)
    #expect(try restored.store.snapshot() == sample)
    #expect(try other.open(authentication: owner).store.snapshot() == sample)
    let kept = try FileManager.default.contentsOfDirectory(atPath: target.url.path).filter { $0.hasPrefix("Replaced ") }
    #expect(kept.count == 1)
    let keptFiles = try FileManager.default.contentsOfDirectory(atPath: target.url.appendingPathComponent(kept[0]).path)
    #expect(Set(keptFiles) == ["ledger.sqlite", "keyring.json"])
}

@Test func keyringCreationNeverOverwritesAnotherInstancesKeyring() throws {
    let folder = Folder(); defer { folder.remove() }
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let url = folder.url.appendingPathComponent("keyring.json")
    let first = LedgerKeyring(ledgerID: UUID(), device: nil, recovery: SealedKey(combined: Data([1])), recoveryConfirmed: false)
    let second = LedgerKeyring(ledgerID: UUID(), device: nil, recovery: SealedKey(combined: Data([2])), recoveryConfirmed: false)
    #expect(try KeyringFile.create(first, at: url))
    #expect(try !KeyringFile.create(second, at: url))
    #expect(try KeyringFile.read(url) == first)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["keyring.json"])
}

@Test(.enabled(if: SecureEnclave.isAvailable)) func secureEnclaveWrapOpensOnlyWithItsOwnKey() throws {
    // Omitting .userPresence keeps this test free of authentication prompts.
    let enclave = SecureEnclaveKeyProtector(flags: [.privateKeyUsage])
    let ledgerID = UUID()
    let key = Data(repeating: 9, count: 32)
    let wrap = try enclave.protect(key, ledgerID: ledgerID)
    #expect(try enclave.reveal(wrap, ledgerID: ledgerID, authentication: owner) == key)
    #expect(throws: KeyringError.recoveryRequired) { try enclave.reveal(wrap, ledgerID: UUID(), authentication: owner) }
    let other = try enclave.protect(key, ledgerID: ledgerID)
    let crossed = DeviceWrap(protection: .secureEnclave, privateKey: other.privateKey,
                             ephemeralPublicKey: wrap.ephemeralPublicKey, sealed: wrap.sealed)
    #expect(throws: KeyringError.recoveryRequired) { try enclave.reveal(crossed, ledgerID: ledgerID, authentication: owner) }
}

@Test func erasingRemovesTheLedgerAndItsKeysAndTheNextOpeningStartsEmpty() throws {
    let folder = Folder(); defer { folder.remove() }
    let legacy = LegacyItem(Data(repeating: 9, count: 32))
    let vault = LedgerVault(location: .init(folder: folder.url), device: SoftwareDevice(), legacy: legacy.source)
    let first = try vault.open(authentication: owner)
    let recovery = try #require(first.newRecoveryKey)
    try first.store.merge(sample)
    let backup = folder.url.appendingPathComponent("kept." + LedgerVault.backupExtension)
    try vault.exportBackup(from: first.store, to: backup)
    first.store.close()

    try vault.erase()
    #expect(try vault.status() == .empty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.hasPrefix("ledger") || $0.hasPrefix("keyring") }.isEmpty)
    #expect(legacy.value.withLock { $0 } == nil)
    #expect(FileManager.default.fileExists(atPath: backup.path))

    let second = try vault.open(authentication: owner)
    #expect(second.newRecoveryKey != nil && second.newRecoveryKey != recovery)
    #expect(try second.store.snapshot() == LedgerSnapshot())
    try vault.erase()
    try vault.erase()
}

#if DEBUG
@Test func checkingCopyIsIsolatedAndRequiresDeviceAuthorization() throws {
    let folder = Folder(); defer { folder.remove() }
    let device = SoftwareDevice()
    let vault = LedgerVault(location: .init(folder: folder.url), device: device, legacy: .none)
    let original = try vault.open(authentication: owner).store
    try original.merge(sample)
    let before = try Data(contentsOf: vault.location.ledger)
    let memory = try vault.checkingCopy(authentication: owner)
    #expect(try memory.snapshot() == sample)
    try memory.setOwnership(.external, accountID: account.id)
    memory.close()
    #expect(try original.overlay().evidence.ownership.isEmpty)
    #expect(try Data(contentsOf: vault.location.ledger) == before)
    device.denies.withLock { $0 = true }
    #expect(throws: (any Error).self) { try vault.checkingCopy(authentication: owner) }
}
#endif

@Test func existingKeyringCannotSilentlyCreateAnotherLedger() throws {
    let folder = Folder(); defer { folder.remove() }
    let vault = LedgerVault(location: .init(folder: folder.url), device: SoftwareDevice(), legacy: .none)
    let first = try vault.open(authentication: owner)
    let recovery = try #require(first.newRecoveryKey)
    first.store.close()
    try vault.confirmRecoveryKey()
    try FileManager.default.removeItem(at: vault.location.ledger)
    #expect(throws: (any Error).self) { try vault.open(authentication: owner) }
    #expect(!FileManager.default.fileExists(atPath: vault.location.ledger.path))
    try Data().write(to: vault.location.ledger)
    #expect(throws: (any Error).self) { try vault.open(recoveryKey: recovery) }
    #expect(try Data(contentsOf: vault.location.ledger).isEmpty)
}

@Test func truncatedBackupCannotReplaceCurrentWorkspace() throws {
    let folder = Folder(), exports = Folder()
    defer { folder.remove(); exports.remove() }
    let vault = LedgerVault(location: .init(folder: folder.url), device: SoftwareDevice(), legacy: .none)
    let first = try vault.open(authentication: owner)
    let recovery = try #require(first.newRecoveryKey)
    try first.store.merge(sample)
    try FileManager.default.createDirectory(at: exports.url, withIntermediateDirectories: true)
    let backup = exports.url.appendingPathComponent("test.stashedbackup")
    try vault.exportBackup(from: first.store, to: backup)
    first.store.close()
    try Data().write(to: backup.appendingPathComponent("ledger.sqlite"))
    #expect(throws: KeyringError.invalidBackup) { try vault.restore(backup: backup, recoveryKey: recovery) }
    #expect(try vault.open(authentication: owner).store.snapshot() == sample)
}

@Test func reopeningRecoversEveryPrecommitRestoreBoundary() throws {
    let files = FileManager.default
    for point in 0...5 {
        let folder = Folder()
        defer { folder.remove() }
        let vault = LedgerVault(location: .init(folder: folder.url), device: SoftwareDevice(), legacy: .none)
        do {
            let original = try vault.open(authentication: owner)
            try original.store.merge(sample)
            original.store.close()
        }
        let previous = folder.url.appendingPathComponent(".restore-pending/previous")
        try files.createDirectory(at: previous, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let database = previous.appendingPathComponent("ledger.sqlite")
        let ring = previous.appendingPathComponent("keyring.json")
        if point >= 1 { try files.moveItem(at: vault.location.ledger, to: database) }
        if point >= 2 { try files.moveItem(at: vault.location.keyring, to: ring) }
        if point >= 3 { try Data("incomplete replacement".utf8).write(to: vault.location.ledger) }
        if point >= 4 { try Data("incomplete replacement".utf8).write(to: vault.location.keyring) }
        // Process exit in the middle of rollback must also be recoverable.
        if point == 5 {
            try files.removeItem(at: vault.location.ledger)
            try files.moveItem(at: database, to: vault.location.ledger)
        }
        let restored = try vault.open(authentication: owner)
        #expect(try restored.store.snapshot() == sample)
        #expect(!files.fileExists(atPath: previous.deletingLastPathComponent().path))
        restored.store.close()
    }
}
