import CryptoKit
import Foundation

/// Encrypted by the store for exactly one local profile and Plaid environment.
struct BankState: Codable, Sendable, CustomStringConvertible, CustomReflectable {
    struct Item: Codable, Sendable {
        let item_id: String
        let access_token: String
    }

    enum Link: Codable, Sendable {
        case pending(token: String, until: Date)
        case exchanging
        case checking(Item)
        case revoking(Item)
        case ready(Item, institution: String, marks: Set<Data>)
        case duplicate(until: Date)

        var item: Item? {
            switch self {
            case .checking(let item), .revoking(let item), .ready(let item, _, _): item
            default: nil
            }
        }

        var expired: Bool {
            switch self {
            case .pending(_, let until), .duplicate(let until): until <= Date()
            default: false
            }
        }
    }

    var credentials: BankCredentials
    let owner: UUID
    var detailLinks: Set<String>?
    struct Upgrade: Codable {
        let token: String
        let expires: Date
        // Optional for encrypted sessions written by earlier releases.
        let eligible: Set<String>?
        let requested: Set<String>?
    }
    var upgrades: [String: Upgrade]?
    var links: [String: Link] = [:]
    var description: String { "BankState" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The XPC service serializes operations across every checkpoint and API
/// call. Neither the app nor a retry is responsible for storing Plaid tokens.
struct BankEngine: Sendable {
    private let sender: any BankSender

    init(sender: any BankSender = BankHTTPS()) {
        self.sender = sender
    }

    func run(_ request: BankRequest, store: any BankStore) async throws -> Data {
        do { return try await execute(request, store: store) }
        catch let problem as BankFailure { throw problem }
        catch { throw BankFailure("UPSTREAM_ERROR") }
    }

    private func execute(_ request: BankRequest, store: any BankStore) async throws -> Data {
        let existing = try store.load()
        if let saved = existing?.credentials {
            guard saved.environment == request.environment else { throw BankFailure("ENVIRONMENT_MISMATCH") }
            if let id = request.clientID, id != saved.clientID { throw BankFailure("CLIENT_MISMATCH") }
        }
        let credentials: BankCredentials
        if let client = request.clientID, let secret = request.secret {
            guard request.action == .start || request.action == .rotate else { throw BankFailure("BAD_REQUEST") }
            credentials = BankCredentials(environment: request.environment, clientID: client, secret: secret)
        } else if let saved = existing?.credentials {
            credentials = saved
        } else {
            switch request.action {
            case .forget: return Data("{}".utf8)
            case .remove where request.environment == "sandbox": return Data("{}".utf8)
            case .start, .rotate: throw BankFailure("CREDENTIALS_REQUIRED")
            default: throw BankFailure("LINK_NOT_FOUND")
            }
        }
        let api = BankAPI(credentials: credentials, sender: sender)
        var state = existing ?? BankState(credentials: credentials, owner: UUID())
        if request.action == .start {
            return try await start(api, details: request.interaction == "trialDetails", state: &state, store: store)
        }
        if request.action == .rotate {
            try await verify(api, state: state)
            state.credentials = credentials
            try store.save(state)
            return Data("{}".utf8)
        }
        guard let handle = request.handle else { throw BankFailure("BAD_REQUEST") }
        guard let link = state.links[handle] else {
            if request.action == .forget || (request.action == .remove && request.environment == "sandbox") {
                return Data("{}".utf8)
            }
            throw BankFailure("LINK_NOT_FOUND")
        }
        switch request.action {
        case .remove, .forget:
            if case .exchanging = link {
                guard request.action == .forget else { throw BankFailure("EXCHANGE_UNCERTAIN") }
            } else {
                guard request.action == .remove else { throw BankFailure("BAD_REQUEST") }
                if let item = link.item { try await revoke(api, item) }
            }
            state.detailLinks?.remove(handle)
            state.upgrades?[handle] = nil
            state.links[handle] = nil
            state.links = state.links.filter { !$0.value.expired }
            try store.save(state.links.isEmpty ? nil : state)
            return Data("{}".utf8)
        case .finish:
            return try await finish(api, link: link, handle: handle, state: &state, store: store)
        case .status, .trialRefresh:
            guard request.environment == "production", case .ready(let item, _, _) = link else { throw BankFailure("LINK_NOT_READY") }
            let parameters = ["access_token": item.access_token]
            if request.action == .trialRefresh {
                guard request.interaction == "confirmedFreeTrial" else { throw BankFailure("BAD_REQUEST") }
                struct Acknowledgement: Decodable { let request_id: String }
                let _: Acknowledgement = try await api.post(.trialRefresh, parameters)
                return Data("{}".utf8)
            }
            let report: BankActivityStatus = try await api.post(.status, parameters)
            guard report.item.item_id == item.item_id else { throw BankFailure("UPSTREAM_ERROR") }
            return try report.redacted()
        case .upgrade, .confirmUpgrade:
            guard request.environment == "production", request.interaction == "trialDetails" else { throw BankFailure("BAD_REQUEST") }
            guard case .ready(let item, _, _) = link else { throw BankFailure("LINK_NOT_READY") }
            if request.action == .upgrade {
                let status = try await detailStatus(api, item)
                guard !status.active.isEmpty || !status.available.isEmpty else {
                    throw BankFailure("PRODUCTS_NOT_SUPPORTED")
                }
                if status.missing.isEmpty {
                    // The user confirmed Trial access and Plaid has no new consent
                    // to collect. Never open a redundant or empty hosted update.
                    return try await enableDetails(api, item, handle, &state, store,
                                                   status: status, eligible: status.available)
                }
                return try await start(api, details: true, state: &state, store: store, update: (handle, item, status))
            }
            return try await confirmUpgrade(api, item, handle, &state, store)
        case .wealth:
            guard request.environment == "production", request.interaction == "silent",
                  state.detailLinks?.contains(handle) == true, case .ready(let item, _, _) = link else {
                throw BankFailure("BAD_REQUEST")
            }
            return try await BankDetails.read(api, item: item)
        case .accounts, .sync:
            guard case .ready(let item, let institutionID, _) = link else { throw BankFailure("LINK_NOT_READY") }
            if request.action == .sync {
                var params: [String: Any] = ["access_token": item.access_token, "count": 500,
                                             "options": ["personal_finance_category_version": "v2"]]
                if let cursor = request.cursor { params["cursor"] = cursor }
                let page: BankSyncPage = try await api.post(.sync, params)
                return try JSONEncoder().encode(page)
            }
            let accounts = try await readAccounts(api, item)
            guard accounts.item.institution_id == institutionID else { throw BankFailure("UPSTREAM_ERROR") }
            var name = accounts.item.institution_name ?? ""
            if name.isEmpty { name = try await institutionName(api, institutionID) }
            return try accounts.response(handle: handle, institutionName: name)
        case .start, .rotate: throw BankFailure("BAD_REQUEST")
        }
    }

    private func confirmUpgrade(_ api: BankAPI, _ item: BankState.Item, _ handle: String,
                                _ state: inout BankState, _ store: any BankStore) async throws -> Data {
        struct Poll: Decodable {
            struct Session: Decodable {
                struct Event: Decodable { let event_name: String }
                let events: [Event]?
                let finished_at: String?
            }
            let link_sessions: [Session]?
        }
        guard let pending = state.upgrades?[handle], pending.expires > Date() else { throw BankFailure("INVALID_LINK_TOKEN") }
        let poll: Poll = try await api.post(.poll, ["link_token": pending.token])
        let waiting = Data(#"{"ready":false}"#.utf8)
        guard poll.link_sessions?.contains(where: { session in
            session.finished_at != nil && session.events?.contains { $0.event_name == "HANDOFF" } == true
        }) == true else { return waiting }
        let status = try await detailStatus(api, item)
        // A completed browser session alone does not prove that any of the
        // requested permissions changed. An older subscription cannot count.
        if let requested = pending.requested {
            let supported = requested.intersection(status.active.union(status.available))
            guard !supported.isEmpty else { throw BankFailure("PRODUCTS_NOT_SUPPORTED") }
            guard !supported.isDisjoint(with: status.active.union(status.consented)) else {
                throw BankFailure("ADDITIONAL_CONSENT_REQUIRED")
            }
        }
        return try await enableDetails(api, item, handle, &state, store, status: status,
                                       eligible: pending.eligible ?? status.available)
    }

    private func detailStatus(_ api: BankAPI, _ item: BankState.Item) async throws -> BankDetails.Status.Item {
        let status: BankDetails.Status = try await api.post(.status, ["access_token": item.access_token])
        try Task.checkCancellation()
        guard status.item.item_id == item.item_id else { throw BankFailure("UPSTREAM_ERROR") }
        return status.item
    }

    private func enableDetails(_ api: BankAPI, _ item: BankState.Item, _ handle: String,
                               _ state: inout BankState, _ store: any BankStore,
                               status: BankDetails.Status.Item, eligible: Set<String>) async throws -> Data {
        // Only an explicit foreground Trial confirmation may initialize a product.
        // Recheck support and consent after the browser, scoped to the original request.
        let body = ["access_token": item.access_token]
        let permitted = eligible.intersection(status.available).intersection(status.consented)
        var enabled = !status.active.isEmpty
        if permitted.contains("liabilities") {
            try Task.checkCancellation()
            let _: BankDetails.Loans = try await api.post(.liabilities, body)
            enabled = true
        }
        if permitted.contains("investments") {
            try Task.checkCancellation()
            let _: BankDetails.Portfolio = try await api.post(.holdings, body)
            enabled = true
        }
        guard enabled else {
            throw BankFailure(status.available.isEmpty ? "PRODUCTS_NOT_SUPPORTED" : "ADDITIONAL_CONSENT_REQUIRED")
        }
        try Task.checkCancellation()
        state.detailLinks = (state.detailLinks ?? []).union([handle])
        state.upgrades?[handle] = nil
        try store.save(state)
        return Data(#"{"ready":true}"#.utf8)
    }

    private func start(_ api: BankAPI, details: Bool, state: inout BankState, store: any BankStore,
                       update: (String, BankState.Item, BankDetails.Status.Item)? = nil) async throws -> Data {
        struct Session: Decodable {
            let hosted_link_url: String
            let link_token: String
        }
        state.links = state.links.filter { !$0.value.expired }
        guard update != nil || state.links.count < 100 else { throw BankFailure("LINK_LIMIT") }
        var parameters: [String: Any] = [
            "client_name": "Stashed", "language": "en", "country_codes": ["US"],
            "products": ["transactions"], "user": ["client_user_id": state.owner.uuidString],
            "transactions": ["days_requested": 730], "hosted_link": ["url_lifetime_seconds": 1800]
        ]
        if let (_, item, status) = update {
            parameters["products"] = nil
            parameters["transactions"] = nil
            parameters["access_token"] = item.access_token
            parameters["additional_consented_products"] = ["investments", "liabilities"].filter { status.missing.contains($0) }
        } else if details {
            guard api.credentials.environment == "production" else { throw BankFailure("BAD_REQUEST") }
            parameters["optional_products"] = ["investments", "liabilities"]
        }
        let session: Session = try await api.post(.create, parameters)
        let url = session.hosted_link_url
        let prefix = "https://secure.plaid.com/hl/"
        guard !session.link_token.isEmpty, !url.contains(session.link_token),
              url.hasPrefix(prefix), (1...2048).contains(url.utf8.count - prefix.utf8.count),
              url.dropFirst(prefix.count).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) })
        else { throw BankFailure("LINK_RESPONSE_INVALID") }
        if let (handle, item, status) = update {
            guard !url.contains(item.access_token) else { throw BankFailure("LINK_RESPONSE_INVALID") }
            var pending = (state.upgrades ?? [:]).filter { $0.value.expires > Date() }
            pending[handle] = BankState.Upgrade(token: session.link_token, expires: Date().addingTimeInterval(1800),
                                                eligible: status.available, requested: status.missing)
            state.upgrades = pending
            try Task.checkCancellation()
            try store.save(state)
            return try JSONEncoder().encode(["url": url])
        }
        let handle = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        state.credentials = api.credentials
        state.detailLinks = state.detailLinks?.intersection(state.links.keys)
        if details { state.detailLinks = (state.detailLinks ?? []).union([handle]) }
        state.links[handle] = .pending(token: session.link_token, until: Date().addingTimeInterval(3600))
        try Task.checkCancellation()
        try store.save(state)
        return try JSONEncoder().encode(["link_id": handle, "url": url])
    }

    /// Rotate against existing metadata. This also works when a ready Item
    /// needs a new bank sign-in and /accounts/get would fail.
    private func verify(_ api: BankAPI, state: BankState) async throws {
        for case .ready(_, let institutionID, _) in state.links.values {
            _ = try await institutionName(api, institutionID)
            return
        }
        for link in state.links.values {
            if let item = link.item {
                _ = try await readAccounts(api, item)
                return
            }
            if case .pending(let token, _) = link, !link.expired {
                let _: BankLinkSession = try await api.post(.poll, ["link_token": token])
                return
            }
        }
        throw BankFailure("LINK_NOT_READY")
    }

    private func finish(_ api: BankAPI, link: BankState.Link, handle: String,
                        state: inout BankState, store: any BankStore) async throws -> Data {
        let ready = Data(#"{"ready":true}"#.utf8)
        let seen = Set(state.links.values.flatMap { other -> Set<Data> in
            if case .ready(_, _, let marks) = other { return marks }
            return []
        })
        func checkpoint(_ progress: BankState.Link) throws {
            state.links[handle] = progress
            try store.save(state)
        }
        func duplicate() throws -> Never {
            try checkpoint(.duplicate(until: Date().addingTimeInterval(3600)))
            throw BankFailure("DUPLICATE_ITEM")
        }
        let item: BankState.Item
        switch link {
        case .ready: return ready
        case .duplicate: throw BankFailure("DUPLICATE_ITEM")
        case .exchanging: throw BankFailure("EXCHANGE_UNCERTAIN")
        case .revoking(let previous):
            try await revoke(api, previous)
            try duplicate()
        case .checking(let previous):
            item = previous
        case .pending(let token, _):
            guard !link.expired else { throw BankFailure("INVALID_LINK_TOKEN") }
            let session: BankLinkSession = try await api.post(.poll, ["link_token": token])
            let results = session.results
            guard let candidate = results.first else { return Data(#"{"ready":false}"#.utf8) }
            guard results.count == 1, !candidate.public_token.isEmpty else { throw BankFailure("UPSTREAM_ERROR") }
            let marks = try BankIdentity.marks(candidate.institution?.institution_id, candidate.accounts ?? [])
            if !seen.isDisjoint(with: marks) { try duplicate() }

            // A single-use public token cannot safely be retried after a crash,
            // timeout or failed local save. Persist this barrier before sending.
            try Task.checkCancellation()
            try checkpoint(.exchanging)
            do {
                item = try await api.post(.exchange, ["public_token": candidate.public_token])
                guard !item.item_id.isEmpty, !item.access_token.isEmpty else { throw BankFailure("UPSTREAM_ERROR") }
            } catch { throw BankFailure("EXCHANGE_UNCERTAIN") }
            if state.links.values.contains(where: { $0.item?.item_id == item.item_id }) {
                try duplicate() // Never revoke an existing Item.
            }
            do { try checkpoint(.checking(item)) }
            catch { throw BankFailure("EXCHANGE_UNCERTAIN") }
        }
        // From here on retries only inspect or remove a known Item.
        let accounts = try await readAccounts(api, item)
        let institution = accounts.item.institution_id
        let marks = try BankIdentity.marks(institution, accounts.accounts.map(\.identity))
        if !seen.isDisjoint(with: marks) {
            try checkpoint(.revoking(item))
            try await revoke(api, item)
            try duplicate()
        }
        try checkpoint(.ready(item, institution: institution, marks: marks))
        return ready
    }

    private func revoke(_ api: BankAPI, _ item: BankState.Item) async throws {
        struct Removed: Decodable { let request_id: String }
        do {
            let response: Removed = try await api.post(.remove, ["access_token": item.access_token])
            guard !response.request_id.isEmpty else { throw BankFailure("UPSTREAM_ERROR") }
        } catch let problem as BankFailure where problem.code == "ITEM_NOT_FOUND" {
            // The remote removal succeeded but the local commit may have failed.
        }
    }

    private func readAccounts(_ api: BankAPI, _ item: BankState.Item) async throws -> BankAccounts {
        let result: BankAccounts = try await api.post(.accounts, ["access_token": item.access_token])
        guard result.item.item_id == item.item_id, !result.item.institution_id.isEmpty else {
            throw BankFailure("UPSTREAM_ERROR")
        }
        guard !result.accounts.isEmpty else { throw BankFailure("NO_ACCOUNTS") }
        guard result.accounts.allSatisfy({ !$0.account.account_id.isEmpty && !$0.account.name.isEmpty && !$0.account.type.isEmpty }),
              Set(result.accounts.map(\.account.account_id)).count == result.accounts.count else {
            throw BankFailure("UPSTREAM_ERROR")
        }
        return result
    }

    private func institutionName(_ api: BankAPI, _ id: String) async throws -> String {
        struct Result: Decodable {
            struct Bank: Decodable { let institution_id: String; let name: String }
            let institution: Bank
        }
        let result: Result = try await api.post(.institution, ["institution_id": id, "country_codes": ["US"]])
        guard result.institution.institution_id == id, !result.institution.name.isEmpty else {
            throw BankFailure("UPSTREAM_ERROR")
        }
        return result.institution.name
    }
}
