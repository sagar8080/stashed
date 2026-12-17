import SwiftUI
import FinanceCore
import FinanceIntelligence

/// Shows exactly what a cloud request will send, and what stays on the Mac and why, before
/// anything leaves. The person can keep any merchant back, which adds it to Never send.
struct CloudSendSheet: View {
    let state: AppState
    let pending: PendingCloudRequest
    @Environment(\.dismiss) private var dismiss
    @State private var excluded: Set<String> = []

    var body: some View {
        let hidden = state.overlay.privateMerchants
        if !state.previewIsCurrent(pending) || !hidden.isDisjoint(with: pending.prepared.merchantKeys.values) ||
            pending.prepared.withheld.contains(where: { hidden.contains($0.merchantKey) }) {
            Color.clear.frame(width: 1, height: 1).onAppear { dismiss() }
        } else {
            preview
        }
    }

    private var preview: some View {
        let items = pending.prepared.request.items.sorted { $0.merchant.localizedStandardCompare($1.merchant) == .orderedAscending }
        let sending = items.count - excluded.count
        return VStack(alignment: .leading, spacing: Space.x4) {
            Text("Send to \(pending.engine.name)?").font(.role(.heading))
            if pending.provider == .chatGPT, let profile = state.activeChatGPT {
                HStack(spacing: Space.x2) {
                    Text("Using ChatGPT plan with \(profile.label)").font(.role(.caption)).foregroundStyle(.textSecondary)
                    PlanUsageLink()
                }
            }
            Text("Stashed sends only these cleaned merchant names, each with a rough amount band, and built-in spending categories. Dates, exact amounts, accounts, notes and people’s names stay on this Mac.")
                .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Caption("Merchant")
                        Spacer()
                        Caption("Amount band").frame(width: 110, alignment: .leading)
                        Caption("Send").frame(width: 44, alignment: .trailing)
                    }.padding(.bottom, Space.x2)
                    Rule()
                    ForEach(items, id: \.key) { item in
                        HStack {
                            Text(item.merchant).font(.role(.body)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            Spacer(minLength: Space.x2)
                            Text(item.band.rawValue).font(.role(.caption)).foregroundStyle(.textSecondary)
                                .frame(width: 110, alignment: .leading)
                            Toggle("Send \(item.merchant)", isOn: Binding(get: { !excluded.contains(item.key) }, set: { send in
                                if send { excluded.remove(item.key) } else { excluded.insert(item.key) }
                            })).labelsHidden().toggleStyle(.checkbox).frame(width: 44, alignment: .trailing)
                        }.padding(.vertical, Space.x1)
                        Rule()
                    }
                    if !pending.prepared.withheld.isEmpty {
                        Caption("Staying on this Mac").padding(.top, Space.x4).padding(.bottom, Space.x2)
                        ForEach(pending.prepared.withheld, id: \.merchantKey) { item in
                            VStack(alignment: .leading, spacing: Space.half) {
                                Text(item.merchant).font(.role(.body)).fixedSize(horizontal: false, vertical: true)
                                Text(item.reason.explanation).font(.role(.caption)).foregroundStyle(.textSecondary)
                            }.padding(.vertical, Space.x1)
                        }
                    }
                }
            }.frame(maxHeight: 320)
            Text("Merchants you uncheck are added to Never send. Every request is kept in Settings › Sent to the cloud.")
                .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("The request, exactly as sent") {
                ScrollView {
                    Text(pending.prepared.excluding(excluded).request.preview).font(.role(.code)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 160)
            }.font(.role(.body))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(sending == 0 ? "Keep All on This Mac" : "Send \(AppState.count(sending, "merchant"))") {
                    let keep = excluded
                    dismiss()
                    Task { await state.send(pending, keepingOnMac: keep) }
                }
                .keyboardShortcut(.defaultAction).accessibilityIdentifier("cloud-send")
            }
        }
        .padding(Space.x6).frame(width: 520)
    }
}
