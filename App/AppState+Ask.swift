import Foundation
import FoundationModels
import FinanceCore
import FinanceIntelligence

extension AppState {
    /// A local reader may help understand the wording. Only AssistantBook can supply figures.
    var questionReader: (any QuestionReader)? {
        guard !intelligence.privacySettingsUnavailable else { return nil }
        if hardwareTier == .local, let model = models.selected { return LocalQuestionReader(model: model, helper: models.helper) }
        if intelligence.useOnDeviceModel, SystemLanguageModel.default.isAvailable {
            return FoundationModelsQuestionReader(model: SystemLanguageModel.default, engine: .appleOnDevice)
        }
        return nil
    }

    /// Match whole labels against the original request in one pass. Never scan
    /// generated aliases, and keep ambiguous or out-of-scope questions on the Mac.
    nonisolated static func cloudQuestion(_ text: String, accounts: [FinancialAccount], aliases: [String: String]) -> String? {
        let byID = Dictionary(aliases.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        let locale = Locale(identifier: "en_US_POSIX")
        func fold(_ name: String) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        }
        var replacements: [String: Set<String>] = [:]
        for account in accounts {
            let name = fold(account.name.trimmingCharacters(in: .whitespacesAndNewlines))
            if !name.isEmpty { replacements[name, default: []].insert(byID[account.id] ?? "") }
            let bank = fold(account.institution.trimmingCharacters(in: .whitespacesAndNewlines))
            if !bank.isEmpty && bank != name { replacements[bank, default: []].insert("") }
        }
        let sorted = replacements.keys.sorted { $0.count > $1.count }
        guard !sorted.isEmpty else { return QuestionScrubber.scrub(text) }
        let pattern = sorted.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        guard pattern.utf8.count < 32_768,
              let expression = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])(?:"# + pattern + #")(?![\p{L}\p{N}])"#, options: .caseInsensitive) else { return nil }
        let folded = text.folding(options: [.diacriticInsensitive], locale: locale)
        let ranges = expression.matches(in: folded, range: NSRange(folded.startIndex..., in: folded))
        if ranges.isEmpty { return QuestionScrubber.scrub(text) }
        var output = ""
        var start = folded.startIndex
        for match in ranges {
            guard let range = Range(match.range, in: folded), let options = replacements[fold(String(folded[range]))],
                  options.count == 1, let alias = options.first, !alias.isEmpty else { return nil }
            output += folded[start..<range.lowerBound] + alias
            start = range.upperBound
        }
        output += folded[start...]
        return QuestionScrubber.scrub(output)
    }

    /// Previously saved searches still work. New questions use AssistantChat.
    func answer(_ question: LedgerQuestion) -> LedgerAnswer {
        LedgerAnswering.answer(question, in: snapshot, currency: currency, asOf: throughToday)
    }

    nonisolated static func kindName(_ kind: AccountKind) -> String {
        switch kind {
        case .checking: "checking"
        case .savings: "savings"
        case .credit: "credit card"
        case .investment: "investment"
        case .loan: "loan"
        case .other: "other"
        }
    }
}
