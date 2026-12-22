import Foundation
import FinanceCloud
import FinanceCore
import FinanceIntelligence

/// Whether other apps on this Mac may look figures up, and the address and token they use.
/// Saved inside the encrypted workspace, so it belongs to one workspace and is unreadable while locked.
struct ConnectorSettings: WorkspaceFeature {
    static let key = "connector.v1"
    var isOn = false
    /// Chosen by the Mac the first time, then kept so an app's setup goes on working. 0 before that.
    var port: UInt16 = 0
    var token = ""
}

extension Engine {
    /// How a connected app appears in the sharing history: "Another app on this Mac".
    static let connectedApp = Engine.local(name: "Another app")
}

/// The figures connected apps see, kept until something they depend on changes.
struct ConnectorRecords {
    struct Key: Equatable {
        let session, revision: UInt64
        let currency: String
        let today: Date
        let notBills: Set<String>
    }
    let key: Key
    let book: Task<AssistantBook, any Error>
}

extension AppState {
    /// Only a real, open workspace whose privacy settings could be read.
    private var mayConnect: Bool { cloudModelsAllowed && !isLocked && isReady }

    /// Listens if the person turned the connector on in this workspace.
    func startConnector() {
        guard connector == nil, mayConnect else { return }
        let settings = feature(ConnectorSettings.self)
        guard settings.isOn else { return }
        connectorProblem = nil
        let opened = session
        do {
            let server = try LedgerConnector(port: settings.port, token: settings.token, version: Self.releaseVersion, source: .init { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.connectorBook(session: opened)
            } maySearch: { [weak self] words in
                await self?.mayShare(words, session: opened) ?? false
            } report: { [weak self] step in
                guard let self else { throw CancellationError() }
                try await self.recordConnector(step, session: opened)
            })
            connector = server
            if server.port != settings.port, !updateFeature(ConnectorSettings.self, { $0.port = server.port }) {
                stopConnector()
                connectorProblem = "The connector’s address couldn’t be saved."
            }
        } catch { connectorProblem = error.localizedDescription }
    }

    func stopConnector() {
        connector?.stop()
        connector = nil
        connectorProblem = nil
        connectorRecords?.book.cancel()
        connectorRecords = nil
    }

    @discardableResult
    func setConnector(on: Bool) -> Bool {
        guard mayConnect else { return false }
        do {
            var settings = feature(ConnectorSettings.self)
            settings.isOn = on
            if on, settings.token.isEmpty { settings.token = try LedgerConnector.makeToken() }
            // Off means off at once, even if saving the choice then fails.
            if !on { stopConnector() }
            guard updateFeature(ConnectorSettings.self, { $0 = settings }) else { return false }
            startConnector()
            return !on || connector != nil
        } catch {
            connectorProblem = error.localizedDescription
            return false
        }
    }

    /// Cuts off every app set up so far. `moving` also picks another port, for when something else took this one.
    func renewConnector(moving: Bool = false) {
        guard mayConnect, let token = try? LedgerConnector.makeToken() else { return }
        stopConnector()
        guard updateFeature(ConnectorSettings.self, { $0.token = token; if moving { $0.port = 0 } }) else { return }
        startConnector()
    }

    private func connectorBook(session opened: UInt64) async throws -> AssistantBook {
        guard session == opened, connector != nil, mayConnect, CurrencyPrecision.isValid(currency) else { throw CancellationError() }
        let key = ConnectorRecords.Key(session: session, revision: ledgerRevision, currency: currency, today: throughToday, notBills: Set(reviewDecisions.notBills))
        if connectorRecords?.key != key {
            connectorRecords?.book.cancel()
            let build = assistantBook(proposing: false)
            connectorRecords = ConnectorRecords(key: key, book: Task { try await Self.background(build) })
        }
        guard let records = connectorRecords else { throw CancellationError() }
        let book: AssistantBook
        do { book = try await records.book.value } catch {
            if connectorRecords?.book == records.book { connectorRecords = nil }
            throw error
        }
        guard session == opened, connector != nil, mayConnect else { throw CancellationError() }
        return book
    }

    private func mayShare(_ words: String, session opened: UInt64) -> Bool {
        guard session == opened, mayConnect else { return false }
        return HistoricalMerchantPrivacy.outbound(self).display(words) == words
    }

    /// Written before the reply leaves. Throwing keeps it from being sent.
    private func recordConnector(_ step: AssistantStep, session opened: UInt64) throws {
        guard connector != nil, mayConnect else { throw CancellationError() }
        try recordCloud(CloudLog.Entry(sentAt: .now, engine: .connectedApp, step: step), session: opened)
    }

    static var releaseVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1" }
}
