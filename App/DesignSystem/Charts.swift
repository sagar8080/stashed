import Charts
import FinanceCore
import SwiftUI

// Shared charts. The rules they follow are in DESIGN.md § Data visualisation: colour by meaning,
// bars from zero on one axis, a second cue besides colour, and a caption in words beside every chart.

/// An amount for an axis or a bar end: `$2.4M`, `$48K`, `$1.2K`, `$850`.
func axisMoney(_ value: Decimal, _ currency: String = "USD") -> String {
    let size = abs(amountValue(value))
    guard size >= 1000 else { return money(value, currency, cents: false) }
    let symbol = money(0, currency).replacingOccurrences(of: "0", with: "")
    // From 999.5 thousand up, whole thousands would round to a million.
    let millions = size >= 999_500, scaled = size / (millions ? 1_000_000 : 1000)
    let text = scaled >= 100 || scaled == scaled.rounded() ? String(format: "%.0f", scaled) : String(format: "%.1f", scaled)
    return (value < 0 ? minusSign : "") + symbol + text + (millions ? "M" : "K")
}

// MARK: Pace

/// Spending building up through a month against the month before, and against a limit when there is one.
/// The line for this month is solid, last month's is dashed, and the limit is a labelled rule.
struct PaceChart: View {
    let pace: SpendingPace
    var currency = "USD"
    /// The monthly limit, before anything carried in.
    var limit: Decimal?
    /// What earlier months left for this one, or took from it. The line is drawn at the limit with this added.
    var carried: Decimal = 0
    /// What the line is called. Something other than a limit while none has been set.
    var limitName = "Limit"
    var tint: Color = .accent
    var height: CGFloat = 180
    /// When set, the limit line can be dragged; the new amount arrives on release. Returns whether it was kept.
    var onLimit: ((Decimal) -> Bool)?
    /// The limit under the pointer, and the scale it was picked up on, which must not move while dragging.
    @State private var draft: Decimal?
    @State private var held: Double?

    /// Drags settle on multiples of 5; an exact amount can be typed beside the chart.
    static let step: Decimal = 5

    private struct Point: Identifiable { let id: Int; let day: Int; let amount: Double }
    private func points(_ values: [Decimal]) -> [Point] {
        [Point(id: 0, day: 0, amount: 0)] + values.enumerated().map { Point(id: $0.offset + 1, day: $0.offset + 1, amount: amountValue($0.element)) }
    }

    /// Each day's running total in both months.
    private func stops(_ current: [Point], _ previous: [Point]) -> [ChartStop<Int>] {
        let name = pace.month.formatted(.dateTime.month(.wide))
        let before = (Calendar.current.date(byAdding: .month, value: -1, to: pace.month) ?? pace.month).formatted(.dateTime.month(.wide))
        return (1..<max(2, current.count, previous.count)).map { day in
            ChartStop(x: day, title: "Through day \(day)", lines:
                (current.indices.contains(day) ? [.init(name: name, value: money(pace.current[day - 1], currency, cents: true), color: tint, y: current[day].amount)] : [])
                + (previous.indices.contains(day) ? [.init(name: before, value: money(pace.previous[day - 1], currency, cents: true), color: .dataNeutral, y: previous[day].amount)] : []))
        }
    }

    var body: some View {
        let current = points(pace.current), previous = points(pace.previous)
        // What there is to spend, which is the limit alone when nothing is carried in.
        let limit = (draft ?? self.limit).map { $0 + carried }
        let over = limit.map { pace.spent > $0 } ?? false
        let amounts = (current + previous).map(\.amount) + [amountValue((self.limit ?? 0) + carried)]
        let low = min(0, amounts.min() ?? 0), high = held ?? max(1, amounts.max() ?? 1) * (onLimit == nil ? 1.12 : 1.35)
        VStack(alignment: .leading, spacing: Space.x2) {
            Chart {
                ForEach(previous) { point in
                    LineMark(x: .value("Day", point.day), y: .value("Spent", point.amount), series: .value("Month", "Last month"))
                        .foregroundStyle(Color.dataNeutral).lineStyle(StrokeStyle(lineWidth: 1.5, lineJoin: .round, dash: [4, 4]))
                }
                ForEach(current) { point in
                    AreaMark(x: .value("Day", point.day), y: .value("Spent", point.amount))
                        .foregroundStyle((over ? Color.attention : tint).fade)
                }
                ForEach(current) { point in
                    LineMark(x: .value("Day", point.day), y: .value("Spent", point.amount), series: .value("Month", "This month"))
                        .foregroundStyle(over ? Color.attention : tint).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
                if let limit, limit > 0 || carried != 0 {
                    RuleMark(y: .value("Limit", amountValue(limit)))
                        .foregroundStyle(onLimit == nil ? Color.ruleStrong : Color.text)
                        .lineStyle(StrokeStyle(lineWidth: onLimit == nil ? 1 : 1.5, dash: onLimit == nil ? [2, 4] : []))
                        .annotation(position: .top, alignment: .leading, spacing: Space.x1,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            Text((carried == 0 ? limitName : "To spend") + ", " + money(limit, currency) + (draft == nil ? "" : pace.spent > limit
                                ? ", " + money(pace.spent - limit, currency) + " over" : ", " + money(limit - pace.spent, currency) + " left"))
                                .font(.role(draft == nil ? .caption : .bodyStrong)).foregroundStyle(draft == nil ? Color.textSecondary : Color.text)
                        }
                }
                if let last = current.last, last.day > 0 {
                    PointMark(x: .value("Day", last.day), y: .value("Spent", last.amount))
                        .foregroundStyle(over ? Color.attention : tint).symbolSize(50)
                        .annotation(position: last.day > pace.daysInMonth * 3 / 4 ? .topLeading : .topTrailing, spacing: Space.x1,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            // Beside a limit that can be dragged the handle needs the room, and the amount is written next to the chart.
                            if onLimit == nil { Text(money(pace.spent, currency)).font(.role(.bodyStrong)).foregroundStyle(over ? Color.attention : Color.text) }
                        }
                }
            }
            .chartXScale(domain: 0...max(1, pace.daysInMonth, pace.previous.count))
            .chartYScale(domain: low...high)
            .chartOverlay { proxy in if onLimit != nil, let limit { knob(proxy, limit: limit, high: high) } }
            .chartXAxis {
                AxisMarks(values: [1, 8, 15, 22, pace.daysInMonth].filter { $0 <= pace.daysInMonth }) { value in
                    AxisGridLine().foregroundStyle(Color.rule)
                    AxisValueLabel { if let day = value.as(Int.self) { Text(String(day)).foregroundStyle(Color.textSecondary) } }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(value.as(Double.self) == 0 ? Color.ruleStrong : Color.rule)
                    AxisValueLabel {
                        if let amount = value.as(Double.self) { Text(axisMoney(Decimal(amount), currency)).foregroundStyle(Color.textSecondary) }
                    }
                }
            }
            .chartLegend(.hidden)
            .chartPlotStyle { $0.wipesIn() }
            .chartReadout(stops(current, previous))
            .motion(.value, value: pace.month)
            .frame(height: height)
            .accessibilityHidden(true)

            HStack(spacing: Space.x4) {
                ChartKey(pace.month.formatted(.dateTime.month(.wide))) { Rectangle().fill(over ? Color.attention : tint).frame(width: 18, height: 2.5) }
                if !pace.previous.isEmpty {
                    ChartKey((Calendar.current.date(byAdding: .month, value: -1, to: pace.month) ?? pace.month).formatted(.dateTime.month(.wide))) {
                        HStack(spacing: 3) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(Color.dataNeutral).frame(width: 4, height: 1.5) } }
                    }
                }
                if onLimit != nil { Spacer(minLength: 0); Caption("Drag the line to change the limit") }
            }.accessibilityHidden(true)
        }
        .onChange(of: self.limit) { draft = nil; held = nil }
    }

    private func knob(_ proxy: ChartProxy, limit: Decimal, high: Double) -> some View {
        GeometryReader { geometry in
            if let anchor = proxy.plotFrame, let y = proxy.position(forY: amountValue(limit)) {
                let plot = geometry[anchor]
                ChartKnob(tint: pace.spent > limit ? .attention : tint, active: draft != nil)
                    .position(x: plot.maxX - 14, y: plot.minY + y)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("pace")).onChanged { drag in
                        guard let value: Double = proxy.value(atY: min(max(drag.location.y, plot.minY), plot.maxY) - plot.minY), value.isFinite else { return }
                        held = high
                        draft = max(Self.step, Decimal(Int(((value - amountValue(carried)) / amountValue(Self.step)).rounded())) * Self.step)
                    }.onEnded { _ in
                        if let next = draft, next != self.limit, onLimit?(next) == true { return }
                        draft = nil; held = nil
                    })
                    .pointerStyle(.rowResize)
            }
        }.coordinateSpace(.named("pace"))
    }
}

/// One entry of a chart's key: a swatch drawn the way the mark is drawn, and its name.
struct ChartKey<Swatch: View>: View {
    let text: String
    @ViewBuilder var swatch: () -> Swatch
    init(_ text: String, @ViewBuilder swatch: @escaping () -> Swatch) {
        self.text = text
        self.swatch = swatch
    }
    var body: some View { HStack(spacing: Space.x2) { swatch(); Caption(text) } }
}

// MARK: Budgets

/// One budget as a ring that fills with what is spent. Past its room it is a different shape, not only another colour:
/// the ring closes and a second arc runs around the outside for the part that is over.
struct BudgetRing: View {
    let symbol: String
    /// Spent as a share of the month's room. Past 1 is over.
    let fraction: Double
    var tint: Color = .accent
    /// How much of the month has passed, while it is still running.
    var marker: Double?
    var size: CGFloat = 76

    private var over: Bool { fraction > 1 }
    private var width: CGFloat { size * 0.11 }

    var body: some View {
        // The track sits inside the frame by the room the outer arc needs, so a ring keeps its size when it goes over.
        let inset = width * 1.35
        ZStack {
            Circle().inset(by: inset).stroke(PS.ink.opacity(0.1), lineWidth: width)
            Circle().inset(by: inset).trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(over ? Color.attention : tint, style: StrokeStyle(lineWidth: width, lineCap: over || fraction <= 0 ? .butt : .round))
                .rotationEffect(.degrees(-90)).motion(.value, value: fraction)
            if over {
                Circle().inset(by: width * 0.3).trim(from: 0, to: min(fraction - 1, 1))
                    .stroke(Color.attention, style: StrokeStyle(lineWidth: width * 0.42, lineCap: .round))
                    .rotationEffect(.degrees(-90)).motion(.value, value: fraction)
            }
            if let marker, marker < 1 {
                // The same tick as on a bar: a hairline across the ring with a gap either side.
                Capsule().fill(Color.text).frame(width: 2, height: width + 6)
                    .background(Capsule().fill(PS.panel).frame(width: 5, height: width + 6))
                    .offset(y: inset - size / 2).rotationEffect(.degrees(360 * marker))
            }
            Image(systemName: over ? "exclamationmark" : symbol).font(.system(size: size * 0.24, weight: .semibold))
                .foregroundStyle(over ? Color.attention : tint)
        }
        .frame(width: size, height: size).sweepsIn().accessibilityHidden(true)
    }
}

/// A ring with its name and what is left written out below, read as one sentence.
struct BudgetRingTile: View {
    let name: String
    let symbol: String
    let left: Decimal
    let room: Decimal
    let spent: Decimal
    let fraction: Double
    let status: BudgetStatus
    let activity: BudgetActivity
    let currency: String
    var tint: Color
    var size: CGFloat = 76

    init(_ standing: BudgetStanding, currency: String, size: CGFloat = 76) {
        name = standing.budget.category
        symbol = CategoryStyle.symbol(for: standing.budget.category)
        (left, room, spent, fraction, status) = (standing.left, standing.room, standing.activity.spent, standing.fraction, standing.status)
        activity = standing.activity
        self.currency = currency
        self.size = size
        tint = .category(standing.budget.category)
    }

    /// The one-number budget.
    init(flexible: BudgetActivity, limit: Decimal, currency: String, size: CGFloat = 76) {
        name = "Flexible"
        symbol = "circle.grid.2x2.fill"
        (left, room, spent) = (limit - flexible.spent, limit, flexible.spent)
        fraction = limit > 0 ? amountValue(flexible.spent / limit) : 0
        status = flexible.status(limit: limit)
        activity = flexible
        self.currency = currency
        self.size = size
        tint = .accent
    }

    var body: some View {
        VStack(spacing: Space.x2) {
            BudgetRing(symbol: symbol, fraction: fraction, tint: tint, marker: activity.finished ? nil : activity.elapsedFraction, size: size)
            VStack(spacing: Space.half) {
                Text(name).font(.role(.body)).foregroundStyle(Color.textSecondary).lineLimit(1)
                Text(money(abs(left), currency) + (left < 0 ? " over" : " left")).font(.role(.amountStrong))
                    .foregroundStyle(left < 0 ? Color.attention : Color.text).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage).accessibilityLabel(words)
    }

    /// "Groceries, $88 left. $612 of $700 spent. On track, 10 days left."
    private var words: String {
        let state = switch status {
        case .onTrack: "On track"
        case .aheadOfPace(let over): "Estimated about " + money(over, currency) + " over by month end"
        case .over: "Over its limit"
        case .finishedUnder: "Ended under its limit"
        }
        return name + ", " + money(abs(left), currency) + (left < 0 ? " over. " : " left. ") + money(spent, currency) + " of " + money(room, currency)
            + " spent. " + state + (activity.finished ? "." : activity.daysLeft == 0 ? ", last day of the month." : ", " + AppState.count(activity.daysLeft, "day") + " left.")
    }
}

// MARK: Shares

/// One part of a whole in a `ShareBar`.
struct ShareSegment: Identifiable, Equatable {
    let name: String
    let amount: Decimal
    let color: Color
    var symbol: String?
    /// What tells two segments apart when their names match, such as an account's id.
    var key: String?
    var id: String { key ?? name }
}

/// A whole split into its parts along one bar, each part named beneath with its amount and share.
/// Parts can be chosen; the chosen one stays at full strength while the others step back.
struct ShareBar: View {
    let segments: [ShareSegment]
    var currency = "USD"
    var selected: String?
    var columns = 3
    var height: CGFloat = 22
    var onSelect: ((String) -> Void)?

    private var total: Decimal { segments.reduce(0) { $0 + max(0, $1.amount) } }

    private func legendRow(_ segment: ShareSegment, percent: Int) -> some View {
        let label: String = segment.name + ", " + money(segment.amount, currency) + ", " + String(percent) + " percent"
        return Button { onSelect?(segment.id) } label: {
            HStack(spacing: Space.x2) {
                RoundedRectangle(cornerRadius: 2).fill(segment.color).frame(width: 10, height: 10)
                Text(segment.name).font(.role(.body)).lineLimit(1)
                Spacer(minLength: Space.x1)
                Text(money(segment.amount, currency)).font(.role(.amount)).monospacedDigit()
                Text(String(percent) + "%").font(.role(.caption)).monospacedDigit()
                    .foregroundStyle(Color.textSecondary).frame(minWidth: 30, alignment: .trailing)
            }
            .opacity(selected == nil || selected == segment.id ? 1 : 0.45)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable).allowsHitTesting(onSelect != nil)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected == segment.id ? .isSelected : [])
    }

    var body: some View {
        let total = total
        VStack(alignment: .leading, spacing: Space.x3) {
            GeometryReader { proxy in
                let gaps = CGFloat(max(0, segments.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(segments) { segment in
                        let share = total > 0 ? amountValue(max(0, segment.amount) / total) : 0
                        RoundedRectangle(cornerRadius: Radius.inner).fill(segment.color)
                            .opacity(selected == nil || selected == segment.id ? 1 : 0.3)
                            .frame(width: max(2, (proxy.size.width - gaps) * share))
                            .onTapGesture { onSelect?(segment.id) }
                    }
                }
                .motion(.value, value: segments).motion(.state, value: selected)
            }
            .frame(height: height).wipesIn()
            .accessibilityHidden(true)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.x4, alignment: .leading), count: columns),
                      alignment: .leading, spacing: Space.x2) {
                let percents = Shares.wholePercents(segments.map(\.amount))
                ForEach(segments.indices, id: \.self) { index in
                    legendRow(segments[index], percent: index < percents.count ? percents[index] : 0)
                }
            }
        }
    }
}

// MARK: Small multiples

/// One category across a run of months: a bar a month, the latest at full strength, with the usual level ruled across.
struct TrendTile: View {
    let trend: CategoryTrend
    var currency = "USD"
    var action: (() -> Void)?

    var body: some View {
        let tint = Color.category(trend.category)
        let change = trend.change, usual = trend.usual
        Button { action?() } label: {
            VStack(alignment: .leading, spacing: Space.x2) {
                HStack(spacing: Space.x2) {
                    CategoryIcon(category: trend.category)
                    Text(trend.category).font(.role(.bodyStrong)).lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                    Text(trend.hasCurrentRecords ? money(trend.latest, currency) : "—").font(.role(.figure)).monospacedDigit()
                        .lineLimit(1).fixedSize()
                    if !trend.hasCurrentRecords {
                        Caption("No records")
                    } else if !trend.hasUsual {
                        Caption("No comparison")
                    } else if abs(change) >= max(1, abs(usual) / 20) {
                        Label(money(abs(change), currency) + (change > 0 ? " more" : " less"),
                              systemImage: change > 0 ? "arrow.up.right" : "arrow.down.right")
                            .font(.role(.caption)).foregroundStyle(change > 0 ? Color.attention : Color.gain).labelStyle(.titleAndIcon)
                    } else {
                        Caption("As usual")
                    }
                }
                Canvas { context, size in
                    drawMonths(in: &context, size: size, tint: tint)
                }
                .frame(height: 44)
                .accessibilityHidden(true)
            }
            .padding(Space.x4).frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.row).allowsHitTesting(action != nil)
        .accessibilityRemoveTraits(action == nil ? .isButton : [])
        .accessibilityLabel(trend.category + (trend.hasCurrentRecords ? ", " + money(trend.latest, currency) + " this month" : ", no records this month")
                            + (trend.hasUsual ? ", usually " + money(usual, currency) : ""))
    }

    private func drawMonths(in context: inout GraphicsContext, size: CGSize, tint: Color) {
        let values = trend.months.map { CGFloat(amountValue($0)) }
        let reference = CGFloat(amountValue(trend.usual))
        let top: CGFloat = max(0, reference, values.max() ?? 0)
        let bottom: CGFloat = min(0, reference, values.min() ?? 0)
        guard top > bottom else { return }
        let scale = size.height / (top - bottom)
        let baseline = top * scale
        let gap: CGFloat = Space.x1
        let count = CGFloat(max(1, values.count))
        let room: CGFloat = size.width - gap * (count - 1)
        let width: CGFloat = max(0, room / count)
        for (index, value) in values.enumerated() {
            let x = CGFloat(index) * (width + gap)
            guard trend.recorded.indices.contains(index), trend.recorded[index] else {
                let rect = CGRect(x: x, y: size.height / 2, width: width, height: Metrics.hairline)
                context.fill(Path(rect), with: .color(.ruleStrong))
                continue
            }
            let rect = CGRect(x: x, y: baseline - max(0, value * scale), width: width, height: abs(value * scale))
            context.fill(Path(roundedRect: rect, cornerRadius: Space.half), with: .color(tint.opacity(index == values.count - 1 ? 1 : 0.4)))
        }
        if bottom < 0 {
            context.fill(Path(CGRect(x: 0, y: baseline, width: size.width, height: Metrics.hairline)), with: .color(.ruleStrong))
        }
        if trend.hasUsual {
            let y = baseline - reference * scale
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(line, with: .color(.textSecondary), style: StrokeStyle(lineWidth: Metrics.hairline, dash: [2, 3]))
        }
    }
}

// MARK: Ranked bars

/// One row of a `RankBars` chart.
struct RankItem: Identifiable {
    let name: String
    let amount: Decimal
    var color: Color = .accent
    var detail: String?
    var symbolCategory: String?
    var id: String { name }
}

/// Amounts ranked on one shared baseline, each bar labelled with its name on the left and its amount at its end.
struct RankBars: View {
    let items: [RankItem]
    var currency = "USD"
    var labelWidth: CGFloat = 160
    var action: ((RankItem) -> Void)?

    var body: some View {
        let top = items.map(\.amount).max() ?? 0
        VStack(alignment: .leading, spacing: Space.x2) {
            ForEach(items) { item in
                Button { action?(item) } label: {
                    HStack(spacing: Space.x3) {
                        HStack(spacing: Space.x2) {
                            if let category = item.symbolCategory { CategoryIcon(category: category) }
                            VStack(alignment: .leading, spacing: 0) {
                                Text(item.name).font(.role(.body)).lineLimit(1)
                                if let detail = item.detail { Text(detail).font(.role(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1) }
                            }
                        }.frame(width: labelWidth, alignment: .leading)
                        GeometryReader { proxy in
                            let fraction = top > 0 ? amountValue(max(0, item.amount) / top) : 0
                            HStack(spacing: Space.x2) {
                                RoundedRectangle(cornerRadius: Radius.inner).fill(item.color)
                                    .frame(width: max(2, (proxy.size.width - 64) * fraction))
                                    .growsIn().motion(.value, value: fraction)
                                Text(money(item.amount, currency)).font(.role(.amount)).monospacedDigit().fixedSize()
                            }.frame(maxHeight: .infinity, alignment: .leading)
                        }.frame(height: 18)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.row).allowsHitTesting(action != nil)
                .accessibilityRemoveTraits(action == nil ? .isButton : [])
                .accessibilityLabel(item.name + ", " + money(item.amount, currency) + (item.detail.map { ", " + $0 } ?? ""))
            }
        }
    }
}

// MARK: Days of the week

/// Average spending on each day of the week as columns from zero, the heaviest day at full strength.
struct WeekdayColumns: View {
    let days: [WeekdaySpending]
    var currency = "USD"
    var height: CGFloat = 120

    var body: some View {
        let top = days.map(\.average).max() ?? 0
        let high = CGFloat(amountValue(max(0, top)))
        let low = CGFloat(amountValue(min(0, days.map(\.average).min() ?? 0)))
        let scale = (height - 40) / max(0.0001, high - low)
        let symbols = Calendar.current.shortWeekdaySymbols
        HStack(alignment: .bottom, spacing: Space.x2) {
            ForEach(days) { day in
                let value = CGFloat(amountValue(day.average)) * scale
                VStack(spacing: Space.x1) {
                    Text(money(day.average, currency)).font(.role(.caption)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(day.average == top ? Color.text : Color.textSecondary)
                    RoundedRectangle(cornerRadius: Radius.inner)
                        .fill(Color.accent.opacity(day.average == top ? 1 : 0.45))
                        .frame(height: abs(value)).growsIn(from: value >= 0 ? .bottom : .top)
                        .offset(y: high * scale - max(0, value))
                        .frame(height: height - 40, alignment: .top)
                        .overlay(alignment: .top) { Rule().offset(y: high * scale) }
                    Text(symbols.indices.contains(day.weekday - 1) ? symbols[day.weekday - 1] : "").font(.role(.caption))
                        .foregroundStyle(Color.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
                .accessibilityLabel((Calendar.current.weekdaySymbols.indices.contains(day.weekday - 1) ? Calendar.current.weekdaySymbols[day.weekday - 1] : "")
                                    + ", about " + money(day.average, currency))
            }
        }
        .frame(height: height, alignment: .bottom)
    }
}

// MARK: Heatmap

/// A month as a calendar, each day shaded by what was spent on it. Days still to come are outlined.
struct SpendHeatmap: View {
    /// Spending on each day so far, index 0 being day 1.
    let daily: [Decimal]
    let month: Date
    var currency = "USD"
    var cell: CGFloat = 30
    var onSelect: ((Date) -> Void)?

    private var calendar: Calendar { .current }

    var body: some View {
        let first = calendar.dateInterval(of: .month, for: month)?.start ?? month
        let offset = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let length = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let top = max(0, daily.max() ?? 0)
        let symbols = calendar.veryShortWeekdaySymbols
        let ordered = (0..<7).map { symbols[($0 + calendar.firstWeekday - 1) % 7] }
        VStack(alignment: .leading, spacing: Space.x2) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(ordered.indices, id: \.self) { index in Caption(ordered[index]).frame(maxWidth: .infinity).id("head-\(index)") }
                ForEach(0..<offset, id: \.self) { blank in Color.clear.frame(height: cell).id("blank-\(blank)") }
                ForEach(Array(1...max(1, length)).map { "day-\($0)" }, id: \.self) { key in
                    let day = Int(key.dropFirst(4)) ?? 1
                    let amount = daily.indices.contains(day - 1) ? daily[day - 1] : nil
                    let date = calendar.date(byAdding: .day, value: day - 1, to: first) ?? first
                    dayButton(day, date: date, amount: amount, top: top)
                }
            }
            HStack(spacing: Space.x2) {
                Caption("Less")
                ForEach([0.18, 0.4, 0.6, 0.8, 1.0], id: \.self) { step in
                    RoundedRectangle(cornerRadius: 2).fill(Color.accent.opacity(step)).frame(width: 12, height: 12)
                }
                Caption("More, up to " + money(top, currency))
                if daily.contains(where: { $0 < 0 }) {
                    Image(systemName: "arrow.uturn.backward")
                    Caption("Net refund")
                }
            }.accessibilityHidden(true)
        }
    }

    private func dayButton(_ number: Int, date: Date, amount: Decimal?, top: Decimal) -> some View {
        let net = amount ?? 0
        let strength = top > 0 && net > 0 ? 0.18 + 0.82 * amountValue(net / top).squareRoot() : 0
        let fill = net < 0 ? Color.gainWash : strength > 0 ? Color.accent.opacity(strength) : Color.dataContext.opacity(0.35)
        let detail = amount == nil ? "Outside recorded period" : money(abs(net), currency) + (net < 0 ? " net refund" : " net spending")
        return Button { onSelect?(date) } label: {
            ZStack {
                if amount == nil {
                    RoundedRectangle(cornerRadius: Radius.inner).strokeBorder(Color.rule, lineWidth: Metrics.hairline)
                } else {
                    RoundedRectangle(cornerRadius: Radius.inner).fill(fill)
                }
                HStack(spacing: Space.half) {
                    if net < 0 { Image(systemName: "arrow.uturn.backward").imageScale(.small) }
                    Text(String(number)).monospacedDigit()
                }
                .font(.role(.caption))
                .foregroundStyle(net < 0 ? Color.gain : strength > 0.6 ? Color.onAccent : Color.text)
            }
            .frame(height: max(cell, Metrics.minimumTarget))
            .contentShape(Rectangle())
        }
        .buttonStyle(.row).disabled(amount == nil || onSelect == nil)
        .help(detail)
        .accessibilityLabel(date.formatted(.dateTime.month(.wide).day()) + ", " + detail)
        .accessibilityIdentifier("spend-day-\(number)")
    }

}

// MARK: Diverging bars

/// One row of a `DivergingBars` chart: how far something sits from its usual level.
struct Divergence: Identifiable {
    let name: String
    let change: Decimal
    var detail: String?
    var id: String { name }
}

/// Changes either side of a centre line: more than usual runs right in `attention`, less runs left in `gain`.
/// The side, the sign and the words carry the direction as well as the colour.
struct DivergingBars: View {
    let items: [Divergence]
    /// What the changes are measured from: "usual", or a month's name.
    var basis = "usual"
    var currency = "USD"
    var labelWidth: CGFloat = 150
    var action: ((Divergence) -> Void)?

    var body: some View {
        let top = items.map { abs($0.change) }.max() ?? 0
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth + Space.x3, height: 1)
                Caption("Less than " + basis).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, Space.x2)
                Caption("More than " + basis).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, Space.x2)
            }.accessibilityHidden(true)
            ForEach(items) { item in
                Button { action?(item) } label: {
                    HStack(spacing: Space.x3) {
                        HStack(spacing: Space.x2) {
                            CategoryIcon(category: item.name)
                            Text(item.name).font(.role(.body)).lineLimit(1)
                        }.frame(width: labelWidth, alignment: .leading)
                        GeometryReader { proxy in
                            let half = proxy.size.width / 2
                            let length = top > 0 ? max(2, (half - 70) * amountValue(abs(item.change) / top)) : 0
                            let more = item.change > 0
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.ruleStrong).frame(width: 1).offset(x: half)
                                RoundedRectangle(cornerRadius: Radius.inner).fill(more ? Color.attention : Color.gain)
                                    .frame(width: length, height: 14).growsIn(from: more ? .leading : .trailing)
                                    .offset(x: more ? half + 1 : half - length)
                                Text(signedMoney(item.change, currency)).font(.role(.amount)).monospacedDigit().fixedSize()
                                    .foregroundStyle(more ? Color.attention : Color.gain)
                                    .frame(width: 64, alignment: more ? .leading : .trailing)
                                    .offset(x: more ? half + length + 6 : half - length - 70)
                            }.frame(maxHeight: .infinity)
                        }.frame(height: 20)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.row).allowsHitTesting(action != nil)
                .accessibilityRemoveTraits(action == nil ? .isButton : [])
                .accessibilityLabel(item.name + ", " + money(abs(item.change), currency) + (item.change > 0 ? " more than usual" : " less than usual"))
            }
        }
    }
}

// MARK: Waterfall

/// One step of a `WaterfallChart`.
struct WaterfallStep: Identifiable {
    enum Kind { case start, down, up, end }
    let name: String
    let amount: Decimal
    let kind: Kind
    var color: Color = .accent
    var id: String { name }
}

/// Income stepping down through what it was spent on to what is left. Each spending bar hangs from where the last ended.
struct WaterfallChart: View {
    let steps: [WaterfallStep]
    var currency = "USD"
    var height: CGFloat = 220

    private struct Bar: Identifiable { let id: String; let low: Double; let high: Double; let step: WaterfallStep }

    private var bars: [Bar] {
        var level = 0.0, result: [Bar] = []
        for step in steps {
            let value = amountValue(step.amount)
            switch step.kind {
            case .start: level = value; result.append(Bar(id: step.name, low: 0, high: value, step: step))
            case .down: result.append(Bar(id: step.name, low: level - value, high: level, step: step)); level -= value
            case .up: result.append(Bar(id: step.name, low: level, high: level + value, step: step)); level += value
            case .end: result.append(Bar(id: step.name, low: min(0, value), high: max(0, value), step: step))
            }
        }
        return result
    }

    var body: some View {
        let bars = bars
        Chart {
            ForEach(bars) { bar in
                BarMark(x: .value("Step", bar.step.name), yStart: .value("From", bar.low), yEnd: .value("To", bar.high), width: .ratio(0.72))
                    .foregroundStyle(bar.step.color)
                    .cornerRadius(Radius.inner)
                    .annotation(position: .top, spacing: 2) {
                        Text((bar.step.kind == .down ? minusSign : bar.step.kind == .up ? "+" : "") + money(bar.step.amount, currency))
                            .font(.role(.caption)).monospacedDigit()
                            .foregroundStyle(bar.step.kind == .down ? Color.textSecondary : Color.text)
                    }
            }
            RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.ruleStrong).lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartXScale(domain: steps.map(\.name))
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel { if let name = value.as(String.self) { Text(name).font(.role(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1) } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Color.rule)
                AxisValueLabel { if let amount = value.as(Double.self) { Text(axisMoney(Decimal(amount), currency)).foregroundStyle(Color.textSecondary) } }
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { $0.risesIn(columns: steps.count) }
        .motion(.value, value: steps.map(\.amount))
        .frame(height: height)
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
        .accessibilityLabel(steps.map { $0.name + " " + money($0.amount, currency) }.joined(separator: ", "))
    }
}

// MARK: In and out

/// A month's income, spending and what was left.
struct MonthFlow: Identifiable {
    let month: Date
    let income: Decimal
    let spending: Decimal
    /// True for a month that is not over: its figures are so far, not final.
    var partial = false
    var id: Date { month }
    var saved: Decimal { income - spending }
}

/// Income and spending side by side for each month, with what was left written above the pair.
/// Income is an outlined column and spending a filled one, so the two differ by more than colour.
struct InOutColumns: View {
    let months: [MonthFlow]
    var currency = "USD"
    var height: CGFloat = 190
    var onSelect: ((Date) -> Void)?

    var body: some View {
        let amounts = months.flatMap { [$0.income, $0.spending] }
        let top = max(0, amounts.max() ?? 0)
        let bottom = min(0, amounts.min() ?? 0)
        let scale: CGFloat = (height - 44) / max(0.0001, CGFloat(amountValue(top - bottom)))
        let baseline = CGFloat(amountValue(top)) * scale
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack(alignment: .bottom, spacing: Space.x3) {
                ForEach(months) { item in
                    monthButton(item, scale: scale, baseline: baseline)
                }
            }
            .frame(height: height, alignment: .bottom)
            HStack(spacing: Space.x4) {
                ChartKey("Income") {
                    RoundedRectangle(cornerRadius: 2).fill(Color.gainWash).overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.gain, lineWidth: 1.5))
                        .frame(width: 10, height: 12)
                }
                ChartKey("Spending") { RoundedRectangle(cornerRadius: 2).fill(Color.accent).frame(width: 10, height: 12) }
                Caption("The figure above each pair is what was left.")
            }.accessibilityHidden(true)
        }
    }

    private func monthButton(_ item: MonthFlow, scale: CGFloat, baseline: CGFloat) -> some View {
        let income = money(item.income, currency)
        let spending = money(item.spending, currency)
        let label = item.month.formatted(.dateTime.month(.wide).year()) + ", " + income + " in, " + spending + " spent, "
        return Button { onSelect?(item.month) } label: {
            VStack(spacing: Space.x1) {
                Text(signedMoney(item.saved, currency))
                    .font(.role(.caption)).monospacedDigit().foregroundStyle(Color.change(item.saved)).lineLimit(1).minimumScaleFactor(0.7)
                HStack(alignment: .top, spacing: Space.x1) {
                    column(item.income, scale: scale, baseline: baseline, income: true)
                    column(item.spending, scale: scale, baseline: baseline, income: false)
                }
                .frame(height: height - 44, alignment: .top)
                .overlay(alignment: .top) { Rule().offset(y: baseline) }
                Text(item.month.formatted(.dateTime.month(.abbreviated)) + (item.partial ? ", so far" : "")).font(.role(.caption))
                    .foregroundStyle(Color.textSecondary).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row).disabled(onSelect == nil)
        .accessibilityLabel(label + signedMoney(item.saved, currency) + " left")
        .help("Income " + income + ", spending " + spending)
    }

    private func column(_ value: Decimal, scale: CGFloat, baseline: CGFloat, income: Bool) -> some View {
        let size = CGFloat(amountValue(abs(value))) * scale
        return RoundedRectangle(cornerRadius: Radius.inner)
            .fill(income ? Color.gainWash : Color.accent)
            .overlay {
                if income { RoundedRectangle(cornerRadius: Radius.inner).strokeBorder(Color.gain, lineWidth: 1.5) }
            }
            .frame(height: size)
            .offset(y: baseline - (value > 0 ? size : 0))
    }

}

// MARK: Timeline

/// Something due on a day: a bill going out or pay coming in.
struct DueMark: Identifiable {
    let name: String
    let date: Date
    /// Negative for money out.
    let amount: Decimal
    var id: String { name + String(date.timeIntervalSinceReferenceDate) }
}

/// What is due over the coming days, placed along a line of dates. A taller stem is a larger amount;
/// bills hang below the line in `accent` and pay stands above it in `gain`. The largest are named.
struct DueTimeline: View {
    let marks: [DueMark]
    let start: Date
    var days = 30
    var currency = "USD"
    var height: CGFloat = 190

    private var calendar: Calendar { .current }

    private var top: Decimal { marks.map { abs($0.amount) }.max() ?? 0 }

    private func x(_ date: Date, _ width: CGFloat) -> CGFloat {
        let gap = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: date)).day ?? 0
        return 8 + (width - 16) * CGFloat(min(max(gap, 0), days)) / CGFloat(max(1, days))
    }

    private func length(_ mark: DueMark, _ size: CGSize) -> CGFloat {
        let axis = size.height * 0.42
        let reach = min(axis, size.height - axis) - 34
        let top = top
        guard top > 0 else { return 8 }
        return max(8, reach * CGFloat((amountValue(abs(mark.amount)) / amountValue(top)).squareRoot()))
    }

    @ViewBuilder private func tick(_ offset: Int, _ size: CGSize) -> some View {
        let date = calendar.date(byAdding: .day, value: offset, to: start) ?? start
        let position = x(date, size.width)
        Caption(offset == 0 ? "Today" : date.formatted(.dateTime.month(.abbreviated).day()))
            .fixedSize().position(x: min(max(position, 22), size.width - 22), y: size.height - 6)
        Rectangle().fill(Color.rule).frame(width: 1, height: 5).offset(x: position, y: size.height * 0.42 - 2)
    }

    @ViewBuilder private func stem(_ mark: DueMark, _ size: CGSize, named: Bool) -> some View {
        let income = mark.amount > 0
        let axis = size.height * 0.42
        let reach = length(mark, size)
        let position = x(mark.date, size.width)
        let tint: Color = income ? .gain : .accent
        Rectangle().fill(tint).frame(width: 2, height: reach).offset(x: position - 1, y: income ? axis - reach : axis)
        Circle().fill(income ? Color.canvas : tint).overlay(Circle().strokeBorder(tint, lineWidth: 2))
            .frame(width: 9, height: 9).position(x: position, y: income ? axis - reach : axis + reach)
            .help(mark.name + ", " + signedMoney(mark.amount, currency))
        if named {
            VStack(spacing: 0) {
                Text(mark.name).font(.role(.caption)).lineLimit(1)
                Text("~" + signedMoney(mark.amount, currency)).font(.role(.caption)).monospacedDigit()
                    .foregroundStyle(income ? Color.gain : Color.textSecondary)
            }
            .fixedSize()
            .position(x: min(max(position, 50), size.width - 50), y: income ? axis - reach - 18 : axis + reach + 18)
        }
    }

    var body: some View {
        let named = Set(marks.sorted { abs($0.amount) > abs($1.amount) }.prefix(4).map(\.id))
        let ticks = Array(stride(from: 0, through: days, by: 7))
        return GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.ruleStrong).frame(height: 1).offset(y: proxy.size.height * 0.42)
                ForEach(ticks, id: \.self) { offset in tick(offset, proxy.size) }
                ForEach(marks) { mark in stem(mark, proxy.size, named: named.contains(mark.id)) }
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
        .accessibilityLabel(marks.map { $0.name + " " + signedMoney($0.amount, currency) + " on " + $0.date.formatted(.dateTime.month(.abbreviated).day()) }
            .joined(separator: ", "))
    }
}

// MARK: Mini bars

/// A handful of amounts as small columns, the latest at full strength. For a card that names one merchant or goal.
struct MiniBars: View {
    let values: [Decimal]
    var tint: Color = .accent

    var body: some View {
        Canvas { context, size in
            let numbers = values.map { abs(amountValue($0)) }
            guard let top = numbers.max(), top > 0 else { return }
            let gap: CGFloat = 3, width = min(14, (size.width - gap * CGFloat(numbers.count - 1)) / CGFloat(max(1, numbers.count)))
            for (index, value) in numbers.enumerated() {
                let barHeight = max(2, size.height * value / top)
                let rect = CGRect(x: CGFloat(index) * (width + gap), y: size.height - barHeight, width: width, height: barHeight)
                context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(tint.opacity(index == numbers.count - 1 ? 1 : 0.35)))
            }
        }
        .growsIn(from: .bottom)
        .accessibilityHidden(true)
    }
}
