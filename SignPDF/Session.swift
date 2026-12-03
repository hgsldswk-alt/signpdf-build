import PDFKit
import PencilKit
import SwiftUI

enum Route: Equatable { case home, editor, result }
enum Panel: String, Identifiable {
    case settings, library, history, writing, entry, password, delivery, rename, style, editMark, milestone
    case saveFile, shareFile, shareCard, shareStyle, sample, dateValue
    case templates, pages, signing, audit, formats, transfer, transferReview, sharePrepared, importPreview, nearby
    var id: String { rawValue }
}

@MainActor
final class Session: ObservableObject {
    @Published private(set) var data = LocalState()
    @Published var route = Route.home
    @Published var panel: Panel?
    @Published var issue: PDFIssue?
    @Published var busy = false
    @Published var pending: [URL] = []
    @Published var draft: Draft?
    @Published var document: PDFDocument?
    @Published var result: SignedFile?
    @Published var resultDocument: PDFDocument?
    @Published var tool = Tool.signature
    @Published var selection: UUID?
    @Published var preview = false
    @Published var back: [[Mark]] = []
    @Published var forward: [[Mark]] = []
    @Published var milestone: Int?
    @Published var attachLink = false
    @Published var customDate: String?
    @Published var savedToFiles = false
    @Published var assigning: UUID?
    @Published var signingTarget: UUID?
    @Published var pendingTransfer: URL?
    @Published var pendingTransferName: String?
    @Published var pendingTransferSigner: String?
    @Published var sharedURLs: [URL] = []
    @Published var imageURLs: [URL] = []
    @Published var officePreview: URL?
    @Published var officeDocument: PDFDocument?
    @Published var nearbyFile: URL?

    struct Spot {
        let page: Int
        let point: CGPoint
        let zoom: CGFloat
    }

    private struct LockedSource {
        let draft: Draft
        let original: URL?
        let fresh: Bool
    }

    let workspace: Workspace
    private var ready = false
    private var queuedTransfer: URL?
    private var ignoredIncoming = Set<URL>()
    private var locked: LockedSource?
    var password: String?
    private var transientSignature: Signature?
    private var spot: Spot?
    var fillingField: SigningField?
    private var editingSignature: UUID?
    private(set) var seedURL: URL?
    let seed: Bool
    let seedNoSignature: Bool
    let mockScan: Bool

    init(workspace suppliedWorkspace: Workspace? = nil) {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        seed = arguments.contains("-seed")
        seedNoSignature = arguments.contains("-seed-empty")
        mockScan = arguments.contains("-seed-scan")
        #else
        seed = false
        seedNoSignature = false
        mockScan = false
        #endif
        let testRoot = FileManager.default.temporaryDirectory.appending(path: "SignPDF-UI",
                                                                         directoryHint: .isDirectory)
        if seed { try? FileManager.default.removeItem(at: testRoot) }
        workspace = suppliedWorkspace ?? Workspace(root: seed ? testRoot : nil)
    }

    var openDrafts: [Draft] {
        let exported = Set(data.files.map(\.revision))
        return data.drafts.filter { !exported.contains($0.revision) }
    }

    var pageIndex: Int { draft?.page ?? 0 }
    var currentPage: PDFPage? { document?.page(at: pageIndex) }
    var pageCount: Int { document?.pageCount ?? 0 }
    var defaultSignature: Signature? {
        data.signatures.first { $0.id == data.defaultSignature } ?? data.signatures.first
    }

    var selectedMark: Mark? { draft?.marks.first { $0.id == selection } }
    var writingSignature: Signature? { data.signatures.first { $0.id == editingSignature } }
    var writingForSpot: Bool { spot != nil }
    var canSaveSignature: Bool { editingSignature != nil || data.signatures.count < 3 }
    var entryTool: Tool { tool }

    func start() {
        guard !ready else { return }
        do {
            try workspace.prepare()
            data = try workspace.load()
            workspace.reconcile(data)
            ready = true
            #if DEBUG
            if seed {
                let sample = workspace.root.appending(path: L.t("sample.lease") + ".pdf")
                try Fixtures.lease(at: sample)
                seedURL = sample
                if !seedNoSignature {
                    try change {
                        $0.signatures = [Fixtures.signature()]
                        if ProcessInfo.processInfo.arguments.contains("-seed-library") {
                            $0.signatures.append(Fixtures.typedSignature())
                            $0.initials = "MC"
                        }
                    }
                }
            }
            #endif
            if let queuedTransfer {
                self.queuedTransfer = nil
                receive(queuedTransfer)
            }
            activate()
        } catch {
            issue = PDFIssue.storage(error)
        }
    }

    func activate() {
        guard ready else { return }
        if !seed { try? change { $0.progress.noteUse(on: .now) } }
        let incoming = workspace.incomingPDFs
        for url in incoming where !pending.contains(url) && !ignoredIncoming.contains(url) { pending.append(url) }
        processIncoming()
    }

    func receive(_ url: URL) {
        if url.isFileURL, url.pathExtension.lowercased() == "signpdf" {
            guard ready else { queuedTransfer = url; return }
            if !busy, pendingTransfer == nil { stageIncomingTransfer(url) }
            return
        }
        guard url.isFileURL, url.pathExtension.lowercased() == "pdf" else { return }
        if !pending.contains(url) { pending.append(url) }
        processIncoming()
    }

    private func processIncoming() {
        guard ready, !busy, panel == nil, locked == nil, route == .home, issue == nil,
              draft == nil, openDrafts.isEmpty, let url = pending.first else { return }
        Task { await importPDF(url) }
    }

    private func save(_ state: LocalState) throws {
        try workspace.save(state)
        data = state
    }

    func change(_ mutate: (inout LocalState) -> Void) throws {
        guard ready else { throw PDFIssue.write }
        var copy = data
        mutate(&copy)
        try save(copy)
    }

    func guarded(_ work: () throws -> Void) {
        do { try work() } catch { issue = PDFIssue.storage(error) }
    }

    func importPDF(_ url: URL, scanned: Bool = false) async {
        guard ready, !busy else { return }
        issue = nil
        busy = true
        defer { busy = false }
        var candidate = Draft(name: FormRules.safeStem(url.lastPathComponent) + ".pdf")
        candidate.scanned = scanned
        let target = workspace.source(candidate)
        let operation = await Task.detached(priority: .userInitiated) {
            Result {
                try PDFWork.copy(url, to: target)
                _ = try PDFWork.open(target)
            }
        }.value
        switch operation {
        case .success:
            finishOpening(candidate, password: nil, fresh: true, original: url)
        case .failure(let failure):
            if failure as? PDFIssue == .password {
                locked = LockedSource(draft: candidate, original: url, fresh: true)
                panel = .password
            } else {
                try? FileManager.default.removeItem(at: target)
                if pending.contains(url) { ignoredIncoming.insert(url); pending.removeAll { $0 == url } }
                issue = PDFIssue.storage(failure, fallback: .unreadable)
            }
        }
    }

    func resume(_ item: Draft) async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        let url = workspace.source(item)
        let operation = await Task.detached(priority: .userInitiated) {
            Result { _ = try PDFWork.open(url) }
        }.value
        switch operation {
        case .success:
            finishOpening(item, password: nil, fresh: false, original: nil)
        case .failure(let failure):
            if failure as? PDFIssue == .password {
                locked = LockedSource(draft: item, original: nil, fresh: false)
                panel = .password
            } else {
                issue = PDFIssue.storage(failure, fallback: .unreadable)
            }
        }
    }

    func unlock(_ value: String) async {
        guard let locked, !busy else { return }
        let target = workspace.source(locked.draft)
        busy = true
        issue = nil
        defer { busy = false }
        let operation = await Task.detached(priority: .userInitiated) {
            Result { _ = try PDFWork.open(target, password: value) }
        }.value
        switch operation {
        case .success:
            self.locked = nil
            panel = nil
            finishOpening(locked.draft, password: value, fresh: locked.fresh, original: locked.original)
        case .failure(let failure):
            issue = PDFIssue.storage(failure)
        }
    }

    func cancelPassword() {
        guard let locked, !busy else { return }
        if locked.fresh {
            try? FileManager.default.removeItem(at: workspace.source(locked.draft))
        }
        self.locked = nil
        issue = nil
        panel = nil
    }

    @discardableResult
    func finishOpening(_ originalItem: Draft, password: String?, fresh: Bool, original: URL?) -> Bool {
        var item = originalItem
        do {
            let source = workspace.source(item)
            guard let opened = PDFDocument(url: source) else { throw PDFIssue.invalid }
            if opened.isLocked {
                guard let password, opened.unlock(withPassword: password) else { throw PDFIssue.wrongPassword }
            }
            if item.audit == nil {
                var trail = AuditTrail()
                try trail.record(.opened, revision: item.revision, source: PDFWork.fingerprint(source))
                item.audit = trail
            }
            if fresh { try change { $0.drafts.insert(item, at: 0) } }
            else if originalItem.audit == nil { try updateDraft(item) }
            if let original {
                pending.removeAll { $0 == original }
                if original.deletingLastPathComponent().standardizedFileURL == workspace.incoming.standardizedFileURL {
                    try? FileManager.default.removeItem(at: original)
                }
            }
            draft = item
            document = opened
            self.password = password
            selection = nil
            preview = false
            tool = .signature
            customDate = nil
            back = []
            forward = []
            transientSignature = nil
            assigning = nil
            signingTarget = nil
            fillingField = nil
            spot = nil
            panel = nil
            route = .editor
            return true
        } catch {
            if fresh { try? FileManager.default.removeItem(at: workspace.source(item)) }
            issue = PDFIssue.storage(error)
            return false
        }
    }

    func home() {
        dismissCorePanel()
        route = .home
        resultDocument = nil
        result = nil
        milestone = nil
        draft = nil
        document = nil
        password = nil
        transientSignature = nil
        assigning = nil
        signingTarget = nil
        fillingField = nil
        spot = nil
        clearPrepared()
        panel = nil
        issue = nil
    }

    func backFromResult() {
        if draft != nil && document != nil {
            result = nil
            resultDocument = nil
            milestone = nil
            route = .editor
        } else {
            home()
        }
    }

    func updateDraft(_ item: Draft) throws {
        try change { state in
            if let index = state.drafts.firstIndex(where: { $0.id == item.id }) { state.drafts[index] = item }
        }
        draft = item
    }

    func go(_ offset: Int) {
        guard var item = draft, (0..<pageCount).contains(item.page + offset) else { return }
        item.page += offset
        guarded { try updateDraft(item); selection = nil }
    }

    func keepText(_ enabled: Bool) {
        guard canEditContent, var item = draft, item.keepText != enabled else { return }
        item.keepText = enabled
        item.advanceRevision()
        guarded { try record(.edited, in: &item); try updateDraft(item) }
    }

    func toggleSnap(_ value: Bool) {
        guarded { try change { $0.snap = value } }
    }

    func chooseSignature(_ signature: Signature) {
        transientSignature = signature
        choose(.signature)
    }

    func choose(_ value: Tool) {
        guard canEditContent else { return }
        tool = value
        assigning = nil
        selection = nil
        preview = false
    }

    func tap(_ point: CGPoint, zoom: CGFloat, guides: [GuideLine]) {
        guard !preview, let page = currentPage?.pageRef, let geometry = PageGeometry(page) else { return }
        let location = Spot(page: pageIndex, point: point, zoom: zoom)
        if let assigning {
            assignField(to: assigning, on: pageIndex, at: point, size: geometry.size)
            return
        }
        guard canEditContent else { return }
        switch tool {
        case .signature:
            if let signature = transientSignature ?? defaultSignature {
                place(at: location, geometry: geometry, guides: guides, signature: signature)
            } else {
                spot = location
                editingSignature = nil
                panel = .writing
            }
        case .check:
            place(at: location, geometry: geometry, guides: guides)
        case .initials:
            if data.initials.isEmpty { requestEntry(at: location) }
            else { place(at: location, geometry: geometry, guides: guides, text: data.initials) }
        case .date:
            place(at: location, geometry: geometry, guides: guides, text: customDate ?? FormRules.date())
        case .text:
            requestEntry(at: location)
        case .highlight:
            place(at: location, geometry: geometry, guides: guides)
        case .field:
            break
        }
    }

    private func requestEntry(at location: Spot) {
        spot = location
        panel = .entry
    }

    func addAccessible() {
        guard let page = currentPage?.pageRef, let geometry = PageGeometry(page) else { return }
        tap(CGPoint(x: geometry.size.width * 0.5, y: geometry.size.height * 0.72), zoom: 1, guides: [])
    }

    private func place(at spot: Spot, geometry: PageGeometry, guides: [GuideLine],
                       signature: Signature? = nil, text: String = "") {
        guard let item = draft, item.page == spot.page else { return }
        let size: CGSize
        switch tool {
        case .signature:
            guard let signature else { return }
            let aspect = signature.aspect
            let width = min(geometry.size.width * 0.28, aspect * 62)
            size = CGSize(width: width, height: width / aspect)
        case .check:
            size = CGSize(width: 25, height: 25)
        case .date, .text, .initials:
            let measured = (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            size = CGSize(width: max(16, measured.width + 3), height: 21)
        case .highlight:
            size = CGSize(width: min(geometry.size.width * 0.4, 170), height: 18)
        case .field:
            return
        }
        var mark = Mark(page: spot.page, tool: tool, center: spot.point, size: size,
                        ink: signature?.ink ?? data.style.ink, weight: data.style.weight, text: text, signature: signature)
        if tool == .signature { mark.center.y -= size.height / 2 }
        mark.fit(in: geometry.size)
        if data.snap, tool == .signature, let line = Alignment.guide(for: mark, lines: guides, zoom: spot.zoom) {
            mark.center.y += line.y - mark.envelope.maxY
            mark.fit(in: geometry.size)
        }
        setMarks(item.marks + [mark], selecting: mark.id)
    }

    func finishEntry(_ text: String) {
        if let field = fillingField {
            let value = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(field.tool == .initials ? 8 : 160))
            guard !value.isEmpty else { return }
            if fill(field, text: value) { fillingField = nil; panel = nil }
            return
        }
        guard let spot, let page = currentPage?.pageRef, let geometry = PageGeometry(page) else { return }
        let value = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(tool == .initials ? 8 : 160))
        guard !value.isEmpty else { return }
        if tool == .initials { guarded { try change { $0.initials = value } } }
        place(at: spot, geometry: geometry, guides: [], text: value)
        self.spot = nil
        panel = nil
    }

    func beginWriting(_ signature: Signature? = nil) {
        spot = nil
        signingTarget = nil
        fillingField = nil
        editingSignature = signature?.id
        panel = .writing
    }

    func finishWriting(_ drawing: PKDrawing, ink: Ink, saveInLibrary: Bool) {
        guard !drawing.strokes.isEmpty else { return }
        finishSignature(Signature(id: editingSignature ?? UUID(), strokes: drawing.dataRepresentation(), ink: ink),
                        saveInLibrary: saveInLibrary)
    }

    func finishTyped(_ text: String, font: SignatureFont, ink: Ink, saveInLibrary: Bool) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        finishSignature(Signature(id: editingSignature ?? UUID(), strokes: Data(), ink: ink,
                                  typed: String(name.prefix(60)), font: font),
                        saveInLibrary: saveInLibrary)
    }

    func finishPhoto(_ mask: Data, ink: Ink, saveInLibrary: Bool) {
        finishSignature(Signature(id: editingSignature ?? UUID(), strokes: Data(), ink: ink, photo: mask),
                        saveInLibrary: saveInLibrary)
    }

    private func finishSignature(_ signature: Signature, saveInLibrary: Bool) {
        if let signingTarget {
            finishRequestSignature(signature, recipient: signingTarget)
            return
        }
        if let field = fillingField {
            if fill(field, signature: signature) { fillingField = nil; panel = nil }
            return
        }
        if saveInLibrary {
            do {
                guard canSaveSignature else { return }
                try change { state in
                    if let index = state.signatures.firstIndex(where: { $0.id == signature.id }) {
                        state.signatures[index] = signature
                    } else {
                        state.signatures.append(signature)
                    }
                    if state.defaultSignature == nil { state.defaultSignature = signature.id }
                }
            } catch {
                issue = PDFIssue.storage(error)
                return
            }
        }
        if let spot, let page = currentPage?.pageRef, let geometry = PageGeometry(page) {
            if !saveInLibrary { transientSignature = signature }
            let guides = Alignment.lines(in: geometry.image(page, maxEdge: 1100), pageSize: geometry.size)
            place(at: spot, geometry: geometry, guides: guides, signature: signature)
        }
        panel = route == .home ? .library : nil
        spot = nil
        editingSignature = nil
    }

    func setDefault(_ item: Signature) { guarded { try change { $0.defaultSignature = item.id } } }

    func setSignatureFont(_ font: SignatureFont, for id: UUID) {
        guard let index = data.signatures.firstIndex(where: { $0.id == id && $0.typed != nil }) else { return }
        guarded { try change { $0.signatures[index].font = font } }
    }

    func removeSignature(_ item: Signature) {
        guarded {
            try change {
                $0.signatures.removeAll { $0.id == item.id }
                if $0.defaultSignature == item.id { $0.defaultSignature = $0.signatures.first?.id }
            }
        }
    }

    func recolor(_ item: Signature, ink: Ink) {
        guarded {
            try change {
                if let index = $0.signatures.firstIndex(where: { $0.id == item.id }) { $0.signatures[index].ink = ink }
            }
        }
    }

    func setInitials(_ text: String) {
        let value = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8))
        guarded { try change { $0.initials = value } }
    }

    func apply(_ style: FillStyle) { guarded { try change { $0.style = style }; panel = .library } }

    func updateStyle(ink: Ink) { guarded { try change { $0.style.ink = ink } } }

    func updateStyle(weight: Weight) { guarded { try change { $0.style.weight = weight } } }

    func setMarks(_ marks: [Mark], selecting id: UUID?) {
        guard canEditContent, var item = draft, item.marks != marks else { return }
        let old = item.marks
        item.marks = marks
        item.advanceRevision()
        guarded {
            try record(.edited, in: &item)
            let previousIDs = Set(old.map(\.id))
            if let added = marks.first(where: { $0.tool == .signature && !previousIDs.contains($0.id) }) {
                try record(.selfSigned, in: &item, signer: added.signature?.typed)
            }
            try updateDraft(item)
            back.append(old)
            if back.count > 30 { back.removeFirst() }
            forward = []
            selection = id
        }
    }

    func replace(_ mark: Mark) {
        guard !isRequestField(mark.id), var marks = draft?.marks,
              let index = marks.firstIndex(where: { $0.id == mark.id }) else { return }
        marks[index] = mark
        setMarks(marks, selecting: mark.id)
    }

    func removeSelection() {
        guard let selection, !isRequestField(selection), let marks = draft?.marks else { return }
        setMarks(marks.filter { $0.id != selection }, selecting: nil)
    }

    func historyStep(undo: Bool) {
        guard canEditContent, var item = draft,
              let replacement = (undo ? back : forward).last else { return }
        let old = item.marks
        item.marks = replacement
        item.advanceRevision()
        guarded {
            try record(.edited, in: &item)
            try updateDraft(item)
            if undo { back.removeLast(); forward.append(old) }
            else { forward.removeLast(); back.append(old) }
            selection = nil
        }
    }

    func adjust(dx: CGFloat = 0, dy: CGFloat = 0, scale: CGFloat = 1, rotation: CGFloat = 0) {
        guard var mark = selectedMark, let page = currentPage?.pageRef, let geometry = PageGeometry(page) else { return }
        mark.center.x += dx
        mark.center.y += dy
        if mark.size.width * scale >= 6 && mark.size.height * scale >= 4 {
            mark.size.width *= scale
            mark.size.height *= scale
        }
        mark.angle += rotation
        mark.fit(in: geometry.size)
        replace(mark)
    }

    func clearDrafts() {
        let sources = data.drafts.map { workspace.source($0) }
        guarded {
            try change { $0.drafts = [] }
            for source in sources { try? FileManager.default.removeItem(at: source) }
        }
    }

    func export() async {
        guard let item = draft, !item.marks.isEmpty, !busy else { return }
        guard item.invitation == nil, item.request?.complete != false else { issue = .requestIncomplete; return }
        if let file = data.files.first(where: { $0.revision == item.revision && $0.draft == item.id }),
           FileManager.default.fileExists(atPath: workspace.output(file).path) {
            show(file)
            return
        }
        issue = nil
        busy = true
        defer { busy = false }
        let staged = workspace.scratch()
        defer { try? FileManager.default.removeItem(at: staged) }
        let source = workspace.source(item)
        let password = password
        let operation = await Task.detached(priority: .userInitiated) {
            Result {
                let fingerprint = try PDFWork.fingerprint(source)
                let pages = try PDFWork.export(source: source, password: password, draft: item, to: staged)
                return (pages, fingerprint, try PDFWork.fingerprint(staged))
            }
        }.value
        do {
            let (pages, fingerprint, outputHash) = try operation.get()
            let name = FormRules.available(FormRules.signedName(item.name)) {
                FileManager.default.fileExists(atPath: workspace.exports.appending(path: $0).path)
            }
            var file = SignedFile(draft: item.id, revision: item.revision, name: name, pages: pages)
            file.hasSignature = item.marks.contains { $0.tool == .signature }
            var trail = item.audit ?? AuditTrail()
            try trail.record(.exported, revision: item.revision, source: fingerprint, output: outputHash)
            file.audit = trail
            let output = workspace.output(file)
            try FileManager.default.moveItem(at: staged, to: output)
            var event: Int?
            do {
                try change { state in
                    var seen = state.verifiedSources ?? []
                    if seen.insert(fingerprint).inserted, !state.files.contains(where: { $0.draft == item.id }) {
                        event = state.progress.noteExport()
                    }
                    state.verifiedSources = seen
                    state.files.removeAll { $0.draft == item.id && $0.revision == item.revision }
                    state.files.insert(file, at: 0)
                }
            } catch {
                try? FileManager.default.removeItem(at: output)
                throw error
            }
            milestone = event
            show(file)
        } catch {
            issue = PDFIssue.storage(error)
        }
    }

    func show(_ file: SignedFile) {
        guard let opened = PDFDocument(url: workspace.output(file)), opened.pageCount == file.pages else {
            issue = .unreadable
            return
        }
        if result?.id != file.id { savedToFiles = false }
        result = file
        resultDocument = opened
        route = .result
        panel = nil
    }

    func rename(_ proposed: String) {
        guard var file = result else { return }
        let old = workspace.output(file)
        let oldName = file.name
        file.name = FormRules.available(proposed) { candidate in
            candidate != oldName && FileManager.default.fileExists(atPath: workspace.exports.appending(path: candidate).path)
        }
        let new = workspace.output(file)
        guard new != old else { panel = nil; return }
        guarded {
            if new.lastPathComponent.caseInsensitiveCompare(old.lastPathComponent) == .orderedSame {
                panel = nil
                return
            }
            try FileManager.default.copyItem(at: old, to: new)
            do {
                try Workspace.protect(new)
                try change {
                    if let index = $0.files.firstIndex(where: { $0.id == file.id }) { $0.files[index] = file }
                }
            } catch {
                try? FileManager.default.removeItem(at: new)
                throw error
            }
            show(file)
            try? FileManager.default.removeItem(at: old)
        }
    }

    func consumeRating(version: String) -> Bool {
        guard !seed, ready, route == .home, panel == nil, !busy, issue == nil,
              pending.isEmpty, data.progress.canRate(version) else { return false }
        do {
            try change { $0.progress.ratedVersions.insert(version) }
            return true
        } catch {
            return false
        }
    }
}
