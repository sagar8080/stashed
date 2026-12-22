import FinanceCore
import FinanceIntelligence
import SwiftUI

/// A card being added or edited. Text stays as typed until it is saved.
struct CardDraft: Identifiable {
    struct Rule: Identifiable {
        var id = UUID()
        var categories: Set<String> = []
        var rate = ""
        /// The spending limit it draws from.
        var limit: UUID?
        var dated = false
        var from = Date()
        var through = Date()
        var needsActivation = false
        var isActivated = false
        var included = ""
        var excluded = ""
    }

    struct Limit: Identifiable {
        var id = UUID()
        var amount = ""
        var period = EarningCap.Period.month
    }

    let id: UUID
    let isNew: Bool
    /// Still looking for the card in the built-in list.
    var isChoosing = false
    var name = ""
    var accountID = ""
    var baseRate = ""
    var fee = "0"
    var hasFeeDate = false
    var feeDue = Date()
    var rules: [Rule] = []
    var limits: [Limit] = []
    var earnsPoints = false
    /// Cents a point is worth.
    var pointValue = ""
    var credits = ""
    var templateID = ""
    var choice = ""
    var checkedOn: Date?

    private static func text(_ number: Decimal) -> String { NSDecimalNumber(decimal: number).stringValue }

    init(account: FinancialAccount?, template: CardTemplate? = nil) {
        id = UUID()
        isNew = true
        accountID = account?.id ?? ""
        if let template { apply(template) } else { isChoosing = true }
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
        if let value = card.program?.pointValue { earnsPoints = true; pointValue = Self.text(value) }
        if let used = card.program?.creditsUsed { credits = Self.text(used) }
    }

    mutating func apply(_ template: CardTemplate) {
        isChoosing = false
        templateID = template.id
        name = template.name
        baseRate = Self.text(template.baseRate)
        fee = template.annualFee.map(Self.text) ?? ""
        earnsPoints = template.points != nil
        pointValue = template.points?.value.map(Self.text) ?? ""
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
        limits = program.caps.map { Limit(id: $0.id, amount: Self.text($0.amount), period: $0.period) }
        rules = program.rules.map { rule in
            Rule(id: rule.id, categories: Set(rule.categories), rate: Self.text(rule.rate), limit: rule.capID, dated: rule.from != nil || rule.through != nil,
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

    struct Earning: Identifiable { let id: UUID; let rate: String; let label: String }

    /// The bonuses running on a date as they stand in this draft, best first, then everything else.
    func earnings(_ template: CardTemplate, on date: Date) -> [Earning] {
        rules.filter { rule in
            !rule.dated || EarningRule(categories: [], rate: 0, from: rule.from, through: rule.through).isDated(on: date, calendar: .current)
        }.sorted { (parsedDecimal($0.rate) ?? 0) > (parsedDecimal($1.rate) ?? 0) }.map { rule in
            let merchants = Self.merchants(rule.included)
            return Earning(id: rule.id, rate: rule.rate, label: template.label(categories: rule.categories, included: Set(merchants))
                           ?? ListFormatter.localizedString(byJoining: rule.categories.sorted() + merchants))
        } + [Earning(id: id, rate: baseRate, label: rules.isEmpty ? "Every purchase" : "Everything else")]
    }

    /// Limits a bonus still draws from.
    var usedLimits: [Limit] { limits.filter { limit in rules.contains { $0.limit == limit.id } } }

    /// What is wrong, in words, or nil when the card can be saved.
    func problem(currency: String, others: [CardPreference]) -> String? {
        func isRate(_ text: String) -> Bool { parsedDecimal(text).map { (0...100).contains($0) } ?? false }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Name the card." }
        if !accountID.isEmpty, others.contains(where: { $0.accountID == accountID && $0.id != id }) { return "Another card is already linked to this account." }
        if !isRate(baseRate) { return "Enter the rate on every purchase, from 0 to 100." }
        if earnsPoints, parsedDecimal(pointValue).map({ $0 <= 0 || $0 > 100 }) ?? true { return "Enter what a point is worth to you, in cents." }
        if parsedMoney(fee, currency: currency).map({ $0 < 0 }) ?? true { return "Enter the annual fee, or 0." }
        if !credits.isEmpty, parsedMoney(credits, currency: currency).map({ $0 < 0 }) ?? true { return "Enter the credits you use in a year, or leave it empty." }
        for rule in rules {
            if !isRate(rule.rate) { return "Enter a rate from 0 to 100 for each bonus." }
            if rule.categories.isEmpty, Self.merchants(rule.included).isEmpty { return "Choose a category or merchant for each bonus." }
            if rule.dated, Calendar.current.startOfDay(for: rule.from) > Calendar.current.startOfDay(for: rule.through) { return "A bonus ends before it starts." }
        }
        if usedLimits.contains(where: { (parsedMoney($0.amount, currency: currency) ?? 0) <= 0 }) { return "Enter an amount for each spending limit." }
        return nil
    }

    func card(currency: String) -> CardPreference? {
        guard let base = parsedDecimal(baseRate), let annual = parsedMoney(fee, currency: currency) else { return nil }
        let caps = usedLimits.compactMap { limit in
            parsedMoney(limit.amount, currency: currency).flatMap { $0 > 0 ? EarningCap(id: limit.id, amount: $0, period: limit.period) : nil }
        }
        let terms = rules.compactMap { rule in
            parsedDecimal(rule.rate).map {
                EarningRule(id: rule.id, categories: rule.categories.sorted(), rate: $0, from: rule.dated ? rule.from : nil, through: rule.dated ? rule.through : nil,
                            needsActivation: rule.needsActivation, isActivated: rule.needsActivation && rule.isActivated,
                            included: Self.merchants(rule.included), excluded: Self.merchants(rule.excluded), capID: caps.first { $0.id == rule.limit }?.id)
            }
        }
        var card = CardPreference(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), baseRate: base, category: "Other", bonusRate: base,
                                  accountID: accountID.isEmpty ? nil : accountID, annualFee: annual, currency: currency)
        card.setProgram(CardProgram(rules: terms, caps: caps, catalogID: templateID.isEmpty ? nil : templateID, checkedOn: checkedOn,
                                    feeDue: hasFeeDate && annual > 0 ? feeDue : nil, pointValue: earnsPoints ? parsedDecimal(pointValue) : nil,
                                    creditsUsed: annual > 0 ? parsedMoney(credits, currency: currency).flatMap { $0 > 0 ? $0 : nil } : nil))
        return card
    }
}

struct CardEditor: View {
    let state: AppState
    @State var draft: CardDraft
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    /// The full terms, open from the start when the person enters their own.
    @State private var showsTerms = false

    private var template: CardTemplate? { CardCatalog.template(draft.templateID) }
    private var institution: String? { state.snapshot.accounts.first { $0.id == draft.accountID }?.institution }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.isChoosing ? "Which card is it?" : draft.isNew ? "Add a card" : "Edit card").font(.role(.heading)).padding(Space.x6)
            if draft.isChoosing {
                CardPicker(institution: institution, date: state.reference) { draft.apply($0) }
            } else { form }
            footer
        }
        .frame(width: 654, height: min(640, (NSScreen.main?.visibleFrame.height ?? 800) - 80)).background(PS.panel).tint(PS.accent)
        .confirmationDialog("Delete \(draft.name)?", isPresented: $deleting) {
            Button("Delete card", role: .destructive) {
                if state.updatePreferences({ $0.cards.removeAll { $0.id == draft.id } }) {
                    state.updateFeature(CardCreditBook.self) { $0.cards[draft.id.uuidString] = nil }
                    dismiss()
                }
            }.accessibilityIdentifier("card-confirm-delete")
        } message: { Text("This removes the terms you saved and what you marked for it. The account and its transactions stay.") }
    }

    private var footer: some View {
        let problem = draft.isChoosing ? nil : draft.problem(currency: state.currency, others: state.preferences.cards)
        return HStack {
            if draft.isChoosing {
                Button("Enter the terms myself") { draft.isChoosing = false }.accessibilityIdentifier("card-custom")
            } else if draft.isNew {
                Button("Choose another card") { draft.isChoosing = true }.accessibilityIdentifier("card-back")
            } else {
                Button("Delete…", role: .destructive) { deleting = true }.accessibilityIdentifier("card-delete")
            }
            if let problem { Caption(problem) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            if !draft.isChoosing {
                Button("Save", action: save).buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).disabled(problem != nil).accessibilityIdentifier("card-save")
            }
        }.padding(Space.x5)
    }

    private var form: some View {
        Form {
            if let template { summary(template) }
            Section {
                if template == nil { TextField("Card name", text: $draft.name).accessibilityLabel("Card name").accessibilityIdentifier("card-name") }
                Picker("Account", selection: $draft.accountID) {
                    Text("Not linked").tag("")
                    ForEach(state.snapshot.accounts.filter { $0.kind == .credit && $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }) {
                        Text(state.label(for: $0)).tag($0.id)
                    }
                }.accessibilityIdentifier("card-account")
                if let template, !template.choices.isEmpty {
                    Picker("Your chosen category", selection: Binding(get: { draft.choice }, set: { draft.choose($0) })) {
                        if draft.choice.isEmpty { Text("Edited below").tag("") }
                        ForEach(template.choices) { Text($0.name).tag($0.name) }
                    }.accessibilityIdentifier("card-choice")
                }
                if draft.earnsPoints {
                    TextField("What a point is worth to you (¢)", text: $draft.pointValue).accessibilityLabel("What a point is worth to you (¢)").accessibilityIdentifier("card-point-value")
                    if let basis = template?.points?.basis { Caption(basis) }
                }
                TextField("Annual fee (\(state.currency))", text: $draft.fee).accessibilityLabel("Annual fee (\(state.currency))").accessibilityIdentifier("card-fee")
                if (parsedMoney(draft.fee, currency: state.currency) ?? 0) > 0 {
                    TextField("Credits you use in a year (\(state.currency), optional)", text: $draft.credits).accessibilityLabel("Credits you use in a year (\(state.currency), optional)").accessibilityIdentifier("card-credits")
                        .help("Used until the credits you mark come to more, or cover a full year.")
                    Toggle("Remind me before the fee is due", isOn: $draft.hasFeeDate)
                    if draft.hasFeeDate { DatePicker("Fee date", selection: $draft.feeDue, displayedComponents: .date) }
                }
            }
            if template != nil, !showsTerms {
                Section { Button("Change the terms") { showsTerms = true }.accessibilityIdentifier("card-terms") }
            } else { terms }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }

    /// The card as it earns today, and where its terms came from.
    private func summary(_ template: CardTemplate) -> some View {
        Section {
            HStack(alignment: .top, spacing: Space.x4) {
                CardArt(issuer: template.issuer, width: 96)
                VStack(alignment: .leading, spacing: Space.x2) {
                    VStack(alignment: .leading, spacing: Space.x1) {
                        Text(draft.name).font(.role(.heading))
                        Caption(template.issuer)
                    }
                    ForEach(draft.earnings(template, on: state.reference)) { item in
                        HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                            Text(item.rate + (draft.earnsPoints ? "x" : "%")).font(.role(.amountStrong)).frame(width: 48, alignment: .leading)
                            Text(item.label).font(.role(.body)).foregroundStyle(Color.textSecondary)
                        }.accessibilityElement(children: .combine)
                    }
                }
                Spacer(minLength: 0)
                if !template.notes.isEmpty { InfoSign(template.notes.joined(separator: "\n\n"), about: "what isn’t counted for " + template.name) }
            }.padding(.vertical, Space.x1)
            HStack(spacing: Space.x3) {
                Caption("Read \((draft.checkedOn ?? template.checkedOn()).formatted(date: .abbreviated, time: .omitted)). Check it matches your card.")
                Spacer(minLength: Space.x2)
                Link("Issuer’s page", destination: template.source).buttonStyle(TextLink())
                Button("I checked today") { draft.checkedOn = state.reference }.buttonStyle(TextLink())
            }.font(.role(.caption))
        }.accessibilityIdentifier("card-summary")
    }

    @ViewBuilder private var terms: some View {
        Section {
            if template != nil { TextField("Card name", text: $draft.name).accessibilityLabel("Card name").accessibilityIdentifier("card-name") }
            Picker("Pays in", selection: $draft.earnsPoints) {
                Text("Cash back").tag(false)
                Text("Points or miles").tag(true)
            }.accessibilityIdentifier("card-kind")
            TextField(draft.earnsPoints ? "Points on every purchase, for each \(state.currency)" : "Cashback on every purchase (%)", text: $draft.baseRate).accessibilityLabel(draft.earnsPoints ? "Points on every purchase, for each \(state.currency)" : "Cashback on every purchase (%)")
                .accessibilityIdentifier("card-base")
        }
        ForEach($draft.rules) { $rule in bonus($rule) }
        Section {
            Button("Add a bonus") { draft.rules.append(.init()) }.accessibilityIdentifier("card-add-bonus")
        }
        ForEach($draft.limits) { $limit in
            if let index = draft.usedLimits.firstIndex(where: { $0.id == limit.id }) {
                Section {
                    TextField("Spending limit (\(state.currency))", text: $limit.amount).accessibilityLabel("Spending limit (\(state.currency))").accessibilityIdentifier("card-cap")
                    Picker("Resets every", selection: $limit.period) {
                        Text("Month").tag(EarningCap.Period.month)
                        Text("Quarter").tag(EarningCap.Period.quarter)
                        Text("Year").tag(EarningCap.Period.year)
                    }.accessibilityIdentifier("card-cap-period")
                } header: {
                    HStack(spacing: Space.x1) {
                        Text("Limit \(index + 1)")
                        InfoSign("Bonuses that draw from this limit share it. Purchases beyond it earn the rate on every purchase.", about: "spending limits")
                    }
                }
            }
        }
    }

    private func bonus(_ rule: Binding<CardDraft.Rule>) -> some View {
        let item = rule.wrappedValue
        return Section {
            HStack {
                TextField(draft.earnsPoints ? "Points for each \(state.currency)" : "Cashback (%)", text: rule.rate).accessibilityLabel(draft.earnsPoints ? "Points for each \(state.currency)" : "Cashback (%)").accessibilityIdentifier("card-bonus-rate")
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
            TextField("Also at these merchants (optional, separate with commas)", text: rule.included).accessibilityLabel("Also at these merchants (optional, separate with commas)")
            TextField("Not at these merchants (optional)", text: rule.excluded).accessibilityLabel("Not at these merchants (optional)")
            Picker("Spending limit", selection: Binding(get: { item.limit }, set: { set($0, on: rule) })) {
                Text("None").tag(UUID?.none)
                ForEach(Array(draft.usedLimits.enumerated()), id: \.element.id) { index, limit in
                    Text("Limit \(index + 1)" + (limit.amount.isEmpty ? "" : ", \(limit.amount) a \(limit.period.rawValue)")).tag(UUID?.some(limit.id))
                }
                Text("New limit").tag(UUID?.some(Self.newLimit))
            }.accessibilityIdentifier("card-bonus-limited")
            Toggle("Only between two dates", isOn: rule.dated)
            if item.dated {
                DatePicker("From", selection: rule.from, displayedComponents: .date)
                DatePicker("Through", selection: rule.through, displayedComponents: .date)
            }
            Toggle("Has to be activated with the issuer", isOn: rule.needsActivation)
            if item.needsActivation { Toggle("I’ve activated it", isOn: rule.isActivated) }
        } header: { Text("Bonus") }
    }

    /// Stands for "New limit" in the picker until a limit exists.
    private static let newLimit = UUID()

    private func set(_ limit: UUID?, on rule: Binding<CardDraft.Rule>) {
        guard limit == Self.newLimit else { rule.wrappedValue.limit = limit; return }
        let added = CardDraft.Limit()
        draft.limits.append(added)
        rule.wrappedValue.limit = added.id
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
