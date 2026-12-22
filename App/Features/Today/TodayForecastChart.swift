import Charts
import FinanceCore
import FinanceIntelligence
import SwiftUI

/// Where one account's balance has been and where it is heading: posted balances as a solid
/// line, the expected balance dashed inside the range a usual week's spending gives, and the
/// lowest point named. A day's closing balance is drawn at the midnight that ends it.
struct TodayForecastChart: View {
    let forecast: CashForecast
    let past: [BalancePoint]
    let now: Date
    let currency: String
    @State private var selection: Date?

    private struct Point: Identifiable {
        let id: Int
        let date: Date
        let low: Double
        let high: Double
        var middle: Double { (low + high) / 2 }
    }

    static func middle(_ range: ClosedRange<Decimal>) -> Decimal { (range.lowerBound + range.upperBound) / 2 }

    private var calendar: Calendar { .current }
    private func close(of day: Date) -> Date { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) ?? day }

    /// The reported balance: now if it is today's, otherwise the end of the day it was reported.
    private var anchor: Date { min(now, close(of: forecast.balanceDate)) }

    private var soFar: [Point] {
        let earlier = past.dropLast().enumerated().map { index, point in
            Point(id: index, date: close(of: point.date), low: amountValue(point.amount), high: amountValue(point.amount))
        }
        return earlier + [Point(id: earlier.count, date: anchor, low: amountValue(forecast.balance), high: amountValue(forecast.balance))]
    }

    /// From the reported balance on: the days since it, when it is an older one, then the days ahead.
    private var ahead: [Point] {
        [Point(id: 0, date: anchor, low: amountValue(forecast.balance), high: amountValue(forecast.balance))]
            + (forecast.elapsed + forecast.days).enumerated().map { index, day in
                Point(id: index + 1, date: close(of: day.date), low: amountValue(day.balance.lowerBound), high: amountValue(day.balance.upperBound))
            }
    }

    /// Now when the balance is today's; the start of today when the line had to be carried here.
    private var todayMark: Date {
        calendar.isDate(forecast.balanceDate, inSameDayAs: now) ? anchor : calendar.startOfDay(for: now)
    }

    private var stops: [ChartStop<Date>] {
        soFar.map { ChartStop(x: $0.date, title: short($0.date), lines: [.init(name: "Balance", value: money(Decimal($0.middle), currency), color: .text, y: $0.middle)]) }
            + forecast.days.map { day in
                let low = day.balance.lowerBound, high = day.balance.upperBound
                return ChartStop(x: close(of: day.date), title: short(day.date) + ", estimated", lines: low == high
                    ? [.init(name: "Expected", value: "~" + money(low, currency), color: .accent)]
                    : [.init(name: "High", value: "~" + money(high, currency), color: .accent), .init(name: "Low", value: "~" + money(low, currency), color: .accent)])
            }
    }

    private func short(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }

    var body: some View {
        let selected = selectedDay
        let values = soFar.map(\.middle) + ahead.flatMap { [$0.low, $0.high] } + [amountValue(forecast.floor)]
        // Money lines start at zero unless the balance goes below it.
        let bottom = min(0, values.min() ?? 0), top = max(values.max() ?? 1, bottom + 1)
        let floor = bottom < 0 ? bottom - (top - bottom) * 0.06 : 0, ceiling = top + (top - bottom) * 0.08
        VStack(alignment: .leading, spacing: Space.x2) {
            Chart {
                ForEach(ahead) { point in
                    AreaMark(x: .value("Day", point.date), yStart: .value("Low", point.low), yEnd: .value("High", point.high), series: .value("Band", "Range"))
                        .foregroundStyle(Color.accent.opacity(0.18))
                }
                ForEach(soFar) { point in
                    AreaMark(x: .value("Day", point.date), yStart: .value("Base", floor), yEnd: .value("Balance", point.middle), series: .value("Band", "So far"))
                        .foregroundStyle(Color.text.fade.opacity(0.6))
                }
                ForEach(soFar) { point in
                    LineMark(x: .value("Day", point.date), y: .value("Balance", point.middle), series: .value("Line", "So far"))
                        .foregroundStyle(Color.text).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
                ForEach(ahead) { point in
                    LineMark(x: .value("Day", point.date), y: .value("Balance", point.middle), series: .value("Line", "Expected"))
                        .foregroundStyle(Color.accent).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round, dash: [5, 6]))
                }
                RuleMark(x: .value("Today", todayMark))
                    .foregroundStyle(PS.bright.opacity(0.35)).lineStyle(StrokeStyle(lineWidth: Metrics.hairline))
                    .annotation(position: .top, alignment: .leading, spacing: Space.x1) { Caption("Today") }
                if forecast.floor > 0 {
                    RuleMark(y: .value("Cushion", amountValue(forecast.floor)))
                        .foregroundStyle(PS.bright.opacity(0.35)).lineStyle(StrokeStyle(lineWidth: Metrics.hairline, dash: [2, 4]))
                        .annotation(position: .bottom, alignment: .trailing, spacing: Space.x1) {
                            Caption("Your cushion, " + money(forecast.floor, currency))
                        }
                }
                if let selected {
                    RuleMark(x: .value("Selected close", close(of: selected.date)))
                        .foregroundStyle(Color.accent).lineStyle(StrokeStyle(lineWidth: Metrics.hairline, dash: [3, 3]))
                    PointMark(x: .value("Day", close(of: selected.date)), y: .value("Low", amountValue(selected.balance.lowerBound)))
                        .foregroundStyle(selected.balance.lowerBound < forecast.floor ? Color.loss : Color.accent).symbolSize(64)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle()).onTapGesture { location in
                        guard let frame = proxy.plotFrame, geometry[frame].contains(location),
                              let day: Date = proxy.value(atX: location.x - geometry[frame].minX) else { return }
                        selection = day
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: forecast.days.count > 45 ? 14 : 7)) { _ in
                    AxisGridLine().foregroundStyle(PS.leadRule)
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(Color.textSecondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(value.as(Double.self) == 0 ? PS.bright.opacity(0.35) : PS.leadRule)
                    AxisValueLabel {
                        if let amount = value.as(Double.self) { Text(axisMoney(Decimal(amount), currency)).foregroundStyle(Color.textSecondary) }
                    }
                }
            }
            .chartLegend(.hidden)
            .chartYScale(domain: floor...ceiling)
            .chartPlotStyle { $0.wipesIn() }
            .chartReadout(stops)
            .motion(.value, value: values)
            .frame(height: 210)
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
            .accessibilityLabel(summary)
            .accessibilityIdentifier("today-forecast")

            HStack(spacing: Space.x5) {
                key("Balance so far") { Rectangle().fill(Color.text).frame(width: 20, height: 2) }
                key("Expected") {
                    HStack(spacing: Space.x1) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(Color.accent).frame(width: 5, height: 2) } }
                }
                if ahead.contains(where: { $0.low != $0.high }) {
                    key("Estimated range") {
                        RoundedRectangle(cornerRadius: Radius.inner).fill(Color.accent.opacity(0.25)).frame(width: 20, height: 10)
                    }
                }
            }
            .accessibilityHidden(true)
            if let selected { readout(selected) }
        }
    }

    private var selectedDay: ForecastDay? {
        guard let selection else { return forecast.lowestDay }
        return forecast.days.min {
            abs(close(of: $0.date).timeIntervalSince(selection)) < abs(close(of: $1.date).timeIntervalSince(selection))
        }
    }

    private func readout(_ day: ForecastDay) -> some View {
        let isLow = day.date == forecast.lowestDay?.date
        let range = day.balance
        let events = day.events.map { $0.name + " " + signedMoney($0.amount, currency) }.joined(separator: ", ")
        return VStack(alignment: .leading, spacing: Space.x1) {
            HStack(spacing: Space.x2) {
                Text((isLow ? "Lowest estimate, " : "Estimated close, ") + short(day.date)).font(.role(.bodyStrong))
                Spacer(minLength: Space.x1)
                Button("Lowest") { selection = nil }.disabled(isLow).accessibilityIdentifier("forecast-lowest")
                stepButton(day, offset: -1)
                stepButton(day, offset: 1)
            }
            .controlSize(.small)
            Text("~" + money(range.lowerBound, currency) + (range.lowerBound == range.upperBound ? "" : " to " + money(range.upperBound, currency)))
                .font(.role(.amountStrong)).foregroundStyle(range.lowerBound < forecast.floor ? Color.loss : Color.text)
                .accessibilityIdentifier("forecast-range")
            Caption(events.isEmpty ? (forecast.dailySpending.upperBound > 0 ? "Usual spending only" : "No expected activity") : events)
        }
        .padding(Space.x3)
        .background(PS.glass, in: RoundedRectangle(cornerRadius: Radius.element))
    }

    private func stepButton(_ day: ForecastDay, offset: Int) -> some View {
        let date = calendar.date(byAdding: .day, value: offset, to: day.date)
        let next = offset > 0
        return Button {
            if let date { selection = close(of: date) }
        } label: {
            Image(systemName: next ? "chevron.right" : "chevron.left")
        }
        .disabled(!forecast.days.contains { $0.date == date })
        .accessibilityLabel(next ? "Next forecast day" : "Previous forecast day")
        .accessibilityIdentifier(next ? "forecast-next" : "forecast-previous")
    }

    private func key(_ text: String, @ViewBuilder swatch: () -> some View) -> some View {
        HStack(spacing: Space.x2) { swatch(); Caption(text) }
    }

    private var summary: String {
        var text = forecast.estimatedFrom == nil ? "The balance is \(money(forecast.balance, currency)) today."
            : "The balance was \(money(forecast.balance, currency)) on \(short(forecast.balanceDate)) and is estimated at \(money(forecast.opening.lowerBound, currency)) to \(money(forecast.opening.upperBound, currency)) today."
        if let lowest = forecast.lowestDay {
            text += " It is expected to be lowest on \(short(lowest.date)), between \(money(lowest.balance.lowerBound, currency)) and \(money(lowest.balance.upperBound, currency))."
        }
        if let last = forecast.days.last {
            text += " By \(short(last.date)) it is expected to be about \(money(Self.middle(last.balance), currency))."
        }
        return text
    }
}
