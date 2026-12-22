import FinanceCore
import FinanceIntelligence
import SwiftUI

/// A category chosen by typing a few letters or pressing one. With nothing typed it offers the likely ones.
/// The arrow keys move between them, and Return takes the marked one.
struct CategoryFinder: View {
    /// What to offer before anything is typed, best first.
    let likely: [String]
    let names: [String]
    @Binding var text: String
    @Binding var chosen: String?
    var focus: FocusState<Bool>.Binding
    let identifier: String
    let submit: () -> Void

    private var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var choices: [String] { term.isEmpty ? likely : CategorySearch.matches(term, in: names, limit: 8) }
    /// A name no category has yet. Never marked on its own, so a typing slip can't make a category.
    private var new: String? {
        term.count < 2 || names.contains { SpendingCategory.key($0) == SpendingCategory.key(term) } ||
            LocalSpendingCategory.needsDetail(term) || SpendingCategory.isTransfer(term) ? nil : term
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x2) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.textSecondary).accessibilityHidden(true)
                TextField("Type a category", text: $text).accessibilityLabel("Type a category").textFieldStyle(.plain).focused(focus)
                    .onSubmit(submit)
                    .onKeyPress(.downArrow) { step(1) }.onKeyPress(.upArrow) { step(-1) }
                    .accessibilityIdentifier(identifier)
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.pressable).foregroundStyle(Color.textSecondary).accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, Space.x3).frame(height: 34).background(Color.canvas, in: RoundedRectangle(cornerRadius: Radius.element))
            .overlay { RoundedRectangle(cornerRadius: Radius.element).strokeBorder(focus.wrappedValue ? Color.accent : Color.ruleStrong, lineWidth: Metrics.hairline).allowsHitTesting(false) }
            ChipFlow {
                ForEach(choices, id: \.self) { chip($0) }
                if let new { chip(new, isNew: true) }
            }
        }
        .onChange(of: text) { chosen = term.isEmpty ? nil : choices.first }
    }

    private func chip(_ name: String, isNew: Bool = false) -> some View {
        let marked = chosen == name
        return Button { chosen = name } label: {
            HStack(spacing: Space.x2) {
                if isNew { Image(systemName: "plus").imageScale(.small).accessibilityHidden(true) } else { CategoryIcon(category: name) }
                Text(isNew ? "New category “\(name)”" : name).font(.role(marked ? .bodyStrong : .body)).lineLimit(1)
            }
            .padding(.leading, Space.x2).padding(.trailing, Space.x3).frame(height: 32)
            .background(marked ? Color.accentWash : Color.well, in: Capsule())
            .overlay(Capsule().strokeBorder(marked ? Color.accent : .clear, lineWidth: Metrics.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable).accessibilityAddTraits(marked ? .isSelected : [])
        .accessibilityIdentifier("category-choice-" + name)
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        let all = choices + [new].compactMap { $0 }
        guard !all.isEmpty else { return .ignored }
        let index = chosen.flatMap(all.firstIndex(of:))
        chosen = all[index.map { min(max(0, $0 + offset), all.count - 1) } ?? 0]
        return .handled
    }
}
