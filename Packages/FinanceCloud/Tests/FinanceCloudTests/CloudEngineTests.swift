import Testing
import FinanceIntelligence
@testable import FinanceCloud

@Suite struct CloudEngineTests {
    @Test func claudeNeedsAnAppIntegrationClientID() {
        #expect(CloudEngines.claude(clientID: "") == nil)
        #expect(CloudEngines.claude(clientID: "not-a-client-id") == nil)
        #expect(CloudEngines.claude(clientID: "clid_") == nil)
        #expect(CloudEngines.isClientID("clid_01AbC"))
        #expect(!CloudEngines.isClientID("clid_01AbC\n"))
        #expect(!CloudEngines.isClientID("clid_ø"))
        #expect(CloudEngines.claudeStatus(clientID: "") != .available)
    }

    @Test func aClientIDCannotEnableClaudeInAnUnentitledProcess() async throws {
        let clientID = "clid_test_fixture"
        try #require(CloudEngines.claudeStatus(clientID: clientID) != .available)
        #expect(CloudEngines.claude(clientID: clientID) == nil)
        #expect(CloudEngines.claudeCharges(clientID: clientID) == nil)
        #expect(CloudEngines.claudeQuestions(clientID: clientID) == nil)
        #expect(CloudEngines.claudeAssistant(clientID: clientID) == nil)
        await #expect(throws: CloudEngineError.notConfigured) {
            try await CloudEngines.prepareClaude(clientID: clientID)
        }
    }

    @Test func unentitledProcessesCannotConstructThePCCModel() throws {
        try #require(!CloudEngines.privateCloudComputeEntitled)
        #expect(CloudEngines.privateCloudComputeStatus != .available)
        #expect(CloudEngines.privateCloudCompute() == nil)
        #expect(CloudEngines.privateCloudComputeQuestions() == nil)
        #expect(CloudEngines.privateCloudComputeCharges() == nil)
        #expect(CloudEngines.privateCloudComputeAssistant() == nil)
    }

    @Test func cloudEnginesAreMarkedAsLeavingTheMac() {
        #expect(Engine.claude.isCloud && Engine.privateCloudCompute.isCloud)
        #expect(!Engine.appleOnDevice.isCloud && !Engine.local(name: "Qwen").isCloud)
    }
}
