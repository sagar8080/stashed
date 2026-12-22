import AppKit
import FinanceServices
import MetricKit
import SwiftUI
import UniformTypeIdentifiers

/// Lets macOS hand over what it recorded about crashes and hangs. Nothing is kept or sent.
final class DiagnosticsSubscriber: NSObject, MXMetricManagerSubscriber, Sendable {
    static let shared = DiagnosticsSubscriber()
    func start() { MXMetricManager.shared.add(self) }

    static var failures: [ProblemReport.Failure] {
        MXMetricManager.shared.pastDiagnosticPayloads.reversed().flatMap { ProblemReport.failures(in: $0.jsonRepresentation()) }
    }
}

extension ProblemReport {
    /// About this Mac and this copy of Stashed. It takes nothing from the workspace.
    static func current(failures: [Failure]) -> ProblemReport {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var name = [UInt8](repeating: 0, count: max(1, size))
        sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0)
        func info(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
        return ProblemReport(version: info("CFBundleShortVersionString"), build: info("CFBundleVersion"), system: ProcessInfo.processInfo.operatingSystemVersion,
                             chip: String(decoding: name.prefix { $0 != 0 }, as: UTF8.self), memory: ProcessInfo.processInfo.physicalMemory, failures: failures)
    }
}

/// The whole report, readable before anything is done with it.
struct ProblemReportWindow: View {
    @Environment(\.openURL) private var openURL
    @State private var report: ProblemReport?
    @State private var copied = false
    @State private var problem: String?

    init(report: ProblemReport? = nil) { _report = State(initialValue: report) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            VStack(alignment: .leading, spacing: Space.x1) {
                Text("Report a problem").font(PS.title).accessibilityAddTraits(.isHeader)
                Text("This is all of it. Nothing is sent: save or copy it, and choose who sees it.")
                    .font(.role(.body)).foregroundStyle(Color.textSecondary)
            }
            ScrollView {
                Text(report?.text ?? "").font(.role(.code)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("problem-report-text")
            }.frame(height: 280).reportSurface()
            HStack {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color.caution).font(.role(.body)) }
                Button("GitHub Issues") { openURL(ReleaseCheck.issues) }.buttonStyle(TextLink())
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    guard let report else { return }
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(report.text, forType: .string)
                }.accessibilityIdentifier("problem-report-copy")
                Button("Save…", action: save).buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("problem-report-save")
            }.disabled(report == nil)
        }
        .padding(PS.gap).frame(width: 520).fixedSize(horizontal: false, vertical: true)
        .background(PS.canvas).foregroundStyle(PS.ink).tint(PS.accent).buttonStyle(QuietButton())
        .task { if report == nil { report = .current(failures: DiagnosticsSubscriber.failures) } }
    }

    private func save() {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Stashed problem report.txt"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try Data(report.text.utf8).write(to: url, options: .atomic); problem = nil }
            catch { problem = "The report couldn’t be saved there." }
        }
    }
}
