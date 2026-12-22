import FinanceCore
import FinanceIntelligence
import SwiftUI

/// What each card still gives back and until when, as a checklist: one click marks a credit used.
struct CardCreditsView: View {
    let state: AppState
    let cards: [CardPreference]
    let credits: [CardCredits]
    /// Opens a card's terms, to add its fee date or account.
    let edit: (CardPreference) -> Void
    @State private var sheet: CreditSheet?

    private var groups: [(card: CardPreference, credits: CardCredits)] {
        cards.compactMap { card in
            guard let item = credits.first(where: { $0.card == card.id.uuidString }) else { return nil }
            return item.statuses.isEmpty && item.offers.isEmpty && state.feature(CardCreditBook.self)[card].bonus == nil ? nil : (card, item)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Credits", info: "What each issuer’s page stated on \(CardCatalog.creditsCheckedOn().formatted(date: .abbreviated, time: .omitted)). Click the circle when you use one. A statement credit that names it is counted for you.\n\nWhat you used in the last 12 months counts toward the card’s fee.") {
                Menu("Add") { ForEach(cards) { card in Menu(card.name) { additions(card) } } }.fixedSize().accessibilityIdentifier("credit-add")
            }
            if groups.isEmpty {
                Text("None of your cards lists a credit. Add one if yours has it, or a welcome bonus you’re working toward.").font(.role(.body)).foregroundStyle(Color.textSecondary)
            }
            ForEach(groups, id: \.card.id) { group in
                Rule()
                CreditGroup(state: state, card: group.card, credits: group.credits, edit: { edit(group.card) }, editBonus: { sheet = .bonus(group.card) })
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("card-credits-list")
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .credit(let card): NewCreditSheet(state: state, card: card)
            case .bonus(let card): WelcomeBonusSheet(state: state, card: card)
            }
        }
    }

    @ViewBuilder private func additions(_ card: CardPreference) -> some View {
        let record = state.feature(CardCreditBook.self)[card]
        ForEach(CardCreditBook.catalog(card).filter { record.removed.contains($0.id) }) { credit in
            Button("Put back \(credit.name), \(money(credit.amount, state.currency, cents: true)) \(credit.resets.phrase)") {
                state.updateCredits(of: card) { $0.removed.remove(credit.id) }
            }
        }
        Button("Credit…") { sheet = .credit(card) }
        if record.bonus == nil { Button("Welcome bonus…") { sheet = .bonus(card) } }
    }
}

private enum CreditSheet: Identifiable {
    case credit(CardPreference), bonus(CardPreference)
    var id: String {
        switch self {
        case .credit(let card): "credit" + card.id.uuidString
        case .bonus(let card): "bonus" + card.id.uuidString
        }
    }
}

extension CardCredit.Reset {
    var phrase: String {
        switch self {
        case .month: "a month"
        case .quarter: "a quarter"
        case .half: "every half year"
        case .year, .yearly: "a year"
        case .cardYear: "a card year"
        }
    }
}

private func shortDay(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }

/// One card: its welcome bonus, the credits with something left, the ones used up, and statement credits to place.
private struct CreditGroup: View {
    let state: AppState
    let card: CardPreference
    let credits: CardCredits
    let edit: () -> Void
    let editBonus: () -> Void

    private var issuer: String {
        CardCatalog.template(card.program?.catalogID)?.issuer ?? state.snapshot.accounts.first { $0.id == card.accountID }?.institution ?? card.name
    }

    var body: some View {
        let open = credits.statuses.filter { $0.left > 0 }, used = credits.statuses.filter { $0.left == 0 }
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x3) {
                CardArt(issuer: issuer, width: 40)
                Text(card.name).font(.role(.bodyStrong)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.x3)
                if !credits.statuses.isEmpty {
                    Text(open.isEmpty ? "All used" : amount(open.reduce(0) { $0 + $1.left }) + " left now").font(.role(.amountStrong))
                        .foregroundStyle(open.isEmpty ? Color.textSecondary : Color.text)
                }
            }.accessibilityElement(children: .combine)
            if let bonus = credits.bonus { BonusRow(state: state, card: card, bonus: bonus, edit: editBonus) }
            else if state.feature(CardCreditBook.self)[card].bonus != nil {
                HStack {
                    Caption("Link this card to its account to follow its welcome bonus.")
                    Button("Link", action: edit).buttonStyle(TextLink()).accessibilityIdentifier("bonus-link")
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: Space.x8, alignment: .top)], alignment: .leading, spacing: Space.x1) {
                ForEach(open + used) { CreditRow(state: state, card: card, status: $0, addFeeDate: edit) }
            }
            ForEach(credits.offers) { offer($0) }
        }
    }

    private func amount(_ value: Decimal) -> String { money(value, state.currency, cents: true) }

    private func offer(_ offer: CardCredits.Offer) -> some View {
        AttentionRow("From the statement", title: offer.candidates.count == 1 ? "Is this your \(offer.candidates[0].name) credit?" : "Which credit is this?",
                     brief: "\(offer.row.merchant), \(shortDay(offer.row.date))", amount: amount(offer.row.amount), symbol: "questionmark") {
            if offer.candidates.count == 1 {
                Button("Yes") { place(offer, offer.candidates[0].id) }.accessibilityIdentifier("credit-offer-yes")
            } else {
                Menu("Choose") { ForEach(offer.candidates) { credit in Button(credit.name) { place(offer, credit.id) } } }.fixedSize()
                    .accessibilityIdentifier("credit-offer-choose")
            }
            Button(offer.candidates.count == 1 ? "No" : "None") { place(offer, "") }.accessibilityIdentifier("credit-offer-no")
        }
    }

    private func place(_ offer: CardCredits.Offer, _ credit: String) { state.updateCredits(of: card) { $0.placed[offer.id] = credit } }
}

/// A credit as a line of the checklist. The circle fills as it is used.
private struct CreditRow: View {
    let state: AppState
    let card: CardPreference
    let status: CardCredits.Status
    let addFeeDate: () -> Void
    @State private var marking = false

    private var credit: CardCredit { status.credit }
    private var isUsed: Bool { status.left == 0 }
    private func amount(_ value: Decimal) -> String { money(value, state.currency, cents: true) }

    var body: some View {
        HStack(alignment: .center, spacing: Space.x3) {
            Button { mark(isUsed ? 0 : status.amount) } label: {
                CreditDial(share: amountValue(status.used / status.amount))
                    .frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget).contentShape(Circle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(isUsed ? "Mark \(credit.name) as not used" : "Mark \(credit.name) as used").accessibilityIdentifier("credit-use-" + credit.id)
            VStack(alignment: .leading, spacing: Space.half) {
                HStack(spacing: Space.x1) {
                    Text(credit.name).font(.role(.bodyStrong)).foregroundStyle(isUsed ? Color.textSecondary : Color.text)
                    if !credit.covers.isEmpty { InfoSign(details, about: credit.name) }
                }
                Caption(when)
            }
            Spacer(minLength: Space.x2)
            Button { marking = true } label: {
                Text(amount(isUsed ? status.amount : status.left)).font(.role(.amountStrong)).foregroundStyle(isUsed ? Color.textSecondary : Color.text)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable).disabled(isUsed)
            .accessibilityLabel("\(amount(status.left)) left on \(credit.name). Mark part of it used").accessibilityIdentifier("credit-part-" + credit.id)
            .popover(isPresented: $marking, arrowEdge: .bottom) { part }
            Menu {
                if !isUsed { Button("Used part of it…") { marking = true } }
                if status.used > 0 { Button("Not used") { mark(0) } }
                if !status.rows.isEmpty {
                    Button("Show statement credits") { state.openLedger(selection: LedgerSelection(label: credit.name + " credits", rows: status.rows), allTime: true) }
                }
                if credit.resets == .cardYear, card.program?.feeDue == nil { Button("Add the fee date…", action: addFeeDate) }
                Divider()
                Button("Take off the list") { state.updateCredits(of: card) { $0.remove(credit) } }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More for " + credit.name).accessibilityIdentifier("credit-more-" + credit.id)
        }
        .frame(minHeight: 48)
        .accessibilityElement(children: .contain)
    }

    private var when: String {
        let used = status.used > 0 && !isUsed ? "\(amount(status.used)) of \(amount(status.amount)) used, " : ""
        guard let last = status.lastDay else {
            let text = credit.resets == .cardYear ? "each card year" : "once a year"
            return isUsed ? "Used, " + text : used.isEmpty ? text.prefix(1).uppercased() + text.dropFirst() : used + text
        }
        if isUsed {
            let next = Calendar.current.date(byAdding: .day, value: 1, to: last) ?? last
            return credit.through.map { $0 <= last } == true ? "Used" : "Used, back " + (status.isRough ? "~" : "") + shortDay(next)
        }
        // A card year turns around the fee date, so its last day is an estimate.
        return (used.isEmpty ? "Until " : used + "until ") + (status.isRough ? "~" : "") + shortDay(last)
    }

    private var details: String {
        var text = [credit.covers, "\(amount(credit.amount)) \(credit.resets.phrase)."]
        if credit.resets == .yearly { text.append("The issuer’s page doesn’t say when the year starts again, so this counts the last 12 months.") }
        if credit.resets == .cardYear { text.append(status.lastDay == nil ? "Add the card’s fee date to see when it ends." : "It ends around the card’s fee date.") }
        if let through = credit.through { text.append("Offered through \(through.formatted(date: .abbreviated, time: .omitted)).") }
        return text.joined(separator: " ")
    }

    private var part: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Text("Used so far").font(.role(.bodyStrong))
            AmountStepper(label: "Used of " + credit.name, value: status.used, currency: state.currency, identifier: "credit-amount") { mark(min($0, status.amount)) }
            Caption("Of \(amount(status.amount))")
        }.padding(Space.x4)
    }

    @discardableResult private func mark(_ used: Decimal) -> Bool {
        state.updateCredits(of: card) { record in
            record.mark(credit, used: used, today: state.reference, anniversary: card.program?.feeDue)
            // Saying it wasn't used also says these statement credits were something else.
            if used == 0 { for row in status.rows { record.placed[row.ledgerKey.rowKey] = "" } }
        }
    }
}

/// A circle that fills with what was used and turns into a tick when nothing is left.
private struct CreditDial: View {
    let share: Double

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color.accent.opacity(0.35), lineWidth: 1.5)
            Circle().trim(from: 0, to: min(1, max(0, share))).rotation(.degrees(-90)).stroke(Color.accent, lineWidth: 3).padding(Space.half)
            Circle().fill(Color.accent).scaleEffect(share >= 1 ? 1 : 0)
            Image(systemName: "checkmark").imageScale(.small).fontWeight(.semibold).foregroundStyle(PS.bright).opacity(share >= 1 ? 1 : 0)
        }
        .frame(width: 24, height: 24).motion(.state, value: share)
    }
}

/// How far a card is toward its welcome bonus.
private struct BonusRow: View {
    let state: AppState
    let card: CardPreference
    let bonus: CardCredits.Bonus
    let edit: () -> Void

    private func amount(_ value: Decimal) -> String { money(value, state.currency, cents: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack(spacing: Space.x2) {
                Text("Welcome bonus").font(.role(.bodyStrong))
                InfoSign("Counts purchases posted from \(shortDay(bonus.terms.opened)), less refunds. Fees, interest, payments and transfers don’t count. The issuer’s own count decides.", about: "the welcome bonus")
                switch bonus.state {
                case .reached: StatusLabel("Reached", .positive)
                case .missed: StatusLabel("Ended \(shortDay(bonus.terms.ends))", .attention)
                case .open: if bonus.isAtRisk { StatusLabel("Behind", .attention) }
                }
                Spacer(minLength: Space.x2)
                Text(amount(bonus.terms.worth)).font(.role(.amountStrong))
                Menu {
                    Button("Change…", action: edit)
                    Button("Take off the list") { state.updateCredits(of: card) { $0.bonus = nil } }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for the welcome bonus").accessibilityIdentifier("bonus-more")
            }
            Meter(fraction: amountValue(bonus.spent / bonus.terms.spend), tint: bonus.isAtRisk ? .caution : .accent, overIsAttention: false)
            HStack(alignment: .firstTextBaseline) {
                Button {
                    state.openLedger(selection: LedgerSelection(label: card.name + " toward its bonus", rows: bonus.rows), allTime: true)
                } label: {
                    HStack(spacing: Space.x1) { Caption("\(amount(bonus.spent)) of \(amount(bonus.terms.spend))"); RowDisclosure() }.contentShape(Rectangle())
                }.buttonStyle(.row).disabled(bonus.rows.isEmpty).accessibilityIdentifier("bonus-purchases")
                Spacer(minLength: Space.x2)
                if bonus.state == .open {
                    Caption("\(amount(bonus.perDay)) a day for \(bonus.daysLeft) day\(bonus.daysLeft == 1 ? "" : "s"), until \(shortDay(bonus.terms.ends))")
                }
            }
        }
        .padding(.vertical, Space.x2)
        .accessibilityElement(children: .contain).accessibilityIdentifier("card-bonus-progress")
    }
}

/// A credit the issuer's list doesn't have.
struct NewCreditSheet: View {
    let state: AppState
    let card: CardPreference
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var amount: Decimal = 0
    @State private var resets = CardCredit.Reset.month

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x5) {
            Text("Credit on \(card.name)").font(.role(.heading))
            TextField("What it’s for, such as Dining", text: $name).accessibilityLabel("What it’s for").textFieldStyle(.roundedBorder).accessibilityIdentifier("credit-name")
            HStack(spacing: Space.x3) {
                AmountStepper(label: "Credit", value: amount, currency: state.currency, step: 10, identifier: "credit-new-amount", live: true) { amount = $0; return true }
                Picker("Starts again", selection: $resets) {
                    Text("Each month").tag(CardCredit.Reset.month)
                    Text("Each quarter").tag(CardCredit.Reset.quarter)
                    Text("Each half year").tag(CardCredit.Reset.half)
                    Text("Each calendar year").tag(CardCredit.Reset.year)
                    Text("Each card year").tag(CardCredit.Reset.cardYear)
                }.labelsHidden().fixedSize().accessibilityIdentifier("credit-resets")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if state.updateCredits(of: card, { $0.own.append(CardCredit(name: title, amount: amount, resets: resets, names: [title])) }) { dismiss() }
                }.buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).disabled(amount == 0 || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("credit-save")
            }
        }.padding(Space.x6).frame(width: 440).background(PS.panel).tint(PS.accent)
    }
}

struct WelcomeBonusSheet: View {
    let state: AppState
    let card: CardPreference
    @Environment(\.dismiss) private var dismiss
    @State private var spend: Decimal = 0
    @State private var worth: Decimal = 0
    @State private var opened = Date()
    @State private var ends = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x5) {
            Text("Welcome bonus on \(card.name)").font(.role(.heading))
            Grid(alignment: .leading, horizontalSpacing: Space.x5, verticalSpacing: Space.x4) {
                GridRow {
                    Text("Spend")
                    AmountStepper(label: "Amount to spend", value: spend, currency: state.currency, step: 500, identifier: "bonus-spend", live: true) { spend = $0; return true }
                }
                GridRow {
                    Text("Between")
                    HStack(spacing: Space.x2) {
                        DatePicker("From", selection: $opened, displayedComponents: .date).labelsHidden().accessibilityIdentifier("bonus-opened")
                        Text("and").foregroundStyle(Color.textSecondary).fixedSize()
                        DatePicker("Through", selection: $ends, in: opened..., displayedComponents: .date).labelsHidden().accessibilityIdentifier("bonus-ends")
                    }
                }
                GridRow {
                    Text("Worth to you")
                    AmountStepper(label: "What the bonus is worth", value: worth, currency: state.currency, step: 50, identifier: "bonus-worth", live: true) { worth = $0; return true }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if state.updateCredits(of: card, { $0.bonus = WelcomeBonus(spend: spend, worth: worth, opened: opened, ends: ends) }) { dismiss() }
                }.buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).disabled(spend == 0 || worth == 0).accessibilityIdentifier("bonus-save")
            }
        }
        .padding(Space.x6).frame(width: 520).background(PS.panel).tint(PS.accent)
        .onAppear {
            if let saved = state.feature(CardCreditBook.self)[card].bonus { (spend, worth, opened, ends) = (saved.spend, saved.worth, saved.opened, saved.ends); return }
            // A card opened lately: its first record is the best guess at the day it was opened.
            let calendar = Calendar.current, recent = calendar.date(byAdding: .month, value: -6, to: state.reference) ?? state.reference
            let first = state.snapshot.transactions.filter { $0.accountID == card.accountID }.map(\.date).min()
            opened = first.flatMap { $0 > recent ? $0 : nil } ?? state.reference
            ends = max(state.reference, calendar.date(byAdding: .month, value: 3, to: opened) ?? opened)
        }
    }
}
