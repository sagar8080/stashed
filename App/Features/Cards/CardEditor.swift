import FinanceCore
import FinanceIntelligence
import SwiftUI

/// A card being added or edited. Text stays as typed until it is saved.
struct CardDraft: Identifiable {
    struct Rule: Identifiable {
        var id = UUID()
        var categories: Set<String> = []
        var rate = ""
        var limited = false
        var dated = false
        var from = Date()
        var through = Date()
        var needsActivation = false
        var isActivated = false
        var included = ""
        var excluded = ""
    }

    let id: UUID
    let isNew: Bool
    var name = ""
    var accountID = ""
    var baseRate = ""
    var fee = "0"
    var hasFeeDate = false
    var feeDue = Date()
    var rules: [Rule] = []
    var capID = UUID()
    var cap = ""
    var period = EarningCap.Period.month
    var templateID = ""
    var choice = ""
    var checkedOn: Date?

    private static func text(_ number: Decimal) -> String { NSDecimalNumber(decimal: number).stringValue }

    init(account: FinancialAccount?, template: CardTemplate? = nil) {
        id = UUID()
        isNew = true
        accountID = account?.id ?? ""
        if let template { apply(template) }
    }

    init(card: CardPreference) {
        id = card.id
        isNew = false
        name = card.name
        accountID = card.accountID ?? ""
        baseRate = Self.text(card.baseRate)
        fee = Self.text(card.annualFee)
        load(card.earning)
        if let due = card.program?.feeDue { hasFeeDate = true; feeDue = due }
    }

    mutating func apply(_ template: CardTemplate) {
        templateID = template.id
        name = template.name
        baseRate = Self.text(template.baseRate)
        fee = Self.text(template.annualFee)
        choice = template.choices.first?.name ?? ""
        load(template.program())
    }

    /// Changes only the categories the holder picks, and keeps other edits.
    mutating func choose(_ next: String) {
        guard let template = CardCatalog.template(templateID), let old = template.choices.first(where: { $0.name == choice }),
              let new = template.choices.first(where: { $0.name == next }) else { return }
        if let index = rules.firstIndex(where: { $0.categories == Set(old.categories) }) { rules[index].categories = Set(new.categories) }
        choice = next
    }

    private mutating func load(_ program: CardProgram) {
        templateID = program.catalogID ?? ""
        checkedOn = program.checkedOn
        if let limit = program.caps.first { capID = limit.id; cap = Self.text(limit.amount); period = limit.period }
        else { cap = "" }
        rules = program.rules.map { rule in
            Rule(id: rule.id, categories: Set(rule.categories), rate: Self.text(rule.rate), limited: rule.capID != nil, dated: rule.from != nil || rule.through != nil,
                 from: rule.from ?? Date(), through: rule.through ?? Date(), needsActivation: rule.needsActivation, isActivated: rule.isActivated,
                 included: rule.included.joined(separator: ", "), excluded: rule.excluded.joined(separator: ", "))
        }
        if let template = CardCatalog.template(templateID) {
            choice = template.choices.first { option in rules.contains { $0.categories == Set(option.categories) } }?.name ?? ""
        }
    }

    private static func merchants(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// What is wrong, in words, or nil when the card can be saved.
    func problem(currency: String, others: [CardPreference]) -> String? {
        func isRate(_ text: String) -> Bool { parsedDecimal(text).map { (0...100).contains($0) } ?? false }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Name the card." }
        if !accountID.isEmpty, others.contains(where: { $0.accountID == accountID && $0.id != id }) { return "Another card is already linked to this account." }
        if !isRate(baseRate) { return "Enter the cashback on every purchase, from 0 to 100." }
        if parsedMoney(fee, currency: currency).map({ $0 < 0 }) ?? true { return "Enter the annual fee, or 0." }
        for rule in rules {
            if !isRate(rule.rate) { return "Enter a rate from 0 to 100 for each bonus." }
            if rule.categories.isEmpty, Self.merchants(rule.included).isEmpty { return "Choose a category or merchant for each bonus." }
            if rule.dated, Calendar.current.startOfDay(for: rule.from) > Calendar.current.startOfDay(for: rule.through) { return "A bonus ends before it starts." }
        }
        if rules.contains(where: \.limited), (parsedMoney(cap, currency: currency) ?? 0) <= 0 { return "Enter the spending limit the bonuses share." }
        return nil
    }

    func card(currency: String) -> CardPreference? {
        guard let base = parsedDecimal(baseRate), let annual = parsedMoney(fee, currency: currency) else { return nil }
        let limit = parsedMoney(cap, currency: currency).flatMap { $0 > 0 && rules.contains(where: \.limited) ? EarningCap(id: capID, amount: $0, period: period) : nil }
        let terms = rules.compactMap { rule in
            parsedDecimal(rule.rate).map {
                EarningRule(id: rule.id, categories: rule.categories.sorted(), rate: $0, from: rule.dated ? rule.from : nil, through: rule.dated ? rule.through : nil,
                            needsActivation: rule.needsActivation, isActivated: rule.needsActivation && rule.isActivated,
                            included: Self.merchants(rule.included), excluded: Self.merchants(rule.excluded), capID: rule.limited ? limit?.id : nil)
            }
        }
        var card = CardPreference(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), baseRate: base, category: "Other", bonusRate: base,
                                  accountID: accountID.isEmpty ? nil : accountID, annualFee: annual, currency: currency)
        card.setProgram(CardProgram(rules: terms, caps: limit.map { [$0] } ?? [], catalogID: templateID.isEmpty ? nil : templateID, checkedOn: checkedOn,
                                    feeDue: hasFeeDate && annual > 0 ? feeDue : nil))
        return card
    }
}

struct CardEditor: View {
    let state: AppState
    @State var draft: CardDraft
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false

    var body: some View {
        let problem = draft.problem(currency: state.currency, others: state.preferences.cards)
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.isNew ? "Add a card" : "Edit card").font(.role(.heading)).padding(Space.x6)
            Form {
                Section {
                    TextField("Card name", text: $draft.name).accessibilityIdentifier("card-name")
                    Picker("Account", selection: $draft.accountID) {
                        Text("Not linked").tag("")
                        ForEach(state.snapshot.accounts.filter { $0.kind == .credit && $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }) {
                            Text(state.label(for: $0)).tag($0.id)
                        }
                    }.accessibilityIdentifier("card-account")
                    terms
                }
                Section {
                    TextField("Cashback on every purchase (%)", text: $draft.baseRate).accessibilityIdentifier("card-base")
                    TextField("Annual fee (\(state.currency))", text: $draft.fee).accessibilityIdentifier("card-fee")
                    if (parsedMoney(draft.fee, currency: state.currency) ?? 0) > 0 {
                        Toggle("Remind me before the fee is due", isOn: $draft.hasFeeDate)
                        if draft.hasFeeDate { DatePicker("Fee date", selection: $draft.feeDue, displayedComponents: .date) }
                    }
                }
                ForEach($draft.rules) { $rule in bonus($rule) }
                Section {
                    Button("Add a bonus") { draft.rules.append(.init()) }.accessibilityIdentifier("card-add-bonus")
                    if draft.rules.contains(where: \.limited) {
                        TextField("Spending limit (\(state.currency))", text: $draft.cap).accessibilityIdentifier("card-cap")
                        Picker("Limit resets every", selection: $draft.period) {
                            Text("Month").tag(EarningCap.Period.month)
                            Text("Quarter").tag(EarningCap.Period.quarter)
                            Text("Year").tag(EarningCap.Period.year)
                        }.accessibilityIdentifier("card-cap-period")
                        Caption("Bonuses marked as limited share this amount. Purchases beyond it earn the rate on every purchase.")
                    }
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
            HStack {
                if !draft.isNew { Button("Delete…", role: .destructive) { deleting = true }.accessibilityIdentifier("card-delete") }
                if let problem { Caption(problem) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(problem != nil).accessibilityIdentifier("card-save")
            }.padding(Space.x5)
        }
        .frame(width: 654, height: min(640, (NSScreen.main?.visibleFrame.height ?? 800) - 80)).background(PS.panel).tint(PS.accent)
        .confirmationDialog("Delete \(draft.name)?", isPresented: $deleting) {
            Button("Delete card", role: .destructive) {
                if state.updatePreferences({ $0.cards.removeAll { $0.id == draft.id } }) { dismiss() }
            }.accessibilityIdentifier("card-confirm-delete")
        } message: { Text("This removes the terms you saved. The account and its transactions stay.") }
    }

    /// Where the terms came from, with the issuer's page to check them against.
    @ViewBuilder private var terms: some View {
        Picker("Terms", selection: Binding(get: { draft.templateID }, set: { id in
            if let template = CardCatalog.template(id) { draft.apply(template) } else { draft.templateID = ""; draft.checkedOn = nil }
        })) {
            Text("My own").tag("")
            ForEach(CardCatalog.all) { Text($0.issuer + " " + $0.name).tag($0.id) }
        }.accessibilityIdentifier("card-template")
        if let template = CardCatalog.template(draft.templateID) {
            if !template.choices.isEmpty {
                Picker("Your chosen category", selection: Binding(get: { draft.choice }, set: { draft.choose($0) })) {
                    if draft.choice.isEmpty { Text("Edited below").tag("") }
                    ForEach(template.choices) { Text($0.name).tag($0.name) }
                }.accessibilityIdentifier("card-choice")
            }
            VStack(alignment: .leading, spacing: Space.x1) {
                Caption("Read on the issuer’s page on \((draft.checkedOn ?? template.checkedOn()).formatted(date: .abbreviated, time: .omitted)). Check that they match your card.")
                ForEach(template.notes, id: \.self) { Caption($0) }
                HStack(spacing: Space.x3) {
                    Link("Open the issuer’s page", destination: template.source)
                    Button("I checked these today") { draft.checkedOn = state.reference }.buttonStyle(TextLink())
                }.font(.role(.caption))
            }
        }
    }

    private func bonus(_ rule: Binding<CardDraft.Rule>) -> some View {
        let item = rule.wrappedValue
        return Section {
            HStack {
                TextField("Cashback (%)", text: rule.rate).accessibilityIdentifier("card-bonus-rate")
                Button { draft.rules.removeAll { $0.id == item.id } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).accessibilityLabel("Remove this bonus")
            }
            LabeledContent("Categories") {
                Menu(item.categories.isEmpty ? "Choose" : ListFormatter.localizedString(byJoining: item.categories.sorted())) {
                    ForEach(planningCategories(state: state, selected: item.categories.sorted().first ?? "Groceries"), id: \.self) { name in
                        Toggle(name, isOn: Binding(get: { item.categories.contains(name) }, set: { on in
                            if on { rule.wrappedValue.categories.insert(name) } else { rule.wrappedValue.categories.remove(name) }
                        }))
                    }
                }.fixedSize().accessibilityIdentifier("card-bonus-categories")
            }
            TextField("Also at these merchants (optional, separate with commas)", text: rule.included)
            TextField("Not at these merchants (optional)", text: rule.excluded)
            Toggle("Counts toward the spending limit", isOn: rule.limited).accessibilityIdentifier("card-bonus-limited")
            Toggle("Only between two dates", isOn: rule.dated)
            if item.dated {
                DatePicker("From", selection: rule.from, displayedComponents: .date)
                DatePicker("Through", selection: rule.through, displayedComponents: .date)
            }
            Toggle("Has to be activated with the issuer", isOn: rule.needsActivation)
            if item.needsActivation { Toggle("I’ve activated it", isOn: rule.isActivated) }
        } header: { Text("Bonus") }
    }

    private func save() {
        guard let card = draft.card(currency: state.currency) else { return }
        let written = state.updatePreferences { preferences in
            if let index = preferences.cards.firstIndex(where: { $0.id == card.id }) { preferences.cards[index] = card }
            else { preferences.cards.append(card) }
        }
        if written { dismiss() }
    }
}
