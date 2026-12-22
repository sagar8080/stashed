import Charts
import FinanceCore
import SwiftUI

extension EnvironmentValues {
    /// Scrolls the current screen to one of its sections.
    @Entry var scrollToSection: @MainActor (String) -> Void = { _ in }
}

/// Homes, cars and anything else owned: what each is worth, what is owed on it and what is left.
struct PropertyView: View {
    let state: AppState
    /// Every account with a balance today.
    let accounts: [FinancialAccount]
    @Environment(\.scrollToSection) private var scroll
    @State private var removing: FinancialAccount?

    var body: some View {
        let owned = accounts.filter(\.isProperty).sorted { ($1.balance, $0.name, $0.id) < ($0.balance, $1.name, $1.id) }
        let book = state.feature(PropertyBook.self)
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Property", info: "A home, a car or anything else you own. Its value is only what you enter, and holds until you enter another. Stashed never looks one up.") {
                Button("Add property") {
                    if state.personalReady { state.addingProperty = true } else { Task { await state.openPersonal(); state.addingProperty = state.personalReady } }
                }.accessibilityIdentifier("property-add")
            }
            if !owned.isEmpty {
                VStack(spacing: 0) {
                    Rule()
                    ForEach(owned) { account in
                        let item = book.items[account.id] ?? .init(.other), loan = accounts.first { $0.id == item.loan }
                        row(account, kind: item.kind, loan: loan)
                        if state.openedProperty == account.id {
                            PropertyDetail(state: state, account: account, kind: item.kind, loan: loan) { removing = account }
                        }
                        Rule()
                    }
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("property-section")
        .id("property-section")
        .task(id: state.propertyRequest) {
            guard let request = state.propertyRequest else { return }
            state.openedProperty = request
            state.propertyRequest = nil
            scroll("property-section")
        }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { account in
            Button("Remove", role: .destructive) { state.openedProperty = nil; Task { _ = await state.removeProperty(account.id) } }.accessibilityIdentifier("property-confirm-remove")
        } message: { _ in Text("Every value you entered for it goes, with any loan balance you typed in. This can’t be undone.") }
    }

    private func row(_ account: FinancialAccount, kind: PropertyBook.Kind, loan: FinancialAccount?) -> some View {
        let owed = loan.map { max(0, -$0.balance) } ?? 0, equity = account.balance - owed
        return Button { state.openedProperty = state.openedProperty == account.id ? nil : account.id } label: {
            HStack(spacing: Space.x4) {
                Image(systemName: kind.symbol).font(.role(.heading)).foregroundStyle(Color.accent).frame(width: 34, height: 34)
                    .background(PS.tint, in: RoundedRectangle(cornerRadius: Radius.element, style: .continuous)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.x2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(account.name).font(.role(.bodyStrong))
                        Spacer(minLength: Space.x3)
                        Text(amount(account.balance)).font(.role(.amountStrong))
                    }
                    if owed > 0 {
                        Meter(fraction: account.balance > 0 ? amountValue(max(0, equity) / account.balance) : 0, tint: .gain, overIsAttention: false)
                        HStack {
                            Caption("\(amount(equity)) equity")
                            Spacer(minLength: Space.x3)
                            Caption("\(amount(owed)) owed" + (loan.map { " on " + $0.asOf.formatted(date: .abbreviated, time: .omitted) } ?? ""))
                        }
                    } else { Caption("Entered " + account.asOf.formatted(date: .abbreviated, time: .omitted)) }
                }
                Image(systemName: state.openedProperty == account.id ? "chevron.up" : "chevron.down").font(.role(.caption)).foregroundStyle(Color.textSecondary)
            }.padding(.vertical, Space.x3).contentShape(Rectangle())
        }
        .buttonStyle(.row).accessibilityElement(children: .combine)
        .accessibilityLabel("\(account.name), worth \(amount(account.balance))" + (owed > 0 ? ", \(amount(owed)) owed, \(amount(equity)) equity" : ""))
        .accessibilityHint("Shows its values over time").accessibilityIdentifier("property-" + account.id)
    }

    private func amount(_ value: Decimal) -> String { money(value, state.currency, cents: true) }
}

/// The values entered so far, and new ones.
private struct PropertyDetail: View {
    let state: AppState
    let account: FinancialAccount
    let kind: PropertyBook.Kind
    let loan: FinancialAccount?
    let remove: () -> Void
    @State private var entry: Entry?

    private struct Entry: Identifiable { let id: String; let title: String; let amount: Decimal; let date: Date; var isDebt = false }

    private func values(_ account: FinancialAccount) -> [AccountBalance] {
        let calendar = Calendar.current
        let all = state.snapshot.balances.filter { $0.accountID == account.id } + [AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance)]
        let days = Dictionary(all.map { (calendar.startOfDay(for: $0.date), $0) }, uniquingKeysWith: { _, last in last })
        return Array(days.values.sorted { $0.date < $1.date }.drop { $0.amount == 0 })
    }

    var body: some View {
        let worth = values(account), owed = loan.map(values) ?? []
        VStack(alignment: .leading, spacing: Space.x4) {
            if worth.count + owed.count > 2 || worth.count > 1 { ValueChart(worth: worth, owed: owed, through: state.throughToday, currency: state.currency) }
            HStack(spacing: Space.x2) {
                ForEach(worth.suffix(4), id: \.date) { value in
                    Button { entry = Entry(id: account.id, title: "Worth", amount: value.amount, date: value.date) } label: {
                        VStack(alignment: .leading, spacing: Space.half) {
                            Caption(value.date.formatted(date: .abbreviated, time: .omitted))
                            Text(money(value.amount, state.currency, cents: true)).font(.role(.amount))
                        }.padding(.horizontal, Space.x3).padding(.vertical, Space.x2)
                            .background(Color.well, in: RoundedRectangle(cornerRadius: Radius.element)).contentShape(Rectangle())
                    }.buttonStyle(.pressable).help("Change this value").accessibilityIdentifier("property-value")
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: Space.x3) {
                Button("New value") { entry = Entry(id: account.id, title: "Worth", amount: account.balance, date: state.reference) }.accessibilityIdentifier("property-new-value")
                if let loan, loan.isEnteredByHand {
                    Button("New balance owed") { entry = Entry(id: loan.id, title: "Owed", amount: -loan.balance, date: state.reference, isDebt: true) }
                        .accessibilityIdentifier("property-new-owed")
                } else { loanMenu }
                Spacer(minLength: 0)
                Button("Remove…", role: .destructive, action: remove).accessibilityIdentifier("property-remove")
            }.controlSize(.small)
        }
        .padding(.leading, Space.x12).padding(.top, Space.x3).padding(.bottom, Space.x5)
        .popover(item: $entry, arrowEdge: .bottom) { entry in
            ValueForm(title: entry.title, amount: entry.amount, date: entry.date, currency: state.currency, step: kind.step,
                      earliest: entry.id == account.id ? worth.first?.date : loan?.isEnteredByHand == true ? owed.first?.date : nil) { amount, date in
                if !entry.isDebt { return await state.setValue(amount, of: entry.id, on: date) }
                return loan == nil ? await state.addOwed(amount, against: account, on: date) : await state.setValue(-amount, of: entry.id, on: date)
            }
        }
    }

    private var loanMenu: some View {
        Menu(loan.map { "Loan: " + state.label(for: $0) } ?? "Add its loan") {
            ForEach(state.snapshot.accounts.filter { $0.kind == .loan && !$0.isEnteredByHand && $0.currency.caseInsensitiveCompare(account.currency) == .orderedSame }) { item in
                Button(state.label(for: item)) { state.setLoan(item.id, of: account.id) }
            }
            if loan == nil { Button("Enter what’s owed…") { entry = Entry(id: account.id + "|owed", title: "Owed", amount: 0, date: state.reference, isDebt: true) } }
            else { Button("No loan") { state.setLoan(nil, of: account.id) } }
        }.fixedSize().accessibilityIdentifier("property-loan")
    }
}

private struct ValueForm: View {
    let title: String
    @State var amount: Decimal
    @State var date: Date
    let currency: String
    let step: Decimal
    /// A value before the first would leave a hole between them.
    let earliest: Date?
    let save: (Decimal, Date) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x3) {
                Text(title).font(.role(.bodyStrong))
                AmountStepper(label: title, value: amount, currency: currency, step: step, identifier: "property-amount", live: true) { amount = $0; return true }
            }
            HStack(spacing: Space.x3) {
                DatePicker("On", selection: $date, in: (earliest ?? .distantPast)...max(Date(), earliest ?? .distantPast), displayedComponents: .date).fixedSize().accessibilityIdentifier("property-date")
                Button("Save") {
                    saving = true
                    Task { if await save(amount, date) { dismiss() } else { saving = false } }
                }.buttonStyle(PulseAction(primary: true)).disabled(saving || amount == 0).accessibilityIdentifier("property-save-value")
            }
        }.padding(Space.x4)
    }
}

/// Each value held flat until the next one, because that is all anyone said about it.
private struct ValueChart: View {
    let worth: [AccountBalance]
    let owed: [AccountBalance]
    let through: Date
    let currency: String

    private struct Point: Identifiable { let id: String; let series: String; let date: Date; let amount: Decimal }

    private func points(_ values: [AccountBalance], _ series: String, sign: Decimal) -> [Point] {
        let points = values.map { Point(id: series + String($0.date.timeIntervalSinceReferenceDate), series: series, date: $0.date, amount: $0.amount * sign) }
        return points + (points.last.map { [Point(id: series + "now", series: series, date: max(through, $0.date), amount: $0.amount)] } ?? [])
    }

    private func value(_ values: [AccountBalance], at date: Date) -> Decimal? { values.last { $0.date <= date }?.amount }

    var body: some View {
        let lines = points(worth, "Worth", sign: 1) + points(owed, "Owed", sign: -1)
        let days = Set((worth + owed).map(\.date)).filter { day in day >= worth.first?.date ?? day }.sorted()
        Chart(lines) { point in
            LineMark(x: .value("Date", point.date), y: .value("Amount", amountValue(point.amount)), series: .value("Line", point.series))
                .interpolationMethod(.stepEnd).foregroundStyle(point.series == "Worth" ? Color.gain : Color.loss)
        }
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
            AxisGridLine().foregroundStyle(Color.rule)
            AxisValueLabel { if let number = value.as(Double.self) { Text(money(Decimal(number), currency)) } }
        } }
        .chartReadout(days.map { day in
            let held = value(worth, at: day), debt = value(owed, at: day)
            return ChartStop(x: day, title: day.formatted(date: .abbreviated, time: .omitted), lines: [
                held.map { .init(name: "Worth", value: money($0, currency, cents: true), color: .gain, y: amountValue($0)) },
                debt.map { .init(name: "Owed", value: money(-$0, currency, cents: true), color: .loss, y: amountValue(-$0)) }
            ].compactMap { $0 })
        })
        .frame(height: 140).wipesIn().accessibilityLabel("Values entered over time")
    }
}

struct AddPropertySheet: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var kind = PropertyBook.Kind.home
    @State private var name = "Home"
    @State private var worth: Decimal = 0
    @State private var owed: Decimal = 0
    @State var since = Calendar.current.startOfDay(for: Date())
    @State private var worthThen: Decimal = 0
    @State private var owedThen: Decimal = 0
    @State var loan = Self.none
    @State private var saving = false

    static let none = "", typed = "typed"
    private var isEarlier: Bool { !Calendar.current.isDateInToday(since) }
    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Every amount shown has to be entered: none is guessed.
    private var isComplete: Bool {
        !title.isEmpty && worth > 0 && (!isEarlier || worthThen > 0) && (loan != Self.typed || (owed > 0 && (!isEarlier || owedThen > 0)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x5) {
            HStack(spacing: Space.x3) {
                ForEach(PropertyBook.Kind.allCases) { option in
                    Button { choose(option) } label: {
                        VStack(spacing: Space.x2) {
                            Image(systemName: option.symbol).font(.role(.title))
                            Text(option.rawValue).font(.role(.body))
                        }
                        .foregroundStyle(kind == option ? Color.accent : Color.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 84)
                        .background(kind == option ? Color.accentWash : Color.well, in: RoundedRectangle(cornerRadius: Radius.element, style: .continuous))
                        .contentShape(Rectangle())
                    }.buttonStyle(.pressable).accessibilityAddTraits(kind == option ? .isSelected : []).accessibilityIdentifier("property-kind-" + option.symbol)
                }
            }
            TextField("Name", text: $name).accessibilityLabel("Name").textFieldStyle(.roundedBorder).accessibilityIdentifier("property-name")
            Grid(alignment: .leading, horizontalSpacing: Space.x5, verticalSpacing: Space.x4) {
                GridRow {
                    Text("Count it from")
                    HStack(spacing: Space.x1) {
                        DatePicker("Count it from", selection: $since, in: ...Date(), displayedComponents: .date).labelsHidden().accessibilityIdentifier("property-since")
                        InfoSign("Net worth includes it from this day on. Pick the day you got it to see it in your history.", about: "the first day")
                    }
                    if isEarlier { Text("Today").foregroundStyle(Color.textSecondary) }
                }
                GridRow {
                    Text("Worth")
                    if isEarlier { stepper("Worth then", $worthThen, "property-worth-then") }
                    stepper("Worth now", $worth, "property-worth")
                }
                GridRow {
                    Text("Loan")
                    Picker("Loan", selection: $loan) {
                        Text("None").tag(Self.none)
                        ForEach(state.snapshot.accounts.filter { $0.kind == .loan && !$0.isEnteredByHand && $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }) {
                            Text(state.label(for: $0)).tag($0.id)
                        }
                        Text("Enter what’s owed").tag(Self.typed)
                    }.labelsHidden().fixedSize().accessibilityIdentifier("property-loan-choice")
                }
                if loan == Self.typed {
                    GridRow {
                        Text("Owed")
                        if isEarlier { stepper("Owed then", $owedThen, "property-owed-then") }
                        stepper("Owed now", $owed, "property-owed")
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add", action: save).buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).disabled(!isComplete || saving).accessibilityIdentifier("property-save")
            }
        }.padding(Space.x6).frame(width: 560).background(PS.panel).tint(PS.accent)
    }

    private func stepper(_ label: String, _ value: Binding<Decimal>, _ id: String) -> some View {
        AmountStepper(label: label, value: value.wrappedValue, currency: state.currency, step: kind.step, identifier: id, live: true) { value.wrappedValue = $0; return true }
    }

    private func choose(_ next: PropertyBook.Kind) {
        if name.isEmpty || PropertyBook.Kind.allCases.contains(where: { $0.rawValue == name }) { name = next == .other ? "" : next.rawValue }
        kind = next
    }

    private func save() {
        saving = true
        let typed = loan == Self.typed
        var values = [PropertyValue(worth: worth, owed: typed ? owed : nil, date: Date())]
        if isEarlier { values.insert(PropertyValue(worth: worthThen, owed: typed ? owedThen : nil, date: since), at: 0) }
        Task {
            if await state.addProperty(kind, name: title, loan: typed || loan == Self.none ? nil : loan, values: values) { dismiss() } else { saving = false }
        }
    }
}
