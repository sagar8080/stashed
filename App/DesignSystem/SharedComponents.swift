import FinanceCore
import SwiftUI

// The pieces every screen uses to name an account, say what is missing, say what a figure
// covers, choose a period and raise a problem. Their rules are in DESIGN.md.

/// An account as one row names it: type symbol, name, bank and last four digits.
struct AccountLabel: View {
    let account: FinancialAccount
    let digits: String?
    /// Added after the bank, such as the account's type.
    var detail: String?

    init(_ account: FinancialAccount, digits: String?, detail: String? = nil) {
        self.account = account; self.digits = digits; self.detail = detail
    }

    private var supporting: String {
        let bank = account.name.localizedCaseInsensitiveContains(account.institution) ? "" : account.institution
        return [bank, digits.map { account.name.contains($0) ? "" : "ending " + $0 } ?? "", detail ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: Space.x3) {
            Image(systemName: account.kind.ledgerSymbol).font(.role(.heading))
                .foregroundStyle(Color.textSecondary).frame(width: 27).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(account.name).font(.role(.bodyStrong)).lineLimit(1)
                if !supporting.isEmpty { Caption(supporting) }
            }
        }.accessibilityElement(children: .combine)
    }
}

/// What belongs in an empty region, what is missing, and the one action that fills it. `extra` can also
/// hold a preview drawn from the person's own records.
struct EmptyMessage<Extra: View>: View {
    let symbol: String
    let title: String
    let detail: String
    /// A place to begin, for the first screen of an area. It takes the symbol's place.
    var scene: Scenery?
    @ViewBuilder var extra: () -> Extra

    init(symbol: String, title: String, detail: String, scene: Scenery? = nil, @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
        self.symbol = symbol; self.title = title; self.detail = detail; self.scene = scene; self.extra = extra
    }

    var body: some View {
        VStack(spacing: Space.x4) {
            if let scene {
                SceneryView(scene: scene).frame(height: 220).clipShape(RoundedRectangle(cornerRadius: Radius.container, style: .continuous))
                    .padding(.bottom, Space.x2)
            }
            VStack(spacing: Space.x2) {
                if scene == nil { Image(systemName: symbol).pulseSymbol().accessibilityHidden(true) }
                Text(title).font(PS.heading).foregroundStyle(PS.ink).multilineTextAlignment(.center)
                Text(detail).font(PS.note).foregroundStyle(PS.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }.accessibilityElement(children: .combine)
            extra()
        }.frame(maxWidth: .infinity).padding(.top, scene == nil ? Space.x8 : 0).padding(.bottom, scene == nil ? Space.x8 : Space.x4)
    }
}

/// Which accounts and dates a figure includes, and what it leaves out.
struct CoverageNote: View {
    let text: String
    /// True when something is left out that would change the figure.
    var incomplete = false

    init(_ text: String, incomplete: Bool = false) { self.text = text; self.incomplete = incomplete }

    /// "2 of 3 accounts, Jan 4 – Dec 15, 2026. Left out: Savings."
    init(accounts: Int, of total: Int, from: Date?, through: Date?, leftOut: [String] = []) {
        var parts = [accounts == total ? AppState.count(total, "account") : "\(accounts) of \(AppState.count(total, "account"))"]
        if let from, let through {
            let style = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
            parts.append(Calendar.current.isDate(from, inSameDayAs: through) ? from.formatted(style) : from.formatted(style) + " – " + through.formatted(style))
        }
        text = parts.joined(separator: ", ") + (leftOut.isEmpty ? "" : ". Left out: " + ListFormatter.localizedString(byJoining: leftOut) + ".")
        incomplete = accounts < total || !leftOut.isEmpty
    }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: incomplete ? "circle.lefthalf.filled" : "checkmark.circle").accessibilityHidden(true)
        }
        .font(.role(.caption)).foregroundStyle(Color.textSecondary)
        .accessibilityLabel((incomplete ? "Partly covered. " : "") + text)
    }
}

/// The period a screen shows: a month, or all time where the screen offers it.
struct PeriodControl: View {
    @Binding var month: Date
    let months: [Date]
    let latest: Date
    var allTime: Binding<Bool>?
    var identifier = "month"

    var body: some View {
        HStack(spacing: Space.x3) {
            if allTime?.wrappedValue != true {
                MonthStepper(month: $month, months: months, latest: latest, identifier: identifier)
            }
            if let allTime {
                Picker("Period", selection: allTime) {
                    Text("All time").tag(true)
                    Text("Month").tag(false)
                }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("period")
            }
        }
    }
}

/// One thing that needs a look: its kind, what happened, why it matters, and what to do about it.
struct AttentionRow<Actions: View>: View {
    let kind: String
    let title: String
    var detail: String?
    var amount: String?
    var urgent = false
    @ViewBuilder var actions: () -> Actions

    init(_ kind: String, title: String, detail: String? = nil, amount: String? = nil, urgent: Bool = false, @ViewBuilder actions: @escaping () -> Actions) {
        self.kind = kind; self.title = title; self.detail = detail; self.amount = amount; self.urgent = urgent; self.actions = actions
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.x3) {
            HStack(spacing: Space.x1) {
                if urgent { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).accessibilityHidden(true) }
                Text(kind)
            }
            .font(.role(.bodyStrong)).foregroundStyle(urgent ? Color.attention : Color.textSecondary)
            .frame(width: 96, alignment: .leading)
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(title).font(.role(.bodyStrong)).fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(.role(.caption)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Space.x2)
            if let amount { Text(amount).font(.role(.amount)) }
            actions().controlSize(.small)
        }
        .padding(.vertical, Space.x3)
        .accessibilityElement(children: .contain)
    }
}
