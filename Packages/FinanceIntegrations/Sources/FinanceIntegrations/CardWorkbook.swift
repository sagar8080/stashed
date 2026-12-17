import FinanceCore
import Foundation
import zlib

/// Reads the worksheet parts in memory. No archive member is written to disk.
private struct WorkbookArchive {
    struct Entry {
        let offset, compressed, size, method: Int
        let checksum: UInt32
    }
    let bytes: Data
    var entries: [String: Entry] = [:]
    static let invalid = ProviderError.invalidStatement("This workbook is damaged, encrypted or uses an unsupported ZIP layout. Export it as a new XLSX or CSV.")

    init(_ original: Data) throws {
        let data = original.startIndex == 0 ? original : Data(original)
        bytes = data
        guard data.count >= 22 else { throw Self.invalid }
        var footer: Int?
        for i in stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1) where data[i] == 0x50 {
            if data.u32(i) == 0x06054b50, i + 22 + data.u16(i + 20) == data.count { footer = i; break }
        }
        guard let footer, data.u16(footer + 4) == 0, data.u16(footer + 6) == 0 else { throw Self.invalid }
        let count = data.u16(footer + 10)
        guard count <= 4000 else { throw Self.invalid }
        var index = data.u32(footer + 16)
        var total = 0
        for _ in 0..<count {
            guard index + 46 <= footer, data.u32(index) == 0x02014b50 else { throw Self.invalid }
            let length = data.u16(index + 28), start = index + 46
            let next = start + length + data.u16(index + 30) + data.u16(index + 32)
            guard next <= footer, let name = String(data: data[start..<start + length], encoding: .utf8),
                  entries[name] == nil, data.u16(index + 8) & 1 == 0 else { throw Self.invalid }
            let size = data.u32(index + 24)
            total += size
            guard total <= 128 * 1024 * 1024 else { throw Self.invalid }
            entries[name] = Entry(offset: data.u32(index + 42), compressed: data.u32(index + 20),
                                  size: size, method: data.u16(index + 10), checksum: UInt32(data.u32(index + 16)))
            index = next
        }
    }

    func xml(_ name: String) throws -> SheetXML.Node {
        guard let e = entries[name], e.offset + 30 <= bytes.count, bytes.u32(e.offset) == 0x04034b50,
              e.size > 0, e.size <= 16 * 1024 * 1024 else { throw Self.invalid }
        let start = e.offset + 30 + bytes.u16(e.offset + 26) + bytes.u16(e.offset + 28)
        guard start + e.compressed <= bytes.count else { throw Self.invalid }
        let input = bytes.subdata(in: start..<start + e.compressed)
        let result: Data
        switch e.method {
        case 0: result = input
        case 8:
            var output = Data(count: e.size)
            try output.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
                try input.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                    var stream = z_stream()
                    stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                    stream.avail_in = UInt32(input.count)
                    stream.next_out = target.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = UInt32(target.count)
                    guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Self.invalid }
                    defer { inflateEnd(&stream) }
                    guard inflate(&stream, Z_FINISH) == Z_STREAM_END, stream.total_out == e.size else { throw Self.invalid }
                }
            }
            result = output
        default: throw Self.invalid
        }
        let crc = result.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, UInt32($0.count)) }
        guard result.count == e.size, crc == e.checksum else { throw Self.invalid }
        return try SheetXML.parse(result)
    }
}

private extension Data {
    func u16(_ i: Int) -> Int { Int(self[i]) | Int(self[i + 1]) << 8 }
    func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
}

private final class SheetXML: NSObject, XMLParserDelegate {
    final class Node {
        let name: String
        let attributes: [String: String]
        var children: [Node] = []
        var text = ""
        init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }
        func child(_ name: String) -> Node? { children.first { $0.name == name } }
        var richText: String {
            if let t = child("t") { return t.text }
            return children.filter { $0.name == "r" }.compactMap { $0.child("t")?.text }.joined()
        }
    }

    var stack: [Node] = [Node("document", [:])]
    var nodes = 0
    var forbiddenDeclaration = false

    static func parse(_ bytes: Data) throws -> Node {
        // XML parts can use UTF-16 with or without a byte-order mark. Inspect the
        // same character stream that XMLParser will read, including markup.
        let first = Array(bytes.prefix(2))
        let encoding: String.Encoding
        if first == [0xff, 0xfe] || first == [0xfe, 0xff] { encoding = .utf16 }
        else if first.first == 0 { encoding = .utf16BigEndian }
        else if first.last == 0 { encoding = .utf16LittleEndian }
        else { encoding = .utf8 }
        guard let text = String(data: bytes, encoding: encoding), !text.utf8.contains(0),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else {
            throw WorkbookArchive.invalid
        }
        let reader = SheetXML()
        let parser = XMLParser(data: bytes)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(), !reader.forbiddenDeclaration, reader.stack.count == 1, let root = reader.stack.first?.children.first else { throw WorkbookArchive.invalid }
        return root
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        nodes += 1
        guard nodes <= StatementLimits.xmlElements, stack.count < 48 else { parser.abortParsing(); return }
        let child = Node(String(elementName.split(separator: ":").last ?? ""), attributeDict)
        stack.last?.children.append(child)
        stack.append(child)
    }
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        forbiddenDeclaration = true
        parser.abortParsing()
    }
    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        forbiddenDeclaration = true
        parser.abortParsing()
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text.append(string) }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if stack.count > 1 { stack.removeLast() }
    }
}

enum CardWorkbook {
    static func read(_ data: Data, convention: CardAmountConvention, end: Date?, accountKind: AccountKind? = nil,
                     textBudget: Int = StatementLimits.fileBytes) throws -> CardStatementPreview {
        let zip = try WorkbookArchive(data)
        let book = try zip.xml("xl/workbook.xml"), rels = try zip.xml("xl/_rels/workbook.xml.rels")
        let properties = book.child("workbookPr")?.attributes
        let epoch = ImportValue.day(["1", "true"].contains(properties?["date1904"] ?? "") ? "1904-01-01" : "1899-12-30")!
        func path(_ relation: SheetXML.Node) throws -> String {
            guard let target = relation.attributes["Target"], relation.attributes["TargetMode"] != "External",
                  !target.contains(".."), !target.contains("\\") else { throw WorkbookArchive.invalid }
            return target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
        }
        var strings: [String] = []
        if let rel = rels.children.first(where: { $0.attributes["Type"]?.hasSuffix("/sharedStrings") == true }) {
            strings = try zip.xml(path(rel)).children.filter { $0.name == "si" }.map(\.richText)
        }
        let sheets = book.child("sheets")?.children.filter { $0.name == "sheet" } ?? []
        guard (1...64).contains(sheets.count) else { throw WorkbookArchive.invalid }
        var candidate: CardStatementPreview?
        var unknownSheets: [String] = []
        var visitedParts = Set<String>()
        var remainingText = textBudget
        for sheet in sheets {
            try Task.checkCancellation()
            guard let id = sheet.attributes.first(where: { $0.key.hasSuffix(":id") })?.value,
                  let rel = rels.children.first(where: { $0.attributes["Id"] == id }),
                  let title = sheet.attributes["name"] else { throw WorkbookArchive.invalid }
            // Office sheet names are limited to 31 characters. This name is repeated
            // in every preview row's evidence, independently of cell text budgets.
            guard !title.isEmpty, title.unicodeScalars.prefix(32).count <= 31 else {
                throw ProviderError.invalidStatement("Worksheet names must contain 1–31 characters. Rename the sheet in Excel or Numbers and export again.")
            }
            if rel.attributes["Type"]?.hasSuffix("/chartsheet") == true { continue }
            guard rel.attributes["Type"]?.hasSuffix("/worksheet") == true else { throw WorkbookArchive.invalid }
            let part = try path(rel)
            guard visitedParts.insert(part).inserted else { throw WorkbookArchive.invalid }
            let xml = try zip.xml(part)
            let table = try cells(xml, strings: strings, remainingText: &remainingText)
            if table.contains(where: CardTable.isHeader) {
                guard candidate == nil else {
                    throw ProviderError.invalidStatement("Multiple worksheets contain transactions. Export one card statement at a time.")
                }
                candidate = try CardTable.review(table, source: title, convention: convention, end: end, accountKind: accountKind, excelEpoch: epoch)
            } else if table.contains(where: { $0.contains(where: { !$0.isEmpty }) }) { unknownSheets.append(title) }
        }
        guard var result = candidate else {
            throw ProviderError.invalidStatement("No worksheet has transaction columns. Export a sheet with date, description and amount or debit/credit columns.")
        }
        if !unknownSheets.isEmpty {
            result.issues.append("Other populated worksheets could not be interpreted: \(unknownSheets.joined(separator: ", ")). Export only the transaction sheet.")
        }
        return result
    }

    private static func cells(_ sheet: SheetXML.Node, strings: [String], remainingText: inout Int) throws -> [[String]] {
        guard let body = sheet.child("sheetData") else { throw WorkbookArchive.invalid }
        var table: [[String]] = []
        var allocatedCells = 0
        for row in body.children where row.name == "row" {
            let index = row.attributes["r"].flatMap(Int.init) ?? (table.count + 1)
            guard index > table.count, index <= StatementLimits.rows else { throw WorkbookArchive.invalid }
            while table.count < index - 1 { table.append([]) }
            var fields: [String] = []
            for cell in row.children where cell.name == "c" {
                var column = 0
                if let reference = cell.attributes["r"] {
                    for c in reference.utf8.prefix(while: { (65...90).contains($0) }) {
                        column = column * 26 + Int(c) - 64
                        guard column <= StatementLimits.columns else { throw WorkbookArchive.invalid }
                    }
                } else { column = fields.count + 1 }
                guard column > fields.count, column <= StatementLimits.columns else { throw WorkbookArchive.invalid }
                while fields.count < column - 1 { fields.append("") }
                let value = cell.child("v")?.text ?? ""
                let text: String
                switch cell.attributes["t"] {
                case "s":
                    guard let i = Int(value), strings.indices.contains(i) else { throw WorkbookArchive.invalid }
                    text = strings[i]
                case "inlineStr": text = cell.child("is")?.richText ?? ""
                case "e": throw ProviderError.invalidStatement("The workbook contains a cell error. Correct it and export again.")
                case "d": text = String(value.prefix(10))
                default:
                    guard cell.child("f") == nil || !value.isEmpty else {
                        throw ProviderError.invalidStatement("The workbook contains a formula without a saved value. Recalculate it in Numbers or Excel and save again.")
                    }
                    text = value
                }
                let count = text.utf8.count
                guard count <= StatementLimits.fieldBytes, count <= remainingText else {
                    throw StatementLimits.tableError
                }
                remainingText -= count
                fields.append(text)
            }
            allocatedCells += fields.count
            guard allocatedCells <= StatementLimits.cells else { throw WorkbookArchive.invalid }
            table.append(fields)
        }
        return table
    }
}
