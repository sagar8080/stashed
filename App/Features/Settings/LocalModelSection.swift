import SwiftUI
import AppKit
import FinanceLocalModels

/// Choosing, downloading and removing the open model this Mac runs, on Macs with 24 GB or more.
struct LocalModelSection: View {
    let state: AppState
    @State private var addingModel = false
    @State private var removing: LocalModel?

    private var library: ModelLibrary { state.models }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Caption("Model on this Mac")
            Picker("Suggest categories with", selection: Binding(get: { library.selected?.id }, set: { id in
                library.select(library.models.first { $0.id == id })
                state.scheduleLocalPurchaseCategories()
            })) {
                Text("No downloaded model").tag(String?.none)
                ForEach(library.models.filter { library.installed.contains($0.id) }) { model in
                    Text(model.name).tag(Optional(model.id))
                }
            }
            .accessibilityIdentifier("local-model")
            ForEach(library.models) { model in
                ModelRow(library: library, model: model, remove: { removing = model })
                Rule()
            }
            HStack {
                Button("Other Model…") { addingModel = true }
                Spacer()
            }
            Text("Models run offline. Stashed checks their files before each use and stops them when you lock your workspace.")
                .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .task { await library.refresh() }
        .sheet(isPresented: $addingModel) { AddModelSheet(library: library) }
        .confirmationDialog("Remove \(removing?.name ?? "the model")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                if let model = removing { Task { await library.remove(model) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("This deletes the model’s files from this Mac. Suggestions it already made stay.")
        }
    }
}

private struct ModelRow: View {
    let library: ModelLibrary
    let model: LocalModel
    let remove: () -> Void

    var body: some View {
        let refusal = library.refusal(for: model)
        VStack(alignment: .leading, spacing: Space.x1) {
            HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                Text(model.name).font(.role(.bodyStrong))
                if !model.isTested { Text("Untested").font(.role(.caption)).foregroundStyle(.textSecondary) }
                Spacer(minLength: Space.x2)
                action(refusal: refusal)
            }
            Text(details).font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            if let refusal, !library.installed.contains(model.id) {
                Text(refusal).font(.role(.caption)).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true)
            }
            if case .failed(let message) = library.activity[model.id] {
                Text(message).font(.role(.caption)).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Space.x1)
    }

    private var details: String {
        let download = ByteCountFormatter.string(fromByteCount: model.downloadBytes, countStyle: .file)
        let weights = ByteCountFormatter.string(fromByteCount: model.weightsBytes, countStyle: .memory)
        let summary = model.summary.isEmpty ? "" : model.summary + " "
        return "\(summary)\(download) download, \(weights) of weights in memory. \(model.licence)."
    }

    @ViewBuilder private func action(refusal: String?) -> some View {
        switch library.activity[model.id] {
        case .downloading(let fraction):
            ProgressView(value: fraction).frame(width: 90).accessibilityLabel("Downloading \(model.name)")
            Button("Cancel") { library.cancel(model) }.controlSize(.small)
        case .installing:
            ProgressView().controlSize(.small)
            Text("Checking").font(.role(.caption)).foregroundStyle(.textSecondary)
        case .failed:
            Button("Try Again") { library.download(model) }.controlSize(.small).disabled(refusal != nil)
        case nil:
            if library.installed.contains(model.id) {
                Button("Remove…", action: remove).controlSize(.small)
            } else if case .huggingFace = model.source {
                Button("Download") { library.download(model) }.controlSize(.small).disabled(refusal != nil)
                    .accessibilityIdentifier("download-\(model.id)")
            }
        }
    }
}

/// Adds a model from Hugging Face or a folder. Such models are untested, so the sheet says so.
private struct AddModelSheet: View {
    let library: ModelLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var repository = ""
    @State private var revision = ""
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Add a Model").font(.role(.heading))
            Text("Choose a compatible MLX model from Hugging Face or a folder. Stashed checks the files before use and blocks later changes. Only add models you trust. Models outside the list are untested.")
                .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Repository", text: $repository, prompt: Text("mlx-community/Qwen3-4B-4bit")).accessibilityLabel("Repository")
                TextField("Revision", text: $revision, prompt: Text("main, a tag or a commit")).accessibilityLabel("Revision")
            }
            .formStyle(.columns)
            if let problem {
                Text(problem).font(.role(.caption)).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Choose Folder…", action: chooseFolder).disabled(working)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Download") {
                    working = true
                    problem = nil
                    Task {
                        do {
                            try await library.add(repository: repository.trimmingCharacters(in: .whitespaces), revision: revision)
                            dismiss()
                        } catch { problem = error.localizedDescription }
                        working = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(working || !HuggingFaceListing.isRepository(repository.trimmingCharacters(in: .whitespaces)))
            }
        }
        .padding(Space.x6).frame(width: 480)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add Model"
        panel.message = "Choose a folder with an MLX model’s safetensors and configuration files."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try library.add(folder: url)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
