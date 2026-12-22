import Foundation

/// Capability-limited IPC. Neither an endpoint, a product nor an arbitrary
/// Plaid payload can be supplied by the UI.
struct BankRequest: Codable, Sendable, CustomStringConvertible, CustomReflectable {
    enum Action: String, Codable, Sendable { case start, upgrade, confirmUpgrade, wealth, finish, accounts, sync, status, trialRefresh, remove, rotate, forget }
    let action: Action
    let environment: String
    let profile: UUID
    let handle: String?
    let cursor: String?
    let clientID: String?
    let secret: String?
    var interaction: String? = nil

    var description: String { "BankRequest" }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    static func decode(_ data: Data) throws -> Self {
        guard (1...8192).contains(data.count),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["action", "environment", "profile", "handle", "cursor", "clientID", "secret", "interaction"]),
              object.values.allSatisfy({ $0 is String }),
              let request = try? JSONDecoder().decode(Self.self, from: data),
              ["sandbox", "production"].contains(request.environment) else { throw BankFailure("BAD_REQUEST") }
        if request.interaction == "trialDetails" {
            guard [.start, .upgrade, .confirmUpgrade].contains(request.action), request.environment == "production" else { throw BankFailure("BAD_REQUEST") }
        } else if request.action == .upgrade || request.action == .confirmUpgrade {
            throw BankFailure("BAD_REQUEST")
        } else if request.action == .wealth {
            guard request.interaction == "silent", request.environment == "production" else { throw BankFailure("BAD_REQUEST") }
        } else if request.action == .trialRefresh {
            guard request.environment == "production", request.interaction == "confirmedFreeTrial" else { throw BankFailure("BAD_REQUEST") }
        } else if request.interaction == "manualSync" {
            guard request.environment == "production", request.action == .status else { throw BankFailure("BAD_REQUEST") }
        } else if let interaction = request.interaction {
            guard interaction == "silent", request.environment == "production",
                  request.action == .sync || request.action == .accounts || request.action == .status else { throw BankFailure("BAD_REQUEST") }
        }
        let needsHandle = request.action != .start && request.action != .rotate
        guard needsHandle == (request.handle != nil),
              (request.secret == nil) == (request.clientID == nil),
              request.action == .sync || request.cursor == nil,
              request.action == .start || request.action == .rotate || request.secret == nil,
              request.action != .rotate || (request.secret != nil && request.environment == "production") else {
            throw BankFailure("BAD_REQUEST")
        }
        if (request.action == .forget || request.action == .status) && request.environment != "production" { throw BankFailure("BAD_REQUEST") }
        if let handle = request.handle, !safeText(handle, length: 43...43) { throw BankFailure("BAD_REQUEST") }
        if let cursor = request.cursor, cursor == "now" || !safeText(cursor, length: 1...256, extra: "+/=") {
            throw BankFailure("BAD_REQUEST")
        }
        if let client = request.clientID, let secret = request.secret {
            guard client != secret, safeText(client, length: 1...128), safeText(secret, length: 1...128) else {
                throw BankFailure("INVALID_API_KEYS")
            }
        }
        return request
    }

    private static func safeText(_ value: String, length: ClosedRange<Int>, extra: String = "") -> Bool {
        length.contains(value.utf8.count) && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || extra.contains($0))
        }
    }
}

struct BankFailure: Error, Sendable {
    let code: String
    init(_ code: String) { self.code = code }
}

protocol BankStore: Sendable {
    func load() throws -> BankState?
    func save(_ state: BankState?) throws
}
