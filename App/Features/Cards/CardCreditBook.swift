import FinanceCore
import FinanceIntelligence
import Foundation

/// Each card's credits as the person left them, by card.
struct CardCreditBook: WorkspaceFeature {
    static let key = "card.credits"
    var cards: [String: CardCreditRecord] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        cards = try values.decodeIfPresent([String: CardCreditRecord].self, forKey: .cards) ?? [:]
    }

    subscript(card: CardPreference) -> CardCreditRecord {
        get { cards[card.id.uuidString] ?? .init() }
        set { cards[card.id.uuidString] = newValue == .init() ? nil : newValue }
    }

    /// The issuer's credits for a card. Its page states them in US dollars.
    static func catalog(_ card: CardPreference) -> [CardCredit] {
        (card.currency ?? "USD").caseInsensitiveCompare("USD") == .orderedSame ? CardCatalog.credits(for: card.program?.catalogID) : []
    }

    /// Each card's credits on a day, from its linked account's rows.
    func credits(for cards: [CardPreference], rows: [LedgerTransaction], through end: Date, digits: Int, calendar: Calendar = .current) -> [CardCredits] {
        let accounts = Set(cards.compactMap(\.accountID)), start = calendar.date(byAdding: .month, value: -27, to: end) ?? end
        let recent = Dictionary(grouping: rows.filter { accounts.contains($0.accountID) && $0.date >= start }, by: \.accountID)
        return cards.map { card in
            CardCredits(card: card.id.uuidString, credits: self[card].credits(catalog: Self.catalog(card)), record: self[card],
                        typed: card.program?.creditsUsed ?? 0, account: card.accountID, anniversary: card.program?.feeDue,
                        rows: card.accountID.flatMap { recent[$0] } ?? [], through: end, digits: digits, calendar: calendar)
        }
    }
}

extension AppState {
    @discardableResult
    func updateCredits(of card: CardPreference, _ change: (inout CardCreditRecord) -> Void) -> Bool {
        updateFeature(CardCreditBook.self) { book in change(&book[card]) }
    }
}
