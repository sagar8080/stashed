import Foundation

/// Key material in memory Stashed controls, so it can be overwritten with zeros when the
/// ledger locks. `Data` gives no such guarantee: freeing it leaves the bytes in place.
/// The buffer is allocated once, never copied, and zeroed with `memset_s`, which the
/// compiler may not remove.
public final class SecretBytes: @unchecked Sendable {
    private let lock = NSLock()
    private let buffer: UnsafeMutableRawBufferPointer
    private var wiped = false

    public init(_ bytes: Data) {
        let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: max(bytes.count, 1), alignment: 16)
        storage.initializeMemory(as: UInt8.self, repeating: 0)
        bytes.withUnsafeBytes { source in
            if let base = source.baseAddress, !source.isEmpty { storage.baseAddress!.copyMemory(from: base, byteCount: source.count) }
        }
        buffer = storage
        count = bytes.count
    }

    public let count: Int

    public var isWiped: Bool { lock.withLock { wiped } }

    /// Lends the bytes as `Data` that points at this buffer, without copying them.
    /// The `Data` must not escape `body`. Throws once the bytes have been wiped.
    public func withData<Result>(_ body: (Data) throws -> Result) throws -> Result {
        try lock.withLock {
            guard !wiped else { throw SecretBytesError.wiped }
            let view = Data(bytesNoCopy: buffer.baseAddress!, count: count, deallocator: .none)
            return try body(view)
        }
    }

    /// Overwrites the bytes with zeros. Later reads throw.
    public func wipe() {
        lock.withLock {
            guard !wiped else { return }
            _ = memset_s(buffer.baseAddress!, buffer.count, 0, buffer.count)
            wiped = true
        }
    }

    deinit {
        _ = memset_s(buffer.baseAddress!, buffer.count, 0, buffer.count)
        buffer.deallocate()
    }

    #if DEBUG
    /// The raw buffer, for tests that check the bytes really are zero after `wipe()`.
    func rawBytesForTesting() -> [UInt8] { Array(UnsafeRawBufferPointer(buffer).prefix(count)) }
    #endif
}

public enum SecretBytesError: Error, LocalizedError {
    case wiped
    public var errorDescription: String? { "The ledger is locked." }
}
