import PDFKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let signingTransfer = UTType(exportedAs: "com.hgsldswk.signpdf.transfer", conformingTo: .data)
}

@MainActor
extension Session {
    var activeAudit: AuditTrail? { route == .result ? result?.audit : draft?.audit }
    var recipients: [SigningRecipient] { draft?.request?.recipients ?? [] }
    var templates: [SigningTemplate] { data.templates ?? [] }
    var canEditContent: Bool {
        draft?.invitation == nil && !recipients.contains { $0.prepared != nil || $0.signed != nil }
    }
    var canEditPages: Bool { canEditContent && recipients.isEmpty && document?.isEncrypted == false }
    var canBatchSign: Bool {
        guard let selectedMark else { return false }
        return canEditContent && selectedMark.tool == .signature && pageCount > 1 && !isRequestField(selectedMark.id)
    }

    func dismissCorePanel() {
        switch panel {
        case .sharePrepared: clearPrepared()
        case .formats: clearImages()
        case .importPreview: discardOfficePreview()
        case .transferReview: discardIncoming()
        case .writing:
            signingTarget = nil
            fillingField = nil
        case .entry:
            fillingField = nil
        case .nearby:
            discardNearby()
        default: break
        }
    }

    func discardNearby() {
        if let nearbyFile { try? FileManager.default.removeItem(at: nearbyFile.deletingLastPathComponent()) }
        nearbyFile = nil
    }

    func record(_ action: AuditTrail.Action, in item: inout Draft, signer: String? = nil,
                sourceHash: String? = nil, date: Date = .now) throws {
        var audit = item.audit ?? AuditTrail()
        let hash = try sourceHash ?? audit.entries.last?.sourceHash ?? PDFWork.fingerprint(workspace.source(item))
        try audit.record(action, revision: item.revision, source: hash, signer: signer, on: date)
        item.audit = audit
    }

    func size(at page: Int) -> CGSize? {
        document?.page(at: page)?.pageRef.flatMap(PageGeometry.init)?.size
    }

    var canvasMarks: [Mark] {
        guard let item = draft, let size = size(at: pageIndex) else { return [] }
        let marks = item.marks.filter { $0.page == pageIndex }
        let filled = Set(marks.map(\.id))
        let slots = (item.fields ?? []).filter { $0.page == pageIndex && !filled.contains($0.id) }
        if preview { return marks }
        return slots.map { field in
            let name = recipients.first { $0.id == field.recipient }?.name ?? item.invitation?.name ?? field.tool.label
            return field.mark(on: size, tool: .field, text: name)
        } + marks
    }

    func selectCanvas(_ id: UUID?) {
        guard let id, let item = draft else { selection = nil; return }
        if item.marks.contains(where: { $0.id == id }) {
            selection = id
            return
        }
        guard let field = item.fields?.first(where: { $0.id == id }) else { return }
        if let recipient = field.recipient {
            if item.invitation?.recipient == recipient { beginRequestSignature(recipient) }
            else { panel = .signing }
            return
        }
        guard canEditContent else { return }
        switch field.tool {
        case .signature:
            if let signature = defaultSignature { _ = fill(field, signature: signature) }
            else { beginWriting(); fillingField = field }
        case .date:
            _ = fill(field, text: customDate ?? FormRules.date())
        case .check:
            _ = fill(field)
        case .text, .initials:
            tool = field.tool
            fillingField = field
            panel = .entry
        case .highlight, .field:
            break
        }
    }

    func fill(_ field: SigningField, text: String = "", signature: Signature? = nil) -> Bool {
        guard canEditContent, let item = draft, item.fields?.contains(field) == true,
              let pageSize = size(at: field.page) else { return false }
        let mark = field.mark(on: pageSize, tool: field.tool, ink: data.style.ink, text: text, signature: signature)
        setMarks(item.marks + [mark], selecting: mark.id)
        return draft?.marks.contains { $0.id == mark.id } == true
    }

    func batchSign(following: Bool) {
        guard let item = draft, let selected = selectedMark, canBatchSign else { return }
        let sizes = (0..<pageCount).compactMap { size(at: $0) }
        guard sizes.count == pageCount else { issue = .invalid; return }
        let priorCopies = item.marks.filter { $0.batchSource == selected.id }
        var copies = BatchSigning.copies(of: selected, sizes: sizes, startingAt: following ? pageIndex + 1 : 0)
        guard !copies.isEmpty else { return }
        for index in copies.indices {
            if let previous = priorCopies.first(where: { $0.page == copies[index].page }) { copies[index].id = previous.id }
        }
        let targets = Set(copies.map(\.page))
        let unchanged = item.marks.filter { $0.batchSource != selected.id || !targets.contains($0.page) }
        setMarks(unchanged + copies, selecting: selected.id)
    }

    func saveTemplate(_ templateName: String) {
        guard let item = draft, let document, document.isEncrypted == false else { issue = .restricted; return }
        let name = String(templateName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !name.isEmpty else { return }
        let filled = item.marks.filter { Tool.allCases.contains($0.tool) && !isRequestField($0.id) }.compactMap { mark in
            size(at: mark.page).map { SigningField(mark, pageSize: $0) }
        }
        let unfilled = (item.fields ?? []).filter { $0.recipient == nil && fieldIsPending($0, item: item) }
        let fields = filled + unfilled
        guard fields.count <= 500 else { issue = .invalid; return }
        guarded {
            let template = SigningTemplate(name: name, layout: try SigningTemplate.layout(of: document), fields: fields)
            let target = workspace.template(template.id)
            do {
                try PDFWork.copy(workspace.source(item), to: target)
                try change { $0.templates = [template] + ($0.templates ?? []) }
            } catch {
                try? FileManager.default.removeItem(at: target)
                throw error
            }
        }
    }

    func removeTemplate(_ template: SigningTemplate) {
        guarded {
            try change { $0.templates?.removeAll { $0.id == template.id } }
            try? FileManager.default.removeItem(at: workspace.template(template.id))
        }
    }

    func useTemplate(_ template: SigningTemplate) async {
        if route == .home {
            let target = workspace.template(template.id)
            var candidate = Draft(name: FormRules.safeStem(template.name) + ".pdf")
            candidate.fields = freshFields(template)
            guarded {
                do {
                    guard let document = PDFDocument(url: target), try SigningTemplate.layout(of: document) == template.layout
                    else { throw PDFIssue.templateMismatch }
                    try PDFWork.copy(target, to: workspace.source(candidate))
                    finishOpening(candidate, password: nil, fresh: true, original: nil)
                } catch {
                    try? FileManager.default.removeItem(at: workspace.source(candidate))
                    throw error
                }
            }
            return
        }
        guard !busy, canEditContent, var item = draft, let document else { return }
        guarded {
            guard try SigningTemplate.layout(of: document) == template.layout else { throw PDFIssue.templateMismatch }
            let existing = (item.fields ?? []).filter { $0.recipient != nil || !fieldIsPending($0, item: item) }
            item.fields = existing + freshFields(template)
            item.advanceRevision()
            try record(.layout, in: &item)
            try updateDraft(item)
            panel = nil
        }
    }

    private func freshFields(_ template: SigningTemplate) -> [SigningField] {
        template.fields.map {
            var field = $0
            field.id = UUID()
            return field
        }
    }

    private func fieldIsPending(_ field: SigningField, item: Draft) -> Bool {
        !item.marks.contains { $0.id == field.id }
    }

    func editPages(_ plan: [PDFPages.Page], addition: URL? = nil, extracting: Bool = false) async {
        guard !busy, canEditPages, var item = draft else { issue = .editLocked; return }
        let old = workspace.source(item)
        let protectedCopy = workspace.scratch()
        let next = UUID()
        let target = workspace.source(next)
        busy = true
        issue = nil
        defer {
            busy = false
            try? FileManager.default.removeItem(at: protectedCopy)
        }
        let operation = await Task.detached(priority: .userInitiated) {
            Result {
                if let addition { try PDFWork.copy(addition, to: protectedCopy) }
                try PDFPages.write(source: old, password: nil, pages: plan,
                                   addition: addition == nil ? nil : protectedCopy, to: target)
                return try PDFWork.fingerprint(target)
            }
        }.value
        do {
            let hash = try operation.get()
            item.marks = PDFPages.remap(item.marks, using: plan, index: \.page)
            item.fields = PDFPages.remap(item.fields ?? [], using: plan, index: \.page)
            item.page = plan.firstIndex(of: .original(item.page)) ?? min(item.page, plan.count - 1)
            item.advanceRevision()
            item.sourceVersion = next
            try record(.layout, in: &item, sourceHash: hash)
            if extracting {
                item.id = UUID()
                item.lineage = nil
                item.previousRevisions = nil
                item.name = FormRules.safeStem(item.name) + " - " + L.t("core.extractedName") + ".pdf"
                finishOpening(item, password: nil, fresh: true, original: nil)
            } else {
                guard let newDocument = PDFDocument(url: target) else { throw PDFIssue.write }
                try updateDraft(item)
                document = newDocument
                back = []
                forward = []
                selection = nil
                panel = nil
                try? FileManager.default.removeItem(at: old)
            }
        } catch {
            try? FileManager.default.removeItem(at: target)
            issue = PDFIssue.storage(error)
        }
    }

    func merge(_ url: URL, into plan: [PDFPages.Page], at index: Int) async {
        guard canEditPages, !busy, (0...plan.count).contains(index) else { return }
        let staged = workspace.scratch()
        defer { try? FileManager.default.removeItem(at: staged) }
        do {
            try PDFWork.copy(url, to: staged)
            let addition = try PDFWork.open(staged)
            var pages = plan
            pages.insert(contentsOf: (0..<addition.pageCount).map(PDFPages.Page.added), at: index)
            await editPages(pages, addition: staged)
        } catch { issue = PDFIssue.storage(error, fallback: .unreadable) }
    }

    func addRecipient(_ value: String) {
        guard var item = draft, item.invitation == nil, recipients.count < 30,
              document?.isEncrypted == false else { issue = .restricted; return }
        let name = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !name.isEmpty else { return }
        var request = item.request ?? SigningRequest()
        let recipient = SigningRecipient(name)
        request.recipients.append(recipient)
        item.request = request
        item.advanceRevision()
        guarded {
            try record(.requested, in: &item, signer: name)
            try updateDraft(item)
            startAssigning(recipient.id)
        }
    }

    func startAssigning(_ recipient: UUID) {
        guard recipients.contains(where: { $0.id == recipient && $0.prepared == nil && $0.signed == nil }) else { return }
        assigning = recipient
        selection = nil
        preview = false
        panel = nil
    }

    func assignField(to recipient: UUID, on page: Int, at point: CGPoint, size: CGSize) {
        guard var item = draft, let person = recipients.first(where: { $0.id == recipient }),
              person.prepared == nil && person.signed == nil, (item.fields?.count ?? 0) < 500 else { return }
        var mark = Mark(page: page, tool: .signature, center: point,
                        size: CGSize(width: min(size.width * 0.32, 180), height: 42), ink: .blue)
        mark.fit(in: size)
        item.fields = (item.fields ?? []) + [SigningField(mark, pageSize: size, recipient: recipient)]
        item.advanceRevision()
        guarded {
            try record(.layout, in: &item, signer: person.name)
            try updateDraft(item)
        }
    }

    func removeField(_ field: SigningField) {
        guard var item = draft, let person = recipients.first(where: { $0.id == field.recipient }),
              person.prepared == nil, person.signed == nil else { return }
        item.fields?.removeAll { $0.id == field.id }
        item.advanceRevision()
        guarded {
            try record(.layout, in: &item, signer: person.name)
            try updateDraft(item)
        }
    }

    func removeRecipient(_ id: UUID) {
        guard var item = draft, let person = recipients.first(where: { $0.id == id }), person.signed == nil else { return }
        item.request?.recipients.removeAll { $0.id == id }
        if item.request?.recipients.isEmpty == true { item.request = nil }
        item.fields?.removeAll { $0.recipient == id }
        item.advanceRevision()
        guarded {
            try record(.edited, in: &item, signer: person.name)
            try updateDraft(item)
            if assigning == id { assigning = nil }
        }
    }

    func isRequestField(_ id: UUID) -> Bool {
        draft?.fields?.contains { $0.id == id && $0.recipient != nil } == true
    }

    func requestFields(_ recipient: UUID) -> [SigningField] {
        (draft?.fields ?? []).filter { $0.recipient == recipient }
    }

    func beginRequestSignature(_ recipient: UUID) {
        guard !requestFields(recipient).isEmpty,
              draft?.invitation?.recipient == recipient || recipients.contains(where: { $0.id == recipient && $0.signed == nil })
        else { return }
        beginWriting()
        signingTarget = recipient
    }

    func finishRequestSignature(_ signature: Signature, recipient: UUID) {
        guard var item = draft else { return }
        guarded {
            guard signature.hasTransferInk else { throw PDFIssue.transferInvalid }
            if let invitation = item.invitation {
                guard invitation.recipient == recipient else { throw PDFIssue.transferInvalid }
                try addSignatures(signature, to: invitation.fields, in: &item)
                item.advanceRevision()
                try record(.signed, in: &item, signer: invitation.name)
                try updateDraft(item)
                panel = .signing
            } else {
                try accept(signature, for: recipient, into: &item)
            }
            signingTarget = nil
        }
    }

    private func addSignatures(_ signature: Signature, to fields: [SigningField], in item: inout Draft) throws {
        guard !fields.isEmpty else { throw PDFIssue.requestIncomplete }
        let ids = Set(fields.map(\.id))
        let marks = try fields.map { field in
            guard let size = size(at: field.page) else { throw PDFIssue.transferInvalid }
            return field.mark(on: size, tool: .signature, signature: signature)
        }
        item.marks.removeAll { ids.contains($0.id) }
        item.marks += marks
    }

    private func accept(_ signature: Signature, for recipient: UUID, into item: inout Draft,
                        remoteDate: Date? = nil) throws {
        guard let index = item.request?.recipients.firstIndex(where: { $0.id == recipient }),
              let person = item.request?.recipients[index], person.signed == nil else { throw PDFIssue.transferInvalid }
        try addSignatures(signature, to: requestFields(recipient), in: &item)
        item.request?.recipients[index].signed = .now
        item.advanceRevision()
        if let remoteDate { try record(.signed, in: &item, signer: person.name, date: remoteDate) }
        try record(remoteDate == nil ? .signed : .received, in: &item, signer: person.name)
        try updateDraft(item)
        back = []
        forward = []
        selection = nil
        panel = .signing
    }

    func prepareInvitation(to id: UUID) {
        guard var item = draft, let index = item.request?.recipients.firstIndex(where: { $0.id == id }),
              let person = item.request?.recipients[index], person.signed == nil else { return }
        guarded {
            let source = try transferBytes(workspace.source(item))
            let visible = organizerMarks(item)
            let invitation = try invitation(for: person, item: item, hash: SigningJSON.hash(source), visible: visible)
            guard let invitation, invitation.isValid else { throw PDFIssue.requestIncomplete }
            let file = try writeTransfer(.invitation(invitation, item.name, source, visible),
                                         name: FormRules.safeStem(item.name) + " - " + L.t("core.invitationFilename"))
            do {
                if person.prepared == nil {
                    item.request?.recipients[index].prepared = .now
                    item.advanceRevision()
                    try record(.requested, in: &item, signer: person.name)
                    try updateDraft(item)
                }
                sharePrepared([file])
            } catch {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                throw error
            }
        }
    }

    private func organizerMarks(_ item: Draft) -> [Mark] {
        let assigned = Set((item.fields ?? []).filter { $0.recipient != nil }.map(\.id))
        return item.marks.filter { !assigned.contains($0.id) }
    }

    private func invitation(for person: SigningRecipient, item: Draft, hash: String, visible: [Mark]) throws -> SigningInvitation? {
        guard let request = item.request else { return nil }
        return SigningInvitation(request: request.id, recipient: person.id, name: person.name, secret: person.secret,
                                 documentHash: hash, contextHash: try SigningJSON.hash(SigningJSON.encode(visible)),
                                 fields: (item.fields ?? []).filter { $0.recipient == person.id })
    }

    func prepareReply() {
        guard let item = draft, let invitation = item.invitation, let field = invitation.fields.first,
              let signature = item.marks.first(where: { $0.id == field.id })?.signature else { return }
        guarded {
            let signedAt = item.audit?.entries.last(where: { $0.action == .signed })?.date ?? .now
            let reply = try SigningReply(invitation: invitation, signature: signature, on: signedAt)
            sharePrepared([try writeTransfer(.reply(reply),
                                              name: FormRules.safeStem(item.name) + " - " + L.t("core.replyFilename"))])
        }
    }

    func prepareSnapshot(item: Draft?, output: SignedFile?) throws -> URL {
        var transferable = item
        var source: Data?
        if let item {
            let location = workspace.source(item)
            do {
                _ = try PDFWork.open(location)
                source = try transferBytes(location)
            } catch PDFIssue.password where output != nil {
                transferable = nil
            }
        }
        let final = try output.map { try transferBytes(workspace.output($0)) }
        let snapshot = SigningTransfer.Snapshot(draft: transferable, output: output, source: source, finalPDF: final)
        guard (source?.count ?? 0) + (final?.count ?? 0) <= SigningTransfer.maximumBytes * 3 / 4,
              snapshot.isValid else { throw PDFIssue.transferInvalid }
        let stem = FormRules.safeStem(output?.name ?? item?.name ?? "PDF")
        return try writeTransfer(.snapshot(snapshot), name: stem + " - " + L.t("core.transferFilename"))
    }

    func shareSnapshot(item: Draft?, output: SignedFile?) {
        guarded { sharePrepared([try prepareSnapshot(item: item, output: output)]) }
    }

    private func writeTransfer(_ content: SigningTransfer.Content, name: String) throws -> URL {
        let bytes = try SigningJSON.encode(SigningTransfer(content))
        guard bytes.count <= SigningTransfer.maximumBytes else { throw PDFIssue.transferInvalid }
        let folder = try temporaryFolder()
        let url = folder.appending(path: name + ".signpdf")
        do { try bytes.write(to: url, options: [.atomic, .completeFileProtection]) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
        return url
    }

    private func transferBytes(_ url: URL) throws -> Data {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...SigningTransfer.maximumBytes * 3 / 4).contains(size) else { throw PDFIssue.transferInvalid }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    func temporaryFolder() throws -> URL {
        let folder = workspace.temporary.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        return folder
    }

    func stageIncomingTransfer(_ url: URL) {
        guard !busy, pendingTransfer == nil else { return }
        guarded {
            let folder = try temporaryFolder()
            let staged = folder.appending(path: "received.signpdf")
            do {
                try PDFWork.copy(url, to: staged)
                let transfer = try SigningTransfer.read(staged)
                switch transfer.content {
                case let .snapshot(snapshot):
                    pendingTransferName = snapshot.output?.name ?? snapshot.draft?.name
                case let .invitation(invitation, name, _, _):
                    pendingTransferName = name
                    pendingTransferSigner = invitation.name
                case .reply:
                    pendingTransferName = L.t("core.returnedReply")
                }
                pendingTransfer = staged
                issue = nil
                panel = .transferReview
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        }
    }

    func discardIncoming() {
        if let pendingTransfer { try? FileManager.default.removeItem(at: pendingTransfer.deletingLastPathComponent()) }
        pendingTransfer = nil
        pendingTransferName = nil
        pendingTransferSigner = nil
    }

    func acceptTransfer() {
        guard let pendingTransfer else { return }
        guarded {
            switch try SigningTransfer.read(pendingTransfer).content {
            case let .snapshot(snapshot): try importSnapshot(snapshot)
            case let .invitation(invitation, name, source, visible):
                try importInvitation(invitation, name: name, source: source, visible: visible)
            case let .reply(reply): try importReply(reply)
            }
            discardIncoming()
        }
    }

    private func importInvitation(_ invitation: SigningInvitation, name: String, source: Data, visible: [Mark]) throws {
        guard invitation.isValid, SigningJSON.hash(source) == invitation.documentHash,
              try SigningJSON.hash(SigningJSON.encode(visible)) == invitation.contextHash,
              Set(visible.map(\.id)).isDisjoint(with: invitation.fields.map(\.id)) else { throw PDFIssue.transferInvalid }
        if let existing = data.drafts.first(where: {
            $0.invitation?.request == invitation.request && $0.invitation?.recipient == invitation.recipient
                && $0.invitation?.documentHash == invitation.documentHash && $0.invitation?.fields == invitation.fields
                && $0.invitation?.contextHash == invitation.contextHash
        }) {
            guard finishOpening(existing, password: nil, fresh: false, original: nil) else {
                throw issue ?? PDFIssue.transferInvalid
            }
            return
        }
        var item = Draft(name: FormRules.safeStem(name) + ".pdf")
        item.fields = invitation.fields
        item.invitation = invitation
        item.marks = visible
        let url = workspace.source(item)
        do {
            try source.write(to: url, options: [.atomic, .completeFileProtection])
            let pdf = try PDFWork.open(url)
            try validateDraft(item, document: pdf, sourceHash: invitation.documentHash)
            try record(.received, in: &item, signer: invitation.name, sourceHash: invitation.documentHash)
            guard finishOpening(item, password: nil, fresh: true, original: nil) else {
                throw issue ?? PDFIssue.transferInvalid
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func importReply(_ reply: SigningReply) throws {
        let candidates = data.drafts.filter { $0.request?.id == reply.payload.request }
        for var item in candidates {
            guard let person = item.request?.recipients.first(where: { $0.id == reply.payload.recipient }),
                  let request = try invitation(for: person, item: item, hash: PDFWork.fingerprint(workspace.source(item)),
                                               visible: organizerMarks(item)),
                  reply.matches(request) else { continue }
            if person.signed != nil {
                guard finishOpening(item, password: nil, fresh: false, original: nil) else {
                    throw issue ?? PDFIssue.transferInvalid
                }
                panel = .signing
                return
            }
            guard finishOpening(item, password: nil, fresh: false, original: nil) else {
                throw issue ?? PDFIssue.transferInvalid
            }
            try accept(reply.payload.signature, for: person.id, into: &item, remoteDate: reply.payload.date)
            return
        }
        throw PDFIssue.transferInvalid
    }

    private func importSnapshot(_ value: SigningTransfer.Snapshot) throws {
        guard value.isValid else { throw PDFIssue.transferInvalid }
        var imported: Draft?
        var output: SignedFile?
        var replacedSource: URL?
        var newFiles: [URL] = []
        do {
            if var item = value.draft, let bytes = value.source {
                let lineage = item.lineage ?? item.id
                let family = data.drafts.filter { ($0.lineage ?? $0.id) == lineage }
                imported = family.first { $0.revision == item.revision }
                if imported == nil {
                    let ancestors = Set(item.previousRevisions ?? [])
                    let older = family.filter { ancestors.contains($0.revision) }
                    let local = older.count == 1 ? older.first : nil
                    if value.output == nil, let newer = family.first(where: {
                        $0.previousRevisions?.contains(item.revision) == true
                    }) {
                        guard finishOpening(newer, password: nil, fresh: false, original: nil) else {
                            throw issue ?? PDFIssue.transferInvalid
                        }
                        return
                    }
                    replacedSource = local.map { workspace.source($0) }
                    item.lineage = lineage
                    item.id = local?.id ?? UUID()
                    item.sourceVersion = local == nil ? nil : UUID()
                    item.name = FormRules.safeStem(item.name) + ".pdf"
                    let url = workspace.source(item)
                    newFiles.append(url)
                    try bytes.write(to: url, options: [.atomic, .completeFileProtection])
                    let pdf = try PDFWork.open(url)
                    try validateDraft(item, document: pdf, sourceHash: value.sourceHash)
                    imported = item
                } else if let local = imported, try PDFWork.fingerprint(workspace.source(local)) != value.sourceHash {
                    throw PDFIssue.transferInvalid
                }
            }
            if var file = value.output, let bytes = value.finalPDF {
                if let existing = data.files.first(where: { $0.id == file.id }),
                   try PDFWork.fingerprint(workspace.output(existing)) == value.outputHash {
                    output = existing
                } else {
                    if data.files.contains(where: { $0.id == file.id }) { file.id = UUID() }
                    if let imported { file.draft = imported.id }
                    file.name = FormRules.available(file.name) {
                        FileManager.default.fileExists(atPath: workspace.exports.appending(path: $0).path)
                    }
                    let url = workspace.output(file)
                    newFiles.append(url)
                    try bytes.write(to: url, options: [.atomic, .completeFileProtection])
                    guard try PDFWork.open(url).pageCount == file.pages else { throw PDFIssue.transferInvalid }
                    output = file
                }
            }
            try change { state in
                if let imported {
                    state.drafts.removeAll { $0.id == imported.id }
                    state.drafts.insert(imported, at: 0)
                }
                if let output, !state.files.contains(where: { $0.id == output.id }) { state.files.insert(output, at: 0) }
            }
            if let replacedSource { try? FileManager.default.removeItem(at: replacedSource) }
            if let output {
                home()
                show(output)
            } else if let imported { finishOpening(imported, password: nil, fresh: false, original: nil) }
        } catch {
            for url in newFiles { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    private func validateFields(_ fields: [SigningField], in pdf: PDFDocument) throws {
        guard fields.count <= 500, Set(fields.map(\.id)).count == fields.count,
              fields.allSatisfy({ $0.isValid && (0..<pdf.pageCount).contains($0.page) }) else {
            throw PDFIssue.transferInvalid
        }
    }

    private func validateDraft(_ item: Draft, document: PDFDocument, sourceHash: String?) throws {
        try validateFields(item.fields ?? [], in: document)
        guard (0..<document.pageCount).contains(item.page), item.marks.count <= 5000,
              Set(item.marks.map(\.id)).count == item.marks.count,
              (item.previousRevisions?.count ?? 0) <= 64 && item.previousRevisions?.contains(item.revision) != true,
              item.audit?.entries.last.map({ $0.sourceHash == sourceHash }) != false,
              (item.request?.recipients.count ?? 0) <= 30,
              item.invitation?.isValid != false,
              item.invitation?.documentHash == nil || item.invitation?.documentHash == sourceHash,
              item.marks.allSatisfy({
                  (0..<document.pageCount).contains($0.page) && $0.tool != .field
                      && [$0.center.x, $0.center.y, $0.size.width, $0.size.height, $0.angle].allSatisfy(\.isFinite)
                      && $0.size.width > 0 && $0.size.height > 0 && $0.size.width < 100_000 && $0.size.height < 100_000
                      && $0.text.count <= 160 && ($0.signature?.hasTransferInk ?? ($0.tool != .signature))
              }) else { throw PDFIssue.transferInvalid }
    }

    func prepareAuditShare() {
        guard let audit = activeAudit else { return }
        guarded {
            let folder = try temporaryFolder()
            let url = folder.appending(path: L.t("core.auditFilename") + ".json")
            do {
                try SigningJSON.encode(audit).write(to: url, options: [.atomic, .completeFileProtection])
                sharePrepared(result.map { [workspace.output($0), url] } ?? [url])
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        }
    }

    func generateImages(_ format: SignedImageFormat) async {
        guard !busy, let file = result else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let folder = try temporaryFolder()
            let input = workspace.output(file)
            let operation = await Task.detached(priority: .userInitiated) {
                Result { try SignedImages.write(pdf: input, name: file.name, format: format, folder: folder) }
            }.value
            do {
                clearImages()
                imageURLs = try operation.get()
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        } catch { issue = PDFIssue.storage(error) }
    }

    func clearImages() {
        if let first = imageURLs.first { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        imageURLs = []
    }

    func sharePrepared(_ urls: [URL]) {
        let previous = sharedURLs
        sharedURLs = urls
        removeTemporaryCopies(previous.filter { !urls.contains($0) })
        panel = .sharePrepared
    }

    func clearPrepared() {
        removeTemporaryCopies(sharedURLs)
        sharedURLs = []
    }

    private func removeTemporaryCopies(_ urls: [URL]) {
        for folder in Set(urls.map { $0.deletingLastPathComponent() })
            where folder.deletingLastPathComponent() == workspace.temporary {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func previewOffice(_ input: URL) async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let folder = try temporaryFolder()
            let local = folder.appending(path: "input." + input.pathExtension.lowercased())
            let output = folder.appending(path: FormRules.safeStem(input.deletingPathExtension().lastPathComponent) + ".pdf")
            let operation = await Task.detached(priority: .userInitiated) {
                Result {
                    try PDFWork.copy(input, to: local)
                    try OfficeImport.write(local, to: output)
                }
            }.value
            do {
                try operation.get()
                guard let document = PDFDocument(url: output) else { throw PDFIssue.officeFormat }
                officePreview = output
                officeDocument = document
                panel = .importPreview
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        } catch { issue = PDFIssue.storage(error, fallback: .officeFormat) }
    }

    func discardOfficePreview() {
        if let officePreview { try? FileManager.default.removeItem(at: officePreview.deletingLastPathComponent()) }
        officePreview = nil
        officeDocument = nil
    }
}
