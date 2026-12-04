import Foundation

public enum LocalModelError: Error, Equatable, LocalizedError, Sendable {
    case unsafeName(String)
    case disallowedFile(String)
    case missingFile(String)
    case unexpectedFile(String)
    case sizeMismatch(String)
    case hashMismatch(String)
    case incomplete(missing: [String])
    case tooLarge(weights: Int64, allowed: Int64)
    case notARepository(String)
    case unreadableListing

    public var errorDescription: String? {
        switch self {
        case .unsafeName(let name): "“\(name)” isn’t a name Stashed accepts for a model or its files."
        case .disallowedFile(let name): "“\(name)” isn’t a weights, configuration or tokenizer file."
        case .missingFile(let name): "The model is missing “\(name)”."
        case .unexpectedFile(let name): "The model folder holds “\(name)”, which isn’t part of the model."
        case .sizeMismatch(let name): "“\(name)” isn’t the expected size."
        case .hashMismatch(let name): "“\(name)” doesn’t match its recorded SHA-256, so Stashed won’t use it."
        case .incomplete(let missing): "A model needs \(missing.joined(separator: ", "))."
        case .tooLarge(let weights, let allowed):
            "Its weights take \(Self.gigabytes(weights)), more than half this Mac’s memory (\(Self.gigabytes(allowed)))."
        case .notARepository(let text): "“\(text)” isn’t a Hugging Face repository, such as mlx-community/Qwen3-4B-4bit."
        case .unreadableListing: "Hugging Face didn’t return a file list for that repository and revision."
        }
    }

    static func gigabytes(_ bytes: Int64) -> String {
        Measurement(value: Double(bytes) / 1_000_000_000, unit: UnitInformationStorage.gigabytes)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))))
    }
}

/// Which files a model may contain, and how big a model this Mac may run.
public enum ModelFilePolicy {
    /// Weights as safetensors, and JSON, Jinja and text configuration and tokenizer files.
    /// Never Python, pickled weights or anything else that could carry code.
    public static let allowedExtensions: Set<String> = ["safetensors", "json", "jinja", "txt"]

    /// What every model needs for the helper to load it.
    public static let requiredFiles = ["config.json", "tokenizer.json", "tokenizer_config.json"]

    /// A single path component of letters, digits, dots, dashes and underscores, so a name can
    /// never climb out of the model's folder.
    public static func isSafeName(_ name: String) -> Bool {
        guard (1...128).contains(name.count), name.first != ".", !name.contains("..") else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar))
        }
    }

    public static func isAllowed(_ fileName: String) -> Bool {
        isSafeName(fileName) && allowedExtensions.contains((fileName as NSString).pathExtension.lowercased())
    }

    /// Models whose weights exceed half the Mac's memory are refused, which leaves room for
    /// macOS, Stashed and the model's working memory.
    public static func maximumWeights(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int64 {
        Int64(physicalMemory / 2)
    }

    /// Throws unless the model has safe, allowed file names, the files it needs, and weights
    /// that fit this Mac.
    public static func check(_ model: LocalModel, physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) throws {
        guard isSafeName(model.id) else { throw LocalModelError.unsafeName(model.id) }
        for file in model.files {
            guard isSafeName(file.name) else { throw LocalModelError.unsafeName(file.name) }
            guard isAllowed(file.name) else { throw LocalModelError.disallowedFile(file.name) }
            guard file.sha256.count == 64, file.sha256.allSatisfy(\.isHexDigit) else { throw LocalModelError.hashMismatch(file.name) }
        }
        let names = Set(model.files.map(\.name))
        var missing = requiredFiles.filter { !names.contains($0) }
        if model.weightsBytes == 0 { missing.append("safetensors weights") }
        guard missing.isEmpty else { throw LocalModelError.incomplete(missing: missing) }
        let allowed = maximumWeights(physicalMemory: physicalMemory)
        guard model.weightsBytes <= allowed else { throw LocalModelError.tooLarge(weights: model.weightsBytes, allowed: allowed) }
    }

    /// The helper's folder name for a Hugging Face model: its name and the start of its commit.
    public static func modelID(repository: String, commit: String) -> String {
        let name = repository.split(separator: "/").last.map(String.init) ?? repository
        return String((name.lowercased() + "-" + commit.prefix(7)).prefix(128))
    }
}
