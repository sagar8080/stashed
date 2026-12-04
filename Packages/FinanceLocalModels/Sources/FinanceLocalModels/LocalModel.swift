import Foundation

/// One file of a model, with the SHA-256 it must have.
public struct ModelFile: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let size: Int64
    /// Lowercase hex. Pinned in the app for catalog models; recorded on first install for others.
    public let sha256: String

    public init(name: String, size: Int64, sha256: String) {
        self.name = name
        self.size = size
        self.sha256 = sha256.lowercased()
    }
}

/// An open model Stashed can run in its sealed helper.
public struct LocalModel: Codable, Equatable, Identifiable, Sendable {
    public enum Source: Codable, Equatable, Sendable {
        /// A Hugging Face repository at an exact commit.
        case huggingFace(repository: String, commit: String)
        /// A folder the person chose on this Mac.
        case folder(name: String)
    }

    /// Also the helper's folder name for the model, so it is limited to safe characters.
    public let id: String
    public let name: String
    public let source: Source
    public let files: [ModelFile]
    public let licence: String
    /// End-of-turn markers some chat templates use besides the tokenizer's own.
    public let extraEOSTokens: [String]
    /// True for catalog models, which Stashed has tried and whose hashes are pinned in the app.
    public let isTested: Bool
    /// One line on what the model is good for.
    public let summary: String

    public init(id: String, name: String, source: Source, files: [ModelFile], licence: String,
                extraEOSTokens: [String] = [], isTested: Bool, summary: String = "") {
        self.id = id
        self.name = name
        self.source = source
        self.files = files.sorted { $0.name < $1.name }
        self.licence = licence
        self.extraEOSTokens = extraEOSTokens
        self.isTested = isTested
        self.summary = summary
    }

    /// The bytes of the weights themselves, which is most of the memory a model uses.
    public var weightsBytes: Int64 { files.filter { $0.name.hasSuffix(".safetensors") }.reduce(0) { $0 + $1.size } }
    public var downloadBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Where each file downloads from, at the pinned commit. Nil for a model from a folder.
    public func downloadURL(for file: ModelFile) -> URL? {
        guard case .huggingFace(let repository, let commit) = source else { return nil }
        return URL(string: "https://huggingface.co/\(repository)/resolve/\(commit)/\(file.name)")
    }
}
