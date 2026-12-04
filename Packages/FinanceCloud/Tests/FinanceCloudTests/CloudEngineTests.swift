import Testing
import FinanceIntelligence
@testable import FinanceCloud

@Suite struct CloudEngineTests {
    @Test func claudeNeedsAnAppIntegrationClientID() {
        #expect(CloudEngines.claude(clientID: "") == nil)
        #expect(CloudEngines.claude(clientID: "sk-ant-api03-secret") == nil)
        #expect(CloudEngines.claude(clientID: "clid_") == nil)
        #expect(CloudEngines.claude(clientID: "clid_01AbC")?.engine == .claude)
        #expect(CloudEngines.claudeStatus(clientID: "") != .available)
    }

    @Test func cloudEnginesAreMarkedAsLeavingTheMac() {
        #expect(Engine.claude.isCloud && Engine.privateCloudCompute.isCloud)
        #expect(!Engine.appleOnDevice.isCloud && !Engine.local(name: "Qwen").isCloud)
    }
}
