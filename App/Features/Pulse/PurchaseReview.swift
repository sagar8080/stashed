import FinanceCore
import SwiftUI
import UniformTypeIdentifiers

struct PurchaseReview: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var year = 0
    @State private var exporting = false
    @State private var summary: ReviewSummary?
    @State private var search = ""
    @State private var importing = false
    @State private var rows: [LedgerTransaction] = []
    @State private var scan: Receipt?
    @State private var matched = Set<String>()
    @State private var issue: String?
    @State private var scanning = false
    @State private var tagged = false
    @State private var limit = 40
    @State private var task: Task<Void, Never>?
    private let groups = ["Business", "Charity", "Education", "Health", "Other"]
    private var calendar: Calendar { .current }
    private func value(_ amount: Decimal) -> String { money(amount, state.currency, cents: true) }
    private func yearOf(_ row: LedgerTransaction) -> Int { calendar.component(.year, from: row.date) }
    var body: some View {
        let tags = state.tagBook.taxGroups
        let years = Set(rows.map(yearOf)).sorted(by: >)
        let selected = year == 0 ? years.first ?? calendar.component(.year, from: state.reference) : year
        let annual = rows.filter { yearOf($0) == selected }
        let flagged = annual.filter { tags[$0.ledgerKey.rowKey] != nil }
        let visible = scan == nil ? (tagged ? flagged : annual).filter {
            search.isEmpty || $0.merchant.localizedCaseInsensitiveContains(search) || $0.category.localizedCaseInsensitiveContains(search)
        } : rows.filter { matched.contains($0.ledgerKey.rowKey) }
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack {
                PulseHeading("Receipts and taxes")
                Button("Scan receipt") { importing = true }.buttonStyle(PulseAction(primary: true)).disabled(scanning)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if scanning { ProgressView("Reading on this Mac") }
            if let issue { PulseNote(issue) }
            if let scan {
                HStack {
                    Text("Receipt  " + value(scan.total ?? 0)).font(PS.heading)
                    Spacer()
                    Button("Discard scan") { self.scan = nil }
                }
                itemList(scan)
                PulseNote(visible.isEmpty ? "No matching visible charge found in \(state.currency)." : "Choose the matching purchase. Only these receipt details are saved.")
            } else {
                HStack {
                    Picker("Year", selection: Binding(get: { selected }, set: { year = $0 })) {
                        ForEach(years, id: \.self) { Text(String($0)).tag($0) }
                    }.frame(width: 140)
                    Toggle("Tagged only", isOn: $tagged)
                    TextField("Find a merchant or category", text: $search).accessibilityLabel("Find a merchant or category")
                }
                HStack {
                    PulseFigure(value(flagged.reduce(0) { $0 - $1.amount }), PS.amount)
                    PulseNote("Tagged in \(String(selected))", info: "Tagged purchases less tagged refunds. Tags apply to the whole purchase. Review eligibility separately.")
                    Spacer()
                    Button("Export totals…") {
                        summary = ReviewSummary(year: selected, currency: state.currency, groups: groups, rows: flagged, tags: tags)
                        exporting = true
                    }.disabled(flagged.isEmpty)
                }
                if !flagged.isEmpty {
                    HStack {
                        ForEach(groups, id: \.self) { group in
                            let list = flagged.filter { tags[$0.ledgerKey.rowKey] == group }
                            if !list.isEmpty {
                                VStack(alignment: .leading) {
                                    PulseNote(group)
                                    PulseFigure(value(list.reduce(0) { $0 - $1.amount }), PS.strong)
                                }.pulseTile()
                            }
                        }
                    }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.x3) {
                    ForEach(visible.prefix(limit), id: \.reviewID) { row in
                        let key = row.ledgerKey.rowKey
                        HStack {
                            VStack(alignment: .leading) {
                                Text(row.displayName).font(PS.strong).lineLimit(1)
                                PulseNote(row.date.formatted(date: .abbreviated, time: .omitted) + " / " + row.category)
                            }
                            Spacer()
                            Text(value(-row.amount)).monospacedDigit()
                            if let scan {
                                Button("Attach") {
                                    if state.attach(scan, to: row) { self.scan = nil }
                                }.disabled(state.receipt(for: row) != nil)
                            } else {
                                Menu(tags[key] ?? "Tag for review") {
                                    ForEach(groups, id: \.self) { group in
                                        Button(group) { state.updateTags { $0.setTaxGroup(group, for: row.ledgerKey) } }
                                    }
                                    if tags[key] != nil { Button("Remove tag") { state.updateTags { $0.setTaxGroup(nil, for: row.ledgerKey) } } }
                                }.frame(width: 160)
                            }
                        }
                        if let receipt = state.receipt(for: row) {
                            DisclosureGroup("Receipt  " + value(receipt.total ?? 0)) {
                                if row.splitParentID == nil {
                                    ReceiptLines(state: state, row: row, receipt: receipt)
                                } else {
                                    itemList(receipt)
                                }
                                Button("Remove receipt") { state.removeReceipt(from: row) }
                            }
                        }
                        Rule()
                    }
                    if visible.count > limit { Button("Show more") { limit += 40 } }
                }
            }
        }.padding(PS.inset).frame(width: 740, height: 610).background(PS.panel).foregroundStyle(PS.ink)
            .task(id: state.ledgerRevision) {
                let analytics = state.analytics, end = state.throughToday
                let next = try? await AppState.background {
                    analytics.recordedExpenses(from: .distantPast, through: end).filter {
                        $0.merchant != LedgerOverlay.privateLabel
                    }.sorted { $0.date > $1.date }
                }
                if !Task.isCancelled { rows = next ?? [] }
            }
            .onDisappear { task?.cancel() }
            .onChange(of: state.currency) { dismiss() }
            .onChange(of: state.isLocked) { dismiss() }
            .fileExporter(isPresented: $exporting, document: summary, contentType: .commaSeparatedText,
                          defaultFilename: "Stashed-review-\(selected)") { result in
                if case .failure = result { issue = "Couldn’t save the summary." }
                summary = nil
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.jpeg,.png,.heic,.tiff]) { choice in
                guard case .success(let url) = choice else { return }
                read(url)
            }
    }
    @ViewBuilder func itemList(_ receipt: Receipt) -> some View {
        if let items = receipt.items {
            ScrollView {
                ForEach(items.indices, id: \.self) { i in
                    HStack { Text(items[i].name); Spacer(); Text(value(items[i].amount)) }
                }
            }.frame(maxHeight: 120)
        }
    }
    func read(_ url: URL) {
        issue = nil
        scan = nil
        scanning = true
        let session = state.session
        task = Task {
            defer { scanning = false }
            do {
                let data = try await AppState.background {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw CocoaError(.fileReadUnknown) }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    return try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data()
                }
                try Task.checkCancellation()
                guard state.session == session else { return }
                let found = try await state.readReceipt(data)
                try Task.checkCancellation()
                guard state.session == session else { return }
                scan = found.receipt
                matched = Set(found.matches.map(\.id))
            } catch { if !Task.isCancelled { issue = "Couldn’t read this receipt. Choose a clear image under 32 MB." } }
        }
    }
}

private extension LedgerTransaction {
    var reviewID: FinanceCore.TransactionKey { FinanceCore.TransactionKey(self) }
}

struct ReviewSummary: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    let data: Data
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }

    init(year: Int, currency: String, groups: [String], rows: [LedgerTransaction], tags: [String:String]) {
        // Only fixed labels and numbers. Never export receipt text, merchant or account identifiers.
        var csv = "year,currency,group,expenses,refunds,net\n"
        for group in groups where ["Business","Charity","Education","Health","Other"].contains(group) {
            let amounts = rows.filter { tags[$0.ledgerKey.rowKey] == group }.map(\.amount)
            if amounts.isEmpty { continue }
            let spent = amounts.filter { $0 < 0 }.reduce(Decimal.zero,-)
            let refunded = amounts.filter { $0 > 0 }.reduce(Decimal.zero,+)
            let values = [spent, refunded, spent - refunded].map { NSDecimalNumber(decimal: $0).stringValue }
            csv += "\(year),\(currency),\(group)," + values.joined(separator:",") + "\n"
        }
        data = Data(csv.utf8)
    }
}

private struct ReceiptLines: View {
    let state: AppState
    let row: LedgerTransaction
    let receipt: Receipt
    struct Draft: Identifiable {
        let id = UUID()
        var label: String
        var cost: String
        var category: String
    }
    @State private var lines: [Draft] = []
    @State private var confirming = false
    var body: some View {
        let items = lines.compactMap { draft -> Receipt.Item? in
            guard let amount = parsedMoney(draft.cost, currency: state.currency) else { return nil }
            return Receipt.Item(name: draft.label, amount: amount, category: draft.category)
        }
        let reviewed = items.count == lines.count ? receipt.reviewed(items, currency: state.currency) : nil
        let split = receipt.split(for: row.amount, currency: state.currency)
        VStack(alignment: .leading, spacing: Space.x2) {
            ForEach($lines) { $line in
                HStack {
                    TextField("Item", text: $line.label).accessibilityLabel("Item")
                    TextField("Amount", text: $line.cost).accessibilityLabel("Amount").frame(width: 105)
                    Picker("Category", selection: $line.category) {
                        ForEach(planningCategories(state: state, selected: line.category), id: \.self) { category in
                            Text(category).tag(category)
                        }
                    }.labelsHidden().frame(width: 170)
                    Button("Remove") { lines.removeAll { $0.id == line.id } }
                }
            }
            HStack {
                Button("Add item") { lines.append(Draft(label: "", cost: "", category: row.category)) }.disabled(lines.count >= 200)
                PulseNote("Remaining  " + money((receipt.total ?? 0) - items.reduce(0) { $0 + $1.amount }, state.currency, cents: true))
                Spacer()
                Button("Save items") {
                    if let reviewed { _ = state.attach(reviewed, to: row) }
                }.disabled(reviewed == nil || reviewed == receipt)
                Button("Split purchase…") { confirming = true }.disabled(split == nil || reviewed != receipt)
            }
            PulseNote("Match the receipt total first", info: "Save items that add up to the receipt total. Splitting also needs the exact charge amount.")
        }
        .onAppear {
            lines = (receipt.items ?? []).map {
                Draft(label: $0.name, cost: $0.amount.formatted(.number.grouping(.never).precision(.fractionLength(0...9))), category: $0.category ?? row.category)
            }
        }
        .confirmationDialog("Apply each item’s category to this purchase?", isPresented: $confirming) {
            Button("Split purchase") {
                if let split, state.receipt(for: row) == receipt, state.overlay.splits[row.ledgerKey] == nil {
                    state.setSplit(split, for: row)
                }
            }
        }
    }
}
