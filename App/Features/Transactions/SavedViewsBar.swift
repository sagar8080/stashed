import FinanceCore
import SwiftUI

/// The person's own views, one press each.
struct SavedViewsBar: View {
    let state: AppState
    let undo: UndoManager?
    /// The one the filters match now.
    let current: UUID?
    let open: (SavedView) -> Void
    @State private var editing = false

    var body: some View {
        let views = state.savedViews
        if !views.isEmpty {
            HStack(alignment: .top, spacing: Space.x2) {
                ChipFlow {
                    ForEach(views) { view in
                        let on = view.id == current
                        Button { open(view) } label: {
                            Label(view.name, systemImage: "bookmark" + (on ? ".fill" : "")).font(.role(on ? .bodyStrong : .body)).lineLimit(1)
                                .foregroundStyle(on ? Color.accent : .text).padding(.horizontal, Space.x3).frame(height: 28)
                                .background(on ? Color.accentWash : .well, in: Capsule()).contentShape(Capsule())
                        }
                        .buttonStyle(.pressable).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("ledger-view-" + view.name)
                    }
                }
                Button("Edit views") { editing = true }.buttonStyle(TextLink()).font(.role(.caption)).frame(height: 28)
                    .accessibilityIdentifier("ledger-edit-views")
                    .popover(isPresented: $editing) { SavedViewsEditor(state: state, undo: undo) }
            }
        }
    }
}

private struct SavedViewsEditor: View {
    let state: AppState
    let undo: UndoManager?
    @State private var renaming: UUID?
    @State private var issue: String?

    var body: some View {
        let views = state.savedViews
        VStack(alignment: .leading, spacing: Space.x2) {
            SectionHeader("Saved views")
            ForEach(Array(views.enumerated()), id: \.element.id) { index, view in
                HStack(spacing: Space.x1) {
                    if renaming == view.id {
                        RenameField(name: view.name) { name in
                            issue = state.rename(view, to: name)?.message
                            if issue == nil { renaming = nil }
                        } cancel: { renaming = nil; issue = nil }
                    } else {
                        Button { renaming = view.id } label: {
                            Text(view.name).font(.role(.bodyStrong)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: Metrics.minimumTarget).contentShape(Rectangle())
                        }.buttonStyle(.row).help("Rename").accessibilityLabel("Rename \(view.name)")
                    }
                    icon("chevron.up", "Move \(view.name) up") { state.move(view, by: -1) }.disabled(index == 0)
                    icon("chevron.down", "Move \(view.name) down") { state.move(view, by: 1) }.disabled(index == views.count - 1)
                    icon("trash", "Delete \(view.name)") { state.decided(state.remove(view), "Delete View", undo) }
                }
                Rule()
            }
            if let issue { Caption(issue) }
        }
        .padding(Space.x5).frame(width: 340).foregroundStyle(Color.text).accessibilityIdentifier("ledger-views-editor")
    }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget).contentShape(Rectangle()) }
            .buttonStyle(.pressable).foregroundStyle(Color.textSecondary).help(label).accessibilityLabel(label)
    }
}

extension AppState.ViewProblem {
    var message: String {
        switch self {
        case .blank: "Give it a name."
        case .taken: "Another view has that name."
        case .isPrivate: "This would give away a private merchant."
        case .unsaved: "Couldn’t save the view."
        }
    }
}

/// Names the filters in use. The name starts as what they say.
struct SaveViewPopover: View {
    let suggestion: String
    /// What went wrong, or nil once it is saved.
    let save: (String) -> String?
    @State private var name = ""
    @State private var issue: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x2) {
                TextField("Name this view", text: $name).accessibilityLabel("Name this view").focused($focused).onSubmit { issue = save(name) }.accessibilityIdentifier("ledger-view-name")
                Button("Save") { issue = save(name) }.buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("ledger-view-save")
            }
            if let issue { Caption(issue) }
        }
        .padding(Space.x4).frame(width: 320)
        .onAppear { name = suggestion; focused = true }.onChange(of: name) { issue = nil }
    }
}
