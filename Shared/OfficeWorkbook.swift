import UIKit

enum OfficeWorkbook {
    static func write(_ archive: WordArchive, to target: URL) throws {
        let book = try WorkbookXML.read(archive.read("xl/workbook.xml"), role: .book)
        let links = try WorkbookXML.read(archive.read("xl/_rels/workbook.xml.rels"), role: .links)
        let shared = archive.contains("xl/sharedStrings.xml")
            ? try WorkbookXML.read(archive.read("xl/sharedStrings.xml"), role: .shared).strings : []
        var sheets: [(label: String, rows: [[Int: String]])] = []
        guard (1...100).contains(book.sheets.count) else { throw PDFIssue.officeLayout }
        var totalCells = 0
        for sheet in book.sheets {
            guard let path = links.links[sheet.id] else { throw PDFIssue.officeLayout }
            let content = try WorkbookXML.read(archive.read(path), role: .sheet, shared: shared)
            totalCells += content.rows.reduce(0) { $0 + $1.count }
            guard totalCells <= 80_000 else { throw PDFIssue.officeLayout }
            sheets.append((sheet.name, content.rows))
        }
        try render(sheets, to: target)
    }

    private static func render(_ sheets: [(label: String, rows: [[Int: String]])], to target: URL) throws {
        let bounds = CGRect(x: 0, y: 0, width: 792, height: 612)
        let grid = bounds.insetBy(dx: 35, dy: 35)
        let columnsPerPage = 7
        let measure: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10),
                                                    .foregroundColor: UIColor.black]
        let header: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 15),
                                                      .foregroundColor: UIColor.black]
        var layoutValid = true
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: target) { render in
            var rendered = 0
            for (label, rows) in sheets {
                let last = rows.compactMap { $0.keys.max() }.max() ?? 0
                for first in stride(from: 0, through: last, by: columnsPerPage) {
                    let columns = first...min(last, first + columnsPerPage - 1)
                    let width = grid.width / CGFloat(columns.count)
                    var y: CGFloat = 0
                    func beginPage() {
                        render.beginPage()
                        rendered += 1
                        let heading = label + (last >= columnsPerPage
                            ? " · \(columnName(columns.lowerBound))–\(columnName(columns.upperBound))" : "")
                        (heading as NSString).draw(at: grid.origin, withAttributes: header)
                        y = grid.minY + 30
                    }
                    beginPage()
                    for row in rows {
                        let cells = columns.map { (row[$0] ?? "") as NSString }
                        let measured = cells.map {
                            $0.boundingRect(with: CGSize(width: width - 12, height: .greatestFiniteMagnitude),
                                            options: measure, attributes: body, context: nil).height
                        }
                        let height = max(23, ceil(measured.max() ?? 0) + 12)
                        guard height <= grid.height - 30, rendered < 1000 else { layoutValid = false; return }
                        if y + height > grid.maxY { beginPage() }
                        for (index, text) in cells.enumerated() {
                            let cell = CGRect(x: grid.minX + CGFloat(index) * width, y: y, width: width, height: height)
                            render.cgContext.setStrokeColor(UIColor(white: 0.75, alpha: 1).cgColor)
                            render.cgContext.setLineWidth(0.5)
                            render.cgContext.stroke(cell)
                            text.draw(with: cell.insetBy(dx: 6, dy: 6), options: measure, attributes: body, context: nil)
                        }
                        y += height
                    }
                }
            }
        }
        guard layoutValid else { throw PDFIssue.officeLayout }
        try Workspace.protect(target)
        _ = try PDFWork.open(target)
    }

    private static func columnName(_ column: Int) -> String {
        let letter = String(UnicodeScalar(65 + column % 26)!)
        return column < 26 ? letter : columnName(column / 26 - 1) + letter
    }
}

private final class WorkbookXML: NSObject, XMLParserDelegate {
    enum Role { case book, links, shared, sheet }
    let role: Role
    let shared: [String]
    var sheets: [(name: String, id: String)] = []
    var links: [String: String] = [:]
    var strings: [String] = []
    var rows: [[Int: String]] = []

    private var row: [Int: String] = [:]
    private var column = 0
    private var type = ""
    private var text = ""
    private var capturing = false
    private var formula = false
    private var hasCachedValue = false
    private var invalid = false
    private var lastRow = 0
    private var currentRow = 0

    init(role: Role, shared: [String]) {
        self.role = role
        self.shared = shared
    }

    static func read(_ bytes: Data, role: Role, shared: [String] = []) throws -> WorkbookXML {
        let content = WorkbookXML(role: role, shared: shared)
        let parser = XMLParser(data: bytes)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = content
        guard parser.parse(), !content.invalid else { throw PDFIssue.officeLayout }
        return content
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        switch (role, name) {
        case (.book, "sheet"):
            guard let label = attributes["name"],
                  let id = attributes["r:id"] ?? attributes.first(where: { $0.key.hasSuffix(":id") })?.value else {
                invalid = true; return
            }
            if attributes["state"] != "hidden", attributes["state"] != "veryHidden" { sheets.append((label, id)) }
        case (.links, "Relationship"):
            guard let id = attributes["Id"], let target = attributes["Target"],
                  attributes["TargetMode"] != "External", attributes["Type"]?.hasSuffix("/worksheet") == true else { return }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            if path.hasPrefix("xl/worksheets/"), !path.split(separator: "/").contains("..") { links[id] = path }
        case (.shared, "si"): text = ""
        case (.shared, "t"): capturing = true
        case (.sheet, "t"): capturing = type == "inlineStr"
        case (.sheet, "v"):
            hasCachedValue = true
            capturing = type != "inlineStr"
        case (.sheet, "row"):
            row = [:]
            column = 0
            currentRow = attributes["r"].flatMap { Int($0) } ?? (lastRow + 1)
            if !(1...20_000).contains(currentRow) || currentRow <= lastRow { invalid = true }
        case (.sheet, "c"):
            if let address = attributes["r"] {
                let letters = address.utf8.prefix(while: { (65...90).contains($0) })
                guard (1...3).contains(letters.count) else { invalid = true; return }
                column = letters.reduce(0) { $0 * 26 + Int($1) - 64 } - 1
            }
            type = attributes["t"] ?? ""
            text = ""
            formula = false
            hasCachedValue = false
        case (.sheet, "f"): formula = true
        case (.sheet, "drawing"), (.sheet, "legacyDrawing"), (.sheet, "oleObjects"), (.sheet, "mergeCell"):
            invalid = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters value: String) {
        if capturing { text += value }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch (role, name) {
        case (.shared, "si"): strings.append(text)
        case (.shared, "t"), (.sheet, "t"), (.sheet, "v"): capturing = false
        case (.sheet, "c"):
            guard (0..<256).contains(column), text.count < 8000 else { invalid = true; return }
            if type == "s" {
                guard let index = Int(text), shared.indices.contains(index) else { invalid = true; return }
                row[column] = shared[index]
            } else if formula && (!hasCachedValue || (text.isEmpty && type != "str")) {
                invalid = true
            } else if !text.isEmpty {
                row[column] = text
            }
            column += 1
        case (.sheet, "row"):
            guard !invalid else { parser.abortParsing(); return }
            rows.append(contentsOf: repeatElement([:], count: currentRow - lastRow - 1))
            rows.append(row)
            lastRow = currentRow
        default: break
        }
    }
}
