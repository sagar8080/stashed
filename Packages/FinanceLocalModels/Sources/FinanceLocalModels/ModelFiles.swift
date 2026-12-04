import CryptoKit
import Foundation

/// Copying, hashing and checking model files. The helper uses these on its own folder before
/// any model code reads a byte.
public enum ModelFiles {
    static let chunk = 8 << 20

    /// The SHA-256 of a file, read in chunks so a large model never sits in memory.
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: chunk), !data.isEmpty {
            hasher.update(data: data)
        }
        return hex(hasher.finalize())
    }

    /// Copies everything readable from `source` into `destination`, hashing as it goes. The copy
    /// is written beside the destination and moved into place only if its size and hash match.
    /// Returns the SHA-256, so a file without a pinned hash can be recorded.
    @discardableResult
    public static func copy(from source: FileHandle, to destination: URL, size expectedSize: Int64?,
                            sha256 expected: String?) throws -> String {
        let fileManager = FileManager.default
        let partial = destination.appendingPathExtension("partial")
        try? fileManager.removeItem(at: partial)
        guard fileManager.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: partial)
        var hasher = SHA256()
        var written: Int64 = 0
        do {
            while let data = try source.read(upToCount: chunk), !data.isEmpty {
                try Task.checkCancellation()
                hasher.update(data: data)
                try output.write(contentsOf: data)
                written += Int64(data.count)
                if let expectedSize, written > expectedSize { throw LocalModelError.sizeMismatch(destination.lastPathComponent) }
            }
            try output.close()
        } catch {
            try? output.close()
            try? fileManager.removeItem(at: partial)
            throw error
        }
        let digest = hex(hasher.finalize())
        let name = destination.lastPathComponent
        guard expectedSize == nil || written == expectedSize else {
            try? fileManager.removeItem(at: partial)
            throw LocalModelError.sizeMismatch(name)
        }
        guard expected == nil || digest == expected?.lowercased() else {
            try? fileManager.removeItem(at: partial)
            throw LocalModelError.hashMismatch(name)
        }
        try? fileManager.removeItem(at: destination)
        try fileManager.moveItem(at: partial, to: destination)
        try fileManager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: destination.path)
        return digest
    }

    /// Throws unless `folder` holds exactly the model's files, each with its recorded size and
    /// SHA-256. Extra files are refused too: the loader reads every safetensors file it finds.
    public static func verify(_ model: LocalModel, in folder: URL) throws {
        let present = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        let expected = Set(model.files.map(\.name))
        if let extra = present.subtracting(expected).sorted().first { throw LocalModelError.unexpectedFile(extra) }
        for file in model.files {
            let url = folder.appendingPathComponent(file.name, isDirectory: false)
            guard present.contains(file.name) else { throw LocalModelError.missingFile(file.name) }
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            guard size == file.size else { throw LocalModelError.sizeMismatch(file.name) }
            guard try sha256(of: url) == file.sha256 else { throw LocalModelError.hashMismatch(file.name) }
        }
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
