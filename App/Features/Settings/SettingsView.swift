import SwiftUI
import ServiceManagement
import UserNotifications
import FinanceServices

struct SettingsView: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow
    @AppStorage("menuBarEnabled") private var menuBarEnabled = true
    @AppStorage("autoSync") private var autoSync = true
    @AppStorage("paymentReminders") private var reminders = false
    @State private var updatingReminders = false
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var localError: String?
    @State private var confirmingDisconnect = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                Text("Settings").font(.system(size: 26, weight: .semibold)).foregroundStyle(OverviewStyle.ink)
                Divider()
                OverviewCaption(title: "Banking")
                LabeledContent("Workspace", value: state.isSample ? "Sample" : (state.isReady ? "Personal" : "Locked"))
                LabeledContent("SimpleFIN", value: state.hasConnection ? "Connected" : "Disconnected")
                if let last = state.preferences.lastSync {
                    LabeledContent("Last synchronized", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if state.hasConnection {
                    HStack {
                        Button("Sync now") { Task { await state.synchronize(); if let message = state.errorMessage { localError = message; state.errorMessage = nil } } }
                        Button("Disconnect…") { confirmingDisconnect = true }
                    }.disabled(state.isBusy)
                } else {
                    Button("Connect SimpleFIN…") { openWindow(id: "workspace"); state.add(.bank) }
                        .disabled(state.isBusy || state.isLocked)
                }
                Toggle("Sync periodically while Stashed is running", isOn: Binding(get: { autoSync }, set: {
                    if state.personalReady { autoSync = $0 }
                })).disabled(!state.personalReady)
                Divider()
                OverviewCaption(title: "On this Mac")
                Toggle("Show Stashed in the menu bar", isOn: $menuBarEnabled)
                Toggle("Show net worth in the menu bar menu", isOn: Binding(get: {
                    state.personalReady && state.preferences.showMenuBalance == true
                }, set: { enabled in
                    guard state.personalReady else { return }
                    state.updatePreferences { $0.showMenuBalance = enabled }
                })).disabled(!state.personalReady || !menuBarEnabled)
                Toggle("Open at login", isOn: Binding(get: { loginEnabled }, set: { enabled in
                    do {
                        if enabled { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                        loginEnabled = SMAppService.mainApp.status == .enabled
                        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                    } catch { localError = error.localizedDescription }
                }))
                Toggle("Upcoming payment reminders", isOn: Binding(get: { reminders }, set: setReminders))
                    .disabled(state.isSample || !state.isReady || updatingReminders)
                Divider()
                VaultSettingsSection(state: state)
                Divider()
                OverviewCaption(title: "Privacy")
                LabeledContent("Personal workspace", value: "Mac authentication required")
                Text("Stashed locks after five minutes of inactivity and when your Mac’s screen locks or sleeps.")
                    .font(.callout).foregroundStyle(OverviewStyle.muted)
                if !state.isSample && state.isReady {
                    Button("Lock workspace") { state.lock() }.accessibilityIdentifier("lock-personal")
                }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 500, height: 600).background(OverviewStyle.paper).foregroundStyle(OverviewStyle.ink)
        .toggleStyle(.switch).tint(OverviewStyle.ink)
        .alert("Settings", isPresented: Binding(get: { localError != nil }, set: { if !$0 { localError = nil } })) {
            Button("OK") { localError = nil }
        } message: { Text(localError ?? "") }
        .onChange(of: state.isLocked) { if state.isLocked { localError = nil; confirmingDisconnect = false } }
        .confirmationDialog("Disconnect SimpleFIN?", isPresented: $confirmingDisconnect) {
            Button("Disconnect", role: .destructive) { state.disconnect() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Disconnecting removes the saved bank connection from this Mac.") }
    }
    private func setReminders(_ enabled: Bool) {
        guard !updatingReminders, !state.isSample, state.isReady else { return }
        updatingReminders = true
        Task {
            defer { updatingReminders = false }
            if !enabled {
                reminders = false
                await PaymentNotifications.clear()
                return
            }
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                guard !state.isSample, state.isReady else { return }
                guard granted else {
                    localError = "Allow notifications for Stashed in System Settings to receive payment reminders."
                    return
                }
                reminders = true
                try await PaymentNotifications.refresh(state.snapshot, now: .now)
            } catch {
                reminders = false
                await PaymentNotifications.clear()
                if !state.isLocked { localError = "Payment reminders could not be enabled." }
            }
        }
    }

}

