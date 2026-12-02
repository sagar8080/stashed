import Foundation
import Security
import Testing
@testable import FinanceServices

@Test func openingAnExistingLedgerNeverCreatesOrReplacesAKey() throws {
    var writes = 0
    let insert: (Data) -> OSStatus = { _ in writes += 1; return errSecSuccess }
    #expect(throws: (any Error).self) {
        try KeychainVault.databaseKey(createIfMissing: false, read: { nil }, insert: insert)
    }
    #expect(throws: (any Error).self) {
        try KeychainVault.databaseKey(createIfMissing: false, read: { Data(count: 1) }, insert: insert)
    }
    let original = Data(repeating: 147, count: 32)
    let key = try KeychainVault.databaseKey(createIfMissing: false, read: { original }, insert: insert)
    #expect(key == original)
    #expect(writes == 0)
}

@Test func concurrentFirstRunUsesTheKeyThatWasActuallyStored() throws {
    let existing = Data(repeating: 235, count: 32)
    var reads = 0
    let value = try KeychainVault.databaseKey(createIfMissing: true, read: {
        reads += 1
        return reads == 1 ? nil : existing
    }, insert: { candidate in
        #expect(candidate.count == 32)
        return errSecDuplicateItem
    })
    #expect(value == existing)
    #expect(reads == 2)
}
