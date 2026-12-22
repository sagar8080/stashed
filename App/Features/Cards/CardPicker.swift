import FinanceCore
import FinanceIntelligence
import SwiftUI

/// Finds a card among the built-in terms. The search runs on this Mac.
struct CardPicker: View {
    /// The bank whose cards come first.
    let institution: String?
    let date: Date
    let pick: (CardTemplate) -> Void
    @State private var search = ""
    @FocusState private var typing: Bool

    private struct Issuer: Identifiable {
        var id: String { name }
        let name: String
        let cards: [CardTemplate]
    }

    private var issuers: [Issuer] {
        let found = search.isEmpty ? CardCatalog.all : CardCatalog.all.filter { $0.matches(search) }
        let bank = SpendingCategory.key(institution ?? "")
        return Dictionary(grouping: found, by: \.issuer).map { Issuer(name: $0.key, cards: $0.value) }.sorted {
            let a = bank.contains(SpendingCategory.key($0.name)), b = bank.contains(SpendingCategory.key($1.name))
            return a == b ? $0.name < $1.name : a
        }
    }

    var body: some View {
        let shown = issuers
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack(spacing: Space.x2) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.textSecondary).accessibilityHidden(true)
                TextField("Search \(CardCatalog.all.count) cards", text: $search).accessibilityLabel("Search \(CardCatalog.all.count) cards").textFieldStyle(.plain).font(.role(.body)).focused($typing)
                    .onSubmit { if let first = shown.first?.cards.first, !search.isEmpty { pick(first) } }
                    .accessibilityIdentifier("card-search")
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.textSecondary) }
                        .buttonStyle(.pressable).accessibilityLabel("Clear search")
                }
            }.padding(Space.x3).background(Color.well, in: RoundedRectangle(cornerRadius: Radius.element, style: .continuous))
                .padding(.horizontal, Space.x6)
            if shown.isEmpty {
                EmptyMessage(symbol: "creditcard", title: "No card called “\(search)”", detail: "Enter its terms yourself with the button below.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.x5) {
                        ForEach(shown) { issuer in
                            VStack(alignment: .leading, spacing: Space.x2) {
                                Text(issuer.name).font(.role(.bodyStrong)).foregroundStyle(Color.textSecondary).accessibilityAddTraits(.isHeader)
                                LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.x3), GridItem(.flexible())], spacing: Space.x3) {
                                    ForEach(issuer.cards) { tile($0) }
                                }
                            }
                        }
                    }.padding(.horizontal, Space.x6).padding(.bottom, Space.x5)
                }
            }
        }
        .onAppear { typing = true }
    }

    private func tile(_ card: CardTemplate) -> some View {
        let best = card.highlights(on: date).prefix(2).map { cardRate($0.rate, points: card.points != nil) + " " + $0.label }
        return Button { pick(card) } label: {
            HStack(spacing: Space.x3) {
                CardArt(issuer: card.issuer)
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(card.name).font(.role(.bodyStrong)).lineLimit(1)
                    ForEach(best, id: \.self) { Caption($0).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }.padding(Space.x3).frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: Radius.element, style: .continuous).strokeBorder(Color.rule))
        }.buttonStyle(.row).accessibilityElement(children: .combine).accessibilityLabel(card.issuer + " " + card.name + ", " + best.joined(separator: ", "))
            .accessibilityIdentifier("card-pick-" + card.id)
    }
}

/// A saved rate as people say it: "3%" on a cashback card, "3x" on a points card.
func cardRate(_ rate: Decimal, points: Bool) -> String { rate.formatted(.number.precision(.fractionLength(0...2))) + (points ? "x" : "%") }
