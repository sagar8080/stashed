import Foundation
import FinanceIntelligence
import FinanceLocalModels
import Synchronization

enum ModelHelperError: Error, LocalizedError {
    case stopped
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .stopped: "The model helper stopped. Try again."
        case .failed(let message): message
        }
    }
}

/// Talks to the sealed model helper. One helper process loads at most one model; switching
/// models, locking and a few idle minutes end the process, and with it everything it was asked.
actor ModelHelperClient {
    private var connection: NSXPCConnection?
    /// Counts connections, so a late callback from an old one is ignored.
    private var generation = 0
    private var loaded: LocalModel?
    /// True once this helper process has seen anything from the ledger.
    private var hasServedRequests = false
    private var installs = 0
    private var idleStop: Task<Void, Never>?
    static let idleLimit = Duration.seconds(5 * 60)

    // MARK: Installing

    func installedModels() async throws -> [String: [String: Int64]] {
        let data: Data = try await call { helper, reply in
            helper.installedModels { data, error in reply(Self.result(data, error)) }
        }
        return try JSONDecoder().decode([String: [String: Int64]].self, from: data)
    }

    /// Hands the helper one file as a read-only handle. Returns the SHA-256 the helper computed.
    func install(model: String, file: String, from url: URL, size: Int64, sha256: String?) async throws -> String {
        installs += 1
        defer { installs -= 1 }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try await call { helper, reply in
            helper.install(model: model, file: file, from: handle, size: size, sha256: sha256) { hash, error in
                reply(Self.result(hash, error))
            }
        }
    }

    func remove(model: String) async throws {
        if loaded?.id == model { await stop() }
        let _: Bool = try await call { helper, reply in
            helper.remove(model: model) { error in reply(error.map { .failure(ModelHelperError.failed($0)) } ?? .success(true)) }
        }
    }

    // MARK: Categorizing

    /// Loads `model` if this process hasn't, after the helper checks every file's hash, then
    /// asks it about a request that has passed the privacy gate.
    func categorize(_ request: CategorizationRequest, with model: LocalModel) async throws -> [ModelAnswer] {
        try await prepare(model)
        let payload = try JSONEncoder().encode(request)
        let data: Data = try await call { helper, reply in
            helper.categorize(payload) { data, error in reply(Self.result(data, error)) }
        }
        scheduleIdleStop()
        return try JSONDecoder().decode([ModelAnswer].self, from: data)
    }

    /// Reads an Ask Stashed question. The request holds the question, category names and account names only.
    func read(_ request: QuestionRequest, with model: LocalModel) async throws -> QuestionReading {
        try await prepare(model)
        let payload = try JSONEncoder().encode(request)
        let data: Data = try await call { helper, reply in
            helper.read(payload) { data, error in reply(Self.result(data, error)) }
        }
        scheduleIdleStop()
        return try JSONDecoder().decode(QuestionReading.self, from: data)
    }

    /// Loads `model` in this helper process, starting a new process when another model is loaded.
    private func prepare(_ model: LocalModel) async throws {
        idleStop?.cancel()
        if let loaded, loaded != model { await stop() }
        hasServedRequests = true
        guard loaded == nil else { return }
        let encoded = try JSONEncoder().encode(model)
        let _: Bool = try await call { helper, reply in
            helper.load(encoded) { error in reply(error.map { .failure(ModelHelperError.failed($0)) } ?? .success(true)) }
        }
        loaded = model
    }

    // MARK: Stopping

    /// Ends the helper. With `onlyIfUsed`, a helper that has only been installing files, and so
    /// never held anything from the ledger, keeps going.
    func stop(onlyIfUsed: Bool = false) async {
        guard let connection else { return }
        if onlyIfUsed, !hasServedRequests { return }
        idleStop?.cancel()
        idleStop = nil
        if let helper = connection.remoteObjectProxyWithErrorHandler({ _ in }) as? ModelHelperProtocol {
            helper.shutdown {}
        }
        connection.invalidate()
        self.connection = nil
        loaded = nil
        hasServedRequests = false
        // Let the old process finish exiting before a new connection could reach it.
        try? await Task.sleep(for: .milliseconds(300))
    }

    var isRunning: Bool { connection != nil }
    var loadedModel: LocalModel? { loaded }

    private func scheduleIdleStop() {
        idleStop?.cancel()
        idleStop = Task { [weak self] in
            do { try await Task.sleep(for: Self.idleLimit) } catch { return }
            guard let self, await self.installs == 0 else { return }
            await self.stop()
        }
    }

    private func dropped(_ dropped: Int) {
        guard dropped == generation, connection != nil else { return }
        connection = nil
        loaded = nil
        hasServedRequests = false
    }

    // MARK: XPC

    private func connect() -> NSXPCConnection {
        if let connection { return connection }
        let connection = NSXPCConnection(serviceName: ModelHelperInterface.serviceName)
        connection.remoteObjectInterface = ModelHelperInterface.make()
        generation += 1
        let current = generation
        connection.interruptionHandler = { [weak self] in Task { await self?.dropped(current) } }
        connection.invalidationHandler = { [weak self] in Task { await self?.dropped(current) } }
        connection.resume()
        self.connection = connection
        return connection
    }

    private func call<T: Sendable>(_ body: (ModelHelperProtocol, @escaping @Sendable (Result<T, Error>) -> Void) -> Void) async throws -> T {
        let connection = connect()
        return try await withCheckedThrowingContinuation { continuation in
            let resumed = Mutex(false)
            let finish: @Sendable (Result<T, Error>) -> Void = { result in
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(with: result) }
            }
            guard let helper = connection.remoteObjectProxyWithErrorHandler({ _ in finish(.failure(ModelHelperError.stopped)) })
                    as? ModelHelperProtocol else {
                finish(.failure(ModelHelperError.stopped))
                return
            }
            body(helper, finish)
        }
    }

    private static func result<T>(_ value: T?, _ error: String?) -> Result<T, Error> {
        if let value { return .success(value) }
        return .failure(ModelHelperError.failed(error ?? "The model helper didn’t answer."))
    }
}
