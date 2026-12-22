import Foundation
import Testing
import FinanceCore
import FoundationModels
@testable import FinanceIntelligence

/// Runs the real Foundation Models session, tools and streaming with Apple's on-device model
/// standing in for Claude, so nothing leaves the Mac. Opt in with STASHED_LIVE_MODEL=1.
/// It checks the plumbing, not the answers: Apple's small model calls tools erratically, which
/// is why only Claude is offered for this.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STASHED_LIVE_MODEL"] == "1"))
struct LiveAssistantTests {
    @Test func purchaseFallbackRunsOnDevice() async throws {
        try #require(SystemLanguageModel.default.isAvailable)
        let engine = FoundationModelsCategorizer(model: SystemLanguageModel.default, engine: .appleOnDevice, batchSize: 8)
        let request = PrivacyGate.prepare([
            .init(merchant: "Fictional Valley Dental Clinic", amount: -40),
            .init(merchant: "Fictional Town Coffee Shop", amount: -10),
            .init(merchant: "Payment Thank You", amount: 50)
        ], categories: LocalSpendingCategory.allowed, destination: .mac)
        #expect(request.request.items.count == 2)
        let results = try await ModelCategorization.run(request, with: engine)
        #expect(!results.isEmpty)
        #expect(results.values.allSatisfy { !$0.engine.isCloud && LocalSpendingCategory.allowed.contains($0.category) })
        // A model may abstain. Flag any confident answer outside the intended group.
        for (merchant, result) in results where result.confidence == .high {
            #expect(CategoryCatalog.group(of: result.category) == (merchant.contains("dental") ? "Health" : "Food"))
        }
    }

    @Test func changesAreReadOnDevice() async throws {
        try #require(SystemLanguageModel.default.isAvailable)
        let reader = ProposalTests().reader, model = FoundationModelsProposalReader(model: SystemLanguageModel.default)
        for line in ["Blue Bottle really belongs with my dining spending", "I should cap what goes on dining at 250", "Help me save up $900 so I can buy skis by June",
                     "Shell counts as gas for me", "I’d like to move to a new flat", "Shell belongs with gas except in June"] {
            let wording = try await model.read(line, categories: ProposalTests().book().limitNames)
            print("LINE: \(line)\nWORDING: \(wording)\nREADING: \(try await reader.read(line, with: model))")
        }
    }

    @Test func toolsRunThroughARealSession() async throws {
        try #require(SystemLanguageModel.default.isAvailable, "Apple's on-device model is unavailable")
        let fixture = AssistantTests()
        let book = fixture.book()
        let log = AssistantTests.Log()
        let toolbox = AssistantToolbox(book: book) { reply in await log.add(reply.step) }
        let conversation = FoundationModelsAssistant(model: SystemLanguageModel.default, engine: .appleOnDevice)
            .conversation(instructions: AssistantInstructions.text, toolbox: toolbox)
        for question in ["How did my grocery spending change from September to October 2026?", "What did I spend at Blue Bottle?"] {
            await book.setQuestion(question)
            let prompt = await book.opening(question: question)
            var answer = ""
            var snapshots = 0
            for try await text in conversation.send(prompt) {
                answer = text
                snapshots += 1
            }
            let rendering = await book.currentSlots().render(answer, currency: "USD", isComplete: true)
            print("QUESTION: \(question)\nRAW (\(snapshots) snapshots): \(answer)\nSHOWN: \(rendering.text)\nREMOVED A FIGURE: \(rendering.removedFigure)")
        }
        let steps = await log.steps
        for step in steps {
            print("SENT [\(step.title)]:\n\(step.sent)")
            fixture.expectNothingPrivate(step.sent)
        }
        if steps.isEmpty { print("The model answered without calling a tool.") }
    }
}
