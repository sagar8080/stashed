import EventKit
import SwiftUI

struct PaymentDateActions: View {
    let state: AppState
    let date: Date
    @State private var pending = false
    @State private var message: String?
    @State private var permission: Bool?
    @State private var added = Set<Bool>()
    var body: some View {
        HStack {
            Button("Add to Calendar") { permission = false }.disabled(added.contains(false))
            Button("Add to Reminders") { permission = true }.disabled(added.contains(true))
            if let message { PulseNote(message) }
        }.disabled(pending || state.isSample)
            .confirmationDialog("Save a payment date?", isPresented: Binding(get: { permission != nil }, set: { if !$0 { permission = nil } })) {
                if let reminder = permission {
                    Button(reminder ? "Add reminder" : "Add calendar event") {
                        pending = true
                        let session = state.session
                        Task { await save(reminder, session: session) }
                    }
                }
            } message: {
                Text("Only “Review upcoming payment” and the date are saved to your default list or calendar. These may sync to your other devices.")
            }
    }

    @MainActor private func save(_ reminder: Bool, session: UInt64) async {
        defer { pending = false }
        guard state.personalReady, state.session == session else { return }
        let store = EKEventStore()
        let title = "Review upcoming payment"
        do {
            let allowed: Bool
            if reminder { allowed = try await store.requestFullAccessToReminders() }
            else { allowed = try await store.requestWriteOnlyAccessToEvents() }
            guard state.session == session, state.personalReady else { return }
            guard allowed else { message = "Access is off in System Settings."; return }
            if reminder {
                guard let list = store.defaultCalendarForNewReminders() else { message = "Choose a default list first."; return }
                let item = EKReminder(eventStore: store)
                item.calendar = list
                item.title = title
                item.dueDateComponents = Calendar.current.dateComponents([.year,.month,.day], from: date)
                try store.save(item, commit: true)
            } else {
                guard let calendar = store.defaultCalendarForNewEvents else { message = "Choose a default calendar first."; return }
                let item = EKEvent(eventStore: store)
                item.calendar = calendar
                item.title = title
                item.isAllDay = true
                item.startDate = Calendar.current.startOfDay(for: date)
                item.endDate = Calendar.current.date(byAdding: .day, value: 1, to: item.startDate)
                try store.save(item, span: .thisEvent)
            }
            added.insert(reminder)
            message = reminder ? "Reminder saved" : "Added to Calendar"
        } catch { message = "Couldn’t save this date. Check access in System Settings." }
    }
}
