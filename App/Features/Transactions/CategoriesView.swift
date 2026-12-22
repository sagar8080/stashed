import FinanceCore
import SwiftUI

/// Every category under its group, with the means to add, rename, merge, move and remove them.
struct CategoriesView: View {
    let state: AppState
    @State private var name = ""
    @State private var group = CategoryCatalog.customGroup
    @State private var newGroup = ""
    @State private var renaming: String?
    @State private var renamed = ""
    @State private var moving: String?
    @State private var movedGroup = ""
    @State private var showingMoves = false

    var body: some View {
        let groups = state.categoryGroups
        let counts = state.categoryCounts
        let builtIn = CategoryCatalog.groups.map(\.name)
        let names = builtIn + groups.map(\.name).filter { !builtIn.contains($0) }
        LazyVStack(alignment: .leading, spacing: Space.x6) {
            refresh
            Panel {
                VStack(alignment: .leading, spacing: Space.x2) {
                    Text("New category").font(.role(.bodyStrong))
                    HStack(spacing: Space.x2) {
                        TextField("Name, such as Climbing", text: $name).accessibilityLabel("Category name").textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                            .onSubmit(add).accessibilityIdentifier("category-new-name")
                        Picker("Group", selection: $group) {
                            ForEach(names, id: \.self) { Text($0).tag($0) }
                            Divider()
                            Text("New group").tag("")
                        }.fixedSize().accessibilityIdentifier("category-new-group")
                        if group.isEmpty {
                            TextField("Group name", text: $newGroup).accessibilityLabel("Group name").textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                                .accessibilityIdentifier("category-new-group-name")
                        }
                        Button("Add", action: add).disabled(!canAdd).accessibilityIdentifier("category-add")
                    }
                    InfoSign("A budget named for a group, such as Food, covers every category in it.", about: "groups")
                }
            }
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 0) {
                    SectionHeader(group.name, note: group.categories.count == 1 ? "1 category" : "\(group.categories.count) categories")
                    ForEach(group.categories, id: \.self) { category in
                        row(category, uses: counts[SpendingCategory.key(category)] ?? 0, names: names)
                        Rule()
                    }
                }.accessibilityIdentifier("category-group-" + group.name)
            }
            let hidden = state.overlay.hiddenCategories.values.sorted()
            if !hidden.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    SectionHeader("Hidden", info: "Left out of pickers. Transactions that use one keep it.")
                    ForEach(hidden, id: \.self) { category in
                        HStack(spacing: Space.x3) {
                            CategoryLabel(category: category)
                            Spacer(minLength: Space.x2)
                            Button("Show") { state.setHidden(false, category: category) }
                                .accessibilityLabel("Show " + category + " in pickers again")
                        }.padding(.vertical, Space.x2)
                        Rule()
                    }
                }.accessibilityIdentifier("category-hidden")
            }
        }
        .sheet(item: Binding(get: { renaming.map(Named.init) }, set: { renaming = $0?.name })) { item in
            edit(title: "Rename " + item.name, prompt: "New name", text: $renamed,
                 note: "Renaming to a category that already exists merges the two.", action: "Rename") {
                if state.renameCategory(item.name, to: renamed) { renaming = nil }
            } cancel: { renaming = nil }
        }
        .sheet(item: Binding(get: { moving.map(Named.init) }, set: { moving = $0?.name })) { item in
            edit(title: "New group for " + item.name, prompt: "Group name", text: $movedGroup, note: nil, action: "Move") {
                if state.setGroup(movedGroup, of: item.name) { moving = nil }
            } cancel: { moving = nil }
        }
    }

    /// Offers to re-read stored transactions with the current merchant list, showing each move and its count first.
    @ViewBuilder private var refresh: some View {
        let changes = state.categoryRefresh
        if !changes.isEmpty {
            let moves = CategoryRefresh.summary(changes)
            Panel {
                VStack(alignment: .leading, spacing: Space.x2) {
                    Text(AppState.count(changes.count, "transaction") + " would get a more specific category").font(.role(.bodyStrong))
                    Text("These were categorized by an earlier, shorter merchant list. Categories your bank supplied, ones you set, and your rules are not touched.")
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(moves.prefix(showingMoves ? moves.count : 6).enumerated()), id: \.offset) { _, move in
                        HStack(spacing: Space.x2) {
                            Text(String(move.count)).font(.role(.body)).monospacedDigit().frame(minWidth: Space.x8, alignment: .trailing)
                            Text(move.from + " to " + move.to).font(.role(.body))
                        }.accessibilityElement(children: .combine)
                    }
                    HStack(spacing: Space.x3) {
                        Button("Update " + AppState.count(changes.count, "transaction")) { Task { _ = await state.refreshCategories() } }
                            .buttonStyle(PulseAction(primary: true)).disabled(state.isBusy || state.isLocked)
                            .accessibilityIdentifier("category-refresh")
                        if moves.count > 6 {
                            Button(showingMoves ? "Show fewer" : "Show all \(moves.count) changes") { showingMoves.toggle() }
                                .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
                        }
                    }.padding(.top, Space.x1)
                }
            }.accessibilityIdentifier("category-refresh-panel")
        }
    }

    private struct Named: Identifiable {
        let name: String
        var id: String { name }
    }

    private var canAdd: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !state.isBusy, !state.isLocked else { return false }
        return !group.isEmpty || !newGroup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func add() {
        guard canAdd else { return }
        let target = group.isEmpty ? newGroup : group
        guard state.addCategory(name) else { return }
        if SpendingCategory.key(state.overlay.group(of: name)) != SpendingCategory.key(target) { state.setGroup(target, of: name) }
        name = ""
        newGroup = ""
        if group.isEmpty { group = CategoryCatalog.customGroup }
    }

    private func row(_ category: String, uses: Int, names: [String]) -> some View {
        let reserved = SpendingCategory.isReserved(category)
        let builtIn = CategoryCatalog.builtInGroup(of: category) != nil
        let activeGroup = SpendingCategory.key(state.overlay.group(of: category))
        return HStack(spacing: Space.x3) {
            CategoryLabel(category: category)
            if !builtIn { Caption("Yours") }
            Spacer(minLength: Space.x2)
            if uses > 0 {
                Button(AppState.count(uses, "transaction")) { state.openLedger(category: category) }
                    .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
                    .accessibilityLabel("Show \(AppState.count(uses, "transaction")) in " + category)
            } else {
                Text("Not used").font(.role(.caption)).foregroundStyle(Color.textSecondary)
            }
            Menu {
                Button("Rename or merge…") { renamed = category; renaming = category }.disabled(reserved)
                Menu("Move to group") {
                    ForEach(names, id: \.self) { target in
                        Button(target) { state.setGroup(target == CategoryCatalog.builtInGroup(of: category) ? nil : target, of: category) }
                            .disabled(SpendingCategory.key(target) == activeGroup)
                    }
                    Divider()
                    Button("New group…") { movedGroup = ""; moving = category }
                }.disabled(reserved)
                Button("Hide from pickers") { state.setHidden(true, category: category) }.disabled(reserved)
                if !builtIn {
                    Button("Delete", role: .destructive) { state.removeCategory(category) }.disabled(state.uses(of: category) > 0)
                }
            } label: { Image(systemName: "ellipsis").accessibilityLabel("Actions for " + category) }
                .menuStyle(.borderlessButton).fixedSize().accessibilityIdentifier("category-actions-" + category)
        }.padding(.vertical, Space.x2)
    }

    private func edit(title: String, prompt: String, text: Binding<String>, note: String?, action: String,
                      commit: @escaping () -> Void, cancel: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Text(title).font(.role(.heading))
            TextField(prompt, text: text).accessibilityLabel(prompt).textFieldStyle(.roundedBorder).onSubmit(commit)
            if let note { Text(note).font(.role(.caption)).foregroundStyle(Color.textSecondary) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(action, action: commit).buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction)
                    .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(Space.x5).frame(width: 380).background(Color.canvas).foregroundStyle(Color.text)
    }
}
