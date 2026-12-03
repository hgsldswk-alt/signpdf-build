import PDFKit
import UIKit

enum PDFPages {
    enum Page: Equatable {
        case original(Int)
        case added(Int)
        case blank
    }

    static func remap<T>(_ elements: [T], using pages: [Page], index: WritableKeyPath<T, Int>) -> [T] {
        let positions = Dictionary(uniqueKeysWithValues: pages.enumerated().compactMap { offset, page in
            if case let .original(old) = page { return (old, offset) }
            return nil
        })
        return elements.compactMap { value in
            guard let offset = positions[value[keyPath: index]] else { return nil }
            var copy = value
            copy[keyPath: index] = offset
            return copy
        }
    }

    static func write(source: URL, password: String?, pages: [Page], addition: URL? = nil, to target: URL) throws {
        guard !pages.isEmpty else { throw PDFIssue.invalid }
        let original = try PDFWork.open(source, password: password)
        guard !original.isEncrypted else { throw PDFIssue.restricted }
        let added = try addition.map { try PDFWork.open($0) }
        let blankSize = original.page(at: 0)?.pageRef.flatMap(PageGeometry.init)?.size
            ?? CGSize(width: 612, height: 792)
        let blankBounds = CGRect(origin: .zero, size: blankSize)
        let blankData = UIGraphicsPDFRenderer(bounds: blankBounds).pdfData { $0.beginPage() }
        let blank = PDFDocument(data: blankData)
        let output = PDFDocument()
        var expected: [(CGSize, String?)] = []
        for entry in pages {
            let page: PDFPage?
            switch entry {
            case let .original(index): page = original.page(at: index)
            case let .added(index): page = added?.page(at: index)
            case .blank: page = blank?.page(at: 0)
            }
            guard let page, let ref = page.pageRef, let geometry = PageGeometry(ref),
                  let copy = page.copy() as? PDFPage else { throw PDFIssue.invalid }
            expected.append((geometry.size, page.string))
            output.insert(copy, at: output.pageCount)
        }
        guard output.write(to: target) else { throw PDFIssue.write }
        try Workspace.protect(target)
        let check = try PDFWork.open(target)
        guard check.pageCount == expected.count else { throw PDFIssue.write }
        for (index, info) in expected.enumerated() {
            guard let page = check.page(at: index), let ref = page.pageRef, let geometry = PageGeometry(ref),
                  abs(info.0.width - geometry.size.width) < 0.01, abs(info.0.height - geometry.size.height) < 0.01,
                  PDFWork.preservesPageText(info.1, in: page.string) else { throw PDFIssue.write }
        }
    }
}

enum SignedImageFormat: String, Identifiable, CaseIterable {
    case png, jpeg
    var id: String { rawValue }
    var label: String { self == .png ? "PNG" : "JPEG" }
    var suffix: String { self == .png ? "png" : "jpg" }
}

enum SignedImages {
    static func write(pdf: URL, name: String, format: SignedImageFormat, folder: URL) throws -> [URL] {
        let document = try PDFWork.open(pdf)
        return try (0..<document.pageCount).map { index in
            try autoreleasepool {
                guard let ref = document.page(at: index)?.pageRef, let geometry = PageGeometry(ref) else {
                    throw PDFIssue.invalid
                }
                let image = geometry.image(ref, maxEdge: 2400)
                let bytes = format == .png ? image.pngData() : image.jpegData(compressionQuality: 0.92)
                guard let bytes else { throw PDFIssue.write }
                let suffix = document.pageCount > 1 ? "-" + String(format: "%03d", index + 1) : ""
                let url = folder.appending(path: FormRules.safeStem(name) + suffix + "." + format.suffix)
                try bytes.write(to: url, options: [.atomic, .completeFileProtection])
                guard let reopened = UIImage(contentsOfFile: url.path), reopened.size == image.size else {
                    throw PDFIssue.write
                }
                return url
            }
        }
    }
}
