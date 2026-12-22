import CryptoKit
import Foundation
import LocalAuthentication
import Security
import Synchronization

/// Substitute only the Keychain, so the real persistence code runs on
/// temporary data and the test never touches the login Keychain.
private final class TestKeys: BankKeys {
    let values = Mutex<[UUID: SymmetricKey]>([:])
    let reads = Mutex(0)
    let denyRead = Mutex<Int?>(nil)
    let replaceOnAccess = Mutex<URL?>(nil)
    let prompts = Mutex(0)
    let cancelPrompt = Mutex(false)
    let denySilent = Mutex(false)
    func get(_ profile: UUID, allowInteraction: Bool = false) throws -> SymmetricKey? {
        let read = reads.withLock { $0 += 1; return $0 }
        if allowInteraction {
            prompts.withLock { $0 += 1 }
            if cancelPrompt.withLock({ $0 }) { throw BankFailure("KEYCHAIN_CANCELLED") }
        }
        if !allowInteraction && denySilent.withLock({ $0 }) { throw BankFailure("KEYCHAIN_DENIED") }
        if denyRead.withLock({ $0 == read }) { throw BankFailure("KEYCHAIN_INTERACTION") }
        if let url = replaceOnAccess.withLock({ url in defer { url = nil }; return url }) {
            try Data(contentsOf: url).write(to: url, options: .atomic)
        }
        return values.withLock { $0[profile] }
    }
    func create(_ profile: UUID) -> SymmetricKey {
        values.withLock { keys in
            precondition(keys[profile] == nil)
            let key = SymmetricKey(size: .bits256)
            keys[profile] = key
            return key
        }
    }
    func delete(_ profile: UUID) { values.withLock { $0[profile] = nil } }
}

private final class TestSender: BankSender {
    let failNext = Mutex(false)
    let waiting = Mutex(false)
    let handedOff = Mutex(false)
    let requests = Mutex(0)
    let beforeReply = Mutex<(@Sendable () -> Void)?>(nil)

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.withLock { $0 += 1 }
        if failNext.withLock({ flag in defer { flag = false }; return flag }) { throw URLError(.timedOut) }
        let callback = beforeReply.withLock { callback in defer { callback = nil }; return callback }
        callback?()
        let json: String
        switch request.url?.path {
        case BankEndpoint.accounts.rawValue:
            json = #"""
            {"item":{"item_id":"one","institution_id":"bank","institution_name":"Example"},
             "accounts":[{"account_id":"a","name":"Card","type":"credit","balances":{"current":0}}]}
            """#
        case BankEndpoint.status.rawValue:
            json = handedOff.withLock({ value in defer { value = false }; return value })
                ? #"{"item":{"item_id":"one","billed_products":["investments","liabilities"],"available_products":[]}}"#
                : #"{"item":{"item_id":"one","billed_products":["investments"],"available_products":["liabilities"]}}"#
        case BankEndpoint.create.rawValue:
            json = #"{"hosted_link_url":"https://secure.plaid.com/hl/test","link_token":"fake"}"#
        case BankEndpoint.poll.rawValue:
            let finished = !waiting.withLock { $0 }
            handedOff.withLock { $0 = finished }
            json = !finished ? #"{"link_sessions":[]}"# :
                #"{"link_sessions":[{"finished_at":"now","events":[{"event_name":"HANDOFF"}]}]}"#
        case BankEndpoint.sync.rawValue:
            json = #"{"added":[],"modified":[],"removed":[],"has_more":false,"next_cursor":"next"}"#
        case BankEndpoint.remove.rawValue:
            json = #"{"request_id":"ok"}"#
        default: preconditionFailure("Unexpected request")
        }
        return (Data(json.utf8), 200)
    }
}

private func reject(_ work: () throws -> Void) {
    do { try work(); preconditionFailure("Expected the helper to reject unsafe state or input") } catch {}
}

private func expectFailure(_ code: String, _ work: () throws -> Void) throws {
    do { try work(); preconditionFailure("Expected a Keychain error") }
    catch let error as BankFailure { precondition(error.code == code) }
}

@main private enum BankVaultChecks {
    static func sessionChecks(folder: URL, credentials: BankCredentials) async throws {
        let keys = TestKeys(), sender = TestSender(), profile = UUID(), other = UUID()
        let first = String(repeating: "a", count: 43), second = String(repeating: "b", count: 43)
        let makeVault: @Sendable (UUID) throws -> BankVault = {
            try BankVault(profile: $0, folder: folder, keys: keys)
        }
        func session() -> BankSession { BankSession(sender: sender, openVault: makeVault) }
        var state = BankState(credentials: credentials, owner: UUID())
        for (handle, id) in [(first, "one"), (second, "two")] {
            let item = BankState.Item(item_id: id, access_token: UUID().uuidString)
            state.links[handle] = .ready(item, institution: "bank", marks: [])
        }
        try makeVault(profile).save(state)
        try makeVault(other).save(state)

        func check(_ session: BankSession, _ action: BankRequest.Action = .sync, handle: String? = nil,
                   id: UUID? = nil, environment: String = "production", reads: Int, error: String? = nil,
                   line: UInt = #line) async throws {
            let request = BankRequest(action: action, environment: environment, profile: id ?? profile,
                                      handle: handle ?? first, cursor: nil, clientID: nil, secret: nil,
                                      interaction: [.upgrade, .confirmUpgrade].contains(action) ? "trialDetails" : nil)
            let before = keys.reads.withLock { $0 }
            let data = await session.exchange(try JSONEncoder().encode(request))
            let result = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            precondition(result != nil && result?["error"] as? String == error, "Unexpected reply at line \(line)")
            precondition(keys.reads.withLock { $0 } == before + reads, "Unexpected key reads at line \(line)")
        }

        // All pages and links of one profile share one authorization.
        let automatic = session()
        let silent = BankRequest(action: .sync, environment: "production", profile: profile, handle: first,
                                 cursor: nil, clientID: nil, secret: nil, interaction: "silent")
        keys.denyRead.withLock { $0 = keys.reads.withLock { $0 + 1 } }
        let refusal = await automatic.exchange(try JSONEncoder().encode(silent))
        precondition(String(decoding: refusal, as: UTF8.self).contains("KEYCHAIN_INTERACTION"))
        try await check(automatic, reads: 1)
        automatic.close()
        precondition(keys.prompts.withLock { $0 } == 0)
        let manual = session()
        let start = BankRequest(action: .status, environment: "production", profile: profile, handle: first,
                                cursor: nil, clientID: nil, secret: nil, interaction: "manualSync")
        let response = await manual.exchange(try JSONEncoder().encode(start))
        precondition(String(decoding: response, as: UTF8.self).contains("needsAttention"))
        try await check(manual, reads: 0)
        try await check(manual, handle: second, reads: 0)
        precondition(keys.prompts.withLock { $0 } == 1)
        manual.close()
        // Existing links may need one fresh Keychain authorization to start
        // an update, even when this session already has a sync read key.
        let details = session()
        try await check(details, reads: 1)
        let file = folder.appendingPathComponent(profile.uuidString + ".sealed")
        let original = try Data(contentsOf: file)
        let beforeCancel = sender.requests.withLock { $0 }
        keys.denySilent.withLock { $0 = true }
        keys.cancelPrompt.withLock { $0 = true }
        try await check(details, .upgrade, reads: 1, error: "KEYCHAIN_CANCELLED")
        let unchanged = try Data(contentsOf: file)
        precondition(original == unchanged && keys.prompts.withLock { $0 } == 2)
        precondition(sender.requests.withLock { $0 } == beforeCancel)
        keys.cancelPrompt.withLock { $0 = false }
        try await check(details, reads: 1, error: "KEYCHAIN_DENIED")
        try await check(details, .upgrade, reads: 1)
        sender.waiting.withLock { $0 = true }
        try await check(details, .confirmUpgrade, reads: 0)
        try await check(details, .sync, handle: second, reads: 0)
        sender.waiting.withLock { $0 = false }
        try await check(details, .confirmUpgrade, reads: 0)
        try await check(details, .status, reads: 0)
        try await check(details, .accounts, reads: 0)
        precondition(keys.prompts.withLock { $0 } == 3)
        keys.denySilent.withLock { $0 = false }
        let saved = try makeVault(profile).load()
        precondition(saved?.detailLinks == [first] && saved?.upgrades?[first] == nil && saved?.links.count == 2)

        // The grant cannot authorize another link, a reopened session, or a
        // replaced vault. Confirmation must stay noninteractive in all cases.
        try await check(details, .upgrade, reads: 1)
        keys.denyRead.withLock { $0 = keys.reads.withLock { $0 + 1 } }
        try await check(details, .confirmUpgrade, handle: second, reads: 1, error: "KEYCHAIN_INTERACTION")
        try await check(details, .upgrade, reads: 1)
        details.close()
        try await check(details, .confirmUpgrade, reads: 0, error: "BAD_REQUEST")
        let reopened = session()
        keys.denyRead.withLock { $0 = keys.reads.withLock { $0 + 1 } }
        try await check(reopened, .confirmUpgrade, reads: 1, error: "KEYCHAIN_INTERACTION")
        try await check(reopened, .upgrade, reads: 1)
        try Data(contentsOf: file).write(to: file, options: .atomic)
        keys.denyRead.withLock { $0 = keys.reads.withLock { $0 + 1 } }
        try await check(reopened, .confirmUpgrade, reads: 1, error: "KEYCHAIN_INTERACTION")
        precondition(keys.prompts.withLock { $0 } == 6)
        try await check(reopened, .upgrade, reads: 1)
        keys.denySilent.withLock { $0 = true }
        try await check(reopened, .confirmUpgrade, id: other, reads: 1, error: "KEYCHAIN_DENIED")
        keys.denySilent.withLock { $0 = false }
        // Do not overwrite a different vault generation if it changes while
        // Plaid creates the hosted Link.
        sender.beforeReply.withLock { $0 = {
            do { try original.write(to: file, options: .atomic) }
            catch { preconditionFailure("Unable to simulate replacement") }
        } }
        try await check(reopened, .upgrade, reads: 1, error: "VAULT")
        let replaced = try Data(contentsOf: file)
        precondition(replaced == original)
        reopened.close()
        let afterUpdates = keys.prompts.withLock { $0 }
        precondition(afterUpdates == 8)
        try makeVault(profile).save(state)

        let active = session()
        try await check(active, .accounts, reads: 1)
        try await check(active, reads: 0)
        try await check(active, handle: second, reads: 0)
        let concurrent = session()
        try await check(concurrent, reads: 1)
        concurrent.close()
        try await check(concurrent, reads: 0, error: "BAD_REQUEST")
        try await check(active, id: other, reads: 1)
        try await check(active, reads: 1)
        try await check(active, environment: "sandbox", reads: 0, error: "PREVIEW_EXPIRED")
        try await check(active, reads: 1)

        // Failures and malformed requests must evict the key. A rejected
        // Keychain read never becomes an authorization for another request.
        sender.failNext.withLock { $0 = true }
        try await check(active, reads: 0, error: "CONNECTION_FAILED")
        keys.denyRead.withLock { $0 = keys.reads.withLock { $0 + 1 } }
        try await check(active, reads: 1, error: "KEYCHAIN_INTERACTION")
        try await check(active, reads: 1)
        _ = await active.exchange(Data())
        try await check(active, reads: 1)

        // A write by another client changes the ciphertext. No cached link
        // or prior authorization may be used to process the next request.
        let url = folder.appendingPathComponent(profile.uuidString + ".sealed")
        try Data(contentsOf: url).write(to: url, options: .atomic)
        keys.replaceOnAccess.withLock { $0 = url }
        try await check(active, reads: 1, error: "VAULT")
        try await check(active, reads: 1)
        state.links[second] = nil
        try makeVault(profile).save(state)
        try await check(active, handle: second, reads: 1, error: "LINK_NOT_FOUND")
        try await check(active, reads: 1)
        try await check(active, .finish, reads: 1)
        try await check(active, reads: 1)
        try await check(active, .remove, reads: 1)
        try await check(active, reads: 0, error: "LINK_NOT_FOUND")
        try makeVault(profile).save(state)
        try await check(active, reads: 1)

        // An in-flight response arriving after lock must not restore access.
        sender.beforeReply.withLock { $0 = { active.close() } }
        try await check(active, reads: 0, error: "BAD_REQUEST")
        try await check(active, reads: 0, error: "BAD_REQUEST")
        let unlocked = session()
        keys.denyRead.withLock { $0 = keys.reads.withLock { $0 + 1 } }
        try await check(unlocked, reads: 1, error: "KEYCHAIN_INTERACTION")
        try await check(unlocked, reads: 1)
        precondition(keys.prompts.withLock { $0 } == afterUpdates)
    }

    static func main() async throws {
        var initial = DarwinBoolean(false)
        precondition(SecKeychainGetUserInteractionAllowed(&initial) == errSecSuccess)
        let failure = try BankKeychain.perform([:]) { dictionary in
            var current = DarwinBoolean(true)
            precondition(SecKeychainGetUserInteractionAllowed(&current) == errSecSuccess && !current.boolValue)
            let request = dictionary as NSDictionary
            precondition((request[kSecUseAuthenticationContext] as? LAContext)?.interactionNotAllowed == true)
            return errSecInteractionNotAllowed
        }
        _ = try BankKeychain.perform([:], allowInteraction: true) { dictionary in
            var current = DarwinBoolean(false)
            precondition(SecKeychainGetUserInteractionAllowed(&current) == errSecSuccess && current.boolValue == initial.boolValue)
            precondition((dictionary as NSDictionary)[kSecUseAuthenticationContext] == nil)
            return errSecSuccess
        }
        var restored = DarwinBoolean(false)
        precondition(SecKeychainGetUserInteractionAllowed(&restored) == errSecSuccess && restored.boolValue == initial.boolValue)
        try expectFailure("KEYCHAIN_INTERACTION") { try BankKeychain.check(failure) }
        try BankKeychain.check(errSecSuccess)
        for (status, code) in [
            (errSecInteractionNotAllowed, "KEYCHAIN_INTERACTION"), (errSecInteractionRequired, "KEYCHAIN_INTERACTION"),
            (errSecUserCanceled, "KEYCHAIN_CANCELLED"), (errSecAuthFailed, "KEYCHAIN_DENIED"),
            (errSecMissingEntitlement, "KEYCHAIN_SIGNING"), (errSecDuplicateItem, "KEYCHAIN_CONFLICT"),
            (errSecNoDefaultKeychain, "KEYCHAIN_UNAVAILABLE"), (errSecParam, "KEYCHAIN")
        ] {
            try expectFailure(code) { try BankKeychain.check(status) }
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: folder) }
        let keys = TestKeys()
        let profile = UUID()
        let store = try BankVault(profile: profile, folder: folder, keys: keys)
        let credentials = BankCredentials(environment: "production", clientID: UUID().uuidString, secret: UUID().uuidString)
        let item = BankState.Item(item_id: UUID().uuidString, access_token: UUID().uuidString)
        var state = BankState(credentials: credentials, owner: UUID())
        state.links["fixture"] = .checking(item)
        let denied = TestKeys()
        denied.denyRead.withLock { $0 = 2 }
        let unverified = try BankVault(profile: profile, folder: folder, keys: denied)
        try expectFailure("KEYCHAIN_INTERACTION") { try unverified.save(state) }
        let files = try fm.contentsOfDirectory(atPath: folder.path)
        precondition(files.isEmpty)
        try store.save(state)
        let url = folder.appendingPathComponent(profile.uuidString + ".sealed")
        let original = try Data(contentsOf: url)
        for value in [credentials.clientID, credentials.secret, item.item_id, item.access_token] {
            precondition(original.range(of: Data(value.utf8)) == nil)
        }
        let reopened = try BankVault(profile: profile, folder: folder, keys: keys)
        let loaded = try reopened.load()
        precondition(loaded?.links["fixture"]?.item?.access_token == item.access_token)
        let nextRead = keys.reads.withLock { $0 + 1 }
        keys.denyRead.withLock { $0 = nextRead }
        // Checkpoints within the same exchange must not require another prompt.
        try reopened.save(state)
        try reopened.save(state)
        precondition(keys.reads.withLock { $0 } == nextRead - 1)
        let new = try Data(contentsOf: url)
        precondition(original != new)
        let retry = try BankVault(profile: profile, folder: folder, keys: keys)
        try expectFailure("KEYCHAIN_INTERACTION") { _ = try retry.load() }
        let unchanged = try Data(contentsOf: url)
        precondition(unchanged == new)
        let resumed = try retry.load()
        precondition(resumed?.links["fixture"]?.item?.access_token == item.access_token)
        var damaged = new
        damaged[damaged.count / 2] ^= 1
        try damaged.write(to: url)
        reject { _ = try store.load() }
        try new.write(to: url)
        let other = UUID()
        keys.values.withLock { $0[other] = $0[profile] }
        try new.write(to: folder.appendingPathComponent(other.uuidString + ".sealed"))
        reject { _ = try BankVault(profile: other, folder: folder, keys: keys).load() }
        let lost = try BankVault(profile: profile, folder: folder, keys: TestKeys())
        reject { _ = try lost.load() }
        reject { try lost.save(state) }
        try reopened.save(nil)
        let deleted = try keys.get(profile)
        precondition(deleted == nil && !fm.fileExists(atPath: url.path))
        try await sessionChecks(folder: folder, credentials: credentials)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        reject { _ = try BankVault(profile: profile, folder: folder, keys: keys) }

        let session = BankSession()
        let base = ["action": "start", "environment": "sandbox", "profile": profile.uuidString]
        let handle = String(repeating: "a", count: 43)
        let bad = [
            ["interaction": "silent"], ["interaction": "foreground"], ["interaction": "manualSync"],
            ["environment": "production", "action": "sync", "handle": handle, "interaction": "manualSync"],
            ["environment": "production", "action": "remove", "handle": handle, "interaction": "manualSync"],
            ["environment": "production", "action": "trialRefresh", "handle": handle, "interaction": "manualSync"],
            ["environment": "production", "action": "remove", "handle": handle, "interaction": "silent"],
            ["environment": "production", "action": "sync", "handle": handle, "interaction": "prompt"],
            ["environment": "unknown"], ["action": "send"], ["action": "start", "product": "other"],
            ["url": "https://invalid.example"], ["secret": credentials.secret], ["cursor": "now"],
            ["action": "rotate", "clientID": credentials.clientID, "secret": credentials.secret],
            ["handle": handle], ["action": "remove"], ["action": "forget", "handle": handle],
            ["action": "finish", "handle": handle, "clientID": credentials.clientID, "secret": credentials.secret]
        ]
        for extra in bad {
            let data = try JSONEncoder().encode(base.merging(extra) { _, new in new })
            reject { _ = try BankRequest.decode(data) }
            let reply = await session.exchange(data)
            let error = try JSONDecoder().decode([String: String].self, from: reply)
            precondition(error == ["error": "BAD_REQUEST"])
        }
        reject { _ = try BankRequest.decode(Data(repeating: 65, count: 8193)) }
        let valid = try JSONEncoder().encode(base.merging(["clientID": credentials.clientID, "secret": credentials.secret]) { _, new in new })
        let request = try BankRequest.decode(valid)
        precondition(!String(reflecting: request).contains(credentials.secret))
        print("Bank vault encryption, read-key isolation, lock, tamper checks, cleanup and IPC restrictions passed.")
    }
}
