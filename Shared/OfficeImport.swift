import Compression
import CoreText
import UIKit
import UniformTypeIdentifiers

enum OfficeImport {
    static let extensions = ["docx", "xlsx", "xlsm", "rtf", "txt", "csv"]
    static var types: [UTType] { extensions.compactMap { UTType(filenameExtension: $0) } }

    static func write(_ input: URL, to target: URL) throws {
        let size = try input.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...48_000_000).contains(size) else { throw PDFIssue.officeFormat }
        let bytes = try Data(contentsOf: input, options: .mappedIfSafe)
        switch input.pathExtension.lowercased() {
        case "docx":
            let archive = try WordArchive(bytes)
            let document = WordBody(archive: archive)
            try document.read()
            try render(document.blocks, settings: document.paper, to: target)
        case "rtf":
            let text = try NSAttributedString(data: bytes, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                              documentAttributes: nil)
            guard !text.containsAttachments(in: NSRange(location: 0, length: text.length))
            else { throw PDFIssue.officeLayout }
            try render([.text(text)], settings: Paper(), to: target)
        case "xlsx", "xlsm":
            try OfficeWorkbook.write(WordArchive(bytes), to: target)
        case "txt", "csv":
            guard let string = String(data: bytes, encoding: .utf8) ??
                (bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff])
                    ? String(data: bytes, encoding: .utf16) : nil) else { throw PDFIssue.officeFormat }
            let text = NSAttributedString(string: string, attributes: [.font: UIFont.systemFont(ofSize: 12)])
            try render([.text(text)], settings: Paper(), to: target)
        default: throw PDFIssue.officeFormat
        }
    }

    fileprivate enum Block {
        case text(NSAttributedString)
        case image(UIImage, CGSize)
        case pageBreak
    }

    fileprivate struct Paper {
        var width: CGFloat = 612
        var height: CGFloat = 792
        var top: CGFloat = 54
        var bottom: CGFloat = 54
        var left: CGFloat = 54
        var right: CGFloat = 54
        var page: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
        var body: CGRect { CGRect(x: left, y: top, width: width - left - right, height: height - top - bottom) }
        var valid: Bool { (100...3000).contains(width) && (100...3000).contains(height)
            && min(top, bottom, left, right) >= 0 && body.width >= 50 && body.height >= 50 }
    }

    private static func render(_ elements: [Block], settings: Paper, to target: URL) throws {
        guard settings.valid, elements.contains(where: {
            switch $0 {
            case let .text(value): return !value.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .image: return true
            case .pageBreak: return false
            }
        }) else { throw PDFIssue.officeFormat }
        let body = settings.body
        var renderingIssue: PDFIssue?
        try UIGraphicsPDFRenderer(bounds: settings.page).writePDF(to: target) { render in
            var y = body.minY
            var pages = 0
            func newPage() {
                render.beginPage()
                y = body.minY
                pages += 1
            }
            newPage()
            for block in elements {
                switch block {
                case .pageBreak:
                    newPage()
                case let .image(image, preferred):
                    let scale = min(1, body.width / preferred.width, body.height / preferred.height)
                    let size = CGSize(width: preferred.width * scale, height: preferred.height * scale)
                    if y + size.height > body.maxY { newPage() }
                    image.draw(in: CGRect(x: body.minX, y: y, width: size.width, height: size.height))
                    y += size.height + 4
                case let .text(text):
                    let setter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
                    var offset = 0
                    while offset < text.length {
                        if y + 16 > body.maxY { newPage() }
                        let path = CGPath(rect: CGRect(x: 0, y: 0, width: body.width, height: body.maxY - y),
                                          transform: nil)
                        let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
                        let visible = CTFrameGetVisibleStringRange(frame)
                        if visible.length == 0 {
                            if y == body.minY { renderingIssue = .officeLayout; return }
                            newPage()
                            continue
                        }
                        let context = render.cgContext
                        context.saveGState()
                        context.textMatrix = .identity
                        context.translateBy(x: body.minX, y: body.maxY)
                        context.scaleBy(x: 1, y: -1)
                        CTFrameDraw(frame, context)
                        context.restoreGState()
                        offset += visible.length
                        if offset < text.length {
                            newPage()
                        } else {
                            let used = CTFramesetterSuggestFrameSizeWithConstraints(
                                setter, visible, nil, CGSize(width: body.width, height: body.height), nil)
                            y += max(12, ceil(used.height))
                        }
                        if pages > 1000 { renderingIssue = .officeLayout; return }
                    }
                }
                if pages > 1000 { renderingIssue = .officeLayout; return }
            }
        }
        if let renderingIssue { throw renderingIssue }
        try Workspace.protect(target)
        _ = try PDFWork.open(target)
    }
}

struct WordArchive {
    private struct Member {
        let method: Int
        let stored: Int
        let expanded: Int
        let offset: Int
    }

    private let bytes: Data
    private let members: [String: Member]
    private let directoryStart: Int

    func contains(_ name: String) -> Bool { members[name] != nil }

    init(_ bytes: Data) throws {
        self.bytes = bytes
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22,
                                                  through: max(0, bytes.count - 65_557), by: -1)
            .first(where: { bytes.uint($0, 4) == 0x06054b50 && $0 + 22 + bytes.uint($0 + 20, 2) == bytes.count }),
              bytes.uint(end + 4, 4) == 0, bytes.uint(end + 8, 2) == bytes.uint(end + 10, 2)
        else { throw PDFIssue.officeFormat }
        let count = bytes.uint(end + 10, 2)
        let start = bytes.uint(end + 16, 4)
        var offset = start
        let limit = offset + bytes.uint(end + 12, 4)
        guard count <= 10_000, limit <= end else { throw PDFIssue.officeFormat }
        var entries: [String: Member] = [:]
        for _ in 0..<count {
            guard offset + 46 <= limit, bytes.uint(offset, 4) == 0x02014b50 else { throw PDFIssue.officeFormat }
            let length = bytes.uint(offset + 28, 2)
            let next = offset + 46 + length + bytes.uint(offset + 30, 2) + bytes.uint(offset + 32, 2)
            guard next <= limit, bytes.uint(offset + 8, 2) & 1 == 0, bytes.uint(offset + 34, 2) == 0,
                  let name = String(data: bytes.subdata(in: (offset + 46)..<(offset + 46 + length)), encoding: .utf8),
                  entries[name] == nil else { throw PDFIssue.officeFormat }
            entries[name] = Member(method: bytes.uint(offset + 10, 2), stored: bytes.uint(offset + 20, 4),
                                   expanded: bytes.uint(offset + 24, 4), offset: bytes.uint(offset + 42, 4))
            offset = next
        }
        directoryStart = start
        members = entries
    }

    func read(_ name: String) throws -> Data {
        guard let item = members[name], item.expanded <= 24_000_000,
              item.offset + 30 <= directoryStart, bytes.uint(item.offset, 4) == 0x04034b50,
              bytes.uint(item.offset + 6, 2) & 1 == 0, bytes.uint(item.offset + 8, 2) == item.method else {
            throw PDFIssue.officeFormat
        }
        let nameStart = item.offset + 30
        let nameEnd = nameStart + bytes.uint(item.offset + 26, 2)
        let start = nameEnd + bytes.uint(item.offset + 28, 2)
        let end = start + item.stored
        guard end <= directoryStart,
              String(data: bytes.subdata(in: nameStart..<nameEnd), encoding: .utf8) == name else {
            throw PDFIssue.officeFormat
        }
        let compressed = bytes.subdata(in: start..<end)
        if item.method == 0, item.stored == item.expanded { return compressed }
        guard item.method == 8, !compressed.isEmpty else { throw PDFIssue.officeFormat }
        return try Self.inflate(compressed, expandedSize: item.expanded)
    }

    private static func inflate(_ compressed: Data, expandedSize: Int) throws -> Data {
        var output = Data(count: expandedSize + 1)
        try output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            try compressed.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                try withUnsafeTemporaryAllocation(of: compression_stream.self, capacity: 1) { storage in
                    let stream = storage.baseAddress!
                    guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
                            == COMPRESSION_STATUS_OK else { throw PDFIssue.officeFormat }
                    defer { compression_stream_destroy(stream) }
                    stream.pointee.src_ptr = src.bindMemory(to: UInt8.self).baseAddress!
                    stream.pointee.src_size = src.count
                    stream.pointee.dst_ptr = dst.bindMemory(to: UInt8.self).baseAddress!
                    stream.pointee.dst_size = dst.count
                    let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    guard status == COMPRESSION_STATUS_END, stream.pointee.src_size == 0,
                          stream.pointee.dst_size == 1 else { throw PDFIssue.officeFormat }
                }
            }
        }
        output.removeLast()
        return output
    }
}

private extension Data {
    func uint(_ start: Int, _ count: Int) -> Int {
        var value = 0
        for index in 0..<count { value |= Int(self[start + index]) << (index * 8) }
        return value
    }
}

private final class WordBody: NSObject, XMLParserDelegate {
    let archive: WordArchive
    var paper = OfficeImport.Paper()
    private(set) var blocks: [OfficeImport.Block] = []
    private var relationships: [String: String] = [:]
    private var paragraph = NSMutableAttributedString(string: "")
    private var alignment = NSTextAlignment.natural
    private var readingText = false
    private var readingRelationships = false
    private var layoutUnsupported = false
    private var inTable = false
    private var sectionCount = 0
    private var bold = false
    private var italic = false
    private var underline = false
    private var points: CGFloat = 11
    private var ink = UIColor.black
    private var extent: CGSize?

    init(archive: WordArchive) { self.archive = archive }

    func read() throws {
        if let data = try? archive.read("word/_rels/document.xml.rels") {
            readingRelationships = true
            try parse(data)
            readingRelationships = false
        }
        try parse(archive.read("word/document.xml"))
        if layoutUnsupported { throw PDFIssue.officeLayout }
    }

    private func parse(_ data: Data) throws {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        guard parser.parse() else { throw PDFIssue.officeFormat }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributes: [String: String]) {
        if readingRelationships {
            if name == "Relationship", let key = attributes["Id"], let target = attributes["Target"],
               attributes["TargetMode"] != "External", target.hasPrefix("media/"), !target.contains("..") {
                relationships[key] = "word/" + target
            }
            return
        }
        func attribute(_ key: String) -> String? {
            attributes[key] ?? attributes.first(where: { $0.key.hasSuffix(":" + key) })?.value
        }
        func length(_ key: String, fallback: CGFloat) -> CGFloat {
            guard let string = attribute(key), let number = Double(string), number.isFinite else { return fallback }
            return CGFloat(number / 20)
        }
        switch name {
        case "p":
            if !inTable { finishParagraph() }
            alignment = .natural
        case "r":
            bold = false
            italic = false
            underline = false
            points = 11
            ink = .black
        case "t": readingText = true
        case "b": bold = !["0", "false", "off"].contains(attribute("val") ?? "")
        case "i": italic = !["0", "false", "off"].contains(attribute("val") ?? "")
        case "u": underline = attribute("val") != "none"
        case "sz": points = min(144, max(6, length("val", fallback: 1.1) * 10))
        case "color":
            if let raw = attribute("val"), raw.count == 6, let color = UInt32(raw, radix: 16) {
                ink = UIColor(red: CGFloat(color >> 16) / 255, green: CGFloat((color >> 8) & 255) / 255,
                              blue: CGFloat(color & 255) / 255, alpha: 1)
            }
        case "jc":
            alignment = ["right": .right, "center": .center, "both": .justified][attribute("val") ?? ""] ?? .natural
        case "tab": append("\t")
        case "br":
            if attribute("type") == "page" { finishParagraph(); blocks.append(.pageBreak) }
            else { append("\n") }
        case "pageBreakBefore":
            if !["0", "false", "off"].contains(attribute("val") ?? "") { blocks.append(.pageBreak) }
        case "tbl":
            if inTable { layoutUnsupported = true }
            finishParagraph()
            inTable = true
        case "sectPr":
            sectionCount += 1
            if sectionCount > 1 { layoutUnsupported = true }
        case "pgSz":
            paper.width = length("w", fallback: paper.width)
            paper.height = length("h", fallback: paper.height)
        case "pgMar":
            paper.top = length("top", fallback: paper.top)
            paper.bottom = length("bottom", fallback: paper.bottom)
            paper.left = length("left", fallback: paper.left)
            paper.right = length("right", fallback: paper.right)
        case "extent":
            if let width = attribute("cx").flatMap({ Double($0) }),
               let height = attribute("cy").flatMap({ Double($0) }), width > 0, height > 0, width.isFinite, height.isFinite {
                extent = CGSize(width: CGFloat(width / 12700), height: CGFloat(height / 12700))
            }
        case "blip":
            guard let id = attribute("embed"), let path = relationships[id], let data = try? archive.read(path),
                  let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
                layoutUnsupported = true
                return
            }
            finishParagraph()
            blocks.append(.image(image, extent ?? image.size))
            extent = nil
        case "altChunk", "object", "pict", "txbxContent", "footnoteReference", "endnoteReference", "chart",
             "headerReference", "footerReference", "numPr", "ins", "del", "sdt", "instrText":
            layoutUnsupported = true
        case "cols":
            if (attribute("num").flatMap(Int.init) ?? 1) > 1 { layoutUnsupported = true }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if readingText { append(string) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if readingRelationships { return }
        switch name {
        case "t": readingText = false
        case "p":
            if !inTable { finishParagraph(evenIfEmpty: true) }
        case "tc": append("\t")
        case "tr": finishParagraph()
        case "tbl": inTable = false
        default: break
        }
    }

    private func append(_ text: String) {
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        let base = UIFont.systemFont(ofSize: points)
        let font = base.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: points) } ?? base
        paragraph.append(NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: ink, .underlineStyle: underline ? NSUnderlineStyle.single.rawValue : 0
        ]))
    }

    private func finishParagraph(evenIfEmpty: Bool = false) {
        guard evenIfEmpty || paragraph.length > 0 else { return }
        append("\n")
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.paragraphSpacing = inTable ? 3 : 5
        paragraph.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: paragraph.length))
        blocks.append(.text(NSAttributedString(attributedString: paragraph)))
        paragraph = NSMutableAttributedString(string: "")
    }
}
