import Foundation
import CryptoKit
import Security

extension Data {
    var chatGPTBase64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(chatGPTBase64URL text: String) {
        guard !text.isEmpty, text.utf8.count <= 65536 else { return nil }
        let input = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - input.utf8.count % 4) % 4)
        guard let decoded = Data(base64Encoded: input + padding), decoded.chatGPTBase64URL == text else { return nil }
        self = decoded
    }
}

/// The issuer and JWKS source are fixed by the application. Token-supplied
/// key locations, embedded keys and other signature algorithms are invalid.
struct ChatGPTIdentity {
    let subject: String
    let email: String?

    private struct Keys: Decodable {
        struct Key: Decodable {
            let kid: String?
            let kty: String
            let alg: String?
            let use: String?
            let key_ops: [String]?
            let n: String?
            let e: String?
        }
        let keys: [Key]
    }

    private struct Claims: Decodable {
        let iss: String
        let sub: String
        let azp: String?
        let nonce: String?
        let sid: String?
        let iat: Double
        let exp: Double
        let nbf: Double?
        let email: String?
        let email_verified: Bool?
    }

    static func verify(_ token: String, keys: Data, clientID: String, nonce: String, refreshing: Bool,
                       now: Date = Date()) throws -> Self {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard token.utf8.count <= 65536, parts.count == 3,
              let header = Data(chatGPTBase64URL: String(parts[0])),
              let fields = try? JSONSerialization.jsonObject(with: header) as? [String: Any],
              fields["alg"] as? String == "RS256", let kid = fields["kid"] as? String, valid(kid),
              ["jku", "jwk", "x5u", "crit", "b64"].allSatisfy({ fields[$0] == nil }),
              let signature = Data(chatGPTBase64URL: String(parts[2])),
              let key = publicKey(kid: kid, data: keys),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil),
              let payload = Data(chatGPTBase64URL: String(parts[1])),
              let claims = try? JSONDecoder().decode(Claims.self, from: payload),
              claims.iss == "https://auth.openai.com", valid(claims.sub), claims.sid.map(valid) != false,
              claims.exp > now.timeIntervalSince1970, claims.exp > claims.iat, claims.iat <= now.timeIntervalSince1970 + 5,
              claims.nbf.map({ $0 <= now.timeIntervalSince1970 + 5 }) != false,
              let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let audiences = (object["aud"] as? String).map({ [$0] }) ?? object["aud"] as? [String],
              audiences.contains(clientID), audiences.count == 1 || claims.azp == clientID,
              claims.azp == nil || claims.azp == clientID,
              !nonce.isEmpty, (refreshing && claims.nonce == nil) || matches(claims.nonce ?? "", nonce)
        else { throw ChatGPTSignInError.invalidResponse }
        let email = claims.email.flatMap { valid($0) && claims.email_verified != false ? $0 : nil }
        return Self(subject: claims.sub, email: email)
    }

    private static func valid(_ string: String) -> Bool {
        (1...1024).contains(string.utf8.count) && !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            string.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func matches(_ a: String, _ b: String) -> Bool {
        SHA256.hash(data: Data(a.utf8)) == SHA256.hash(data: Data(b.utf8))
    }

    private static func publicKey(kid: String, data: Data) -> SecKey? {
        guard let matches = try? JSONDecoder().decode(Keys.self, from: data).keys.filter({ $0.kid == kid }),
              matches.count == 1, let jwk = matches.first, jwk.kty == "RSA",
              jwk.alg == nil || jwk.alg == "RS256", jwk.use == nil || jwk.use == "sig",
              jwk.key_ops?.contains("verify") != false,
              let modulus = Data(chatGPTBase64URL: jwk.n ?? ""), (256...1024).contains(modulus.count),
              let top = modulus.first, top > 0, modulus.count > 256 || top >= 128,
              let exponent = Data(chatGPTBase64URL: jwk.e ?? ""), exponent.count <= 4, exponent.first != 0
        else { return nil }
        let value = exponent.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard (3...2147483647).contains(value), !value.isMultiple(of: 2) else { return nil }
        // Security accepts a DER PKCS #1 RSAPublicKey, a sequence of two
        // positive integers. Its implementation performs the actual verify.
        let key = der(0x30, der(0x02, modulus) + der(0x02, exponent))
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        return SecKeyCreateWithData(key as CFData, attributes, nil)
    }

    private static func der(_ tag: UInt8, _ value: Data) -> Data {
        let bytes = tag == 0x02 && (value.first ?? 0) >= 128 ? Data([0]) + value : value
        var header = Data([tag])
        switch bytes.count {
        case 0..<128: header.append(UInt8(bytes.count))
        case 128..<256: header.append(contentsOf: [0x81, UInt8(bytes.count)])
        default: header.append(contentsOf: [0x82, UInt8(bytes.count >> 8), UInt8(bytes.count & 255)])
        }
        return header + bytes
    }
}
