// Synthetic CSV handoff through encrypted commit and Overview calculations.
// No user files, live vault or GUI. The driver launches fresh processes for cold trials.
import FinanceCore
import FinanceIntegrations
import FinanceStorage
import Foundation

@main
struct MeasureIntake {
    static func main() async throws {
        if CommandLine.arguments.count == 2, ["interrupt", "recover"].contains(CommandLine.arguments[1]) {
            return try CrashCheck.run(interrupt: CommandLine.arguments[1] == "interrupt")
        }
        guard CommandLine.arguments.count == 3, let count = Int(CommandLine.arguments[1]), [1, 12].contains(count),
              let runs = Int(CommandLine.arguments[2]), [1, 31].contains(runs) else { exit(2) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try (0..<count).map { index -> URL in
            let file = dir.appendingPathComponent(UUID().uuidString + ".csv")
            var rows = ["Institution,Example Bank", "Checking account statement", "Account ending in \(1000 + index)",
                        "Currency,USD", "Statement period: 2025-01-01 to 2025-01-31", "Opening balance,0.00",
                        "Closing balance as of 2025-01-31,901.00", "Date,Description,Amount", "2025-01-02,Payroll,1000.00"]
            for i in 1...99 { rows.append("2025-01-12,Whole Foods \(i),-1.00") }
            try Data(rows.joined(separator: "\n").utf8).write(to: file)
            return file
        }
        for round in 0..<runs {
            let store = try LedgerStore(url: dir.appendingPathComponent("test-\(round).sqlite"), key: Data(repeating: 46, count: 32))
            defer { store.close() }
            let begin = DispatchTime.now().uptimeNanoseconds
            let known = try store.documentDigests()
            var documents = [StatementEvidence]()
            try await withThrowingTaskGroup(of: StatementEvidence.self) { group in
                var cursor = files.makeIterator()
                func read(_ file: URL) async throws -> StatementEvidence {
                    try await AutomaticStatement.read(data: Data(contentsOf: file), filename: file.lastPathComponent)
                }
                for _ in 0..<2 {
                    if let file = cursor.next() { group.addTask { try await read(file) } }
                }
                while let item = try await group.next() {
                    documents.append(item)
                    if let file = cursor.next() { group.addTask { try await read(file) } }
                }
            }
            let plan = StatementPlan(documents, stored: .init(), suffixes: [:], known: known)
            guard try store.importDocuments(plan.accepted, group: UUID()) == count, let end = documents.first?.intervals.first?.lastDay else { exit(3) }
            let journal = try EconomicLedger(snapshot: store.snapshot(), overlay: store.overlay())
            let view = OverviewReport(snapshot: journal.presented.snapshot, currency: "USD", ending: end, calendar: .current,
                                      allTime: true, journal: journal)
            guard view.lifetime?.netIncome == Decimal(count * 1000), view.lifetime?.netSpending == Decimal(count * 99),
                  view.financial.values.first?.netSavings == Decimal(count * 901),
                  view.balanceHistory.last?.amount == Decimal(count * 901), view.allEntries.count == count * 100 else {
                FileHandle.standardError.write(Data("Synthetic intake did not reconcile.\n".utf8))
                exit(4)
            }
            if runs == 1 || round > 0 { print(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6) }
        }
    }
}
