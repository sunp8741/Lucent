import Foundation

/// 解析 .xlsx 内容。xlsx 本质上是 zip + XML；这里用系统自带的 unzip 读取部件，
/// 再用 XMLParser 还原每个工作表的单元格。不依赖第三方库。
enum XLSXLoader {

    private static let maxRows = 2000
    private static let maxColumns = 100
    private static let maxSheets = 8

    static func load(url: URL) -> SpreadsheetPreview? {
        let path = url.path

        guard let workbookData = unzipEntry(path: path, entry: "xl/workbook.xml") else {
            return fallbackSingleSheet(path: path)
        }

        let sheetsInfo = WorkbookParser.parse(workbookData)
        if sheetsInfo.isEmpty {
            return fallbackSingleSheet(path: path)
        }

        var relationships: [String: String] = [:]
        if let data = unzipEntry(path: path, entry: "xl/_rels/workbook.xml.rels") {
            relationships = RelationshipsParser.parse(data)
        }

        var sharedStrings: [String] = []
        if let data = unzipEntry(path: path, entry: "xl/sharedStrings.xml") {
            sharedStrings = SharedStringsParser.parse(data)
        }

        var sheets: [SpreadsheetSheet] = []
        var truncated = false

        for info in sheetsInfo.prefix(maxSheets) {
            let target = relationships[info.relationshipID] ?? "worksheets/sheet1.xml"
            let entry = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target

            guard let data = unzipEntry(path: path, entry: entry) else { continue }
            let parsed = WorksheetParser.parse(
                data,
                sharedStrings: sharedStrings,
                maxRows: maxRows,
                maxColumns: maxColumns
            )
            truncated = truncated || parsed.truncated
            sheets.append(
                SpreadsheetSheet(id: info.relationshipID.isEmpty ? info.name : info.relationshipID,
                                 name: info.name,
                                 rows: parsed.rows)
            )
        }

        if sheetsInfo.count > maxSheets {
            truncated = true
        }
        guard !sheets.isEmpty else { return fallbackSingleSheet(path: path) }
        return SpreadsheetPreview(sheets: sheets, isTruncated: truncated)
    }

    // MARK: - Zip

    private static func unzipEntry(path: String, entry: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", path, entry]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 && !data.isEmpty ? data : nil
    }

    private static func fallbackSingleSheet(path: String) -> SpreadsheetPreview? {
        guard let data = unzipEntry(path: path, entry: "xl/worksheets/sheet1.xml") else { return nil }
        let parsed = WorksheetParser.parse(
            data,
            sharedStrings: [],
            maxRows: maxRows,
            maxColumns: maxColumns
        )
        guard !parsed.rows.isEmpty else { return nil }
        return SpreadsheetPreview(
            sheets: [SpreadsheetSheet(id: "sheet1", name: "Sheet 1", rows: parsed.rows)],
            isTruncated: parsed.truncated
        )
    }
}

// MARK: - XML parsers

private extension XMLParserDelegate {
    static func localName(_ elementName: String) -> String {
        elementName.split(separator: ":").last.map(String.init) ?? elementName
    }
}

private final class WorkbookParser: NSObject, XMLParserDelegate {
    struct SheetInfo {
        let name: String
        let relationshipID: String
    }

    private var sheets: [SheetInfo] = []

    static func parse(_ data: Data) -> [SheetInfo] {
        let parser = WorkbookParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.sheets
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard Self.localName(elementName) == "sheet" else { return }
        let name = attributeDict["name"] ?? "Sheet \(sheets.count + 1)"
        let relationshipID = attributeDict["r:id"] ?? attributeDict["id"] ?? ""
        sheets.append(SheetInfo(name: name, relationshipID: relationshipID))
    }
}

private final class RelationshipsParser: NSObject, XMLParserDelegate {
    private var relationships: [String: String] = [:]

    static func parse(_ data: Data) -> [String: String] {
        let parser = RelationshipsParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.relationships
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard Self.localName(elementName) == "Relationship",
              let id = attributeDict["Id"],
              let target = attributeDict["Target"]
        else { return }
        relationships[id] = target
    }
}

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    private var strings: [String] = []
    private var current = ""
    private var collecting = false

    static func parse(_ data: Data) -> [String] {
        let parser = SharedStringsParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.strings
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch Self.localName(elementName) {
        case "si":
            current = ""
        case "t":
            collecting = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collecting {
            current += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch Self.localName(elementName) {
        case "t":
            collecting = false
        case "si":
            strings.append(current)
        default:
            break
        }
    }
}

private final class WorksheetParser: NSObject, XMLParserDelegate {
    struct Result {
        let rows: [[String]]
        let truncated: Bool
    }

    private let sharedStrings: [String]
    private let maxRows: Int
    private let maxColumns: Int

    private var rows: [[String]] = []
    private var currentRow: [String] = []
    private var currentColumn = 0
    private var currentType = ""
    private var value = ""
    private var inlineText = ""
    private var collectingValue = false
    private var collectingInline = false
    private var truncated = false
    private var stopped = false

    init(sharedStrings: [String], maxRows: Int, maxColumns: Int) {
        self.sharedStrings = sharedStrings
        self.maxRows = maxRows
        self.maxColumns = maxColumns
    }

    static func parse(
        _ data: Data,
        sharedStrings: [String],
        maxRows: Int,
        maxColumns: Int
    ) -> Result {
        let parser = WorksheetParser(
            sharedStrings: sharedStrings,
            maxRows: maxRows,
            maxColumns: maxColumns
        )
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return Result(rows: parser.rows, truncated: parser.truncated)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard !stopped else {
            parser.abortParsing()
            return
        }

        switch Self.localName(elementName) {
        case "row":
            if let raw = attributeDict["r"], let number = Int(raw), number > 1 {
                while rows.count < number - 1, rows.count < maxRows {
                    rows.append([])
                }
            }
            currentRow = []
            currentColumn = 0

        case "c":
            if let reference = attributeDict["r"] {
                currentColumn = columnIndex(from: reference)
            }
            currentType = attributeDict["t"] ?? ""
            value = ""
            inlineText = ""

        case "v":
            collectingValue = true
            value = ""

        case "is":
            collectingInline = true
            inlineText = ""

        case "t":
            collectingInline = true

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collectingValue {
            value += string
        }
        if collectingInline {
            inlineText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch Self.localName(elementName) {
        case "v":
            collectingValue = false
        case "t":
            collectingInline = false
        case "is":
            collectingInline = false
        case "c":
            commitCell()
        case "row":
            rows.append(currentRow)
            currentRow = []
            if rows.count >= maxRows {
                truncated = true
                stopped = true
                parser.abortParsing()
            }
        default:
            break
        }
    }

    private func commitCell() {
        guard currentColumn < maxColumns else {
            truncated = true
            return
        }
        let text: String
        switch currentType {
        case "s":
            if let index = Int(value), sharedStrings.indices.contains(index) {
                text = sharedStrings[index]
            } else {
                text = ""
            }
        case "inlineStr":
            text = inlineText
        case "b":
            text = value == "1" ? "TRUE" : "FALSE"
        default:
            text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        while currentRow.count <= currentColumn {
            currentRow.append("")
        }
        currentRow[currentColumn] = text
        currentColumn += 1
    }

    private func columnIndex(from reference: String) -> Int {
        var index = 0
        for character in reference.uppercased() {
            guard character.isLetter else { break }
            index = index * 26 + Int(character.unicodeScalars.first!.value - 64)
        }
        return max(0, index - 1)
    }
}
