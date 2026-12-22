import SwiftUI

// The shared pieces every screen is built from. Each one exists because a rule in
// DESIGN.md needs it in more than one place. Add a component only when a second
// screen needs the same thing; otherwise compose these.

/// A label above a value, a column head or a group name: caption size, sentence case, secondary.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.role(.caption)).foregroundStyle(.textSecondary)
    }
}

/// A small "i" that holds an explanation. It opens when the pointer rests on it, stays open after a
/// click, and VoiceOver reads the text without opening it. Facts, warnings and errors stay on the page.
struct InfoSign: View {
    let text: String
    let about: String
    @State private var open = false
    @State private var pinned = false
    @State private var over = false

    init(_ text: String, about: String) { self.text = text; self.about = about }

    var body: some View {
        Button { pinned.toggle(); open = pinned } label: {
            Image(systemName: open ? "info.circle.fill" : "info.circle").font(.system(size: 13, weight: .regular))
                .foregroundStyle(open ? Color.accent : Color.textSecondary)
                .frame(width: 22, height: 22).contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .onHover { over = $0; if !$0 && !pinned { open = false } }
        .task(id: over) {
            guard over, !open else { return }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            open = true
        }
        .popover(isPresented: Binding(get: { open }, set: { open = $0; if !$0 { pinned = false } }), arrowEdge: .bottom) {
            Text(text).font(.role(.body)).foregroundStyle(Color.text).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true).frame(width: 270, alignment: .leading)
                .padding(Space.x4).background(PS.panel.padding(-Space.x10))
        }
        .accessibilityLabel("About " + about).accessibilityHint(text)
    }
}

/// Names a section inside a screen, with trailing controls. `note` is a short fact shown under the
/// title; `info` explains the section and waits behind an `InfoSign`.
struct SectionHeader<Trailing: View>: View {
    let title: String
    var note: String?
    var info: String?
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, note: String? = nil, info: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title; self.note = note; self.info = info; self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x4) {
            VStack(alignment: .leading, spacing: Space.x1) {
                HStack(spacing: Space.x1) {
                    Text(title).font(PS.heading).foregroundStyle(PS.ink).accessibilityAddTraits(.isHeader)
                    if let info { InfoSign(info, about: title) }
                }
                if let note {
                    Text(note).font(.role(.body)).foregroundStyle(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            trailing()
        }
    }
}

/// A labelled figure. `lead` marks the one figure the screen is about; there is at most one.
/// `tint` colours a figure that is itself a change, such as net cash flow; `change` adds how
/// much the figure moved, under it.
struct Figure: View {
    let label: String
    let value: String
    var detail: String?
    var lead = false
    var tint: Color = .text
    var change: Change?
    var identifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Caption(label)
            MoneyFigure(value, lead ? .figureLead : .figure).foregroundStyle(tint)
            if let change { ChangeLabel(change) }
            if let detail {
                Text(detail).font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier ?? "")
    }
}

/// How much something moved over a period.
struct Change: Equatable {
    var amount: Decimal
    /// The move as a fraction of where it started: 0.058 for 5.8%.
    var fraction: Decimal?
    /// "this month", "vs October".
    var period: String?
    var currency = "USD"
    /// False for spending and debt, where an increase is the bad direction.
    var risingIsGood = true
}

/// "▲ $2,650 (5.8%) this month": a triangle, the amount, the percent and the period, in
/// `gain` or `loss` by what the move means. The triangle says the direction without the
/// colour, and VoiceOver hears "up" or "down". In a narrow space the percent goes first,
/// then the period moves to its own line.
struct ChangeLabel: View {
    let change: Change
    /// Drops the period, then the percent, instead of wrapping. Hover and VoiceOver still give both.
    var oneLine = false
    init(_ change: Change, oneLine: Bool = false) { self.change = change; self.oneLine = oneLine }

    private var amountText: String { money(abs(change.amount), change.currency) }
    private var percentText: String? {
        change.fraction.map { abs($0).formatted(.percent.precision(.fractionLength(1))) }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(percent: true, period: true)
            line(percent: false, period: true)
            if oneLine {
                line(percent: true, period: false)
                line(percent: false, period: false)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    line(percent: true, period: false)
                    if let period = change.period {
                        Text(period).font(.role(.caption)).foregroundStyle(.textSecondary)
                    }
                }
            }
        }
        .help(oneLine ? change.period ?? "" : "")
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(spoken)
    }

    private func line(percent: Bool, period: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x1) {
            if change.amount != 0 {
                Image(systemName: change.amount > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                    .font(.system(size: 8))
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            }
            Text(change.amount == 0 ? "No change"
                 : [amountText, percent ? percentText.map { "(" + $0 + ")" } : nil].compactMap { $0 }.joined(separator: " "))
                .font(.role(.amountStrong))
            if period, let text = change.period {
                Text(text).font(.role(.body)).foregroundStyle(.textSecondary)
            }
        }
        .foregroundStyle(Color.change(change.amount, risingIsGood: change.risingIsGood))
        .lineLimit(1)
        .fixedSize()
    }

    private var spoken: String {
        let direction = change.amount > 0 ? "Up" : change.amount < 0 ? "Down" : "No change"
        return [direction == "No change" ? direction : direction + " " + amountText,
                percentText, change.period].compactMap { $0 }.joined(separator: ", ")
    }
}

/// One month's figure on a quiet card: its name, the amount, how it moved and a small trend.
/// A screen shows a few of these side by side; `lead` marks the one the screen is about.
struct StatCard: View {
    let label: String
    let value: String
    var tint: Color = .text
    var change: Change?
    /// Shown when there is nothing to compare with.
    var note: String?
    /// What the figure counts, shown on hover and read by VoiceOver.
    var explanation: String?
    /// Oldest first, ending at the figure's own month. `nil` is a month with no data.
    var trend: [Decimal?] = []
    var trendTint: Color = .accent
    var trendCrossesZero = false
    var lead = false
    var identifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Caption(label)
            MoneyFigure(value, lead ? .figureLead : .title).foregroundStyle(tint)
            // One line, kept even when empty, so figures and trends line up across a row of cards.
            Group {
                if let change { ChangeLabel(change, oneLine: true) }
                else { Text(note ?? " ").font(.role(.body)).foregroundStyle(.textSecondary).lineLimit(1) }
            }.frame(height: 18, alignment: .leading)
            Spacer(minLength: Space.x2)
            if trend.compactMap({ $0 }).count > 1 {
                Sparkline(points: trend, tint: trendTint, showsZero: trendCrossesZero).frame(height: 44)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(StatSurface(lead: lead))
        .help(explanation ?? "")
        .accessibilityElement(children: .combine)
        .accessibilityHint(explanation ?? "")
        .accessibilityIdentifier(identifier ?? "")
    }
}

/// The figure a screen is about sits on the lead panel; the ones beside it on white.
private struct StatSurface: ViewModifier {
    let lead: Bool
    func body(content: Content) -> some View {
        if lead { content.leadSurface(inset: Space.x5) } else { content.padding(Space.x5).cardSurface() }
    }
}

/// A trend drawn small: a line with a flat, faint fill under it and a dot on the last month.
/// Months with no data break the line rather than being drawn as zero.
struct Sparkline: View {
    let points: [Decimal?]
    var tint: Color = .accent
    /// Draw a dotted zero line and keep zero in range, for a figure that can go negative.
    var showsZero = false

    var body: some View {
        Canvas { context, size in
            let values = points.compactMap { $0 }.map(amountValue)
            guard points.count > 1, var low = values.min(), var high = values.max() else { return }
            if showsZero { low = min(low, 0); high = max(high, 0) }
            let inset: CGFloat = 3
            func position(_ index: Int, _ value: Double) -> CGPoint {
                let fraction = high > low ? (value - low) / (high - low) : 0.5
                return CGPoint(x: inset + CGFloat(index) / CGFloat(points.count - 1) * (size.width - inset * 2),
                               y: inset + (1 - fraction) * (size.height - inset * 2))
            }
            if showsZero, low < 0 {
                let y = position(0, 0).y
                var zero = Path()
                zero.move(to: CGPoint(x: 0, y: y)); zero.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(zero, with: .color(.ruleStrong), style: StrokeStyle(lineWidth: Metrics.hairline, dash: [2, 3]))
            }
            var segments: [[CGPoint]] = [[]]
            for (index, point) in points.enumerated() {
                if let point { segments[segments.count - 1].append(position(index, amountValue(point))) }
                else if !segments[segments.count - 1].isEmpty { segments.append([]) }
            }
            let floor = showsZero ? position(0, 0).y : size.height
            // A month with no neighbour has no line to join; it is still a reading, so it shows as a dot.
            for segment in segments where segment.count == 1 {
                context.fill(Path(ellipseIn: CGRect(x: segment[0].x - 1.5, y: segment[0].y - 1.5, width: 3, height: 3)), with: .color(tint))
            }
            for segment in segments where segment.count > 1 {
                var line = Path()
                line.addLines(segment)
                var area = line
                area.addLine(to: CGPoint(x: segment.last!.x, y: floor))
                area.addLine(to: CGPoint(x: segment.first!.x, y: floor))
                area.closeSubpath()
                let top = segment.map(\.y).min() ?? 0
                context.fill(area, with: .linearGradient(.init(colors: [tint.opacity(0.28), tint.opacity(0.02)]),
                                                         startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: max(top + 1, floor))))
                context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let last = points.last, let last {
                let end = position(points.count - 1, amountValue(last))
                context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)), with: .color(tint))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A category's symbol cut out of a solid tile in its colour. The same square
/// marks the category in a ledger row, a cash-flow band and a budget line.
struct CategoryIcon: View {
    let category: String
    var size: CGFloat = 20

    var body: some View {
        let tint = Color.category(category)
        Image(systemName: CategoryStyle.symbol(for: category))
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.canvas)
            .frame(width: size, height: size)
            .background(tint, in: RoundedRectangle(cornerRadius: size * 0.29, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A category's name led by its icon.
struct CategoryLabel: View {
    let category: String
    var body: some View {
        HStack(spacing: Space.x2) {
            CategoryIcon(category: category)
            Text(category).lineLimit(1)
        }
    }
}

/// The trailing mark on a row that opens somewhere else. The whole row is the target;
/// the chevron only says so. Never on link text, which reads as a link by its colour.
struct RowDisclosure: View {
    var body: some View {
        Image(systemName: "chevron.forward").font(.role(.caption)).foregroundStyle(.textTertiary)
            .accessibilityHidden(true)
    }
}

/// A hairline between rows or sections.
struct Rule: View {
    var axis: Axis = .horizontal
    @Environment(\.onLead) private var onLead
    var body: some View {
        Rectangle().fill(onLead ? PS.leadRule : Color.rule)
            .frame(width: axis == .vertical ? Metrics.hairline : nil, height: axis == .horizontal ? Metrics.hairline : nil)
            .accessibilityHidden(true)
    }
}

/// Progress from zero toward a limit or a goal. Its colour comes from the caller: a budget passes
/// the colour of its pace status (green, amber, red), a goal passes `gain`. A meter that passes its limit fills and
/// turns `attention`, and the words beside it say by how much; colour is never the only signal.
/// `marker` draws today's position: where spending would be if it ran exactly to the limit.
struct Meter: View {
    /// Spent or saved so far, as a fraction of the limit or goal. Above 1 is over.
    let fraction: Double
    var tint: Color = .accent
    /// True when going past the limit is bad (a budget), false when it is good (a goal).
    var overIsAttention = true
    /// The fraction of the period that has passed, while it is still running.
    var marker: Double?

    private var isOver: Bool { fraction > 1 }

    @Environment(\.onLead) private var onLead

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Radius.inner).fill(onLead ? PS.leadRule : Color.dataContext.opacity(0.6))
                    .frame(height: 8)
                RoundedRectangle(cornerRadius: Radius.inner)
                    .fill(isOver && overIsAttention ? Color.attention : tint)
                    .frame(width: proxy.size.width * min(max(fraction, 0), 1), height: 8)
                    .motion(.value, value: fraction)
                if let marker, marker < 1 {
                    // A hairline taller than the bar, with a gap of canvas either side so it reads on any fill.
                    Rectangle().fill(.text)
                        .frame(width: 1.5, height: 12)
                        .background(Rectangle().fill(.canvas).frame(width: 4.5, height: 12))
                        .offset(x: proxy.size.width * min(max(marker, 0), 1) - 0.75)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}

/// A state that needs action, or one that is settled, said in words with a symbol.
/// No decorative dots: the symbol names the state.
struct StatusLabel: View {
    enum Kind { case attention, positive }
    let text: String
    let kind: Kind

    init(_ text: String, _ kind: Kind) { self.text = text; self.kind = kind }

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: kind == .attention ? "exclamationmark.circle" : "checkmark.circle")
        }
        .font(.role(.caption))
        .foregroundStyle(kind == .attention ? Color.attention : Color.positive)
    }
}

/// A self-contained region set apart from the canvas by a quiet fill, never a border and a shadow.
/// Use it for a widget or a hard boundary. Records are rows, not wells.
struct Panel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content().pulseTile()
    }
}

/// The head of every screen: its name, a line under it, and its controls on the right.
struct ScreenHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Text(title).font(PS.title).foregroundStyle(PS.ink).accessibilityAddTraits(.isHeader)
            if let subtitle { PulseNote(subtitle) }
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.x3) {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: Space.x3)
                trailing().fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: Space.x3) { heading; trailing() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The month half of `PeriodControl`: back, a menu of months with records, forward.
struct MonthStepper: View {
    @Binding var month: Date
    /// Months that can be chosen, newest first.
    let months: [Date]
    let latest: Date
    var identifier = "month"

    private var calendar: Calendar { .current }
    private func start(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }

    var body: some View {
        HStack(spacing: Space.x1) {
            step(-1)
            Menu {
                ForEach(months.filter { $0 <= start(latest) }, id: \.self) { date in
                    Button(date.formatted(.dateTime.month(.wide).year())) { month = date }
                }
            } label: {
                Label(start(month).formatted(.dateTime.month(.wide).year()), systemImage: "calendar").font(.role(.body))
            }
            .fixedSize()
            .accessibilityLabel("Select month").accessibilityValue(start(month).formatted(.dateTime.month(.wide).year()))
            .accessibilityIdentifier(identifier)
            step(1)
        }
    }

    private func step(_ offset: Int) -> some View {
        let next = calendar.date(byAdding: .month, value: offset, to: start(month)) ?? month
        let earliest = months.last ?? start(month)
        return Button { month = next } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .font(.role(.body)).frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).foregroundStyle(.text)
        .disabled(next < earliest || next > start(latest))
        .accessibilityLabel(offset < 0 ? "Previous month" : "Next month")
        .accessibilityIdentifier(offset < 0 ? "month-previous" : "month-next")
    }
}

/// An amount changed in place: nudge it a step, or type it exactly. It saves on Return, on a nudge, or when the field loses focus.
struct AmountStepper: View {
    let label: String
    let value: Decimal
    let currency: String
    var step: Decimal = 5
    /// Whether none at all is a valid amount.
    var allowsZero = false
    let identifier: String
    /// In a sheet with its own Save button: keeps each amount as it is typed, and zero while there is none.
    var live = false
    /// Whether the amount was kept.
    let save: (Decimal) -> Bool
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 0) {
            nudge("minus", -step)
            HStack(spacing: Space.half) {
                Text(money(0, currency).replacingOccurrences(of: "0", with: "")).foregroundStyle(PS.secondary).accessibilityHidden(true)
                TextField(label, text: $text).accessibilityLabel(label)
                    .textFieldStyle(.plain).labelsHidden().fixedSize().focused($typing).onSubmit(commit)
                    .accessibilityLabel(label + ", " + currency).accessibilityIdentifier(identifier)
            }
            .font(.role(.amountStrong)).frame(minWidth: 72).contentShape(Rectangle()).onTapGesture { typing = true }
            nudge("plus", step)
        }
        .background(PS.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.element, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.element, style: .continuous).strokeBorder(PS.ink.opacity(0.12)))
        .onAppear { reset() }
        .onChange(of: value) { if !(live && typing) { reset() } }
        .onChange(of: text) { if live, typing { _ = save(max(0, parsedMoney(text, currency: currency) ?? 0)) } }
        .onChange(of: typing) { if !typing { commit() } }
    }

    private func nudge(_ symbol: String, _ change: Decimal) -> some View {
        Button { typing = false; let next = max(0, value + change); if accepts(next) { _ = save(next) } } label: {
            Image(systemName: symbol).frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.pressable).foregroundStyle(PS.accent).disabled(value + change <= 0 && !(allowsZero && change < 0 && value > 0))
        .accessibilityLabel((change < 0 ? "Lower " : "Raise ") + label.lowercased() + " by " + money(abs(change), currency))
        .accessibilityIdentifier(identifier + (change < 0 ? "-lower" : "-raise"))
    }

    private func accepts(_ amount: Decimal) -> Bool { amount > 0 || allowsZero && amount == 0 }
    private func reset() { text = NSDecimalNumber(decimal: value).stringValue }
    private func commit() {
        guard let amount = parsedMoney(text, currency: currency), accepts(amount) else { reset(); return }
        if amount != value, !save(amount) { reset() }
    }
}

/// One assumption a projection rests on: its name, its value and a slider to change it.
struct AssumptionSlider: View {
    let label: String
    let value: Decimal
    let range: ClosedRange<Double>
    let step: Double
    let identifier: String
    let words: (Decimal) -> String
    let change: (Decimal) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(label).foregroundStyle(Color.textSecondary)
                Spacer(minLength: Space.x2)
                Text(words(value)).font(.role(.amountStrong))
            }.accessibilityHidden(true)
            Slider(value: Binding(get: { min(max(amountValue(value), range.lowerBound), range.upperBound) }, set: { next in
                // Whole steps, counted rather than added up, so 3.1 stays 3.1.
                let count = Int((next / step).rounded()), exact = Decimal(count) * Decimal(string: String(step))!
                if exact != value { change(exact) }
            }), in: range)
            .labelsHidden().controlSize(.small)
            .accessibilityLabel(label).accessibilityValue(words(value)).accessibilityIdentifier(identifier)
            .accessibilityAdjustableAction { direction in
                let next = value + Decimal(string: String(step))! * (direction == .increment ? 1 : -1)
                if range.contains(amountValue(next)) { change(next) }
            }
        }
    }
}

/// The handle on a chart that can be dragged.
struct ChartKnob: View {
    var tint: Color = .accent
    var active = false
    var body: some View {
        Circle().fill(PS.bright).overlay(Circle().strokeBorder(tint, lineWidth: 4))
            .frame(width: 18, height: 18)
            .background(Circle().fill(tint.opacity(active ? 0.35 : 0.18)).frame(width: active ? 38 : 30, height: active ? 38 : 30))
            .frame(width: 40, height: 40).contentShape(Circle())
    }
}
