import FinanceCore
import FinanceIntegrations
import Darwin
import Foundation
import UniformTypeIdentifiers

struct StatementSelection: Equatable, Identifiable {
    let id = UUID()
    let url: URL
}

enum PDFStatementReader: Equatable, Sendable {
    case standard
    case documentRecognition
    case docling(URL)

    var title: String {
        switch self {
        case .standard: "PDF text and OCR"
        case .documentRecognition: "On-device table recognition"
        case .docling: "Docling extraction"
        }
    }
}

struct StatementDocument: Sendable {
    let id: UUID
    let filename: String
    let data: Data

    static let extensions = ["csv", "xlsx", "pdf", "ofx", "qfx"]
    static var types: [UTType] {
        extensions.map { UTType(filenameExtension: $0) ?? UTType(importedAs: "com.stashed.statement." + $0, conformingTo: .data) }
    }
    static func supports(_ url: URL) -> Bool {
        url.isFileURL && extensions.contains(url.pathExtension.lowercased())
    }
    static func read(_ selection: StatementSelection) throws -> StatementDocument {
        let url = selection.url
        guard supports(url) else { throw ProviderError.invalidStatement("Choose a PDF, CSV, XLSX, OFX or QFX statement.") }
        let data = try readFile(at: url, limit: 64 * 1024 * 1024)
        return StatementDocument(id: selection.id, filename: url.lastPathComponent, data: data)
    }

    private static func readFile(at url: URL, limit: Int) throws -> Data {
        guard url.isFileURL else { throw ProviderError.invalidStatement("Choose a local file.") }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_CLOEXEC | O_NONBLOCK) } ?? -1
        }
        guard descriptor >= 0 else { throw ProviderError.invalidStatement("The selected file could not be opened.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else {
            throw ProviderError.invalidStatement("Choose a regular file of up to \(limit / (1024 * 1024)) MiB.")
        }
        var bytes = Data()
        while let chunk = try handle.read(upToCount: min(256 * 1024, limit - bytes.count + 1)), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= limit - bytes.count else { throw ProviderError.invalidStatement("The selected file exceeds the size limit.") }
            bytes.append(chunk)
        }
        return bytes
    }

    func parse(convention: CardAmountConvention, ending: Date?, accountKind: AccountKind? = nil,
               reader: PDFStatementReader = .standard) async throws -> ReviewedStatement {
        let suffix = (filename as NSString).pathExtension.lowercased()
        if reader != .standard {
            guard suffix == "pdf" else { throw ProviderError.invalidStatement("Choose the original PDF for document recognition.") }
        }
        switch reader {
        case .documentRecognition:
            return .tabular(try await CardStatementImporter.previewWithDocumentRecognition(
                data: data, convention: convention, statementEnd: ending, accountKind: accountKind))
        case .docling(let url):
            let evidence = try Self.readFile(at: url, limit: 16 * 1024 * 1024)
            return .tabular(try await CardStatementImporter.preview(doclingJSON: evidence, sourcePDF: data,
                convention: convention, statementEnd: ending, accountKind: accountKind))
        case .standard: break
        }
        if suffix == "ofx" || suffix == "qfx" { return .bank(try OFXImportProvider(data: data).snapshot) }
        return .tabular(try await CardStatementImporter.previewCheckedTwice(data: data, filename: filename,
            convention: convention, statementEnd: ending, accountKind: accountKind))
    }
}

/// A cancelled OCR pass can take a moment to finish. Wait for it before opening the next file.
actor StatementReviewReader {
    private var active: (id: UUID, work: Task<(ReviewedStatement, String), Error>)?

    func read(_ file: StatementSelection, convention: CardAmountConvention, ending: Date?,
              accountKind: AccountKind?, using method: PDFStatementReader = .standard) async throws -> ReviewedStatement {
        try await readWithIdentity(file, convention: convention, ending: ending, accountKind: accountKind, using: method).0
    }

    func readWithIdentity(_ file: StatementSelection, convention: CardAmountConvention, ending: Date?,
                          accountKind: AccountKind?, using method: PDFStatementReader) async throws -> (ReviewedStatement, String) {
        try Task.checkCancellation()
        let previous = active?.work
        previous?.cancel()
        let id = UUID()
        let work = Task.detached(priority: .userInitiated) {
            if let previous { _ = await previous.result }
            try Task.checkCancellation()
            let document = try StatementDocument.read(file)
            let parsed = try await document.parse(convention: convention, ending: ending, accountKind: accountKind, reader: method)
            return (parsed, AutomaticStatement.identity(of: document.data))
        }
        active = (id, work)
        defer { if active?.id == id { active = nil } }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}

enum ReviewedStatement: Sendable {
    case bank(LedgerSnapshot)
    case tabular(CardStatementPreview)
}
