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
                Text(title).font(PS.heading).foregroundStyle(PS.ink).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                Text(detail).font(PS.note).foregroundStyle(PS.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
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

/// One thing that needs a look: who it is, why in a few words, the amount and what to do about it.
/// The full explanation waits behind an `InfoSign`.
struct AttentionRow<Actions: View>: View {
    let kind: String
    let title: String
    var brief: String?
    var info: String?
    var amount: String?
    var urgent = false
    var category: String?
    var symbol: String
    @ViewBuilder var actions: () -> Actions

    init(_ kind: String, title: String, brief: String? = nil, info: String? = nil, amount: String? = nil, urgent: Bool = false,
         category: String? = nil, symbol: String = "bell.fill", @ViewBuilder actions: @escaping () -> Actions) {
        self.kind = kind; self.title = title; self.brief = brief; self.info = info; self.amount = amount; self.urgent = urgent
        self.category = category; self.symbol = symbol; self.actions = actions
    }

    var body: some View {
        HStack(alignment: .center, spacing: Space.x3) {
            if let category { CategoryIcon(category: category, size: 34) }
            else {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(urgent ? Color.attention : Color.accent)
                    .frame(width: 34, height: 34).background(PS.tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.x1) {
                    Text(title).font(.role(.bodyStrong)).fixedSize(horizontal: false, vertical: true)
                    if let info { InfoSign(info, about: title) }
                }
                // Beside its reason when there is room, above it when there isn't.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.x2) { label; reason.lineLimit(1) }
                    VStack(alignment: .leading, spacing: 2) { label; reason.fixedSize(horizontal: false, vertical: true) }
                }.font(.role(.caption))
            }
            Spacer(minLength: Space.x2)
            if let amount { Text(amount).font(.role(.amountStrong)).fixedSize() }
            HStack(spacing: Space.x2) { actions() }.controlSize(.small).fixedSize()
        }
        .padding(.vertical, Space.x3)
        .accessibilityElement(children: .contain)
    }

    private var label: some View {
        HStack(spacing: Space.x1) {
            if urgent { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).accessibilityHidden(true) }
            Text(kind).fontWeight(.semibold)
        }.foregroundStyle(urgent ? Color.attention : Color.textSecondary).lineLimit(1)
    }

    @ViewBuilder private var reason: some View {
        if let brief { Text(brief).foregroundStyle(Color.textSecondary) }
    }
}

/// Dismiss, and beside it the gentler and firmer choices: come back later, or never flag this again.
struct AlertChoices: View {
    let mute: String
    let dismiss: () -> Void
    let snooze: (Int) -> Void
    let silence: () -> Void

    var body: some View {
        Button("Dismiss", action: dismiss).accessibilityIdentifier("alert-dismiss")
        Menu {
            Button("Remind me tomorrow") { snooze(1) }
            Button("Remind me in a week") { snooze(7) }
            Divider()
            Button("Stop alerts for " + mute, action: silence)
        } label: { Image(systemName: "ellipsis").frame(width: 16, height: 14) }
            .menuIndicator(.hidden).fixedSize()
            .help("Remind me later, or stop alerts like this").accessibilityLabel("More choices").accessibilityIdentifier("alert-more")
    }
}

/// What was just decided, with Undo, at the foot of the window. It leaves on its own unless the pointer is on it.
struct DecisionToast: View {
    let state: AppState
    @State private var over = false

    var body: some View {
        ZStack {
            if let action = state.recentDecision {
                HStack(spacing: Space.x3) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.positive).accessibilityHidden(true)
                    Text(action.summary).font(.role(.body)).lineLimit(1)
                    Button("Undo") { state.undo(action); state.recentDecision = nil }
                        .buttonStyle(TextLink()).font(.role(.bodyStrong)).accessibilityIdentifier("decision-undo")
                }
                .padding(.horizontal, Space.x4).frame(height: 40)
                .background(PS.panel, in: Capsule()).overlay(Capsule().strokeBorder(PS.ink.opacity(0.12)))
                .shadow(color: PS.lift.opacity(0.22), radius: 16, y: 6)
                .onHover { over = $0 }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: [state.decisionCount, over ? 1 : 0]) {
                    guard !over else { return }
                    do { try await Task.sleep(for: .seconds(7)) } catch { return }
                    state.recentDecision = nil
                }
            }
        }
        .padding(.bottom, Space.x5)
        .motion(.disclosure, value: state.decisionCount).motion(.disclosure, value: state.recentDecision == nil)
    }
}
