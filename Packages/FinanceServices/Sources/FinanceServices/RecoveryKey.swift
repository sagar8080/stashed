import CryptoKit
import Foundation
import Security

/// A 256-bit secret the person keeps away from this Mac. It unwraps the ledger key after
/// the Secure Enclave key is unavailable, for example on a replacement Mac.
///
/// The text form is 56 Crockford base32 characters in 14 groups of four: 32 key bytes
/// followed by a 3-byte checksum that catches typing mistakes before any decryption.
public struct RecoveryKey: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    static let byteCount = 32
    private static let checksumCount = 3
    private static let characterCount = 56
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    let bytes: Data

    public var description: String { "RecoveryKey(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }

    init(bytes: Data) throws {
        guard bytes.count == Self.byteCount else { throw KeyringError.invalidRecoveryKey }
        self.bytes = bytes
    }

    public static func generate() throws -> RecoveryKey {
        try RecoveryKey(bytes: KeyMaterial.random(byteCount))
    }

    /// Accepts any letter case, spaces and hyphens, and reads O as 0 and I or L as 1.
    public init(text: String) throws {
        guard text.utf8.count <= 512 else { throw KeyringError.invalidRecoveryKey }
        var values: [Int] = []
        for scalar in text.uppercased().unicodeScalars {
            switch scalar {
            case " ", "-", "\t", "\n", "\r": continue
            case "O": values.append(0)
            case "I", "L": values.append(1)
            default:
                guard scalar.isASCII, let index = Self.alphabet.firstIndex(of: UInt8(scalar.value)) else {
                    throw KeyringError.invalidRecoveryKey
                }
                values.append(index)
            }
        }
        guard values.count == Self.characterCount else { throw KeyringError.invalidRecoveryKey }
        var decoded: [UInt8] = []
        var buffer = 0, bits = 0
        for value in values {
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                decoded.append(UInt8((buffer >> bits) & 0xFF))
                buffer &= (1 << bits) - 1
            }
        }
        let key = Data(decoded.prefix(Self.byteCount))
        guard decoded.count == Self.byteCount + Self.checksumCount,
              Data(decoded.suffix(Self.checksumCount)) == Self.checksum(key) else {
            throw KeyringError.mistypedRecoveryKey
        }
        try self.init(bytes: key)
    }

    /// The form to show once and ask the person to store, for example in a password manager.
    public var text: String {
        var characters: [UInt8] = []
        var buffer = 0, bits = 0
        for byte in bytes + Self.checksum(bytes) {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                characters.append(Self.alphabet[(buffer >> bits) & 31])
            }
            buffer &= (1 << bits) - 1
        }
        return stride(from: 0, to: characters.count, by: 4).map {
            String(decoding: characters[$0 ..< min($0 + 4, characters.count)], as: UTF8.self)
        }.joined(separator: "-")
    }

    private static func checksum(_ key: Data) -> Data {
        Data(SHA256.hash(data: Data("stashed.recovery-key.v1".utf8) + key).prefix(checksumCount))
    }
}

enum KeyMaterial {
    static func random(_ count: Int) throws -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw KeyringError.randomUnavailable }
        return bytes
    }
}
