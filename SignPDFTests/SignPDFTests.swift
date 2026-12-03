@testable import SignPDF
import CoreGraphics
import PDFKit
import UIKit
import XCTest

final class SignPDFTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testCoordinatesWithRotationAndNonzeroCrop() throws {
        let url = folder.appending(path: "crop.pdf")
        try fixture(rotations: [0, 90, 180, 270], at: url)
        let document = try XCTUnwrap(CGPDFDocument(url as CFURL))
        let expected = [CGPoint(x: 0, y: 220), .zero, CGPoint(x: 300, y: 0), CGPoint(x: 220, y: 300)]
        for index in 0..<4 {
            let geometry = try XCTUnwrap(document.page(at: index + 1).flatMap(PageGeometry.init))
            XCTAssertEqual(geometry.size, index.isMultiple(of: 2)
                           ? CGSize(width: 300, height: 220) : CGSize(width: 220, height: 300))
            let cropOrigin = CGPoint(x: 24, y: 36)
            let corner = cropOrigin.applying(geometry.pdfToDisplay)
            XCTAssertEqual(corner.x, expected[index].x, accuracy: 0.001)
            XCTAssertEqual(corner.y, expected[index].y, accuracy: 0.001)
            let point = CGPoint(x: 77, y: 119)
            let roundTrip = point.applying(geometry.pdfToDisplay).applying(geometry.displayToPDF)
            XCTAssertEqual(point.x, roundTrip.x, accuracy: 0.001)
            XCTAssertEqual(point.y, roundTrip.y, accuracy: 0.001)
        }
    }

    func testSnapThresholdUsesScreenPointsAndSameLine() {
        let mark = Mark(page: 0, tool: .signature, center: CGPoint(x: 43, y: 20),
                        size: CGSize(width: 25, height: 20), ink: .blue)
        let atLimit = GuideLine(y: 33, start: 10, end: 90)
        let outside = GuideLine(y: 33.01, start: 10, end: 90)
        XCTAssertEqual(Alignment.guide(for: mark, lines: [atLimit], zoom: 2), atLimit)
        XCTAssertNil(Alignment.guide(for: mark, lines: [outside], zoom: 2))
        XCTAssertNil(Alignment.guide(for: mark, lines: [GuideLine(y: 30, start: 50, end: 90)], zoom: 1))
        XCTAssertNil(Alignment.guide(for: mark, lines: [atLimit, GuideLine(y: 27, start: 10, end: 90)], zoom: 2))
    }

    func testLineDetectionUsesCoordinatesFromTopOfPage() throws {
        let size = CGSize(width: 300, height: 220)
        let image = UIGraphicsImageRenderer(size: size).image { result in
            UIColor.white.setFill()
            result.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            result.fill(CGRect(x: 25, y: 57, width: 185, height: 2))
        }
        let first = try XCTUnwrap(Alignment.lines(in: image, pageSize: size).first)
        XCTAssertEqual(first.y, 58, accuracy: 2)
        XCTAssertEqual(first.start, 25, accuracy: 1)
        XCTAssertEqual(first.end, 210, accuracy: 1)
    }

    func testRegionalDatesAndNames() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z"))
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(FormRules.date(date, locale: Locale(identifier: "en_US"), timeZone: utc), "11/29/2026")
        XCTAssertEqual(FormRules.date(date, locale: Locale(identifier: "zh_CN"), timeZone: utc), "2026/11/29")
        XCTAssertEqual(FormRules.date(date, locale: Locale(identifier: "ja_JP"), timeZone: utc), "2026/11/29")
        XCTAssertEqual(FormRules.signedName("租房合同.pdf"), "租房合同_signed.pdf")
        XCTAssertEqual(FormRules.signedName("Lease_SIGNED-5.PDF"), "Lease_signed.pdf")
        XCTAssertEqual(FormRules.signedName("Lease_signed_signed-3.pdf"), "Lease_signed.pdf")
        XCTAssertEqual(FormRules.available("Lease_signed.pdf") { $0 == "Lease_signed.pdf" }, "Lease_signed-2.pdf")
        XCTAssertEqual(FormRules.safeStem("../.hidden.pdf"), "hidden")
    }

    func testStyleCodeContainsOnlyAllowedValues() {
        XCTAssertEqual(FillStyle(code: "SIGNPDF1:blue,regular"), FillStyle())
        XCTAssertEqual(FillStyle(code: "SIGNPDF1:black,bold")?.ink, .black)
        XCTAssertEqual(FillStyle(code: "SIGNPDF1:red,fine")?.ink, .red)
        for code in ["SIGNPDF2:blue,regular", "SIGNPDF1:green,regular", "SIGNPDF1:blue,0",
                     "SIGNPDF1:blue,regular,private", "SIGNPDF1:blue,", "SIGNPDF1:blue,regular" + String(repeating: " ", count: 64)] {
            XCTAssertNil(FillStyle(code: code))
        }
    }

    func testTypedAndPhotoSignaturesRasterAndOldDataDecodes() throws {
        let typed = Signature(strokes: Data(), ink: .red, typed: "Alex Kim", font: .savoye)
        let typedImage = try XCTUnwrap(typed.raster(width: 300))
        XCTAssertGreaterThan(typed.aspect, 1.5)
        XCTAssertNotNil(typedImage.cgImage)

        let one = UIGraphicsImageRendererFormat()
        one.scale = 1
        let paper = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: one).image { context in
            UIColor(white: 0.93, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            UIColor.black.setFill()
            context.fill(CGRect(x: 100, y: 140, width: 200, height: 12))
        }
        let mask = try XCTUnwrap(SignatureMask.fromPhoto(paper))
        let cut = try XCTUnwrap(UIImage(data: mask))
        XCTAssertLessThan(cut.size.width, 240)
        XCTAssertLessThan(cut.size.height, 40)
        XCTAssertNil(SignatureMask.fromPhoto(UIGraphicsImageRenderer(size: CGSize(width: 50, height: 50), format: one).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        }))
        let photo = Signature(strokes: Data(), ink: .blue, photo: mask)
        XCTAssertNotNil(photo.raster(width: 200))
        XCTAssertGreaterThan(photo.aspect, 4)

        let old = try JSONDecoder().decode(Signature.self, from: Data(#"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","strokes":"","ink":"black"}"#.utf8))
        XCTAssertNil(old.typed)
        XCTAssertNil(old.photo)
    }

    func testMilestonesAndRatingAcrossDistinctDays() throws {
        var progress = ReviewProgress()
        var events: [Int] = []
        for _ in 0..<53 {
            if let event = progress.noteExport() { events.append(event) }
        }
        XCTAssertEqual(events, [10, 50])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let first = Date(timeIntervalSince1970: 0)
        progress.noteUse(on: first, calendar: calendar)
        progress.noteUse(on: first.addingTimeInterval(30), calendar: calendar)
        progress.noteUse(on: first.addingTimeInterval(86400), calendar: calendar)
        XCTAssertTrue(progress.canRate("1.0")) // 11-29 规范：一次性工具导出过 1 次即可请求
        XCTAssertFalse(ReviewProgress().canRate("1.0"))
        progress.ratedVersions.insert("1.0")
        let saved = try JSONEncoder().encode(progress)
        var reopened = try JSONDecoder().decode(ReviewProgress.self, from: saved)
        XCTAssertFalse(reopened.canRate("1.0"))
        XCTAssertTrue(reopened.canRate("1.1"))
        XCTAssertNil(reopened.noteExport())
    }

    func testSignatureRasterIsCroppedAndTransparent() throws {
        let signature = Fixtures.signature()
        let image = try XCTUnwrap(signature.image(width: 500)?.cgImage)
        XCTAssertGreaterThan(image.width, image.height)
        XCTAssertLessThanOrEqual(abs(image.width - 500), 1)
        XCTAssertTrue([CGImageAlphaInfo.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo))
    }

    func testExportRendersOnlyInkInAllFourMarkBounds() throws {
        let source = folder.appending(path: "mark-coverage.pdf")
        let target = folder.appending(path: "mark-coverage_signed.pdf")
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 320)
        let signature = Fixtures.signature()
        let signatureMark = Mark(page: 0, tool: .signature, center: CGPoint(x: 86, y: 100),
                                 size: CGSize(width: 120, height: 120 / signature.aspect),
                                 angle: .pi / 12, ink: .blue, signature: signature)
        let line = CGRect(x: signatureMark.rect.minX, y: 99, width: signatureMark.size.width, height: 2)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: source) { output in
            output.beginPage()
            UIColor(white: 0.5, alpha: 1).setFill()
            output.cgContext.fill(line)
            ("Source contract" as NSString).draw(at: CGPoint(x: 24, y: 24), withAttributes: [
                .font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.black,
            ])
        }

        var draft = Draft(name: source.lastPathComponent)
        draft.marks = [
            Mark(page: 0, tool: .text, center: CGPoint(x: 232, y: 100),
                 size: CGSize(width: 120, height: 28), ink: .blue, text: "Tenant"),
            signatureMark,
            Mark(page: 0, tool: .date, center: CGPoint(x: 86, y: 220),
                 size: CGSize(width: 120, height: 24), ink: .blue, text: "2026/11/29"),
            Mark(page: 0, tool: .check, center: CGPoint(x: 232, y: 220),
                 size: CGSize(width: 70, height: 48), ink: .blue, weight: .bold),
        ]
        XCTAssertEqual(try PDFWork.export(source: source, password: nil, draft: draft, to: target), 1)
        let document = try XCTUnwrap(PDFDocument(url: target))
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertTrue(page.annotations.isEmpty)
        let text = try XCTUnwrap(page.string)
        for value in ["Source contract", "Tenant", "2026/11/29"] {
            XCTAssertTrue(text.contains(value), text)
        }
        let original = try XCTUnwrap(PDFDocument(url: source))
        let originalPage = try XCTUnwrap(original.page(at: 0))
        XCTAssertEqual(Array(try pageContentStreams(page).dropFirst().dropLast()), try pageContentStreams(originalPage))

        let scale = 4
        let width = Int(bounds.width) * scale, height = Int(bounds.height) * scale
        let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: flags))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        context.setFillColor(UIColor.white.cgColor)
        context.fill(bounds)
        page.draw(with: .mediaBox, to: context)

        func pixels(_ box: CGRect) -> (columns: Range<Int>, rows: Range<Int>) {
            let box = box.applying(CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
            return (Int(box.minX.rounded(.up))..<Int(box.maxX.rounded(.down)),
                    Int(box.minY.rounded(.up))..<Int(box.maxY.rounded(.down)))
        }
        try withExtendedLifetime(context) {
            let rgba = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
            func pixel(_ x: Int, _ y: Int) -> (red: Int, green: Int, blue: Int) {
                let offset = (y * width + x) * 4
                return (Int(rgba[offset]), Int(rgba[offset + 1]), Int(rgba[offset + 2]))
            }
            for mark in draft.marks {
                let (columns, rows) = pixels(mark.envelope)
                let label = mark.tool.rawValue
                var inkPixels = 0
                for y in rows {
                    for x in columns {
                        let color = pixel(x, y)
                        if color.blue - color.red > 30 { inkPixels += 1 }
                    }
                }
                let coverage = Double(inkPixels) / Double(columns.count * rows.count)
                XCTAssertGreaterThan(inkPixels, 0, label)
                XCTAssertLessThan(coverage, 0.40, "\(label) ink coverage: \(coverage)")
                for y in [rows.lowerBound, rows.upperBound - 1] {
                    for x in [columns.lowerBound, columns.upperBound - 1] {
                        let color = pixel(x, y)
                        XCTAssertGreaterThanOrEqual(min(color.red, color.green, color.blue), 250,
                                                    "\(label) corner (\(x), \(y)): \(color)")
                    }
                }
            }
            let (columns, rows) = pixels(line)
            let visibleLinePixels = columns.filter { x in
                let color = pixel(x, rows.lowerBound + rows.count / 2)
                return (100...160).contains(color.red) && abs(color.red - color.blue) <= 2
            }.count
            XCTAssertGreaterThan(visibleLinePixels, columns.count / 2, "The paper line must show through the signature")
        }
    }

    func testFlattenedPositionWithinOnePointAcrossFourRotations() throws {
        let sourceURL = folder.appending(path: "rotations.pdf")
        let outputURL = folder.appending(path: "rotations_signed.pdf")
        try fixture(rotations: [0, 90, 180, 270], at: sourceURL)
        let original = try Data(contentsOf: sourceURL)
        var draft = Draft(name: "rotations.pdf")
        draft.marks = (0..<4).map { index in
            Mark(page: index, tool: .check, center: CGPoint(x: 91, y: 123), size: CGSize(width: 34, height: 27),
                 angle: .pi / 12, ink: .blue, weight: .bold)
        }
        XCTAssertEqual(try PDFWork.export(source: sourceURL, password: nil, draft: draft, to: outputURL), 4)
        let document = try XCTUnwrap(PDFDocument(url: outputURL))
        XCTAssertEqual(try Data(contentsOf: sourceURL), original)
        for index in 0..<4 {
            let page = try XCTUnwrap(document.page(at: index))
            XCTAssertTrue(page.annotations.isEmpty)
            XCTAssertTrue(page.string?.contains("source text") == true)
            let ref = try XCTUnwrap(page.pageRef)
            let geometry = try XCTUnwrap(PageGeometry(ref))
            let actualImage = geometry.image(ref, maxEdge: 1200)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            format.opaque = true
            let expectedImage = UIGraphicsImageRenderer(size: geometry.size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(geometry.bounds)
                MarkDrawing.draw(draft.marks[index], in: context.cgContext)
            }
            let actual = try XCTUnwrap(blueBounds(actualImage, geometry: geometry.size))
            let expected = try XCTUnwrap(blueBounds(expectedImage, geometry: geometry.size))
            XCTAssertEqual(actual.minX, expected.minX, accuracy: 1)
            XCTAssertEqual(actual.minY, expected.minY, accuracy: 1)
            XCTAssertEqual(actual.maxX, expected.maxX, accuracy: 1)
            XCTAssertEqual(actual.maxY, expected.maxY, accuracy: 1)
        }
    }

    func testExportPreservesSearchableChineseLease() throws {
        for (language, title, checklist, subtitle) in [
            ("zh-Hans", "租房合同", "交接清单", "签署页"),
            ("zh-Hant", "租屋合約", "交接清單", "簽署頁"),
        ] {
            let localization = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let bundle = try XCTUnwrap(Bundle(url: localization))
            let source = folder.appending(path: title + ".pdf")
            let target = folder.appending(path: title + "_signed.pdf")
            try Fixtures.lease(at: source, bundle: bundle)
            let original = try Data(contentsOf: source)
            let sourceDocument = try XCTUnwrap(PDFDocument(url: source))
            let signature = Fixtures.signature()
            let signatureSize = CGSize(width: 117.6, height: 117.6 / signature.aspect)
            var draft = Draft(name: source.lastPathComponent)
            draft.marks = [
                Mark(page: 0, tool: .signature, center: CGPoint(x: 201.6, y: 396 - signatureSize.height / 2),
                     size: signatureSize, ink: signature.ink, signature: signature),
                Mark(page: 0, tool: .date, center: CGPoint(x: 163.8, y: 449.55),
                     size: CGSize(width: 92, height: 21), ink: .blue, text: "2026/11/29"),
            ]
            XCTAssertTrue(draft.keepText)
            do {
                let pageCount = try PDFWork.export(source: source, password: nil, draft: draft, to: target)
                XCTAssertEqual(pageCount, 2, "\(language)\n\(leaseExportDetails(source: source, target: target))")
            } catch {
                let diagnostic = (error as? PDFIssue)?.exportDiagnostic ?? String(describing: error)
                XCTFail("\(language): \(diagnostic)\n\(leaseExportDetails(source: source, target: target))")
            }
            let output = try XCTUnwrap(PDFDocument(url: target))
            for (index, label) in [title, checklist].enumerated() {
                let page = try XCTUnwrap(output.page(at: index))
                XCTAssertTrue(page.annotations.isEmpty, language)
                XCTAssertTrue(page.string?.filter { !$0.isWhitespace }.contains(label) == true, language)
                let originalPage = try XCTUnwrap(sourceDocument.page(at: index))
                XCTAssertTrue(originalPage.string?.contains(subtitle) == true, language)
                XCTAssertTrue(page.string?.contains(subtitle) == true,
                              "\(language), page \(index + 1): \(String(reflecting: page.string))")
                let originalStreams = try pageContentStreams(originalPage)
                let exportedStreams = try pageContentStreams(page)
                if index == 0 {
                    XCTAssertGreaterThanOrEqual(exportedStreams.count, 2, language)
                    if exportedStreams.count >= 2 {
                        XCTAssertEqual(Array(exportedStreams.dropFirst().dropLast()), originalStreams, language)
                    }
                } else {
                    XCTAssertEqual(exportedStreams, originalStreams, language)
                }
            }
            XCTAssertEqual(output.findString(subtitle, withOptions: .literal).count, 2, language)
            XCTAssertEqual(try Data(contentsOf: source), original, language)
        }
    }

    private func pageContentStreams(_ page: PDFPage) throws -> [Data] {
        let dictionary = try XCTUnwrap(page.pageRef?.dictionary)
        func decoded(_ stream: CGPDFStreamRef?) throws -> Data {
            var format = CGPDFDataFormat.raw
            let reference = try XCTUnwrap(stream)
            let data = try XCTUnwrap(CGPDFStreamCopyData(reference, &format))
            XCTAssertEqual(format, .raw)
            return data as Data
        }
        var stream: CGPDFStreamRef?
        if CGPDFDictionaryGetStream(dictionary, "Contents", &stream) { return [try decoded(stream)] }
        var array: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(dictionary, "Contents", &array))
        let streams = try XCTUnwrap(array)
        return try (0..<CGPDFArrayGetCount(streams)).map { index in
            var item: CGPDFStreamRef?
            XCTAssertTrue(CGPDFArrayGetStream(streams, index, &item))
            return try decoded(item)
        }
    }

    private func leaseExportDetails(source: URL, target: URL) -> String {
        let original = PDFDocument(url: source)
        let exported = PDFDocument(url: target)
        let pages = (0..<2).map { index in
            let before = original?.page(at: index)?.string
            let after = exported?.page(at: index)?.string
            return "Page \(index + 1): source=\(String(reflecting: before)), export=\(String(reflecting: after))"
        }
        return pages.joined(separator: "\n")
    }

    func testPageTextCheckNormalizesChineseAndRejectsMissingCharacters() {
        let original = "（承租方）　契約Ａ－１２：每月每月，已確認！"
        let reordered = "契 約 A-12: 已確認!\n每月 每 月,(承租方) 2026/11/29"
        XCTAssertTrue(PDFWork.preservesPageText(original, in: reordered))
        XCTAssertFalse(PDFWork.preservesPageText(original, in: reordered.replacingOccurrences(of: "每 月", with: "")))
        XCTAssertFalse(PDFWork.preservesPageText(original, in: reordered.replacingOccurrences(of: "確認", with: "确认")))
        XCTAssertFalse(PDFWork.preservesPageText(original, in: nil))
        XCTAssertTrue(PDFWork.preservesPageText("　\n", in: nil))
    }

    func testPageTextDiagnosticListsUniqueMissingCharactersAndCodePoints() {
        let missing = PDFWork.missingPageCharacters("赁赁签签", in: "签")
        XCTAssertEqual(missing, ["签", "赁"])
        let issue = PDFIssue.text(page: 2, missingCharacters: missing)
        XCTAssertEqual(issue.textDiagnostic,
                       #"PDFIssue.text (page 2): missing characters: "签" (U+7B7E), "赁" (U+8D41)"#)
        let compound = PDFIssue.text(page: 1, missingCharacters: ["👩‍💻"])
        XCTAssertTrue(compound.textDiagnostic?.contains("(U+1F469 U+200D U+1F4BB)") == true)

        let characters = (0x4E00...0x4E28).compactMap { Unicode.Scalar($0) }.map { Character(String($0)) }
        XCTAssertEqual(PDFWork.missingPageCharacters(String(characters.reversed()), in: nil), Array(characters.prefix(40)))
    }

    func testExportPreservesSearchableChineseParagraphWithFullwidthPunctuation() throws {
        let source = folder.appending(path: "租賃條款.pdf")
        let target = folder.appending(path: "租賃條款_signed.pdf")
        let paragraph = "雙方確認：承租人應於每月五日前繳付租金，並妥善保管門禁卡及所有鑰匙。"
            + "若發現設備故障，請先通知管理處（服務編號：ＡＢＣ－１２３），並保留維修紀錄。"
            + "點交當日應逐項核對水電讀數、家具現況與附屬設施，確認無誤後方可簽署！"
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 555)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: source) { output in
            output.beginPage()
            (paragraph as NSString).draw(in: CGRect(x: 30, y: 36, width: 360, height: 210), withAttributes: [
                .font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.black,
            ])
        }
        let original = try Data(contentsOf: source)
        let sourceDocument = try XCTUnwrap(PDFDocument(url: source))
        func compact(_ text: String) -> String {
            text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
        }
        let expected = compact(paragraph)
        XCTAssertTrue(compact(try XCTUnwrap(sourceDocument.page(at: 0)?.string)).contains(expected))

        let signature = Fixtures.signature()
        var draft = Draft(name: source.lastPathComponent)
        draft.marks = [
            Mark(page: 0, tool: .signature, center: CGPoint(x: 138, y: 280),
                 size: CGSize(width: 120, height: 120 / signature.aspect), ink: signature.ink, signature: signature),
            Mark(page: 0, tool: .date, center: CGPoint(x: 250, y: 280),
                 size: CGSize(width: 92, height: 21), ink: .black, text: "2026/11/29"),
        ]
        XCTAssertEqual(try PDFWork.export(source: source, password: nil, draft: draft, to: target), 1)
        let output = try XCTUnwrap(PDFDocument(url: target))
        let page = try XCTUnwrap(output.page(at: 0))
        let text = compact(try XCTUnwrap(page.string))
        XCTAssertTrue(text.contains(expected), "Extracted paragraph: \(String(reflecting: text))")
        XCTAssertTrue(text.contains("2026/11/29"))
        XCTAssertTrue(page.annotations.isEmpty)
        let ref = try XCTUnwrap(page.pageRef)
        let geometry = try XCTUnwrap(PageGeometry(ref))
        XCTAssertNotNil(blueBounds(geometry.image(ref, maxEdge: 1200), geometry: geometry.size))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testStreamingOver200PagesAndOptionalOriginalText() throws {
        let sourceURL = folder.appending(path: "large.pdf")
        let outputURL = folder.appending(path: "large_signed.pdf")
        try fixture(rotations: Array(repeating: 90, count: 201), at: sourceURL, small: true)
        var draft = Draft(name: "large.pdf")
        draft.keepText = false
        draft.marks = [Mark(page: 200, tool: .check, center: CGPoint(x: 12, y: 18),
                            size: CGSize(width: 10, height: 10), ink: .blue)]
        XCTAssertEqual(try PDFWork.export(source: sourceURL, password: nil, draft: draft, to: outputURL), 201)
        let document = try XCTUnwrap(PDFDocument(url: outputURL))
        let last = try XCTUnwrap(document.page(at: 200)?.pageRef)
        let geometry = try XCTUnwrap(PageGeometry(last))
        XCTAssertNotNil(blueBounds(geometry.image(last, maxEdge: 200), geometry: geometry.size))
    }

    private func blueBounds(_ image: UIImage, geometry: CGSize) -> CGRect? {
        guard let bitmap = image.cgImage else { return nil }
        let width = bitmap.width, height = bitmap.height
        let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
        var left = width, top = height, right = -1, bottom = -1
        for row in 0..<height {
            for column in 0..<width {
                let offset = (row * width + column) * 4
                if Int(pixels[offset + 2]) - Int(pixels[offset]) > 30 {
                    left = min(left, column)
                    right = max(right, column)
                    top = min(top, row)
                    bottom = max(bottom, row)
                }
            }
        }
        guard left <= right else { return nil }
        let unitX = geometry.width / CGFloat(width), unitY = geometry.height / CGFloat(height)
        return CGRect(x: CGFloat(left) * unitX, y: CGFloat(top) * unitY,
                      width: CGFloat(right - left + 1) * unitX, height: CGFloat(bottom - top + 1) * unitY)
    }

    private func fixture(rotations: [Int], at url: URL, small: Bool = false) throws {
        let kids = rotations.indices.map { "\($0 + 3) 0 R" }.joined(separator: " ")
        let font = rotations.count + 3
        let stream = font + 1
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [\(kids)] /Count \(rotations.count) >>"]
        for rotation in rotations {
            let crop = small ? "0 0 34 40" : "24 36 324 256"
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 372 310] /CropBox [\(crop)] /Rotate \(rotation) /Resources << /Font << /F1 \(font) 0 R >> >> /Contents \(stream) 0 R >>")
        }
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        let drawing = "BT /F1 12 Tf 40 70 Td (source text) Tj ET"
        objects.append("<< /Length \(drawing.utf8.count) >>\nstream\n\(drawing)\nendstream")
        var data = Data("%PDF-1.4\n".utf8)
        var offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(data.count)
            data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(offsets.count)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() {
            data.append(Data(String(format: "%010d 00000 n \n", offset).utf8))
        }
        data.append(Data("trailer\n<< /Size \(offsets.count) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        try data.write(to: url)
    }
}
