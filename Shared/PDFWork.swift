import CryptoKit
import Foundation
import PDFKit
import UIKit

enum PDFIssue: Error, Equatable {
    case unreadable, cloud, invalid, password, wrongPassword, restricted, interactive, write, noSpace, cameraDenied, cameraUnavailable
    case officeFormat, officeLayout, templateMismatch, transferInvalid, requestIncomplete, editLocked
    case text(page: Int, missingCharacters: [Character])
    indirect case export(details: [String], cause: PDFIssue)

    var message: String {
        switch self {
        case .unreadable: return L.t("issue.unreadable")
        case .cloud: return L.t("issue.cloud")
        case .invalid: return L.t("issue.invalid")
        case .password: return L.t("issue.password")
        case .wrongPassword: return L.t("issue.wrongPassword")
        case .restricted: return L.t("issue.restricted")
        case .interactive: return L.t("issue.interactive")
        case .write: return L.t("issue.write")
        case .noSpace: return L.t("issue.noSpace")
        case .text: return L.t("issue.text")
        case .cameraDenied: return L.t("issue.cameraDenied")
        case .cameraUnavailable: return L.t("issue.cameraUnavailable")
        case .officeFormat: return L.t("core.officeFormat")
        case .officeLayout: return L.t("core.officeLayout")
        case .templateMismatch: return L.t("core.templateMismatch")
        case .transferInvalid: return L.t("core.transferInvalid")
        case .requestIncomplete: return L.t("core.requestIncomplete")
        case .editLocked: return L.t("core.editLocked")
        case let .export(_, cause): return cause.message
        }
    }

    var textDiagnostic: String? {
        guard case let .text(page, missingCharacters) = self else { return nil }
        let details = missingCharacters.map { character in
            let codePoints = character.unicodeScalars.map { String(format: "U+%04X", $0.value) }
            return "\(String(reflecting: String(character))) (\(codePoints.joined(separator: " ")))"
        }
        return "PDFIssue.text (page \(page)): missing characters: \(details.joined(separator: ", "))"
    }

    var exportDiagnostic: String {
        if case let .export(details, cause) = self {
            return (details + [cause.exportDiagnostic]).joined(separator: " | ")
        }
        return textDiagnostic ?? "PDFIssue.\(self)"
    }

    var canRetryExport: Bool {
        switch self {
        case .write, .text: return true
        case let .export(_, cause): return cause.canRetryExport
        default: return false
        }
    }

    static func exportFailure(_ operation: String, causedBy error: Error) -> PDFIssue {
        if let issue = error as? PDFIssue { return .export(details: [operation], cause: issue) }
        let detail = error as NSError
        let underlying = (detail.userInfo[NSUnderlyingErrorKey] as? NSError)
            .map { " (underlying \($0.domain) code \($0.code))" } ?? ""
        return .export(details: ["\(operation) threw \(detail.domain) code \(detail.code)\(underlying)"], cause: storage(error))
    }

    static func storage(_ failure: Error, fallback: PDFIssue = .write) -> PDFIssue {
        let detail = failure as NSError
        if (detail.domain == NSCocoaErrorDomain && detail.code == NSFileWriteOutOfSpaceError)
            || (detail.domain == NSPOSIXErrorDomain && detail.code == 28) { return .noSpace }
        return failure as? PDFIssue ?? fallback
    }
}

struct PageGeometry {
    let size: CGSize
    let pdfToDisplay: CGAffineTransform

    init?(_ page: CGPDFPage) {
        let crop = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard !crop.isEmpty, !crop.isInfinite, crop.width.isFinite, crop.height.isFinite else { return nil }
        let sideways = page.rotationAngle % 180 != 0
        size = sideways ? CGSize(width: crop.height, height: crop.width) : crop.size
        let quartz = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                              rotate: 0, preserveAspectRatio: true)
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        pdfToDisplay = quartz.concatenating(flip)
    }

    var displayToPDF: CGAffineTransform { pdfToDisplay.inverted() }
    var bounds: CGRect { CGRect(origin: .zero, size: size) }

    func render(_ page: CGPDFPage, in context: CGContext) {
        context.saveGState()
        context.clip(to: bounds)
        context.concatenate(pdfToDisplay)
        context.drawPDFPage(page)
        context.restoreGState()
    }

    func image(_ page: CGPDFPage, maxEdge: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let scale = min(maxEdge / max(size.width, size.height), 3)
        let pixels = CGSize(width: max(1, (size.width * scale).rounded(.up)),
                            height: max(1, (size.height * scale).rounded(.up)))
        return UIGraphicsImageRenderer(size: pixels, format: format).image { renderContext in
            let context = renderContext.cgContext
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: pixels))
            context.scaleBy(x: pixels.width / size.width, y: pixels.height / size.height)
            render(page, in: context)
        }
    }
}

struct GuideLine: Equatable {
    let y: CGFloat
    let start: CGFloat
    let end: CGFloat
}

enum Alignment {
    static let threshold: CGFloat = 6

    static func guide(for mark: Mark, lines: [GuideLine], zoom: CGFloat) -> GuideLine? {
        let frame = mark.envelope
        let limit = threshold / max(zoom, 0.01)
        let candidates = lines.filter {
            abs($0.y - frame.maxY) <= limit && $0.start <= frame.midX && $0.end >= frame.midX
        }.sorted { abs($0.y - frame.maxY) < abs($1.y - frame.maxY) }
        guard let first = candidates.first else { return nil }
        if candidates.count > 1,
           abs(abs(candidates[1].y - frame.maxY) - abs(first.y - frame.maxY)) * zoom < 1 {
            return nil
        }
        return first
    }

    static func lines(in image: UIImage, pageSize: CGSize) -> [GuideLine] {
        guard let bitmap = image.cgImage else { return [] }
        let width = min(640, bitmap.width)
        let height = max(1, Int((CGFloat(width) / CGFloat(bitmap.width)) * CGFloat(bitmap.height)))
        guard height <= 1280,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
        let minLength = max(12, width / 9)
        let dx = pageSize.width / CGFloat(width)
        let dy = pageSize.height / CGFloat(height)
        var lines: [GuideLine] = []
        for row in 0..<height {
            var start = 0
            while start < width {
                guard pixels[row * width + start] < 163 else {
                    start += 1
                    continue
                }
                var end = start + 1
                while end < width && pixels[row * width + end] < 163 { end += 1 }
                if end - start >= minLength {
                    let line = GuideLine(y: (CGFloat(row) + 0.5) * dy,
                                         start: CGFloat(start) * dx, end: CGFloat(end) * dx)
                    if !lines.suffix(24).contains(where: {
                        line.y - $0.y <= dy * 2.1 && abs(line.start - $0.start) <= dx * 3
                            && abs(line.end - $0.end) <= dx * 3
                    }) {
                        lines.append(line)
                    }
                }
                start = end
            }
        }
        return lines
    }
}

enum MarkDrawing {
    static func draw(_ mark: Mark, in context: CGContext, image: UIImage? = nil) {
        context.saveGState()
        context.translateBy(x: mark.center.x, y: mark.center.y)
        context.rotate(by: mark.angle)
        context.translateBy(x: -mark.size.width / 2, y: -mark.size.height / 2)
        if mark.tool == .signature {
            (image ?? mark.signature?.image(width: max(256, mark.size.width * 4)))?.draw(in: mark.local)
        } else if mark.tool == .check {
            let w = mark.size.width, h = mark.size.height
            context.setStrokeColor(mark.ink.color.cgColor)
            context.setLineWidth(min(w, h) * mark.weight.width / 35)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.move(to: CGPoint(x: w * 0.18, y: h * 0.53))
            context.addLines(between: [CGPoint(x: w * 0.18, y: h * 0.53),
                                       CGPoint(x: w * 0.40, y: h * 0.76),
                                       CGPoint(x: w * 0.84, y: h * 0.24)])
            context.strokePath()
        } else if mark.tool == .highlight {
            context.setFillColor(UIColor(red: 1, green: 0.83, blue: 0.16, alpha: 0.38).cgColor)
            context.fill(mark.local)
        } else if mark.tool == .field {
            context.setFillColor(UIColor.systemBlue.withAlphaComponent(0.10).cgColor)
            context.fill(mark.local)
            context.setStrokeColor(UIColor.systemBlue.cgColor)
            context.setLineWidth(1.5)
            context.setLineDash(phase: 0, lengths: [4, 3])
            context.stroke(mark.local.insetBy(dx: 1, dy: 1))
            let label = mark.text as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: min(12, mark.size.height * 0.58), weight: .semibold),
                .foregroundColor: UIColor.systemBlue
            ]
            label.draw(with: mark.local.insetBy(dx: 4, dy: 3), options: .truncatesLastVisibleLine,
                       attributes: attributes, context: nil)
        } else {
            let font = UIFont.systemFont(ofSize: mark.size.height * 0.76,
                                         weight: mark.weight == .bold ? .semibold : .regular)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: mark.ink.color]
            let value = mark.text as NSString
            let measured = value.size(withAttributes: attributes)
            let scale = min(1, mark.size.width / max(1, measured.width))
            context.translateBy(x: 0, y: (mark.size.height - measured.height) / 2)
            context.scaleBy(x: scale, y: 1)
            value.draw(at: .zero, withAttributes: attributes)
        }
        context.restoreGState()
    }
}

private final class FlattenedMark: PDFAnnotation {
    var mark: Mark?
    var map = CGAffineTransform.identity

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let mark else { return }
        context.saveGState()
        if let page {
            let origin = page.bounds(for: box).origin
            context.translateBy(x: -origin.x, y: -origin.y)
        }
        context.concatenate(map)
        UIGraphicsPushContext(context)
        MarkDrawing.draw(mark, in: context)
        UIGraphicsPopContext()
        context.restoreGState()
    }
}

enum PDFWork {
    static func copy(_ url: URL, to target: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationIssue: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationIssue) { readable in
            result = Result {
                let meta = try readable.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey,
                                                                  .ubiquitousItemDownloadingStatusKey])
                if meta.ubiquitousItemDownloadingStatus == .notDownloaded { throw PDFIssue.cloud }
                guard meta.isRegularFile == true, let size = meta.fileSize, size > 0 else { throw PDFIssue.invalid }
                try FileManager.default.copyItem(at: readable, to: target)
                try Workspace.protect(target)
                guard try target.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else { throw PDFIssue.unreadable }
            }
        }
        if let result, coordinationIssue == nil { return try result.get() }
        if (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true {
            throw PDFIssue.cloud
        }
        throw PDFIssue.unreadable
    }

    static func fingerprint(_ url: URL) throws -> String {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var hasher = SHA256()
        while let block = try reader.read(upToCount: 1024 * 1024), !block.isEmpty {
            hasher.update(data: block)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func open(_ url: URL, password: String? = nil) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else { throw PDFIssue.invalid }
        if document.isLocked {
            guard let password else { throw PDFIssue.password }
            guard document.unlock(withPassword: password) else { throw PDFIssue.wrongPassword }
        }
        guard document.allowsPrinting, document.allowsCopying, document.allowsDocumentChanges else { throw PDFIssue.restricted }
        guard document.pageCount > 0, let reference = document.documentRef else { throw PDFIssue.invalid }
        if let catalog = reference.catalog {
            var form: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form) { throw PDFIssue.interactive }
            var permissions: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(catalog, "Perms", &permissions) { throw PDFIssue.interactive }
        }
        for index in 0..<document.pageCount {
            try autoreleasepool {
                guard let page = document.page(at: index), let ref = page.pageRef, PageGeometry(ref) != nil else {
                    throw PDFIssue.invalid
                }
                if page.annotations.contains(where: { $0.type != "Link" && $0.type != "/Link" }) {
                    throw PDFIssue.interactive
                }
            }
        }
        return document
    }

    static func export(source: URL, password: String?, draft: Draft, to target: URL) throws -> Int {
        let document = try open(source, password: password)
        let grouped = Dictionary(grouping: draft.marks, by: \.page)
        var attempts: [String] = []
        if draft.keepText && document.pageCount <= 200 && !document.isEncrypted {
            if !grouped.isEmpty, let reference = document.documentRef {
                do {
                    try PDFContentOverlay.write(reference, marks: grouped, to: target)
                    return try verify(target, against: document, keepText: true)
                } catch {
                    let issue = PDFIssue.exportFailure("PDFContentOverlay.write / output verification", causedBy: error)
                    guard issue.canRetryExport else { throw issue }
                    attempts.append(issue.exportDiagnostic)
                }
            }
            do {
                try removeExportAttempt(at: target)
                guard let annotated = PDFDocument(url: source) else {
                    throw PDFIssue.export(details: ["PDFDocument(url: source) returned nil"], cause: .write)
                }
                try burnIn(grouped, in: annotated, to: target)
                return try verify(target, against: document, keepText: true)
            } catch {
                let issue = PDFIssue.exportFailure("PDFKit annotation burn-in / output verification", causedBy: error)
                guard issue.canRetryExport else { throw PDFIssue.export(details: attempts, cause: issue) }
                attempts.append(issue.exportDiagnostic)
            }
        }
        do {
            if !attempts.isEmpty { try removeExportAttempt(at: target) }
            try stream(document, marks: grouped, keepText: draft.keepText, to: target)
            return try verify(target, against: document, keepText: draft.keepText)
        } catch {
            let api = draft.keepText ? "CGContext.drawPDFPage" : "PageGeometry.image"
            let options = "keepText=\(draft.keepText), pageCount=\(document.pageCount), encrypted=\(document.isEncrypted)"
            let issue = PDFIssue.exportFailure("UIGraphicsPDFRenderer.writePDF (\(api), \(options)) / output verification", causedBy: error)
            throw PDFIssue.export(details: attempts, cause: issue)
        }
    }

    private static func removeExportAttempt(at target: URL) throws {
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        do { try FileManager.default.removeItem(at: target) }
        catch { throw PDFIssue.exportFailure("FileManager.removeItem(at: target)", causedBy: error) }
    }

    private static func burnIn(_ grouped: [Int: [Mark]], in document: PDFDocument, to target: URL) throws {
        for (index, marks) in grouped {
            guard let page = document.page(at: index), let ref = page.pageRef,
                  let geometry = PageGeometry(ref) else { throw PDFIssue.invalid }
            for mark in marks {
                let map = geometry.displayToPDF
                let annotation = FlattenedMark(bounds: mark.envelope.applying(map).insetBy(dx: -0.5, dy: -0.5),
                                               forType: .stamp, withProperties: nil)
                annotation.mark = mark
                annotation.map = map
                annotation.shouldPrint = true
                page.addAnnotation(annotation)
            }
        }
        guard document.write(to: target, withOptions: [.burnInAnnotationsOption: true]) else {
            throw PDFIssue.export(details: ["PDFDocument.write(to: target, withOptions: [.burnInAnnotationsOption: true]) returned false"], cause: .write)
        }
    }

    private static func verify(_ target: URL, against document: PDFDocument, keepText: Bool) throws -> Int {
        do { try Workspace.protect(target) }
        catch { throw PDFIssue.exportFailure("FileManager.setAttributes(.protectionKey: .complete, target)", causedBy: error) }
        guard let reopened = PDFDocument(url: target) else {
            throw PDFIssue.export(details: ["PDFDocument(url: target) returned nil"], cause: .write)
        }
        guard !reopened.isLocked, reopened.pageCount == document.pageCount else {
            throw PDFIssue.export(details: ["output PDFDocument.isLocked=\(reopened.isLocked), pageCount=\(reopened.pageCount), expected \(document.pageCount)"], cause: .write)
        }
        for index in 0..<reopened.pageCount {
            try autoreleasepool {
                guard let original = document.page(at: index), let result = reopened.page(at: index),
                      let originalRef = original.pageRef, let resultRef = result.pageRef,
                      let sourceGeometry = PageGeometry(originalRef), let resultGeometry = PageGeometry(resultRef) else {
                    throw PDFIssue.export(details: ["page \(index + 1): PDFDocument.page(at: \(index)), PDFPage.pageRef or page geometry is unavailable"], cause: .write)
                }
                guard abs(sourceGeometry.size.width - resultGeometry.size.width) <= 0.01,
                      abs(sourceGeometry.size.height - resultGeometry.size.height) <= 0.01 else {
                    throw PDFIssue.export(details: ["page \(index + 1): output size \(resultGeometry.size), expected \(sourceGeometry.size)"], cause: .write)
                }
                let unexpected = result.annotations.filter { $0.type != "Link" && $0.type != "/Link" }
                guard unexpected.isEmpty else {
                    let types = unexpected.map { $0.type ?? "unknown" }.joined(separator: ", ")
                    throw PDFIssue.export(details: ["page \(index + 1): PDFPage.annotations still contains \(types)"], cause: .write)
                }
                if keepText {
                    let missing = missingPageCharacters(original.string, in: result.string)
                    if !missing.isEmpty {
                        throw PDFIssue.export(details: ["PDFPage.string (source vs output)"],
                                              cause: .text(page: index + 1, missingCharacters: missing))
                    }
                }
            }
        }
        return reopened.pageCount
    }

    static func preservesPageText(_ original: String?, in exported: String?) -> Bool {
        missingPageCharacters(original, in: exported).isEmpty
    }

    static func missingPageCharacters(_ original: String?, in exported: String?) -> [Character] {
        var missing: [Character: Int] = [:]
        for character in normalizedPageText(original) {
            missing[character, default: 0] += 1
        }
        if missing.isEmpty { return [] }
        for character in normalizedPageText(exported) {
            guard let count = missing[character] else { continue }
            if count == 1 {
                missing.removeValue(forKey: character)
                if missing.isEmpty { return [] }
            } else {
                missing[character] = count - 1
            }
        }
        return Array(missing.keys.sorted().prefix(40))
    }

    private static func normalizedPageText(_ value: String?) -> String {
        (value ?? "").precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
    }

    private static func stream(_ document: PDFDocument, marks: [Int: [Mark]], keepText: Bool, to target: URL) throws {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        var incompletePage: Int?
        try renderer.writePDF(to: target) { output in
            for index in 0..<document.pageCount {
                autoreleasepool {
                    guard let page = document.page(at: index)?.pageRef, let geometry = PageGeometry(page) else {
                        incompletePage = index + 1
                        return
                    }
                    output.beginPage(withBounds: geometry.bounds, pageInfo: [:])
                    if keepText {
                        geometry.render(page, in: output.cgContext)
                    } else {
                        geometry.image(page, maxEdge: 2400).draw(in: geometry.bounds)
                    }
                    for mark in marks[index, default: []] {
                        MarkDrawing.draw(mark, in: output.cgContext)
                    }
                }
                if incompletePage != nil { break }
            }
        }
        if let incompletePage {
            throw PDFIssue.export(details: ["page \(incompletePage): PDFPage.pageRef or page geometry is unavailable"], cause: .invalid)
        }
    }
}
