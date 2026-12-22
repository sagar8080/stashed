import FinanceCore
import SwiftUI

/// Divides one transaction by dragging along it or typing amounts. The last part always takes what is left,
/// so the parts can't come to anything but the whole.
struct SplitEditor: View {
    let state: AppState
    /// The transaction, or one part of it.
    let row: LedgerTransaction
    let currency: String
    /// The category for the first part of a new split.
    var suggestion: String?
    let cancel: () -> Void
    let save: ([SplitLine]) -> Void

    private struct Part: Identifiable {
        let id = UUID()
        var identity: String?
        var note: String?
        var category: String
        /// Positive. What was typed stays as typed until it is a whole amount of money.
        var amount: Decimal
        var text: String
    }

    @State private var parts: [Part] = []
    @State private var width: CGFloat = 0

    private var whole: Decimal {
        state.rawSnapshot.transactions.first { TransactionKey($0) == row.ledgerKey }?.amount ?? row.amount
    }
    private var total: Decimal { abs(whole) }
    /// Dragging moves by whole units on all but small amounts. Typing can be exact.
    private var step: Decimal { total >= 20 || CurrencyPrecision.digits(currency) == 0 ? 1 : Decimal(string: "0.05")! }
    private var lines: [SplitLine]? {
        let lines = parts.map { part in
            var line = SplitLine(category: part.category, amount: whole < 0 ? -part.amount : part.amount, note: part.note)
            line.identity = part.identity
            return line
        }
        return SplitLine.isValid(lines, total: whole, currency: currency) ? lines : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            bar
            ForEach(parts) { part in partRow(part) }
            HStack(spacing: Space.x2) {
                Button("Add part", systemImage: "plus", action: add).disabled(parts.count >= 8 || (parts.last?.amount ?? 0) < step * 2)
                    .accessibilityIdentifier("split-add")
                Spacer(minLength: 0)
                Button("Cancel", action: cancel).accessibilityIdentifier("split-cancel")
                Button("Split into \(parts.count)") { if let lines { save(lines) } }
                    .buttonStyle(PulseAction(primary: true)).disabled(lines == nil).accessibilityIdentifier("split-save")
            }
        }
        .onAppear(perform: load)
        .accessibilityElement(children: .contain).accessibilityIdentifier("split-editor")
    }

    // MARK: The bar

    private var bar: some View {
        let gap = Space.half
        return HStack(spacing: gap) {
            ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                RoundedRectangle(cornerRadius: Radius.inner)
                    .fill(part.category.isEmpty ? Color.ruleStrong : Color.category(part.category))
                    .frame(width: max(0, (width - gap * CGFloat(parts.count - 1)) * share(part)))
                    .overlay(alignment: .trailing) { if index < parts.count - 1 { handle(index) } }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .coordinateSpace(.named("split")).accessibilityHidden(true)
        .help("Drag between two parts to move money from one to the other")
    }

    private func handle(_ index: Int) -> some View {
        Capsule().fill(Color.canvas).frame(width: 4, height: 16).padding(.horizontal, Space.x1)
            .frame(maxHeight: .infinity).contentShape(Rectangle()).pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("split")).onChanged { drag in
                guard width > 0, parts.indices.contains(index + 1) else { return }
                let before = parts[..<index].reduce(0) { $0 + $1.amount }, end = before + parts[index].amount + parts[index + 1].amount
                let place = Decimal(Double(min(max(0, drag.location.x / width), 1))) * total
                var units = (place - before) / step, whole = Decimal()
                NSDecimalRound(&whole, &units, 0, .plain)
                let amount = min(max(step, whole * step), end - before - step)
                guard amount > 0, end - before - amount > 0 else { return }
                parts[index + 1].amount = end - before - amount
                parts[index + 1].text = Self.text(parts[index + 1].amount)
                parts[index].amount = amount
                parts[index].text = Self.text(amount)
            })
    }

    private func share(_ part: Part) -> CGFloat {
        total > 0 ? CGFloat(truncating: NSDecimalNumber(decimal: min(max(0, part.amount), total) / total)) : 0
    }

    // MARK: The parts

    private func partRow(_ part: Part) -> some View {
        let isLast = part.id == parts.last?.id, number = (parts.firstIndex { $0.id == part.id } ?? 0) + 1
        return HStack(spacing: Space.x2) {
            Menu {
                ForEach(state.categoryGroups.filter { $0.name != "Transfers" }) { group in
                    Section(group.name) { ForEach(group.categories, id: \.self) { name in Button(name) { change(part.id) { $0.category = name } } } }
                }
            } label: {
                if part.category.isEmpty { Text("Choose category") } else { Label(part.category, systemImage: CategoryStyle.symbol(for: part.category)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Category of part \(number)").accessibilityValue(part.category).accessibilityIdentifier("split-category-\(number)")
            if isLast {
                Text(money(part.amount, currency, cents: true)).font(.role(.amountStrong)).foregroundStyle(part.amount > 0 ? Color.text : .loss)
                    .frame(width: 110, alignment: .trailing).help("What is left").accessibilityLabel("Part \(number), what is left")
                    .accessibilityValue(money(part.amount, currency, cents: true)).accessibilityIdentifier("split-rest")
            } else {
                TextField("Amount", text: Binding(get: { part.text }, set: { type($0, in: part.id) })).accessibilityLabel("Amount")
                    .multilineTextAlignment(.trailing).font(.role(.amount)).frame(width: 110)
                    .accessibilityLabel("Amount of part \(number)").accessibilityIdentifier("split-amount-\(number)")
            }
            Button { remove(part.id) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.pressable).foregroundStyle(Color.textSecondary).disabled(parts.count <= 2)
                .accessibilityLabel("Remove part \(number)")
        }
    }

    private func change(_ id: UUID, _ edit: (inout Part) -> Void) {
        guard let index = parts.firstIndex(where: { $0.id == id }) else { return }
        edit(&parts[index])
    }

    private func type(_ text: String, in id: UUID) {
        change(id) { $0.text = text; $0.amount = parsedMoney(text, currency: currency) ?? 0 }
        settle()
    }

    private func settle() {
        guard let last = parts.indices.last else { return }
        parts[last].amount = total - parts[..<last].reduce(0) { $0 + $1.amount }
        parts[last].text = Self.text(parts[last].amount)
    }

    private func add() {
        guard let last = parts.indices.last else { return }
        let half = halved(parts[last].amount)
        parts[last].amount = half
        parts[last].text = Self.text(half)
        parts.append(Part(category: "", amount: 0, text: ""))
        settle()
    }

    private func remove(_ id: UUID) {
        guard parts.count > 2 else { return }
        parts.removeAll { $0.id == id }
        settle()
    }

    private func halved(_ amount: Decimal) -> Decimal {
        var units = amount / 2 / step, whole = Decimal()
        NSDecimalRound(&whole, &units, 0, .down)
        return max(step, whole * step)
    }

    private func load() {
        guard parts.isEmpty else { return }
        if let saved = state.overlay.splits[row.ledgerKey] {
            parts = saved.map { Part(identity: $0.identity, note: $0.note, category: $0.category, amount: abs($0.amount), text: Self.text(abs($0.amount))) }
            return
        }
        let first = suggestion ?? row.category
        parts = [Part(category: LocalSpendingCategory.needsDetail(first) ? "" : first, amount: halved(total), text: Self.text(halved(total))),
                 Part(category: "", amount: 0, text: "")]
        settle()
    }

    private static func text(_ amount: Decimal) -> String { amount.formatted(.number.grouping(.never).precision(.fractionLength(0...4))) }
}
