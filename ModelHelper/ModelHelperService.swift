import Foundation
import FinanceIntelligence
import FinanceLocalModels
import FoundationModels
import MLX
import MLXFoundationModels
import MLXLLM
import MLXLMCommon

/// Answers Stashed's requests. Each call hops onto `ModelRunner`, which owns the model.
final class ModelHelperService: NSObject, ModelHelperProtocol, Sendable {
    static let shared = ModelHelperService()
    private let runner = ModelRunner()

    func installedModels(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task {
            do { reply(try await runner.installedModels(), nil) } catch { reply(nil, Self.describe(error)) }
        }
    }

    func install(model: String, file: String, from handle: FileHandle, size: Int64, sha256: String?,
                 reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do { reply(try await runner.install(model: model, file: file, from: handle, size: size, sha256: sha256), nil) }
            catch { reply(nil, Self.describe(error)) }
        }
    }

    func remove(model: String, reply: @escaping @Sendable (String?) -> Void) {
        Task {
            do { try await runner.remove(model: model); reply(nil) } catch { reply(Self.describe(error)) }
        }
    }

    func load(_ model: Data, reply: @escaping @Sendable (String?) -> Void) {
        Task {
            do { try await runner.load(model); reply(nil) } catch { reply(Self.describe(error)) }
        }
    }

    func categorize(_ request: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task {
            do { reply(try await runner.categorize(request), nil) } catch { reply(nil, Self.describe(error)) }
        }
    }

    func read(_ question: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task {
            do { reply(try await runner.read(question), nil) } catch { reply(nil, Self.describe(error)) }
        }
    }

    func shutdown(reply: @escaping @Sendable () -> Void) {
        reply()
        // Give the reply a moment to leave, then end the process and everything in its memory.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(0) }
    }

    /// Errors cross back as text only. Nothing from a request is echoed.
    static func describe(_ error: Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        return (error as NSError).localizedDescription
    }
}

enum HelperError: Error, LocalizedError {
    case oneModelPerProcess
    case noModel

    var errorDescription: String? {
        switch self {
        case .oneModelPerProcess: "The model helper already has another model loaded."
        case .noModel: "No model is loaded."
        }
    }
}

/// Owns the helper's model folder and the one model this process may load.
actor ModelRunner {
    private var loaded: (model: LocalModel, language: MLXLanguageModel)?

    /// Application Support/Models inside the helper's own sandbox container.
    private var root: URL {
        get throws {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let root = support.appendingPathComponent("Models", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            return root
        }
    }

    private func folder(for model: String) throws -> URL {
        guard ModelFilePolicy.isSafeName(model) else { throw LocalModelError.unsafeName(model) }
        return try root.appendingPathComponent(model, isDirectory: true)
    }

    func installedModels() throws -> Data {
        let fileManager = FileManager.default
        var installed: [String: [String: Int64]] = [:]
        for model in try fileManager.contentsOfDirectory(atPath: root.path) where ModelFilePolicy.isSafeName(model) {
            let folder = try folder(for: model)
            var files: [String: Int64] = [:]
            for name in (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? [] where ModelFilePolicy.isAllowed(name) {
                let size = (try? fileManager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? NSNumber)?.int64Value
                files[name] = size ?? 0
            }
            installed[model] = files
        }
        return try JSONEncoder().encode(installed)
    }

    func install(model: String, file: String, from handle: FileHandle, size: Int64, sha256: String?) throws -> String {
        defer { try? handle.close() }
        guard ModelFilePolicy.isAllowed(file) else { throw LocalModelError.disallowedFile(file) }
        guard loaded?.model.id != model else { throw HelperError.oneModelPerProcess }
        let folder = try folder(for: model)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try ModelFiles.copy(from: handle, to: folder.appendingPathComponent(file, isDirectory: false), size: size, sha256: sha256)
    }

    func remove(model: String) throws {
        guard loaded?.model.id != model else { throw HelperError.oneModelPerProcess }
        let folder = try folder(for: model)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    /// Checks every file against the hashes Stashed holds, then loads the weights. Nothing from
    /// the model folder is parsed before the check passes.
    func load(_ data: Data) async throws {
        let model = try JSONDecoder().decode(LocalModel.self, from: data)
        if let loaded {
            guard loaded.model == model else { throw HelperError.oneModelPerProcess }
            return
        }
        try ModelFilePolicy.check(model)
        let folder = try folder(for: model.id)
        try ModelFiles.verify(model, in: folder)

        let configuration = ModelConfiguration(directory: folder, extraEOSTokens: Set(model.extraEOSTokens))
        let language = MLXLanguageModel(
            configuration: configuration,
            capabilities: [.guidedGeneration],
            weightsLocation: { _ in folder },
            load: { configuration, progress in
                try await loadModelContainer(from: NoDownloads(), using: TransformersTokenizerLoader(),
                                             configuration: configuration, progress: progress)
            })
        try await language.preload()
        loaded = (model, language)
    }

    func categorize(_ data: Data) async throws -> Data {
        guard let loaded else { throw HelperError.noModel }
        let request = try JSONDecoder().decode(CategorizationRequest.self, from: data)
        let categorizer = FoundationModelsCategorizer(model: loaded.language, engine: .local(name: loaded.model.name),
                                                      batchSize: max(1, request.items.count), output: .lines)
        let answers = try await categorizer.answers(for: request)
        // Prompts and caches from this request go now, not when the process ends.
        Memory.clearCache()
        return try JSONEncoder().encode(answers)
    }

    func read(_ data: Data) async throws -> Data {
        guard let loaded else { throw HelperError.noModel }
        let request = try JSONDecoder().decode(QuestionRequest.self, from: data)
        let reader = FoundationModelsQuestionReader(model: loaded.language, engine: .local(name: loaded.model.name), output: .lines)
        let reading = try await reader.read(request)
        Memory.clearCache()
        return try JSONEncoder().encode(reading)
    }
}

/// The helper has no network access, so it never downloads. Stashed installs files first.
struct NoDownloads: Downloader {
    func download(id: String, revision: String?, matching patterns: [String], useLatest: Bool,
                  progressHandler: @Sendable @escaping (Progress) -> Void) async throws -> URL {
        throw URLError(.notConnectedToInternet)
    }
}
