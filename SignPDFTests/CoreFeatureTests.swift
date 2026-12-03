@testable import SignPDF
import PDFKit
import UIKit
import XCTest

final class CoreFeatureTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    @MainActor
    func testMultipleSignersInviteReturnAndKeepProgress() async throws {
        let owner = makeSession("owner")
        let recipient = makeSession("recipient")
        let source = try fixture()
        await owner.importPDF(source)
        owner.choose(.check)
        owner.tap(CGPoint(x: 55, y: 100), zoom: 1, guides: [])
        owner.addRecipient("Taylor")
        let first = try XCTUnwrap(owner.recipients.first?.id)
        owner.tap(CGPoint(x: 180, y: 350), zoom: 1, guides: [])
        owner.addRecipient("Morgan")
        let second = try XCTUnwrap(owner.recipients.last?.id)
        owner.go(1)
        owner.tap(CGPoint(x: 180, y: 380), zoom: 1, guides: [])
        owner.assigning = nil
        owner.prepareInvitation(to: first)
        let invitation = try XCTUnwrap(owner.sharedURLs.first)
        recipient.stageIncomingTransfer(invitation)
        recipient.acceptTransfer()
        XCTAssertNil(recipient.issue)
        XCTAssertEqual(recipient.draft?.marks.first?.tool, .check)
        XCTAssertEqual(recipient.draft?.invitation?.fields.map(\.page), [0])
        recipient.beginRequestSignature(first)
        recipient.finishTyped("Taylor", font: .snell, ink: .blue, saveInLibrary: true)
        XCTAssertTrue(recipient.data.signatures.isEmpty)
        recipient.prepareReply()
        let reply = try XCTUnwrap(recipient.sharedURLs.first)
        owner.stageIncomingTransfer(reply)
        owner.acceptTransfer()
        XCTAssertNil(owner.issue)
        XCTAssertNotNil(owner.recipients.first?.signed)
        XCTAssertNil(owner.recipients.last?.signed)
        XCTAssertEqual(owner.draft?.request?.complete, false)
        await owner.export()
        XCTAssertEqual(owner.issue, .requestIncomplete)
        owner.issue = nil
        owner.beginRequestSignature(second)
        owner.finishTyped("Morgan", font: .snell, ink: .blue, saveInLibrary: true)
        XCTAssertEqual(owner.draft?.request?.complete, true)
        XCTAssertEqual(owner.draft?.marks.filter { $0.tool == .signature }.map(\.page), [0, 1])
        XCTAssertEqual(try owner.workspace.load().drafts.first?.request?.complete, true)
        XCTAssertEqual(owner.draft?.audit?.entries.last?.signer, "Morgan")
        XCTAssertTrue(owner.data.signatures.isEmpty)
    }

    func testSigningReplyBindsSignerSourceContextAndFieldLocations() throws {
        let person = SigningRecipient("Taylor")
        let field = SigningField(Mark(page: 0, tool: .signature, center: CGPoint(x: 100, y: 100),
                                      size: CGSize(width: 90, height: 30), ink: .black),
                                 pageSize: CGSize(width: 420, height: 555), recipient: person.id)
        let request = UUID()
        let source = SigningJSON.hash(Data([1]))
        let context = SigningJSON.hash(Data([2]))
        func invitation(source: String, context: String, fields: [SigningField], key: Data) -> SigningInvitation {
            SigningInvitation(request: request, recipient: person.id, name: person.name, secret: key,
                              documentHash: source, contextHash: context, fields: fields)
        }
        let original = invitation(source: source, context: context, fields: [field], key: person.secret)
        let reply = try SigningReply(invitation: original, signature: Fixtures.typedSignature())
        XCTAssertTrue(reply.matches(original))
        XCTAssertFalse(reply.matches(invitation(source: context, context: context, fields: [field], key: person.secret)))
        XCTAssertFalse(reply.matches(invitation(source: source, context: source, fields: [field], key: person.secret)))
        XCTAssertFalse(reply.matches(invitation(source: source, context: context, fields: [field], key: Data(repeating: 0, count: 32))))
        var moved = field
        moved.page = 1
        XCTAssertFalse(reply.matches(invitation(source: source, context: context, fields: [moved], key: person.secret)))
    }

    func testAuditDetectsChangedRecordAndSignedPDFHash() throws {
        let revision = UUID()
        let source = SigningJSON.hash(Data([0x25]))
        let signed = SigningJSON.hash(Data([0x50]))
        var audit = AuditTrail()
        try audit.record(.opened, revision: revision, source: source, on: Date(timeIntervalSince1970: 100))
        try audit.record(.signed, revision: revision, source: source, signer: "Taylor",
                         on: Date(timeIntervalSince1970: 200))
        try audit.record(.exported, revision: revision, source: source, output: signed,
                         on: Date(timeIntervalSince1970: 300))
        let bytes = try SigningJSON.encode(audit)
        let intact = try JSONDecoder().decode(AuditTrail.self, from: bytes)
        XCTAssertTrue(intact.verifies(output: signed))
        XCTAssertFalse(intact.verifies(output: source))
        let changed = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "Taylor", with: "Morgan")
        XCTAssertFalse(try JSONDecoder().decode(AuditTrail.self, from: Data(changed.utf8)).verifies())
    }

    @MainActor
    func testTemplateRoundTripStartsBlankAndRejectsOtherLayout() async throws {
        let session = makeSession("forms")
        let source = try fixture()
        await session.importPDF(source)
        session.beginWriting()
        session.finishTyped("Private Name", font: .snell, ink: .blue, saveInLibrary: true)
        session.tap(CGPoint(x: 210, y: 300), zoom: 1, guides: [])
        XCTAssertEqual(session.draft?.marks.count, 1)
        session.saveTemplate("Lease")
        let template = try XCTUnwrap(session.templates.first)
        XCTAssertFalse(String(decoding: try SigningJSON.encode(template), as: UTF8.self).contains("Private Name"))
        session.home()
        await session.useTemplate(template)
        XCTAssertTrue(session.draft?.marks.isEmpty == true)
        let field = try XCTUnwrap(session.draft?.fields?.first)
        XCTAssertEqual(session.canvasMarks.first?.tool, .field)
        session.selectCanvas(field.id)
        XCTAssertEqual(session.draft?.marks.first?.signature?.typed, "Private Name")
        let other = folder.appending(path: "other.pdf")
        try simplePDF(["Different"], at: other)
        await session.importPDF(other)
        await session.useTemplate(template)
        XCTAssertEqual(session.issue, .templateMismatch)
    }

    @MainActor
    func testDeviceTransferPreservesDraftAndSignedPDFAndDeduplicatesRevision() async throws {
        let sender = makeSession("sender")
        let receiver = makeSession("receiver")
        let source = try fixture()
        await sender.importPDF(source)
        sender.choose(.check)
        sender.tap(CGPoint(x: 100, y: 100), zoom: 1, guides: [])
        let firstDraft = try XCTUnwrap(sender.draft)
        let snapshot = try sender.prepareSnapshot(item: firstDraft, output: nil)
        receiver.stageIncomingTransfer(snapshot)
        receiver.acceptTransfer()
        XCTAssertNil(receiver.issue)
        XCTAssertEqual(receiver.draft?.marks, firstDraft.marks)
        XCTAssertEqual(receiver.draft?.revision, firstDraft.revision)
        receiver.stageIncomingTransfer(snapshot)
        receiver.acceptTransfer()
        XCTAssertEqual(receiver.data.drafts.count, 1)
        await sender.export()
        let file = try XCTUnwrap(sender.result)
        let completed = try sender.prepareSnapshot(item: firstDraft, output: file)
        receiver.stageIncomingTransfer(completed)
        receiver.acceptTransfer()
        XCTAssertEqual(receiver.route, .result)
        let received = try XCTUnwrap(receiver.result)
        XCTAssertEqual(try PDFWork.fingerprint(receiver.workspace.output(received)),
                       try PDFWork.fingerprint(sender.workspace.output(file)))
        XCTAssertEqual(received.audit, file.audit)
        XCTAssertEqual(receiver.data.drafts.count, 1)
        sender.backFromResult()
        sender.tap(CGPoint(x: 210, y: 210), zoom: 1, guides: [])
        let newer = try sender.prepareSnapshot(item: XCTUnwrap(sender.draft), output: nil)
        receiver.stageIncomingTransfer(newer)
        receiver.acceptTransfer()
        XCTAssertEqual(receiver.data.drafts.count, 1)
        XCTAssertEqual(receiver.draft?.marks.count, 2)
        receiver.choose(.check)
        receiver.tap(CGPoint(x: 100, y: 190), zoom: 1, guides: [])
        sender.tap(CGPoint(x: 240, y: 240), zoom: 1, guides: [])
        let conflicting = try sender.prepareSnapshot(item: XCTUnwrap(sender.draft), output: nil)
        receiver.stageIncomingTransfer(conflicting)
        receiver.acceptTransfer()
        XCTAssertEqual(receiver.data.drafts.count, 2)
        XCTAssertEqual(receiver.draft?.marks.count, 3)
        XCTAssertEqual(Set(receiver.data.drafts.map(\.revision)).count, 2)
        XCTAssertTrue(NearbyTransfer.validCode("012345"))
        XCTAssertFalse(NearbyTransfer.validCode("12345"))
    }

    func testPDFPageToolsReorderMergeInsertSplitAndRemap() throws {
        let original = folder.appending(path: "original.pdf")
        let addition = folder.appending(path: "additional.pdf")
        let merged = folder.appending(path: "merged.pdf")
        let split = folder.appending(path: "split.pdf")
        try simplePDF(["Page One", "Page Two"], at: original)
        try simplePDF(["Inserted Page"], at: addition)
        let plan: [PDFPages.Page] = [.original(1), .blank, .added(0), .original(0)]
        try PDFPages.write(source: original, password: nil, pages: plan, addition: addition, to: merged)
        let opened = try PDFWork.open(merged)
        XCTAssertEqual(opened.pageCount, 4)
        XCTAssertTrue(opened.page(at: 0)?.string?.contains("Page Two") == true)
        XCTAssertTrue(opened.page(at: 2)?.string?.contains("Inserted Page") == true)
        XCTAssertTrue(opened.page(at: 3)?.string?.contains("Page One") == true)
        let mark = Mark(page: 0, tool: .highlight, center: CGPoint(x: 50, y: 50),
                        size: CGSize(width: 60, height: 18), ink: .black)
        XCTAssertEqual(PDFPages.remap([mark], using: plan, index: \.page).map(\.page), [3])
        try PDFPages.write(source: merged, password: nil, pages: [.original(3)], to: split)
        XCTAssertEqual(try PDFWork.open(split).pageCount, 1)
        XCTAssertTrue(try PDFWork.open(split).page(at: 0)?.string?.contains("Page One") == true)
        XCTAssertEqual(try PDFWork.open(original).pageCount, 2)
    }

    func testOfficeImportsDeflatedWordAndPreservesPageBreakAndText() throws {
        let archive = "UEsDBBQACAAIAIO7g10AAAAAAAAAAAAAAAARAAAAd29yZC9kb2N1bWVudC54bWxtkEsOgjAQQK/S9AAOaEKwAc5g5AQFxrYJ/WRarXp6U4xh4+bNYubNr8ti8fPdokvsaVcXRe65TikIgDhrtDIefED3tOvNk5UpHjwpyJ6WQH7GGI1TdoVjVTVgpXF86LKY/PIqMRRQQRqu+DCYWdImMqkIsczsoKQKaeMm7NZELIv0CtjzIBVy+LYajXJMI+FfPeKcLpse1PhmuVxU1+eq4SwL3fO6aU9taQV7Lfx2hv0fwwdQSwcIPdedDbQAAAAcAQAAUEsBAhQAFAAIAAgAg7uDXT3XnQ20AAAAHAEAABEAAAAAAAAAAAAAAIABAAAAAHdvcmQvZG9jdW1lbnQueG1sUEsFBgAAAAABAAEAPwAAAPMAAAAAAA=="
        let input = folder.appending(path: "agreement.docx")
        let output = folder.appending(path: "agreement.pdf")
        try XCTUnwrap(Data(base64Encoded: archive)).write(to: input)
        try OfficeImport.write(input, to: output)
        let pdf = try PDFWork.open(output)
        XCTAssertEqual(pdf.pageCount, 2)
        XCTAssertTrue(pdf.page(at: 0)?.string?.contains("Review this agreement") == true)
        XCTAssertTrue(pdf.page(at: 1)?.string?.contains("Sign here") == true)
        let bounds = try XCTUnwrap(pdf.page(at: 0)).bounds(for: .mediaBox)
        XCTAssertEqual(bounds.width, 11906 / 20.0, accuracy: 0.02)
    }

    func testSignedImagesExportVerifiablePNGAndJPEGForEachPage() throws {
        let source = try fixture()
        let mark = Mark(page: 0, tool: .signature, center: CGPoint(x: 260, y: 380),
                        size: CGSize(width: 100, height: 35), ink: .blue, signature: Fixtures.typedSignature())
        var item = Draft(name: "Test")
        item.marks = [mark]
        let signed = folder.appending(path: "signed.pdf")
        XCTAssertEqual(try PDFWork.export(source: source, password: nil, draft: item, to: signed), 2)
        for format in SignedImageFormat.allCases {
            let urls = try SignedImages.write(pdf: signed, name: "signed.pdf", format: format, folder: folder)
            XCTAssertEqual(urls.map(\.lastPathComponent), ["signed-001.\(format.suffix)", "signed-002.\(format.suffix)"])
            XCTAssertGreaterThan(try XCTUnwrap(UIImage(contentsOfFile: urls[0].path)).size.width, 1000)
            let bytes = try Data(contentsOf: urls[0])
            XCTAssertTrue(bytes.starts(with: format == .png ? [0x89, 0x50, 0x4e, 0x47] : [0xff, 0xd8]))
        }
    }

    func testOfficeImportsWorkbookStoredCellsWithoutRunningFormulas() throws {
        let archive = "UEsDBBQAAAAIAIO7g13649h4jAAAANkAAAAPAAAAeGwvd29ya2Jvb2sueG1sjc8xDsIwDAXQq1Q+AC4MDFXbiaXHCKlLosZxZAfo8ZEo3Zn+8vW+fv8WXe8ia7NxyjZAqLV0iOYDsbOTFMobp0WUXbWT6AOtKLnZAlHlhJe2vSK7mGEXOv3HkGWJnm7in0y57ohScjVKthCLwdh/F+yXTXZMA0z5JdETNNrFeQCd5jPg2OPRxePO+AFQSwMEFAAAAAgAg7uDXSjz8dujAAAAfgEAABoAAAB4bC9fcmVscy93b3JrYm9vay54bWwucmVsc62QPQ6CQBCFr7LZAzBgYWGAyoZWucAGht0N+5eZNeLtTUxUSCgsrF7yiu99efUFnco2BjY2sVi8C9xIk3M6AfBg0CsuYsKweDdF8ipzEUlDUsOsNMKhLI9Aa4Zs6zVTdGMjqRsrKfpHwl/YcZrsgOc43DyGvDMB90gzG8QsRa9IY27kp2J4RVUs3knYlzn8U4aNIhyvmWzQ/BXa1G8Z2NzdPgFQSwMEFAAAAAgAg7uDXVQq5XvEAAAARgEAABgAAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWxVkGFqwzAMha8S9LdQJeko3VAEW3uB0hOYzF5MYzvYatPdvjgJof0nnr6nJ4nGEK+p01qKh+t9aqATGb4QU9tpp9I2DNo/XG9CdErSNsQ/TEPU6ncyuR7rstyjU9YD06SdlCimGMYiNlABU5uL7woKacD63np9kQhMNjEJn2/Ki5V/QmHCrGG7eH6y23C1qQkN0513hPe5jzGMa0i9htRTSIIMlys8D8uU4cPmcxn2Ub0Dx8U87WYYYObwNRBfLsT1dfwEUEsDBBQAAAAAAIO7g11UjDSxYwAAAGMAAAAUAAAAeGwvc2hhcmVkU3RyaW5ncy54bWw8c3N0IHhtbG5zPSJodHRwOi8vc2NoZW1hcy5vcGVueG1sZm9ybWF0cy5vcmcvc3ByZWFkc2hlZXRtbC8yMDA2L21haW4iPjxzaT48dD5BbW91bnQ8L3Q+PC9zaT48L3NzdD5QSwECFAAUAAAACACDu4Nd+uPYeIwAAADZAAAADwAAAAAAAAAAAAAAgAEAAAAAeGwvd29ya2Jvb2sueG1sUEsBAhQAFAAAAAgAg7uDXSjz8dujAAAAfgEAABoAAAAAAAAAAAAAAIABuQAAAHhsL19yZWxzL3dvcmtib29rLnhtbC5yZWxzUEsBAhQAFAAAAAgAg7uDXVQq5XvEAAAARgEAABgAAAAAAAAAAAAAAIABlAEAAHhsL3dvcmtzaGVldHMvc2hlZXQxLnhtbFBLAQIUABQAAAAAAIO7g11UjDSxYwAAAGMAAAAUAAAAAAAAAAAAAACAAY4CAAB4bC9zaGFyZWRTdHJpbmdzLnhtbFBLBQYAAAAABAAEAA0BAAAjAwAAAAA="
        let input = folder.appending(path: "invoice.xlsx")
        let output = folder.appending(path: "invoice.pdf")
        try XCTUnwrap(Data(base64Encoded: archive)).write(to: input)
        try OfficeImport.write(input, to: output)
        let pdf = try PDFWork.open(output)
        XCTAssertEqual(pdf.pageCount, 1)
        let contents = try XCTUnwrap(pdf.page(at: 0)?.string)
        XCTAssertTrue(contents.contains("Invoice"))
        XCTAssertTrue(contents.contains("Quantity"))
        XCTAssertTrue(contents.contains("3"))
        XCTAssertFalse(contents.contains("1+2"))
        XCTAssertTrue(contents.contains("Amount"))
        XCTAssertTrue(contents.contains("41"))
        XCTAssertFalse(contents.contains("8+9"))
    }

    func testBatchPlacementKeepsAspectAndTargetPagesAcrossMixedSizes() throws {
        let signature = Fixtures.typedSignature()
        let selected = Mark(page: 1, tool: .signature, center: CGPoint(x: 180, y: 160),
                            size: CGSize(width: 108, height: 27), ink: .blue, signature: signature)
        let sizes = [CGSize(width: 650, height: 300), CGSize(width: 400, height: 800),
                     CGSize(width: 200, height: 300)]
        let all = BatchSigning.copies(of: selected, sizes: sizes, startingAt: 0)
        XCTAssertEqual(all.map(\.page), [0, 2])
        XCTAssertEqual(Set(all.map(\.id)).count, 2)
        XCTAssertEqual(BatchSigning.copies(of: selected, sizes: sizes, startingAt: 2).map(\.page), [2])
        for copy in all {
            XCTAssertEqual(copy.size.width / copy.size.height, 4, accuracy: 0.001)
            XCTAssertEqual(copy.center.x / sizes[copy.page].width, 0.45, accuracy: 0.001)
            XCTAssertTrue(CGRect(origin: .zero, size: sizes[copy.page]).contains(copy.envelope))
        }
    }

    @MainActor
    private func makeSession(_ directory: String) -> Session {
        let session = Session(workspace: Workspace(root: folder.appending(path: directory, directoryHint: .isDirectory)))
        session.start()
        return session
    }

    private func fixture() throws -> URL {
        let url = folder.appending(path: "Lease.pdf")
        try Fixtures.lease(at: url)
        return url
    }

    private func simplePDF(_ pages: [String], at url: URL) throws {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 500)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { render in
            for text in pages {
                render.beginPage()
                (text as NSString).draw(at: CGPoint(x: 30, y: 30),
                                        withAttributes: [.font: UIFont.systemFont(ofSize: 17)])
            }
        }
    }
}
