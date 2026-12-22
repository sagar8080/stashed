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
    @State private var useRecovery = false

    var body: some View {
        if state.isNewWorkspace, state.unlockIssue == nil { WelcomeView(state: state) } else { locked }
    }

    private var locked: some View {
        VStack(spacing: Space.x3) {
            switch state.unlockIssue {
            case nil:
                EmptyMessage(symbol: "touchid", title: "Personal workspace", detail: "Unlock with Touch ID on this Mac.", scene: .harbour)
                if !useRecovery {
                    Button("Unlock with Touch ID") { Task { await state.openPersonal() } }
                        .buttonStyle(PulseAction(primary: true))
                        .accessibilityIdentifier("unlock-personal")
                        .keyboardShortcut(.defaultAction)
                        .disabled(state.isBusy)
                } else {
                    recoveryEntry
                }
                Button(useRecovery ? "Use Touch ID" : "Use recovery key…") {
                    recoveryText = ""
                    useRecovery.toggle()
                }.buttonStyle(TextLink()).disabled(state.isBusy)
            case .recoveryRequired:
                EmptyMessage(symbol: "key", title: "Enter your recovery key",
                             detail: "This Mac can’t unlock your records automatically. This happens after moving to a new Mac or restoring its files. Enter the recovery key you saved when you set up Stashed.")
                recoveryEntry
            case .missingKey:
                EmptyMessage(symbol: "exclamationmark.lock", title: "Your workspace key is missing",
                             detail: "Stashed can’t find the key to your saved records. Restore a backup with its recovery key.")
            }
            Button("Restore from Backup…") { state.showingRestore = true }
                .buttonStyle(TextLink()).disabled(state.isBusy)
                .accessibilityIdentifier("restore-backup")
        }
        .reportSurface().frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { recoveryText = ""; useRecovery = false }
    }

    @ViewBuilder private var recoveryEntry: some View {
        RecoveryKeyField(text: $recoveryText).frame(width: 470)
        Button("Unlock with Recovery Key") {
            Task { if await state.openPersonal(recoveryKey: recoveryText) { recoveryText = "" } }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(state.isBusy || recoveryText.isEmpty)
        .accessibilityIdentifier("unlock-recovery")
    }
}

struct RecoveryKeyField: View {
    @Binding var text: String

    var body: some View {
        TextField("Recovery key", text: $text, prompt: Text("XXXX-XXXX-XXXX-…")).accessibilityLabel("Recovery key")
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
        VStack(alignment: .leading, spacing: Space.x4) {
            Label("Save your recovery key", systemImage: "key.horizontal")
                .font(.role(.heading))
            Text("Your records are encrypted on this Mac. Save this recovery key to restore a backup or open your records on another Mac.")
                .fixedSize(horizontal: false, vertical: true)
            Text(lines)
                .font(.role(.code))
                .lineSpacing(6)
                .textSelection(.enabled)
                .padding(Space.x4)
                .frame(maxWidth: .infinity)
                .background(Color.well, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.rule))
                .accessibilityLabel("Recovery key")
                .accessibilityValue(key.text)
                .accessibilityIdentifier("recovery-key-text")
            HStack {
                Button(copied ? "Copied" : "Copy") { copy() }
                    .help("Stashed clears the clipboard after a minute, or when it locks")
                Button("Save as Text File…") { save() }
                if copied {
                    Text("Clipboard clears in a minute")
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
            }
            Text("Store it in a password manager, or print it and keep it somewhere safe. Stashed can’t show this key again. If you lose it, you can create a new one while your workspace is unlocked.")
                .font(.role(.body)).foregroundStyle(Color.textSecondary)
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
        .padding(Space.x6)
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
        SensitivePasteboard.copy(key.text)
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
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Restore from Backup").font(.role(.heading))
            Text("Restoring replaces the personal ledger on this Mac. Stashed keeps the ledger it replaces in its data folder.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                VStack(alignment: .leading, spacing: Space.half) {
                    Text(backup?.deletingPathExtension().lastPathComponent ?? "No backup selected")
                        .foregroundStyle(backup == nil ? Color.textSecondary : Color.text)
                    if let created {
                        Text("Created " + created.formatted(date: .abbreviated, time: .shortened))
                            .font(.role(.body)).foregroundStyle(Color.textSecondary)
                    }
                }
                Spacer()
                Button("Choose Backup…") { choose() }
            }
            RecoveryKeyField(text: $recoveryText)
            Text("Enter the recovery key that was current when the backup was made.")
                .font(.role(.body)).foregroundStyle(Color.textSecondary)
            if let problem { Text(problem).font(.role(.body)).foregroundStyle(Color.attention) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Restore…") { confirming = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(backup == nil || recoveryText.isEmpty || state.isBusy)
            }
        }
        .padding(Space.x6)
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
    @State private var replacing = false
    @State private var erasing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Label("Recovery and backup", systemImage: "externaldrive").font(PS.heading)
            if state.personalReady {
                LabeledContent("Protected by", value: state.keyProtection == .keychain ? "Login Keychain on this Mac" : "Secure Enclave on this Mac")
                LabeledContent("Recovery key", value: state.recoveryConfirmed ? "Saved" : "Not saved")
                if !state.recoveryConfirmed {
                    Text("Without a saved recovery key, you can’t open your records or its backups on another Mac.")
                        .font(.role(.body)).foregroundStyle(Color.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(state.recoveryConfirmed ? "Replace Recovery Key…" : "Create New Recovery Key…") {
                        replacing = true
                    }
                    .confirmationDialog("Replace your recovery key?", isPresented: $replacing) {
                        Button("Replace Recovery Key", role: .destructive) {
                            showWorkspace()
                            Task { await state.replaceRecoveryKey() }
                        }
                    } message: {
                        Text("Keep your previous key for existing backups. Save the new key to recover this workspace.")
                    }
                    Button("Verify Recovery Key…") { verifying = true }
                }.disabled(state.isBusy)
                HStack {
                    Button("Back Up Workspace…") { BackupPanel.export(state) }
                    Button("Restore from Backup…") { showWorkspace(); state.showingRestore = true }
                }.disabled(state.isBusy)
                Text("Backups are encrypted. Restoring one needs the recovery key that was current when you made it.")
                    .font(.role(.body)).foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Rule()
                if state.plaid != nil || state.hasLegacyPlaid || state.plaidUnavailable {
                    Text("Disconnect Plaid before erasing your workspace so Stashed can revoke bank access.")
                        .foregroundStyle(Color.attention)
                }
                Button("Erase Personal Workspace…", role: .destructive) { erasing = true }
                    .disabled(state.isBusy || state.plaid != nil || state.hasLegacyPlaid || state.plaidUnavailable)
                    .accessibilityIdentifier("workspace-erase")
                Text("Deletes every account, transaction, category, budget, rule and bank connection stored in this workspace on this Mac.")
                    .font(.role(.body)).foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Unlock your personal workspace to manage its recovery key and backups.")
                    .font(.role(.body)).foregroundStyle(Color.textSecondary)
            }
        }
        .sheet(isPresented: $verifying) { VerifyRecoveryKeySheet(state: state) }
        .confirmationDialog("Erase the personal workspace?", isPresented: $erasing) {
            Button("Erase Everything", role: .destructive) {
                showWorkspace()
                Task { await state.erasePersonalWorkspace() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the ledger and its keys from this Mac and cannot be undone. Backups you exported stay where you saved them and still open with their recovery key. The next time you open the personal workspace it starts empty, with a new recovery key.")
        }
        .onChange(of: state.isLocked) { if state.isLocked { verifying = false; erasing = false } }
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
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Verify Recovery Key").font(.role(.heading))
            Text("Check that your recovery key still unlocks this workspace.")
                .font(.role(.body)).foregroundStyle(Color.textSecondary)
            RecoveryKeyField(text: $text)
            if let verified {
                Label(verified ? "This recovery key opens your ledger." : "This recovery key doesn’t open your ledger.",
                      systemImage: verified ? "checkmark.circle" : "xmark.circle")
                    .foregroundStyle(verified ? Color.positive : Color.attention)
            } else if let problem {
                Text(problem).font(.role(.body)).foregroundStyle(Color.attention)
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
        .padding(Space.x6).frame(width: 470)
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
