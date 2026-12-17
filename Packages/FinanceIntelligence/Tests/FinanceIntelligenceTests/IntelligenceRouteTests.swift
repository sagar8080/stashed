import Testing
import Foundation
@testable import FinanceIntelligence

struct IntelligenceRouteTests {
    @Test(arguments: [Engine.openAI, .claude, .privateCloudCompute])
    func cloudRequiresUnlockedConsentEvenWithoutLocalHardware(_ provider: Engine) {
        for personal in [true, false] {
            for cloud in [provider, nil] {
                let route = IntelligenceRoute(hardware: HardwareTier(physicalMemory: 8 << 30),
                    installed: .local(name: "Too large"), appleReady: false, appleEnabled: true,
                    personalUnlocked: personal, approvedCloud: cloud)
                #expect(route.review == (personal ? cloud : nil))
                #expect(route.automatic(enabled: true).isEmpty)
            }
        }
    }

    @Test func deviceOrderAndFallback() throws {
        let local = Engine.local(name: "Installed")
        let ready = IntelligenceRoute(hardware: .local, installed: local, appleReady: true,
            appleEnabled: true, personalUnlocked: true, approvedCloud: .openAI)
        #expect(ready.review == .openAI)
        #expect(ready.automatic(enabled: true) == [local, .appleOnDevice])
        #expect(ready.automatic(enabled: false).isEmpty)
        let apple = IntelligenceRoute(hardware: .cloud, installed: local, appleReady: true,
            appleEnabled: true, personalUnlocked: true, approvedCloud: nil)
        #expect(apple.review == .appleOnDevice)
        let invalid = IntelligenceRoute(hardware: .local, installed: .openAI, appleReady: true,
            appleEnabled: false, personalUnlocked: true, approvedCloud: local)
        #expect(invalid.review == nil)
        #expect(invalid.automatic(enabled: true).isEmpty)
        #expect(try JSONDecoder().decode(Engine.self, from: JSONEncoder().encode(Engine.openAI)) == .openAI)
    }
}

private struct FixtureEngine: MerchantCategorizing {
    let engine: Engine
    var batchSize = 10
    var answer: @Sendable (CategorizationRequest) throws -> [ModelAnswer]

    func answers(for request: CategorizationRequest) async throws -> [ModelAnswer] {
        try answer(request)
    }
}

extension IntelligenceRouteTests {
    private var request: PrivacyGate.Prepared {
        PrivacyGate.prepare([.init(merchant: "Station Coffee", amount: -5), .init(merchant: "West Grocer", amount: -20)],
                            categories: ["Dining", "Groceries"], destination: .mac)
    }

    @Test func localFallbackOnlySeesUnansweredAndNoRemoteCalls() async throws {
        let local = FixtureEngine(engine: .local(name: "Fixture")) { batch in
            batch.items.filter { $0.merchant.contains("Coffee") }.map { .init(key: $0.key, category: "Dining", confidence: .high) }
        }
        let cloud = FixtureEngine(engine: .openAI) { _ in Issue.record("Automatic cloud request"); return [] }
        let apple = FixtureEngine(engine: .appleOnDevice) { batch in
            #expect(batch.items.count == 1)
            #expect(batch.items.first?.merchant.contains("Grocer") == true)
            return batch.items.map { .init(key: $0.key, category: "Groceries", confidence: .high) }
        }
        let result = try await ModelCategorization.runOnDevice(request, engines: [local, cloud, apple]) { engine, _ in
            #expect(!engine.isCloud)
        }
        #expect(result.unanswered.isEmpty)
        #expect(Set(result.answers.values.map(\.engine)) == [local.engine, apple.engine])
    }

    @Test func outagesRemainRetryableAndLockCancelsFallback() async throws {
        let failed = FixtureEngine(engine: .local(name: "Fixture")) { _ in throw URLError(.cannotConnectToHost) }
        let result = try await ModelCategorization.runOnDevice(request, engines: [failed]) { _, _ in }
        #expect(result.answers.isEmpty && result.unanswered.isEmpty)
        let apple = FixtureEngine(engine: .appleOnDevice) { _ in [] }
        let retry = try await ModelCategorization.runOnDevice(request, engines: [failed, apple]) { _, _ in }
        #expect(retry.unanswered.count == 2)
        await #expect(throws: CancellationError.self) {
            try await ModelCategorization.runOnDevice(request, engines: [failed, apple]) { engine, _ in
                #expect(engine == failed.engine)
                throw CancellationError()
            }
        }
    }
}
