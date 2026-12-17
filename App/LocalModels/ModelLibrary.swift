import Foundation
import FinanceIntelligence
import FinanceLocalModels
import Observation

/// The open models on this Mac: the pinned catalog, models the person added, what's installed in
/// the sealed helper, downloads in progress, and which model suggests categories.
///
/// Nothing here comes from the ledger. The list and the choice are saved per Mac, beside the
/// ledger rather than inside it, because the models themselves live on this Mac.
@MainActor @Observable
final class ModelLibrary {
    enum Activity: Equatable {
        case downloading(fraction: Double)
        case installing
        case failed(String)
    }

    private(set) var custom: [LocalModel] = []
    private(set) var selectedID: String?
    /// Models whose files are all in the helper's folder at the expected sizes.
    private(set) var installed: Set<String> = []
    private(set) var activity: [String: Activity] = [:]

    @ObservationIgnored let helper = ModelHelperClient()
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration)
    }()
    let physicalMemory = ProcessInfo.processInfo.physicalMemory

    /// `directory` holds the list of added models, the choice, and downloads waiting to install.
    /// Nil keeps everything in memory, for checks.
    init(directory: URL? = ModelLibrary.defaultDirectory) {
        self.directory = directory
        if let directory, let data = try? Data(contentsOf: directory.appendingPathComponent("models.json")),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            custom = saved.custom.filter { (try? ModelFilePolicy.check($0, physicalMemory: .max)) != nil }
            selectedID = saved.selected
            installed = Set(saved.installed ?? [])
        }
    }

    nonisolated static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Stashed Models", isDirectory: true)
    }

    var models: [LocalModel] { ModelCatalog.models + custom }

    /// The model that suggests categories, if it's installed.
    var selected: LocalModel? {
        models.first { $0.id == selectedID && installed.contains($0.id) && refusal(for: $0) == nil }
    }

    var categorizer: LocalModelCategorizer? {
        selected.map { LocalModelCategorizer(model: $0, helper: helper) }
    }

    /// Why this Mac can't run a model, or nil.
    func refusal(for model: LocalModel) -> String? {
        do { try ModelFilePolicy.check(model, physicalMemory: physicalMemory); return nil }
        catch { return error.localizedDescription }
    }

    // MARK: Installed models

    /// Asks the helper what it holds. A model counts as installed only when every file is there
    /// at its recorded size; the helper checks the hashes before each load.
    func refresh() async {
        guard let present = try? await helper.installedModels() else { return }
        installed = Set(models.filter { model in
            guard let files = present[model.id] else { return false }
            return model.files.allSatisfy { files[$0.name] == $0.size } && files.count == model.files.count
        }.map(\.id))
        save()
    }

    func select(_ model: LocalModel?) {
        selectedID = model?.id
        save()
    }

    func remove(_ model: LocalModel) async {
        cancel(model)
        do {
            try await helper.remove(model: model.id)
            installed.remove(model.id)
            if selectedID == model.id { selectedID = nil }
            custom.removeAll { $0.id == model.id }
            save()
        } catch {
            activity[model.id] = .failed(error.localizedDescription)
        }
    }

    // MARK: Downloading

    /// Downloads a model's files over HTTPS, then hands each to the helper, which installs it
    /// only if its size and SHA-256 match. Downloads send nothing about the ledger.
    func download(_ model: LocalModel) {
        guard tasks[model.id] == nil, refusal(for: model) == nil else { return }
        let files = model.files.compactMap { file in model.downloadURL(for: file).map { (file, $0) } }
        guard files.count == model.files.count else { return }
        start(model.id) { library in
            _ = try await library.fetch(model.id, files: files.map { file, url in
                Pending(name: file.name, size: file.size, sha256: file.sha256, origin: .web(url))
            })
            library.finish(model)
        }
    }

    /// Adds a model from Hugging Face at a revision. Only allowed file types are fetched; files
    /// without a published SHA-256 are hashed as they install, and that hash is checked from then on.
    func add(repository: String, revision: String) async throws {
        let url = try HuggingFaceListing.apiURL(repository: repository, revision: revision)
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LocalModelError.unreadableListing }
        let listing = try HuggingFaceListing(repository: repository, json: data)
        let id = ModelFilePolicy.modelID(repository: repository, commit: listing.commit)
        let draft = LocalModel(id: id, name: repository.split(separator: "/").last.map(String.init) ?? repository,
                               source: .huggingFace(repository: repository, commit: listing.commit),
                               files: listing.files.map { ModelFile(name: $0.name, size: $0.size, sha256: $0.sha256 ?? Self.unknownHash) },
                               licence: listing.licence ?? "See the model’s page", isTested: false)
        try ModelFilePolicy.check(draft, physicalMemory: physicalMemory)
        guard !models.contains(where: { $0.id == id }) else { return }
        let pending = listing.files.compactMap { file in
            listing.url(for: file).map { Pending(name: file.name, size: file.size, sha256: file.sha256, origin: .web($0)) }
        }
        start(id) { library in
            let hashes = try await library.fetch(id, files: pending)
            library.finish(draft.withHashes(hashes))
        }
    }

    /// Adds a model from a folder the person chose. Its hashes are recorded as it installs.
    func add(folder: URL) throws {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter(ModelFilePolicy.isAllowed).sorted()
        let files = try names.map { name in
            let url = folder.appendingPathComponent(name, isDirectory: false)
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            return Pending(name: name, size: size, sha256: nil, origin: .disk(url))
        }
        let base = folder.lastPathComponent.lowercased().map { ModelFilePolicy.isSafeName(String($0)) ? $0 : "-" }
        let id = String(String(base).prefix(100)) + "-" + UUID().uuidString.prefix(6).lowercased()
        let draft = LocalModel(id: id, name: folder.lastPathComponent, source: .folder(name: folder.lastPathComponent),
                               files: files.map { ModelFile(name: $0.name, size: $0.size, sha256: Self.unknownHash) },
                               licence: "See the model’s licence", isTested: false)
        try ModelFilePolicy.check(draft, physicalMemory: physicalMemory)
        start(id) { library in
            let bookmark = folder.startAccessingSecurityScopedResource()
            defer { if bookmark { folder.stopAccessingSecurityScopedResource() } }
            let hashes = try await library.fetch(id, files: files)
            library.finish(draft.withHashes(hashes))
        }
    }

    func cancel(_ model: LocalModel) {
        tasks[model.id]?.cancel()
        tasks[model.id] = nil
        if case .failed = activity[model.id] {} else { activity[model.id] = nil }
    }

    // MARK: Lock

    /// Ends the helper if it has seen anything from the ledger. A helper that is only copying
    /// model files in keeps going.
    func ledgerLocked() {
        Task { await helper.stop(onlyIfUsed: true) }
    }

    // MARK: Private

    struct Pending: Sendable {
        enum Origin: Sendable { case web(URL), disk(URL) }
        let name: String
        let size: Int64
        let sha256: String?
        let origin: Origin
    }

    private struct Saved: Codable {
        var custom: [LocalModel]
        var selected: String?
        /// What the helper held when last asked, so Stashed needn't start it just to know.
        var installed: [String]?
    }

    /// A placeholder that passes the shape check until the real hash is recorded.
    private static let unknownHash = String(repeating: "0", count: 64)

    private func start(_ id: String, _ work: @escaping @MainActor (ModelLibrary) async throws -> Void) {
        activity[id] = .downloading(fraction: 0)
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            do {
                try await work(self)
                self.activity[id] = nil
            } catch is CancellationError {
                self.activity[id] = nil
            } catch let error as URLError where error.code == .cancelled {
                self.activity[id] = nil
            } catch {
                self.activity[id] = .failed(error.localizedDescription)
            }
            self.tasks[id] = nil
        }
    }

    /// Downloads what isn't staged yet, then installs every file through the helper. Returns
    /// each file's SHA-256 as the helper computed it.
    private func fetch(_ id: String, files: [Pending]) async throws -> [String: String] {
        let total = max(1, files.reduce(0) { $0 + $1.size })
        var done: Int64 = 0
        var staged: [(Pending, URL, Bool)] = []
        for file in files {
            try Task.checkCancellation()
            switch file.origin {
            case .disk(let url):
                staged.append((file, url, false))
            case .web(let url):
                let start = done
                let local = try await download(url, size: file.size, model: id, name: file.name) { [weak self] written in
                    self?.activity[id] = .downloading(fraction: Double(start + written) / Double(total))
                }
                staged.append((file, local, true))
            }
            done += file.size
        }
        activity[id] = .installing
        var hashes: [String: String] = [:]
        for (file, url, temporary) in staged {
            try Task.checkCancellation()
            hashes[file.name] = try await helper.install(model: id, file: file.name, from: url, size: file.size, sha256: file.sha256)
            if temporary { try? FileManager.default.removeItem(at: url) }
        }
        return hashes
    }

    /// One file over HTTPS into the staging folder, reusing a complete earlier download.
    private func download(_ url: URL, size: Int64, model: String, name: String,
                          progress: @escaping @MainActor (Int64) -> Void) async throws -> URL {
        guard url.scheme == "https", url.host() == "huggingface.co" else { throw URLError(.unsupportedURL) }
        let folder = try staging(model)
        let destination = folder.appendingPathComponent(name, isDirectory: false)
        if Self.size(of: destination) == size { return destination }
        let reporter = DownloadProgress { written in Task { @MainActor in progress(written) } }
        let (temporary, response) = try await session.download(from: url, delegate: reporter)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, Self.size(of: temporary) == size else {
            throw LocalModelError.sizeMismatch(name)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        return destination
    }

    private func staging(_ model: String) throws -> URL {
        let base = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("Stashed Models")
        let folder = base.appendingPathComponent("Downloads", isDirectory: true).appendingPathComponent(model, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    private func finish(_ model: LocalModel) {
        if !ModelCatalog.models.contains(where: { $0.id == model.id }), !custom.contains(where: { $0.id == model.id }) {
            custom.append(model)
        }
        installed.insert(model.id)
        if selectedID == nil { selectedID = model.id }
        if let directory {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("Downloads").appendingPathComponent(model.id))
        }
        save()
    }

    private func save() {
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let url = directory.appendingPathComponent("models.json")
            try JSONEncoder().encode(Saved(custom: custom, selected: selectedID, installed: installed.sorted())).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {}
    }

    private nonisolated static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }
}

/// Reports bytes written for one download.
private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, Sendable {
    private let report: @Sendable (Int64) -> Void

    init(_ report: @escaping @Sendable (Int64) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        report(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

/// Categorizes with the model the person chose, in the sealed helper.
struct LocalModelCategorizer: MerchantCategorizing {
    let model: LocalModel
    let helper: ModelHelperClient
    var engine: Engine { .local(name: model.name) }
    let batchSize = 15

    func answers(for request: CategorizationRequest) async throws -> [ModelAnswer] {
        try await helper.categorize(request, with: model)
    }
}

/// Reads Ask Stashed questions with the model the person chose, in the sealed helper.
struct LocalQuestionReader: QuestionReader {
    let model: LocalModel
    let helper: ModelHelperClient
    var engine: Engine { .local(name: model.name) }

    func read(_ request: QuestionRequest) async throws -> QuestionReading {
        try await helper.read(request, with: model)
    }
}

private extension LocalModel {
    /// The model with the hashes the helper recorded as it installed each file.
    func withHashes(_ hashes: [String: String]) -> LocalModel {
        LocalModel(id: id, name: name, source: source,
                   files: files.map { ModelFile(name: $0.name, size: $0.size, sha256: hashes[$0.name] ?? $0.sha256) },
                   licence: licence, extraEOSTokens: extraEOSTokens, isTested: isTested, summary: summary)
    }
}
