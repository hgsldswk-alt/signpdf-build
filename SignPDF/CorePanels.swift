import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct CorePanels: View {
    @ObservedObject var session: Session
    let panel: Panel
    @State private var name = ""
    @State private var previewPage = 0
    @State private var importing = false
    @State private var auditVerified: Bool?
    @State private var nearbyChoice: TransferChoice?

    private struct TransferChoice: Identifiable {
        let id = UUID()
        let draft: Draft?
        let file: SignedFile?
    }

    var body: some View {
        VStack(spacing: 12) {
            AppHeader(title: L.t(title)) {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            } trailing: {
                IconAction(icon: "xmark", title: L.t("common.close"), id: "core.close") {
                    session.dismissCorePanel()
                    session.panel = nil
                }.disabled(session.busy)
            }
            if let issue = session.issue {
                IssueBanner(issue: issue) { session.issue = nil }
            }
            if session.busy { ProgressView(L.t("common.working")) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
                    .padding(.vertical, 6)
                    .disabled(session.busy)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(17)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper.ignoresSafeArea())
    }

    @ViewBuilder private var content: some View {
        switch panel {
        case .templates: templates
        case .pages: PageToolsPanel(session: session)
        case .signing: signing
        case .audit: audit
        case .formats: formats
        case .transfer: transfer
        case .transferReview: reviewTransfer
        case .importPreview: office
        case .nearby: NearbyTransferPanel(session: session)
        default: EmptyView()
        }
    }

    private var title: String {
        switch panel {
        case .templates: return "core.templates"
        case .pages: return "core.pages"
        case .signing: return "core.signing"
        case .audit: return "core.audit"
        case .formats: return "core.formats"
        case .transfer, .nearby: return "core.transfer"
        case .transferReview: return "core.reviewTransfer"
        case .importPreview: return "core.officePreview"
        default: return "app.name"
        }
    }

    private var templates: some View {
        Group {
            if session.route == .editor {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L.t("core.templateHint")).font(.footnote).foregroundStyle(Theme.muted)
                    nameField("core.templateName", id: "template.name")
                    PrimaryButton(title: L.t("core.saveTemplate"), icon: "plus", id: "template.save") {
                        session.saveTemplate(name)
                        if session.issue == nil { name = "" }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(12).paperCard()
            }
            if session.templates.isEmpty {
                HStack {
                    EmptyIllustration()
                    Text(L.t("core.noTemplates")).font(.subheadline)
                    Spacer(minLength: 0)
                }.padding(12).paperCard()
            }
            ForEach(session.templates) { template in
                HStack(spacing: 5) {
                    row(template.name, detail: L.count("core.fieldCount", template.fields.count),
                        icon: "doc.on.doc", id: "template.use") {
                        Task { await session.useTemplate(template) }
                    }
                    Menu {
                        Button(L.t("common.delete"), role: .destructive) { session.removeTemplate(template) }
                    } label: { IconBadge(symbol: "ellipsis", size: 44) }
                    .accessibilityLabel(Text(L.t("editor.options")))
                }.padding(8).paperCard()
            }
        }
    }

    @ViewBuilder private var signing: some View {
        if let invitation = session.draft?.invitation {
            HStack {
                IconBadge(symbol: "person.crop.circle", accent: .gold)
                VStack(alignment: .leading, spacing: 4) {
                    Text(invitation.name).font(.headline)
                    Text(L.count("core.fieldCount", invitation.fields.count)).font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
            }.padding(12).paperCard()
            fields(invitation.fields, removable: false)
            if invitation.fields.allSatisfy({ field in session.draft?.marks.contains { $0.id == field.id } == true }) {
                PrimaryButton(title: L.t("core.returnReply"), icon: "arrowshape.turn.up.left", id: "request.return") {
                    session.prepareReply()
                }
            } else {
                PrimaryButton(title: L.t("core.signFields"), icon: "signature", id: "request.sign") {
                    session.beginRequestSignature(invitation.recipient)
                }
            }
        } else {
            Text(L.t("core.requestHint")).font(.footnote).foregroundStyle(Theme.muted)
            VStack(spacing: 8) {
                nameField("core.signerName", id: "request.name")
                PrimaryButton(title: L.t("core.addSigner"), icon: "person.badge.plus", id: "request.add") {
                    session.addRecipient(name)
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(12).paperCard()
            ForEach(session.recipients) { person in
                recipient(person)
            }
        }
    }

    private func recipient(_ person: SigningRecipient) -> some View {
        let assigned = session.requestFields(person.id)
        let status = person.signed != nil ? "core.signed" : person.prepared != nil ? "core.awaitingReply" : "core.pending"
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                IconBadge(symbol: person.signed == nil ? "person" : "person.crop.circle.badge.checkmark",
                          accent: person.signed == nil ? .gold : .mint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(person.name).font(.headline)
                    Text(L.t(status)).font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
                if person.signed == nil {
                    Menu {
                        Button(L.t("core.removeSigner"), role: .destructive) { session.removeRecipient(person.id) }
                    } label: { IconBadge(symbol: "ellipsis", size: 44) }
                    .accessibilityLabel(Text(L.t("editor.options")))
                }
            }
            fields(assigned, removable: person.prepared == nil && person.signed == nil)
            if person.signed == nil {
                if person.prepared == nil {
                    PrimaryButton(title: L.t("core.addFields"), icon: "plus.viewfinder", id: "request.fields", secondary: true) {
                        session.startAssigning(person.id)
                    }
                }
                if !assigned.isEmpty {
                    PrimaryButton(title: L.t("core.invite"), icon: "square.and.arrow.up", id: "request.invite") {
                        session.prepareInvitation(to: person.id)
                    }
                    PrimaryButton(title: L.t("core.inPerson"), icon: "signature", id: "request.inPerson", secondary: true) {
                        session.beginRequestSignature(person.id)
                    }
                }
            }
        }.padding(12).paperCard()
    }

    private func fields(_ fields: [SigningField], removable: Bool) -> some View {
        ForEach(fields) { field in
            HStack {
                row(L.count("core.pageNumber", field.page + 1), icon: "viewfinder", id: "request.fieldPage") {
                    session.go(field.page - session.pageIndex)
                    session.panel = nil
                }
                if removable {
                    IconAction(icon: "minus.circle", title: L.t("common.delete"), id: "request.removeField") {
                        session.removeField(field)
                    }
                }
            }
        }
    }

    private var audit: some View {
        Group {
            if let trail = session.activeAudit {
                VStack(alignment: .leading, spacing: 7) {
                    Label(L.t(auditVerified == nil ? "common.working" : auditVerified == true ? "core.auditVerified" : "core.auditFailed"),
                          systemImage: auditVerified == false ? "exclamationmark.shield" : "checkmark.shield")
                        .font(.headline)
                    Text(L.t("core.auditHint")).font(.footnote).foregroundStyle(Theme.muted)
                    if let digest = trail.digest {
                        Text(digest).font(.caption2.monospaced()).textSelection(.enabled)
                    }
                }.padding(12).paperCard()
                PrimaryButton(title: L.t("core.shareAudit"), icon: "square.and.arrow.up", id: "audit.share") {
                    session.prepareAuditShare()
                }
                ForEach(Array(trail.entries.reversed().enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .top, spacing: 8) {
                        IconBadge(symbol: "text.document", accent: .mint)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(auditLabel(entry.action)).font(.subheadline.bold())
                            if let signer = entry.signer { Text(signer).font(.subheadline) }
                            Text(entry.date, format: .dateTime.year().month().day().hour().minute().second())
                                .font(.caption).foregroundStyle(Theme.muted)
                            Text(entry.revision.uuidString).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                        Spacer(minLength: 0)
                    }.padding(10).paperCard()
                }
            } else {
                HStack { EmptyIllustration(); Text(L.t("core.noAudit")); Spacer() }.padding(12).paperCard()
            }
        }
        .task {
            guard let trail = session.activeAudit else { return }
            let url = session.route == .result ? session.result.map { session.workspace.output($0) } : nil
            auditVerified = await Task.detached {
                if let url {
                    guard let hash = try? PDFWork.fingerprint(url) else { return false }
                    return trail.verifies(output: hash)
                }
                return trail.verifies()
            }.value
        }
    }

    private var formats: some View {
        Group {
            if session.imageURLs.isEmpty {
                Text(L.t("core.formatsHint")).font(.footnote).foregroundStyle(Theme.muted)
                ForEach(SignedImageFormat.allCases) { format in
                    PrimaryButton(title: format.label, icon: "photo", id: "formats." + format.id, secondary: true) {
                        Task { await session.generateImages(format) }
                    }
                }
            } else {
                if let url = session.imageURLs[safe: previewPage], let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxHeight: 350).frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(url.lastPathComponent))
                        .background(Theme.well, in: RoundedRectangle(cornerRadius: 12))
                    Pager(page: previewPage, total: session.imageURLs.count, id: "formats.pager") { previewPage += $0 }
                    PrimaryButton(title: L.t("common.share"), icon: "square.and.arrow.up", id: "formats.share") {
                        let files = session.imageURLs
                        session.imageURLs = []
                        session.sharePrepared(files)
                    }
                }
                PrimaryButton(title: L.t("core.formats"), icon: "photo.on.rectangle", id: "formats.change", secondary: true) {
                    previewPage = 0
                    session.clearImages()
                }
            }
        }
    }

    private var transfer: some View {
        Group {
            Text(L.t("core.transferHint")).font(.footnote).foregroundStyle(Theme.muted)
            PrimaryButton(title: L.t("core.nearbyReceive"), icon: "dot.radiowaves.left.and.right", id: "transfer.receive") {
                session.nearbyFile = nil
                session.panel = .nearby
            }
            PrimaryButton(title: L.t("core.importTransfer"), icon: "folder", id: "transfer.import", secondary: true) {
                importing = true
            }
            if let item = session.draft, session.route == .editor {
                transferRow(draft: item, file: nil)
            } else if let file = session.result, session.route == .result {
                transferRow(draft: matchingDraft(file), file: file)
            } else {
                ForEach(session.openDrafts) { draft in transferRow(draft: draft, file: nil) }
                ForEach(session.data.files) { file in transferRow(draft: matchingDraft(file), file: file) }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.signingTransfer]) { selection in
            switch selection {
            case let .success(url): session.stageIncomingTransfer(url)
            case let .failure(problem):
                if (problem as NSError).code != NSUserCancelledError { session.issue = .transferInvalid }
            }
        }
        .confirmationDialog(L.t("core.transfer"), isPresented: Binding(get: { nearbyChoice != nil }, set: {
            if !$0 { nearbyChoice = nil }
        }), titleVisibility: .visible, presenting: nearbyChoice) { choice in
            Button(L.t("core.nearbySend")) {
                session.guarded {
                    session.nearbyFile = try session.prepareSnapshot(item: choice.draft, output: choice.file)
                    session.panel = .nearby
                }
            }
            Button(L.t("core.shareTransfer")) { session.shareSnapshot(item: choice.draft, output: choice.file) }
        }
    }

    private func matchingDraft(_ file: SignedFile) -> Draft? {
        session.data.drafts.first { $0.id == file.draft && $0.revision == file.revision }
    }

    private func transferRow(draft: Draft?, file: SignedFile?) -> some View {
        row(file?.name ?? draft?.name ?? "", icon: "arrow.up.right.square", id: "transfer.document") {
            nearbyChoice = TransferChoice(draft: draft, file: file)
        }.padding(8).paperCard()
    }

    private var reviewTransfer: some View {
        Group {
            if let name = session.pendingTransferName {
                HStack(spacing: 10) {
                    IconBadge(symbol: "tray.and.arrow.down", accent: .mint)
                    VStack(alignment: .leading) {
                        Text(name).bold()
                        if let signer = session.pendingTransferSigner { Text(signer) }
                    }
                    Spacer()
                }.padding(10).paperCard()
                PrimaryButton(title: L.t("core.openTransfer"), icon: "tray.and.arrow.down", id: "transfer.accept") {
                    session.acceptTransfer()
                }
            }
        }
    }

    private var office: some View {
        Group {
            if let document = session.officeDocument, let url = session.officePreview {
                Text(L.t("core.officeHint")).font(.footnote).foregroundStyle(Theme.muted)
                FinalPDF(document: document, page: previewPage)
                    .frame(height: 345).clipShape(RoundedRectangle(cornerRadius: 12))
                Pager(page: previewPage, total: document.pageCount, id: "office.pager") { previewPage += $0 }
                PrimaryButton(title: L.t("core.signFile"), icon: "signature", id: "office.sign") {
                    Task {
                        await session.importPDF(url)
                        if session.route == .editor && session.issue == nil { session.discardOfficePreview() }
                    }
                }
            }
        }
    }

    private func nameField(_ key: String, id: String) -> some View {
        TextField(L.t(key), text: $name).textFieldStyle(.roundedBorder)
            .frame(minHeight: 44).accessibilityIdentifier(id)
    }

    private func row(_ title: String, detail: String? = nil, icon: String, id: String,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                IconBadge(symbol: icon)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.caption).foregroundStyle(Theme.muted) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).accessibilityHidden(true)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(id)
    }

    private func auditLabel(_ action: AuditTrail.Action) -> String {
        switch action {
        case .opened: return L.t("core.auditOpened")
        case .edited: return L.t("core.auditEdited")
        case .layout: return L.t("core.auditLayout")
        case .requested: return L.t("core.auditRequested")
        case .signed: return L.t("core.signed")
        case .selfSigned: return L.t("core.auditSelfSigned")
        case .received: return L.t("core.auditReceived")
        case .exported: return L.t("core.auditExported")
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

private struct PageToolsPanel: View {
    struct Entry: Identifiable {
        var id = UUID()
        var page: PDFPages.Page
    }

    @ObservedObject var session: Session
    @State private var entries: [Entry] = []
    @State private var selected: UUID?
    @State private var picking = false
    @State private var extractionStart = 1
    @State private var extractionEnd = 1

    private var insertion: Int { selected.flatMap { id in entries.firstIndex { $0.id == id } }.map { $0 + 1 } ?? entries.count }
    private var plan: [PDFPages.Page] { entries.map(\.page) }

    var body: some View {
        Group {
            if session.canEditPages {
                controls
                pageList
                extraction
            } else {
                Label(L.t("core.editLocked"), systemImage: "lock").padding(12).paperCard()
            }
        }
        .onAppear {
            if entries.isEmpty {
                entries = (0..<session.pageCount).map { Entry(page: .original($0)) }
                if entries.indices.contains(session.pageIndex) { selected = entries[session.pageIndex].id }
                extractionStart = session.pageIndex + 1
                extractionEnd = extractionStart
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf]) { selection in
            switch selection {
            case let .success(url): Task { await session.merge(url, into: plan, at: insertion) }
            case let .failure(problem):
                if (problem as NSError).code != NSUserCancelledError { session.issue = .unreadable }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            PrimaryButton(title: L.t("core.merge"), icon: "doc.badge.plus", id: "pages.merge", secondary: true) {
                picking = true
            }
            PrimaryButton(title: L.t("core.insertBlank"), icon: "plus.rectangle", id: "pages.blank", secondary: true) {
                let entry = Entry(page: .blank)
                entries.insert(entry, at: insertion)
                selected = entry.id
            }
            PrimaryButton(title: L.t("core.applyPages"), icon: "checkmark", id: "pages.apply") {
                Task { await session.editPages(plan) }
            }.disabled(plan == (0..<session.pageCount).map(PDFPages.Page.original))
        }
    }

    private var pageList: some View {
        VStack(spacing: 3) {
            Text(L.t("core.pageToolsHint")).font(.footnote).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                HStack(spacing: 2) {
                    Button {
                        selected = entry.id
                    } label: {
                        HStack(spacing: 5) {
                            IconBadge(symbol: selected == entry.id ? "checkmark.circle.fill" : "doc", accent: .gold)
                            Text(pageLabel(entry.page)).font(.subheadline)
                            Spacer(minLength: 0)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(selected == entry.id ? .isSelected : [])
                    IconAction(icon: "arrow.up", title: L.t("editor.up"), id: "pages.up.\(index)") {
                        entries.swapAt(index, index - 1)
                    }.disabled(index == 0)
                    IconAction(icon: "arrow.down", title: L.t("editor.down"), id: "pages.down.\(index)") {
                        entries.swapAt(index, index + 1)
                    }.disabled(index + 1 == entries.count)
                    IconAction(icon: "minus.circle", title: L.t("common.delete"), id: "pages.remove.\(index)") {
                        entries.remove(at: index)
                        if selected == entry.id { selected = nil }
                    }.disabled(entries.count <= 1)
                }
            }
        }.padding(9).paperCard()
    }

    private var extraction: some View {
        VStack(spacing: 6) {
            Stepper(L.count("core.firstPage", extractionStart), value: $extractionStart, in: 1...max(1, extractionEnd))
                .frame(minHeight: 44)
            Stepper(L.count("core.lastPage", extractionEnd), value: $extractionEnd,
                    in: extractionStart...max(extractionStart, session.pageCount)).frame(minHeight: 44)
            PrimaryButton(title: L.t("core.extract"), icon: "rectangle.split.2x1", id: "pages.extract", secondary: true) {
                let pages = (extractionStart...extractionEnd).map { PDFPages.Page.original($0 - 1) }
                Task { await session.editPages(pages, extracting: true) }
            }
        }.padding(9).paperCard()
    }

    private func pageLabel(_ page: PDFPages.Page) -> String {
        switch page {
        case let .original(index): return L.count("core.pageNumber", index + 1)
        case .blank: return L.t("core.blankPage")
        case .added: return L.t("core.merge")
        }
    }
}
