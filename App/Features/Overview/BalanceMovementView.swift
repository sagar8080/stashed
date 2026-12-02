import Charts
import FinanceCore
import SwiftUI

struct BalanceMovementView: View {
    let months: [BalanceBridgeMonth]
    let selectedMonth: Date
    let currency: String
    let onSelectMonth: (Date) -> Void
    let onShowDay: (Date) -> Void
    var accountNames: [String: String] = [:]
    var onDayChange: ((Date) -> Void)? = nil

    @State private var selectedDay: Date?
    @State private var availableWidth: CGFloat = 940
    private let calendar = Calendar.current

    private var month: BalanceBridgeMonth? {
        months.first { calendar.isDate($0.date, equalTo: selectedMonth, toGranularity: .month) }
    }

    var body: some View {
        let stacked = availableWidth < 610
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 18))
        layout {
            VStack(alignment: .leading, spacing: 6) {
                Text("Balance movement")
                    .font(.system(size: 18, weight: .semibold)).tracking(-0.4)
                Text(periodCaption)
                    .font(.system(size: 11)).foregroundStyle(OverviewStyle.muted)
                MonthlyBalancePlot(months: months, selectedDate: month?.date, currency: currency, choose: onSelectMonth)
                    .padding(.top, 4)
                BalanceLegend()
            }.frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(OverviewStyle.ink.opacity(0.15))
                .frame(width: stacked ? nil : 1, height: stacked ? 1 : nil)
                .accessibilityHidden(true)
            if let month, let day = currentDay(in: month) {
                DailyBalanceInspector(month: month, day: day, currency: currency, accountNames: accountNames,
                                      select: { date in
                                          selectedDay = date
                                          onDayChange?(date)
                                      }, showLedger: onShowDay)
                    .frame(width: stacked ? nil : min(292, max(195, availableWidth * 0.24)), alignment: .leading)
            } else {
                Text("No daily balances for this month.").font(.callout)
                    .foregroundStyle(OverviewStyle.muted)
                    .frame(width: stacked ? nil : 195, alignment: .leading)
            }
        }
        .padding(18)
        .foregroundStyle(OverviewStyle.ink)
        .background(OverviewStyle.paper, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(OverviewStyle.rule, lineWidth: 1).allowsHitTesting(false) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .onChange(of: month?.date) { selectedDay = nil }
        .onChange(of: currency) { selectedDay = nil }
    }

    private var periodCaption: String {
        guard let first = months.first?.date, let last = months.last?.date else { return "Monthly change in net worth" }
        let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
        let firstLabel = sameYear ? first.formatted(.dateTime.month(.wide)) : first.formatted(.dateTime.month(.wide).year())
        return "Monthly change in net worth · \(firstLabel)–\(last.formatted(.dateTime.month(.wide).year()))"
    }

    private func currentDay(in month: BalanceBridgeMonth) -> BalanceDay? {
        if let selectedDay, let found = month.days.first(where: { $0.date == selectedDay }) { return found }
        return biggestMove(in: month) ?? month.days.last(where: { $0.observedAccountCount > 0 }) ?? month.days.last
    }
}

private func biggestMove(in month: BalanceBridgeMonth) -> BalanceDay? {
    month.days.reduce(nil as BalanceDay?) { best, day in
        guard let delta = day.change, delta != 0, day.observedAccountCount > 0 else { return best }
        return best == nil || abs(delta) > abs(best?.change ?? 0) ? day : best
    }
}

private func signedBalance(_ value: Decimal, currency: String, cents: Bool = true) -> String {
    (value < 0 ? "−" : value > 0 ? "+" : "") + money(abs(value), currency, cents: cents)
}

private struct BalanceLegend: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { labels }
            VStack(alignment: .leading, spacing: 5) { labels }
        }.font(.system(size: 10)).foregroundStyle(OverviewStyle.muted)
    }

    @ViewBuilder private var labels: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1).fill(OverviewStyle.accent.opacity(0.45))
                .overlay { RoundedRectangle(cornerRadius: 1).stroke(OverviewStyle.ink.opacity(0.5)) }
                .frame(width: 10, height: 8)
            Text("Opening to closing balance")
        }
        HStack(spacing: 5) {
            Image(systemName: "arrow.up.and.down").font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
            Text("Range of reported balances")
        }
    }
}

private struct BalanceScale {
    let lower: Double
    let upper: Double
    let step: Double

    init(months: [BalanceBridgeMonth]) {
        let values = months.flatMap { [$0.opening, $0.closing, $0.low, $0.high].compactMap { $0 }.map(amountValue) }
        let low = values.min() ?? 0
        let high = values.max() ?? 0
        let span = max(high - low, max(abs(high) * 0.035, 1))
        let rough = span / 4
        let power = pow(10.0, floor(log10(rough)))
        let unit = [1.0, 2, 2.5, 4, 5, 10].first { $0 * power >= rough } ?? 10
        step = unit * power
        lower = floor((low - span * 0.045) / step) * step
        upper = max(lower + step * 2, ceil((high + span * 0.10) / step) * step)
    }

    func y(_ value: Double, in plot: CGRect) -> CGFloat {
        plot.maxY - CGFloat((value - lower) / (upper - lower)) * plot.height
    }
}

private struct MonthlyBalancePlot: View {
    let months: [BalanceBridgeMonth]
    let selectedDate: Date?
    let currency: String
    let choose: (Date) -> Void
    @FocusState private var focusedMonth: Date?

    private let graphHeight: CGFloat = 222
    private let axisWidth: CGFloat = 46
    private var hasReports: Bool { months.contains { $0.opening != nil || $0.closing != nil || $0.low != nil } }
    private let bearish = Ink.rust
    private let steady = OverviewStyle.muted

    var body: some View {
        GeometryReader { proxy in
            let plot = CGRect(x: axisWidth, y: 14, width: max(1, proxy.size.width - axisWidth - 2),
                              height: graphHeight - 48)
            let slot = plot.width / CGFloat(max(1, months.count))
            let scale = BalanceScale(months: months)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    drawChart(in: ctx, plot: plot, slot: slot, scale: scale)
                }.accessibilityHidden(true)
                if !hasReports {
                    Text("No balance reports in this period")
                        .font(.callout).foregroundStyle(OverviewStyle.muted)
                        .frame(width: plot.width, height: plot.height)
                        .offset(x: plot.minX, y: plot.minY)
                        .allowsHitTesting(false)
                }
                HStack(spacing: 0) {
                    ForEach(months) { m in
                        let selected = m.date == selectedDate
                        Button {
                            choose(m.date)
                            focusedMonth = m.date
                        } label: {
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                Text(m.date.formatted(.dateTime.month(.abbreviated)))
                                    .font(.system(size: 10, weight: selected ? .bold : .semibold))
                                    .foregroundStyle(selected ? .white : OverviewStyle.muted)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(selected ? OverviewStyle.accent : .clear, in: RoundedRectangle(cornerRadius: 4))
                            }.padding(.bottom, 3)
                             .frame(width: slot, height: graphHeight)
                             .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focused($focusedMonth, equals: m.date)
                        .accessibilityLabel(m.date.formatted(.dateTime.month(.wide).year()))
                        .accessibilityValue(description(m))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(description(m))
                        .onKeyPress(.leftArrow) { move(from: m.date, by: -1) }
                        .onKeyPress(.rightArrow) { move(from: m.date, by: 1) }
                    }
                }.offset(x: plot.minX)
            }
        }.frame(height: graphHeight)
    }

    private func move(from date: Date, by delta: Int) -> KeyPress.Result {
        guard let index = months.firstIndex(where: { $0.date == date }),
              months.indices.contains(index + delta) else { return .ignored }
        let next = months[index + delta].date
        choose(next)
        focusedMonth = next
        return .handled
    }

    private func description(_ month: BalanceBridgeMonth) -> String {
        let show: (Decimal?) -> String = { $0.map { money($0, currency, cents: true) } ?? "unavailable" }
        return "Opening \(show(month.opening)), closing \(show(month.closing)), change \(show(month.change)). Reported low \(show(month.low)), high \(show(month.high))."
    }

    private func drawChart(in ctx: GraphicsContext, plot: CGRect, slot: CGFloat, scale: BalanceScale) {
        if let index = months.firstIndex(where: { $0.date == selectedDate }) {
            let rect = CGRect(x: plot.minX + CGFloat(index) * slot + 2, y: 0,
                              width: max(1, slot - 4), height: plot.maxY + 4)
            ctx.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(OverviewStyle.accent.opacity(0.07)))
        }
        guard hasReports else { return }
        var tick = scale.lower
        while tick <= scale.upper + scale.step * 0.01 {
            let y = scale.y(tick, in: plot)
            stroke(ctx, from: CGPoint(x: plot.minX, y: y), to: CGPoint(x: plot.maxX, y: y),
                   color: OverviewStyle.ink.opacity(0.16), line: StrokeStyle(lineWidth: 0.7, dash: [2, 3]))
            let label = tick.formatted(.currency(code: currency).notation(.compactName).precision(.significantDigits(1...3)))
            ctx.draw(Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(OverviewStyle.muted),
                     at: CGPoint(x: plot.minX - 5, y: y), anchor: .trailing)
            tick += scale.step
        }
        for (index, month) in months.enumerated() {
            drawMonth(month, index: index, in: ctx, plot: plot, slot: slot, scale: scale)
        }
    }

    private func drawMonth(_ month: BalanceBridgeMonth, index: Int, in ctx: GraphicsContext,
                           plot: CGRect, slot: CGFloat, scale: BalanceScale) {
        let mid = plot.minX + (CGFloat(index) + 0.5) * slot
        let halfBar = min(22, max(4, slot * 0.19))
        let selected = month.date == selectedDate
        let loss = (month.change ?? 0) < 0
        let color = selected ? OverviewStyle.accent : loss ? bearish : steady
        func y(_ v: Decimal) -> CGFloat { scale.y(amountValue(v), in: plot) }
        if let low = month.low, let high = month.high {
            let cap = halfBar * 0.38
            stroke(ctx, from: CGPoint(x: mid, y: y(low)), to: CGPoint(x: mid, y: y(high)), color: color)
            for endpoint in [low, high] {
                stroke(ctx, from: CGPoint(x: mid - cap, y: y(endpoint)), to: CGPoint(x: mid + cap, y: y(endpoint)), color: color)
            }
        }
        if let close = month.closing {
            if let open = month.opening, month.change != nil {
                if index > 0, months[index - 1].closing == open {
                    stroke(ctx, from: CGPoint(x: mid - slot + halfBar, y: y(open)),
                           to: CGPoint(x: mid - halfBar, y: y(open)), color: steady.opacity(0.7),
                           line: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
                let rect = CGRect(x: mid - halfBar, y: min(y(open), y(close)), width: halfBar * 2,
                                  height: max(1.5, abs(y(close) - y(open))))
                let body = Path(roundedRect: rect, cornerRadius: 1.5)
                ctx.fill(body, with: .color(color.opacity(selected ? 0.82 : 0.42)))
                ctx.stroke(body, with: .color(color), lineWidth: 1)
            }
            stroke(ctx, from: CGPoint(x: mid - halfBar, y: y(close)), to: CGPoint(x: mid + halfBar, y: y(close)), color: color,
                   line: StrokeStyle(lineWidth: 1.7, dash: month.low == nil ? [2, 2] : []))
        }
        if let delta = month.change, let top = [month.opening, month.closing, month.high].compactMap({ $0 }).max() {
            let label = signedBalance(delta, currency: currency, cents: slot >= 80)
            let labelStyle = Text(label).font(.system(size: slot < 70 ? 9 : 10.5, weight: .semibold))
                .monospacedDigit().foregroundStyle(loss ? bearish : color)
            let resolved = ctx.resolve(labelStyle)
            if resolved.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity)).width < slot - 2 {
                ctx.draw(resolved, at: CGPoint(x: mid, y: max(1, y(top) - 6)), anchor: .bottom)
            }
        }
    }

    private func stroke(_ ctx: GraphicsContext, from start: CGPoint, to end: CGPoint, color: Color,
                        line: StrokeStyle = StrokeStyle(lineWidth: 1.2)) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        ctx.stroke(path, with: .color(color), style: line)
    }
}

private struct DailyBalanceInspector: View {
    let month: BalanceBridgeMonth
    let day: BalanceDay
    let currency: String
    let accountNames: [String: String]
    let select: (Date) -> Void
    let showLedger: (Date) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Circle().fill(OverviewStyle.accent).frame(width: 6, height: 6)
                OverviewCaption(title: "Daily detail")
            }.foregroundStyle(OverviewStyle.muted)
            Menu {
                Picker("Inspect a day", selection: Binding(get: { day.date }, set: { select($0) })) {
                    ForEach(month.days) { d in
                        Text(d.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())).tag(d.date)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(day.date.formatted(.dateTime.month(.abbreviated).day()))
                        .font(.system(size: 23, weight: .semibold)).tracking(-0.6)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(OverviewStyle.muted)
                }.contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityIdentifier("balance-day-picker")
            .accessibilityLabel("Inspect a day")
            .accessibilityValue(day.date.formatted(date: .long, time: .omitted))

            DailyStepChart(days: month.days, date: day.date, currency: currency, choose: select)
            if let change = day.change {
                let largest = biggestMove(in: month)?.date == day.date
                Text(signedBalance(change, currency: currency) + (largest ? " · largest daily move" : " · daily change"))
                    .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(OverviewStyle.accent)
            }
            Rectangle().fill(OverviewStyle.ink.opacity(0.15)).frame(height: 1).padding(.vertical, 3)
            balanceRow("Opening balance", day.opening)
            balanceRow("Closing balance", day.closing)
            if let evidence {
                Text(evidence).font(.system(size: 10.5))
                    .foregroundStyle(OverviewStyle.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let tx = day.largestTransaction {
                Rectangle().fill(OverviewStyle.ink.opacity(0.15)).frame(height: 1).padding(.vertical, 3)
                Text(day.transactions.filter { !SpendingCategory.isTransfer($0.category) }.count == 1 ? "Transaction" : "Largest transaction")
                    .textCase(.uppercase).font(.system(size: 9, weight: .semibold)).tracking(1.2)
                    .foregroundStyle(OverviewStyle.muted)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(tx.merchant).lineLimit(2)
                    Spacer(minLength: 0)
                    Text(signedBalance(tx.amount, currency: currency)).monospacedDigit().fixedSize()
                }.font(.system(size: 12, weight: .semibold))
                let subtitle = [tx.date.formatted(.dateTime.month(.abbreviated).day()), accountNames[tx.accountID]]
                    .compactMap { $0 }.joined(separator: " · ")
                Text(subtitle).font(.system(size: 10.5)).foregroundStyle(OverviewStyle.muted)
            }
            if !day.transactions.isEmpty {
                Button { showLedger(day.date) } label: {
                    HStack(spacing: 5) {
                        Text("See day in ledger")
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                    }
                }.buttonStyle(.plain).font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(OverviewStyle.accent).padding(.top, 3)
                    .accessibilityIdentifier("balance-show-entries")
                    .accessibilityHint("Opens posted transactions for the selected day")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var evidence: String? {
        if day.closing == nil {
            return day.knownAccountCount == 0 ? "No balance reports by this date."
                : "Balance reports available for \(day.knownAccountCount) of \(day.accountCount) accounts."
        }
        if day.observedAccountCount == 0 { return "Balance carried forward from earlier reports." }
        if day.observedAccountCount < day.accountCount {
            return "\(day.observedAccountCount) of \(day.accountCount) accounts reported. Other balances are carried forward."
        }
        return nil
    }

    private func balanceRow(_ label: String, _ value: Decimal?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(OverviewStyle.muted)
            Spacer(minLength: 1)
            Text(value.map { money($0, currency, cents: true) } ?? "—")
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .accessibilityLabel(value.map { money($0, currency, cents: true) } ?? "Unavailable")
        }.accessibilityElement(children: .combine)
    }
}

private struct DailyStepChart: View {
    let days: [BalanceDay]
    let date: Date
    let currency: String
    let choose: (Date) -> Void
    @FocusState private var focused: Bool

    private struct StepPoint: Identifiable {
        let index: Int
        let value: Double
        let segment: Int
        var id: Int { index }
    }

    private var selectedIndex: Int { days.firstIndex { $0.date == date } ?? 0 }

    private var points: [StepPoint] {
        var segment = 0
        var result: [StepPoint] = []
        for (i, day) in days.enumerated() {
            if let v = day.closing {
                result.append(StepPoint(index: i, value: amountValue(v), segment: segment))
            } else {
                segment += 1
            }
        }
        return result
    }

    var body: some View {
        let points = points
        let low = points.map(\.value).min() ?? 0
        let high = points.map(\.value).max() ?? 1
        let pad = max((high - low) * 0.09, max(abs(high) * 0.0001, 0.01))
        let idx = selectedIndex
        VStack(spacing: 3) {
            Chart {
                ForEach([low - pad, (low + high) / 2, high + pad], id: \.self) { grid in
                    RuleMark(y: .value("Level", grid)).foregroundStyle(OverviewStyle.ink.opacity(0.12))
                        .lineStyle(StrokeStyle(lineWidth: 0.6, dash: [2, 2]))
                }
                ForEach(points) { p in
                    LineMark(x: .value("Day", p.index), y: .value("Balance", p.value),
                             series: .value("Continuous reports", p.segment))
                        .interpolationMethod(.stepEnd)
                        .lineStyle(StrokeStyle(lineWidth: 1.35))
                        .foregroundStyle(OverviewStyle.muted.opacity(0.72))
                }
                ForEach(points.filter { $0.index <= idx }) { p in
                    LineMark(x: .value("Day", p.index), y: .value("Balance", p.value),
                             series: .value("Selected reports", -p.segment - 1))
                        .interpolationMethod(.stepEnd)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .foregroundStyle(OverviewStyle.accent)
                }
                if let chosen = points.first(where: { $0.index == idx }) {
                    RuleMark(x: .value("Inspected day", idx))
                        .lineStyle(StrokeStyle(lineWidth: 0.85, dash: [2, 2]))
                        .foregroundStyle(OverviewStyle.accent.opacity(0.5))
                    PointMark(x: .value("Day", idx), y: .value("Closing", chosen.value))
                        .symbolSize(27).foregroundStyle(OverviewStyle.accent)
                }
            }
            .chartXAxis(.hidden).chartYAxis(.hidden)
            .chartXScale(domain: 0...max(1, days.count - 1), range: .plotDimension(startPadding: 3, endPadding: 3))
            .chartYScale(domain: (low - pad)...(high + pad))
            .frame(height: 42)
            .accessibilityHidden(true)
            dayLabels
        }
        .contentShape(Rectangle())
        .overlay {
            GeometryReader { proxy in
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                        focused = true
                        let fraction = min(1, max(0, (gesture.location.x - 3) / max(1, proxy.size.width - 6)))
                        let index = Int((fraction * CGFloat(max(0, days.count - 1))).rounded())
                        if days.indices.contains(index), date != days[index].date { choose(days[index].date) }
                    })
            }.accessibilityHidden(true)
        }
        .focusable()
        .focused($focused)
        .onKeyPress(.leftArrow) { increment(-1) }
        .onKeyPress(.rightArrow) { increment(1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Daily closing balances")
        .accessibilityValue(accessibleValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: _ = increment(1)
            case .decrement: _ = increment(-1)
            @unknown default: break
            }
        }
        .help("Click or drag to inspect a day. Use the left and right arrow keys to move by one day.")
    }

    private var dayLabels: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let selectedX = min(max(24, w * CGFloat(selectedIndex) / CGFloat(max(1, days.count - 1))), w - 24)
            ZStack(alignment: .leading) {
                if let first = days.first, selectedX > 61 {
                    Text(short(first.date)).foregroundStyle(OverviewStyle.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let last = days.last, selectedX < w - 61 {
                    Text(short(last.date)).foregroundStyle(OverviewStyle.muted)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                Text(short(date)).fontWeight(.semibold).foregroundStyle(OverviewStyle.accent)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(OverviewStyle.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 3))
                    .position(x: selectedX, y: 8)
            }.font(.system(size: 9))
        }.frame(height: 16).accessibilityHidden(true)
    }

    private func short(_ day: Date) -> String { day.formatted(.dateTime.month(.abbreviated).day()) }

    private var accessibleValue: String {
        guard let day = days.first(where: { $0.date == date }) else { return "" }
        let amount = day.closing.map { money($0, currency, cents: true) } ?? "unavailable"
        return "\(day.date.formatted(date: .long, time: .omitted)), closing balance \(amount)"
    }

    private func increment(_ offset: Int) -> KeyPress.Result {
        let index = selectedIndex + offset
        guard days.indices.contains(index) else { return .ignored }
        choose(days[index].date)
        return .handled
    }
}
