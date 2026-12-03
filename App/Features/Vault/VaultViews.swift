import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FinanceServices

extension UTType {
    /// A package with an encrypted copy of the ledger and its recovery-sealed key.
    static let stashedBackup = UTType(exportedAs: "com.stashed.personal.backup")
}

/// Sheets that belong to the personal ledger's keys. Only one shows at a time.
enum VaultSheet: Identifiable {
    case recoveryKey, restore
    var id: Self { self }
}

// MARK: Locked workspace

struct LockedWorkspaceView: View {
    @Bindable var state: AppState
    @State private var recoveryText = ""

    var body: some View {
        VStack(spacing: 12) {
            switch state.unlockIssue {
            case nil:
                EmptyMessage(symbol: "lock", title: "Open your personal workspace", detail: "Unlock the ledger stored on this Mac.")
                Button("Unlock workspace") { Task { await state.openPersonal() } }
                    .accessibilityIdentifier("unlock-personal")
                    .disabled(state.isBusy)
            case .recoveryRequired:
                EmptyMessage(symbol: "key", title: "Enter your recovery key",
                             detail: "This Mac can’t open your ledger with its own key. This happens after moving to a new Mac or restoring its files. Enter the recovery key you saved when you set up Stashed.")
                RecoveryKeyField(text: $recoveryText).frame(width: 470)
                Button("Unlock with Recovery Key") {
                    Task { if await state.openPersonal(recoveryKey: recoveryText) { recoveryText = "" } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(state.isBusy || recoveryText.isEmpty)
                .accessibilityIdentifier("unlock-recovery")
            case .missingKey:
                EmptyMessage(symbol: "exclamationmark.lock", title: "Your ledger’s key is missing",
                             detail: "Stashed found a ledger on this Mac but not the key that opens it. Restore a backup with its recovery key.")
            }
            Button("Restore from Backup…") { state.showingRestore = true }
                .buttonStyle(.link).disabled(state.isBusy)
                .accessibilityIdentifier("restore-backup")
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { recoveryText = "" }
    }
}

struct RecoveryKeyField: View {
    @Binding var text: String

    var body: some View {
        TextField("Recovery key", text: $text, prompt: Text("XXXX-XXXX-XXXX-…"))
            .font(.system(.body, design: .monospaced))
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .accessibilityLabel("Recovery key")
            .accessibilityIdentifier("recovery-key-field")
    }
}

// MARK: Recovery key

struct RecoveryKeySheet: View {
    @Bindable var state: AppState
    let key: RecoveryKey
    @State private var stored = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Save your recovery key", systemImage: "key.horizontal")
                .font(.system(size: 20, weight: .semibold))
            Text("Your ledger is encrypted with a key that only this Mac can use. You need this recovery key to open your ledger on another Mac and to restore its backups.")
                .fixedSize(horizontal: false, vertical: true)
            Text(lines)
                .font(.system(size: 17, weight: .medium, design: .monospaced))
                .lineSpacing(6)
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity)
                .background(OverviewStyle.subtle, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(OverviewStyle.rule))
                .accessibilityLabel("Recovery key")
                .accessibilityValue(key.text)
                .accessibilityIdentifier("recovery-key-text")
            HStack {
                Button(copied ? "Copied" : "Copy") { copy() }
                Button("Save as Text File…") { save() }
            }
            Text("Store it in a password manager, or print it and keep it somewhere safe. Stashed can’t show this key again. If you lose it, you can create a new one while your workspace is unlocked.")
                .font(.callout).foregroundStyle(OverviewStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("I stored this recovery key somewhere other than this Mac", isOn: $stored)
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("recovery-key-stored")
            HStack {
                Button("Remind Me Later") { state.pendingRecoveryKey = nil }
                Spacer()
                Button("Continue") { Task { await state.confirmRecoveryKey() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!stored || state.isBusy)
                    .accessibilityIdentifier("recovery-key-continue")
            }
        }
        .padding(26)
        .frame(width: 520)
        .interactiveDismissDisabled()
    }

    private var lines: String {
        let groups = key.text.split(separator: "-")
        return stride(from: 0, to: groups.count, by: 7).map {
            groups[$0 ..< min($0 + 7, groups.count)].joined(separator: " ")
        }.joined(separator: "\n")
    }

    private func copy() {
        let board = NSPasteboard.general
        board.clearContents()
        // Clipboard managers that honor this marker don't keep the key in their history.
        board.declareTypes([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")], owner: nil)
        board.setString(key.text, forType: .string)
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        copied = true
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Stashed Recovery Key.txt"
        panel.message = "Save the recovery key somewhere other than this Mac, such as a USB drive."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let body = """
            Stashed recovery key
            Created \(Date.now.formatted(date: .long, time: .omitted))

            \(key.text)

            This key opens your Stashed ledger on another Mac and restores its backups.
            Anyone with this key and a copy of your ledger can read it. Keep it private.

            """
        do {
            try Data(body.utf8).write(to: url, options: [.atomic, .completeFileProtection])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { state.errorMessage = error.localizedDescription }
    }
}

// MARK: Restore

struct RestoreBackupSheet: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var backup: URL?
    @State private var created: Date?
    @State private var recoveryText = ""
    @State private var confirming = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Restore from Backup").font(.system(size: 20, weight: .semibold))
            Text("Restoring replaces the personal ledger on this Mac. Stashed keeps the ledger it replaces in its data folder.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(backup?.deletingPathExtension().lastPathComponent ?? "No backup selected")
                        .foregroundStyle(backup == nil ? OverviewStyle.muted : OverviewStyle.ink)
                    if let created {
                        Text("Created " + created.formatted(date: .abbreviated, time: .shortened))
                            .font(.callout).foregroundStyle(OverviewStyle.muted)
                    }
                }
                Spacer()
                Button("Choose Backup…") { choose() }
            }
            RecoveryKeyField(text: $recoveryText)
            Text("Enter the recovery key that was current when the backup was made.")
                .font(.callout).foregroundStyle(OverviewStyle.muted)
            if let problem { Text(problem).font(.callout).foregroundStyle(Ink.rust) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Restore…") { confirming = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(backup == nil || recoveryText.isEmpty || state.isBusy)
            }
        }
        .padding(26)
        .frame(width: 500)
        .onChange(of: recoveryText) { problem = nil }
        .confirmationDialog("Replace the personal ledger on this Mac?", isPresented: $confirming) {
            Button("Restore Backup", role: .destructive) { restore() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The current ledger moves to a “Replaced” folder in Stashed’s data folder.") }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.stashedBackup]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            created = try LedgerVault.backupDate(url)
            backup = url
            problem = nil
        } catch {
            backup = nil
            created = nil
            problem = error.localizedDescription
        }
    }

    private func restore() {
        guard let backup else { return }
        Task {
            if await state.restoreBackup(from: backup, recoveryKey: recoveryText) {
                recoveryText = ""
                dismiss()
            } else if let message = state.errorMessage {
                problem = message
                state.errorMessage = nil
            }
        }
    }
}

// MARK: Settings

struct VaultSettingsSection: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow
    @State private var verifying = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            OverviewCaption(title: "Recovery and backup")
            if state.personalReady {
                LabeledContent("Ledger key", value: state.keyProtection == .keychain ? "Login Keychain on this Mac" : "Secure Enclave on this Mac")
                LabeledContent("Recovery key", value: state.recoveryConfirmed ? "Saved" : "Not saved")
                if !state.recoveryConfirmed {
                    Text("Without a saved recovery key, you can’t open your ledger or its backups on another Mac.")
                        .font(.callout).foregroundStyle(Ink.rust)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(state.recoveryConfirmed ? "Replace Recovery Key…" : "Create New Recovery Key…") {
                        showWorkspace()
                        Task { await state.replaceRecoveryKey() }
                    }
                    Button("Verify Recovery Key…") { verifying = true }
                }.disabled(state.isBusy)
                HStack {
                    Button("Back Up Ledger…") { BackupPanel.export(state) }
                    Button("Restore from Backup…") { showWorkspace(); state.showingRestore = true }
                }.disabled(state.isBusy)
                Text("Backups are encrypted. Restoring one needs the recovery key that was current when you made it.")
                    .font(.callout).foregroundStyle(OverviewStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Unlock your personal workspace to manage its recovery key and backups.")
                    .font(.callout).foregroundStyle(OverviewStyle.muted)
            }
        }
        .sheet(isPresented: $verifying) { VerifyRecoveryKeySheet(state: state) }
        .onChange(of: state.isLocked) { if state.isLocked { verifying = false } }
    }

    private func showWorkspace() {
        NSApp.activate()
        openWindow(id: "workspace")
    }
}

private struct VerifyRecoveryKeySheet: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var verified: Bool?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Verify Recovery Key").font(.system(size: 18, weight: .semibold))
            Text("Check that a saved recovery key still opens this ledger.")
                .font(.callout).foregroundStyle(OverviewStyle.muted)
            RecoveryKeyField(text: $text)
            if let verified {
                Label(verified ? "This recovery key opens your ledger." : "This recovery key doesn’t open your ledger.",
                      systemImage: verified ? "checkmark.circle" : "xmark.circle")
                    .foregroundStyle(verified ? Ink.forest : Ink.rust)
            } else if let problem {
                Text(problem).font(.callout).foregroundStyle(Ink.rust)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Verify") {
                    Task {
                        verified = await state.verifyRecoveryKey(text)
                        if verified == nil {
                            problem = state.errorMessage
                            state.errorMessage = nil
                        }
                    }
                }.keyboardShortcut(.defaultAction).disabled(text.isEmpty)
            }
        }
        .padding(24).frame(width: 470)
        .onChange(of: text) { verified = nil; problem = nil }
    }
}

enum BackupPanel {
    @MainActor static func export(_ state: AppState) {
        guard state.personalReady else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.stashedBackup]
        panel.nameFieldStringValue = "Stashed Backup " + Date.now.formatted(.iso8601.year().month().day())
        panel.message = "Choose a location away from this Mac, such as an external drive."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await state.exportBackup(to: url) }
    }
}
