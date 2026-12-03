import PDFKit
import SwiftUI

struct HomeScreen: View {
    @ObservedObject var session: Session
    var choose: () -> Void
    var scan: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(L.t("app.name")).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    IconAction(icon: "gearshape", title: L.t("settings.title"), id: "home.settings") {
                        session.panel = .settings
                    }
                }
                HeroCard()
                let buttons = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                buttons {
                    IconTile(title: L.t("core.selectFile"), symbol: "doc", id: "home.choose", primary: true, action: choose)
                    IconTile(title: L.t("home.scan"), symbol: "viewfinder", id: "home.scan", action: scan)
                }

                if let incoming = session.pending.first {
                    PrimaryButton(title: L.t("home.incoming"), icon: "tray.and.arrow.down", id: "home.incoming",
                                  secondary: true) { Task { await session.importPDF(incoming) } }
                }
                if let draft = session.openDrafts.first {
                    DraftRow(item: draft, id: "home.resume") { Task { await session.resume(draft) } }
                }
                signature
                buttons {
                    IconTile(title: L.t("core.templates"), symbol: "doc.on.doc", id: "home.templates") {
                        session.panel = .templates
                    }
                    IconTile(title: L.t("core.transfer"), symbol: "arrow.left.arrow.right", id: "home.transfer") {
                        session.panel = .transfer
                    }
                }
                history
                Label(L.t("privacy.short"), systemImage: "lock.shield")
                    .font(.footnote).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity).padding(.top, 8)
            }
            .padding(.horizontal, 17)
            .padding(.vertical, 10)
        }
    }

    private var signature: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L.t("library.title")).font(.headline).accessibilityAddTraits(.isHeader)
            HStack(spacing: 9) {
                IconBadge(symbol: "signature")
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.defaultSignature == nil ? L.t("library.empty") : L.t("library.default"))
                        .font(.subheadline.weight(.semibold))
                    if let signature = session.defaultSignature {
                        Text(signature.ink.title).font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !typeSize.isAccessibilitySize, let image = session.defaultSignature?.image(width: 180) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: 62, height: 38)
                        .accessibilityHidden(true)
                }
                if session.defaultSignature == nil {
                    InlineAction(title: L.t("common.add"), id: "home.addSignature") { session.beginWriting() }
                } else {
                    InlineAction(title: L.t("library.manage"), id: "home.library") { session.panel = .library }
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 8).frame(minHeight: 74)
            .paperCard()
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(L.t("home.recent")).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 2)
                InlineAction(title: L.t("history.all"), id: "home.history") { session.panel = .history }
            }
            if session.data.files.isEmpty {
                HStack(spacing: 8) {
                    EmptyIllustration()
                    Text(L.t("history.empty")).font(.subheadline)
                    Spacer(minLength: 0)
                    InlineAction(title: L.t("home.choose"), id: "home.emptyChoose", action: choose)
                }
                .padding(11).paperCard()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(session.data.files.prefix(3).enumerated()), id: \.element.id) { index, file in
                        if index > 0 { Divider() }
                        SignedRow(file: file, accent: [.mint, .gold, .blue][index], id: "home.recent.\(index)") {
                            session.show(file)
                        }
                    }
                }
                .padding(.horizontal, 11)
                .paperCard()
            }
        }
    }
}

struct DraftRow: View {
    let item: Draft
    let id: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconBadge(symbol: "doc.badge.ellipsis", accent: .gold)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.subheadline.weight(.semibold))
                    Text(L.t("home.resume")).font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.blue).accessibilityHidden(true)
            }
            .padding(10).frame(minHeight: 58).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .paperCard()
        .accessibilityIdentifier(id)
    }
}

struct SignedRow: View {
    let file: SignedFile
    var accent = Accent.mint
    let id: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconBadge(symbol: "doc.text", accent: accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(file.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    HStack(spacing: 4) {
                        Text(file.date, format: .dateTime.month(.abbreviated).day())
                        Text(L.count("page.count", file.pages))
                    }.font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 2)
                StatusPill()
            }
            .padding(.vertical, 7).frame(minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct EditorScreen: View {
    @ObservedObject var session: Session

    var body: some View {
        VStack(spacing: 8) {
            AppHeader(title: session.draft?.name ?? "") {
                IconAction(icon: "chevron.left", title: L.t("common.back"), id: "editor.back") { session.home() }
            } trailing: {
                HStack(spacing: 4) {
                    IconAction(icon: "arrow.uturn.backward", title: L.t("common.undo"), id: "editor.undo") {
                        session.historyStep(undo: true)
                    }
                    .disabled(session.back.isEmpty)
                    .opacity(session.back.isEmpty ? 0.45 : 1)
                    editorMenu
                }
            }
            VStack(spacing: 2) {
                HStack {
                    Text(L.t(session.assigning != nil ? "core.tapField" :
                                session.preview ? "editor.clean" : session.tool == .highlight ? "core.tapHighlight" : "editor.hint"))
                        .font(.caption).foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    InlineAction(title: L.t(session.preview ? "editor.edit" : "editor.preview"), id: "editor.preview") {
                        session.preview.toggle()
                    }
                }
                .padding(.horizontal, 7)
                if let page = session.currentPage?.pageRef {
                    PageCanvas(page: page, marks: session.canvasMarks,
                               selected: session.selection, showControls: !session.preview, snap: session.data.snap,
                               tap: session.tap, select: session.selectCanvas, commit: session.replace)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityAction(named: Text(L.t("editor.addHere"))) { session.addAccessible() }
                }
                Pager(page: session.pageIndex, total: session.pageCount, id: "editor.pager", go: session.go)
            }
            .padding(5)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 17))
            .frame(maxHeight: .infinity)
            if session.canEditContent && session.assigning == nil { toolBar }
            if session.draft?.invitation != nil || session.draft?.request?.complete == false || session.assigning != nil {
                PrimaryButton(title: L.t(session.assigning == nil ? "core.signing" : "core.doneFields"),
                              icon: "person.2", id: "editor.signing") {
                    session.assigning = nil
                    session.panel = .signing
                }
            } else {
                PrimaryButton(title: L.t("editor.export"), icon: "arrow.down.to.line", id: "editor.export") {
                    Task { await session.export() }
                }
                .disabled(session.draft?.marks.isEmpty != false)
            }
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 5)
    }

    private var toolBar: some View {
        HStack(spacing: 2) {
            ForEach(Tool.allCases) { tool in
                Button {
                    session.choose(tool)
                } label: {
                    VStack(spacing: 4) {
                        IconBadge(symbol: tool.icon, accent: accent(tool), size: 32, active: session.tool == tool)
                        Text(tool.label).font(.caption2.weight(session.tool == tool ? .bold : .medium))
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.75).lineLimit(2)
                    }
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(session.tool == tool ? Theme.blue : Theme.muted)
                .accessibilityIdentifier("tool." + tool.rawValue)
                .accessibilityAddTraits(session.tool == tool ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .paperCard(radius: 16)
    }

    private func accent(_ tool: Tool) -> Accent {
        switch tool {
        case .date, .initials: return .gold
        case .check: return .mint
        case .text, .signature: return .blue
        case .highlight, .field: return .gold
        }
    }

    private var editorMenu: some View {
        Menu {
            if session.draft?.invitation == nil {
                Button { session.panel = .signing } label: {
                    Label(L.t("core.signing"), systemImage: "person.2")
                }.accessibilityIdentifier("editor.requests")
                if session.canEditContent {
                    Button { session.panel = .templates } label: {
                        Label(L.t("core.templates"), systemImage: "doc.on.doc")
                    }.accessibilityIdentifier("editor.templates")
                    Button { session.panel = .pages } label: {
                        Label(L.t("core.pages"), systemImage: "square.on.square")
                    }.accessibilityIdentifier("editor.pages")
                    Button { session.choose(.highlight) } label: {
                        Label(L.t("core.highlight"), systemImage: "highlighter")
                    }.accessibilityIdentifier("editor.highlight")
                }
            }
            Button { session.panel = .audit } label: {
                Label(L.t("core.audit"), systemImage: "list.bullet.clipboard")
            }.accessibilityIdentifier("editor.audit")
            Button { session.panel = .transfer } label: {
                Label(L.t("core.transfer"), systemImage: "arrow.left.arrow.right")
            }.accessibilityIdentifier("editor.transfer")
            if session.canBatchSign {
                Button(L.t("core.signAll")) { session.batchSign(following: false) }
                    .accessibilityIdentifier("editor.signAll")
                if session.pageIndex + 1 < session.pageCount {
                    Button(L.t("core.signFollowing")) { session.batchSign(following: true) }
                        .accessibilityIdentifier("editor.signFollowing")
                }
            }
            Button(L.t("common.redo")) { session.historyStep(undo: false) }
                .disabled(session.forward.isEmpty).accessibilityIdentifier("editor.redo")
            Button(L.t("editor.addHere"), action: session.addAccessible)
                .disabled(session.preview).accessibilityIdentifier("editor.addHere")
            Toggle(L.t("editor.snap"), isOn: Binding(get: { session.data.snap }, set: session.toggleSnap))
                .accessibilityIdentifier("editor.snap")
            Toggle(L.t("editor.keepText"), isOn: Binding(get: { session.draft?.keepText ?? true }, set: session.keepText))
                .accessibilityIdentifier("editor.keepText")
            if session.data.signatures.count > 1 {
                Menu(L.t("editor.chooseSignature")) {
                    ForEach(Array(session.data.signatures.enumerated()), id: \.element.id) { index, signature in
                        Button(L.count("library.item", index + 1)) { session.chooseSignature(signature) }
                            .accessibilityIdentifier("editor.signature.\(index)")
                    }
                }
                .accessibilityIdentifier("editor.chooseSignature")
            }
            if session.tool == .date {
                Button(L.t("editor.dateValue")) { session.panel = .dateValue }
                    .accessibilityIdentifier("editor.dateValue")
            }
            if let selected = session.selectedMark, session.canEditContent, !session.isRequestField(selected.id) {
                Menu(L.t("editor.adjust")) {
                    Button(L.t("editor.left")) { session.adjust(dx: -1) }.accessibilityIdentifier("editor.left")
                    Button(L.t("editor.right")) { session.adjust(dx: 1) }.accessibilityIdentifier("editor.right")
                    Button(L.t("editor.up")) { session.adjust(dy: -1) }.accessibilityIdentifier("editor.up")
                    Button(L.t("editor.down")) { session.adjust(dy: 1) }.accessibilityIdentifier("editor.down")
                    Button(L.t("editor.larger")) { session.adjust(scale: 1.1) }.accessibilityIdentifier("editor.larger")
                    Button(L.t("editor.smaller")) { session.adjust(scale: 0.9) }.accessibilityIdentifier("editor.smaller")
                    Button(L.t("editor.rotate")) { session.adjust(rotation: .pi / 12) }
                        .accessibilityIdentifier("editor.rotate")
                }
                .accessibilityIdentifier("editor.adjust")
                if [.date, .text, .initials].contains(selected.tool) {
                    Button(L.t("editor.changeText")) { session.panel = .editMark }
                        .accessibilityIdentifier("editor.changeText")
                }
                Button(L.t("common.delete"), role: .destructive, action: session.removeSelection)
                    .accessibilityIdentifier("editor.delete")
            }
        } label: {
            IconBadge(symbol: "ellipsis", size: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(L.t("editor.options")))
        .accessibilityIdentifier("editor.options")
    }
}

struct ResultScreen: View {
    @ObservedObject var session: Session
    @State private var page = 0

    var body: some View {
        VStack(spacing: 8) {
            AppHeader(title: L.t("result.title")) {
                IconAction(icon: "chevron.left", title: L.t("common.back"), id: "result.back", action: session.backFromResult)
            } trailing: {
                HStack(spacing: 3) {
                    Menu {
                        Button { session.panel = .formats } label: { Label(L.t("core.formats"), systemImage: "photo.on.rectangle") }
                            .accessibilityIdentifier("result.formats")
                        Button { session.panel = .audit } label: { Label(L.t("core.audit"), systemImage: "list.bullet.clipboard") }
                            .accessibilityIdentifier("result.audit")
                        Button { session.panel = .transfer } label: { Label(L.t("core.transfer"), systemImage: "arrow.left.arrow.right") }
                            .accessibilityIdentifier("result.transfer")
                    } label: {
                        IconBadge(symbol: "ellipsis", size: 44)
                    }
                    .accessibilityLabel(Text(L.t("editor.options")))
                    .accessibilityIdentifier("result.options")
                    IconAction(icon: "xmark", title: L.t("common.close"), id: "result.close", action: session.home)
                }
            }
            .padding(.horizontal, 17)
            if let file = session.result, let document = session.resultDocument {
                GeometryReader { layout in
                    ScrollView {
                        VStack(spacing: 11) {
                            HStack(spacing: 12) {
                                IconBadge(symbol: "checkmark", accent: .mint, size: 48)
                                    .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Theme.mint.opacity(0.6)) }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(L.t(session.result?.hasSignature == true ? "result.signatureEmbedded" : "result.embedded"))
                                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                                    Text(L.t("result.subtitle")).font(.footnote).foregroundStyle(Theme.muted)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 4)
                            VStack(spacing: 5) {
                                HStack {
                                    Text(L.t("result.preview")).font(.subheadline.bold())
                                    Spacer()
                                    Text(L.t("result.zoom")).font(.caption).foregroundStyle(Theme.muted)
                                }
                                FinalPDF(document: document, page: page)
                                    .frame(height: max(235, min(460, layout.size.height - 198)))
                                    .background(Theme.well, in: RoundedRectangle(cornerRadius: 13))
                                    .clipShape(RoundedRectangle(cornerRadius: 13))
                                Pager(page: page, total: file.pages, id: "result.pager") { page += $0 }
                            }
                            .padding(10).paperCard()
                            HStack(spacing: 9) {
                                IconBadge(symbol: "doc.text", accent: .mint)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(file.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        .accessibilityIdentifier("result.filename")
                                    Text(L.count("page.count", file.pages) + " · PDF")
                                        .font(.caption).foregroundStyle(Theme.muted)
                                }
                                Spacer(minLength: 4)
                                InlineAction(title: L.t("result.rename"), id: "result.rename") { session.panel = .rename }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7).paperCard()
                            if let milestone = session.milestone {
                                HStack {
                                    IconBadge(symbol: "sparkle", accent: .gold)
                                    InlineAction(title: L.count("milestone.title", milestone), id: "result.milestone") {
                                        session.panel = .milestone
                                    }
                                    Spacer()
                                    IconAction(icon: "xmark", title: L.t("common.close"), id: "milestone.dismiss") {
                                        session.milestone = nil
                                    }
                                }
                                .padding(6).paperCard()
                            }
                        }
                        .padding(.horizontal, 17)
                        .padding(.vertical, 6)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                VStack(spacing: 6) {
                    if session.savedToFiles {
                        Label(L.t("result.fileSaved"), systemImage: "checkmark.circle")
                            .font(.footnote).foregroundStyle(Theme.darkGreen)
                            .accessibilityIdentifier("result.fileSaved")
                    }
                    PrimaryButton(title: L.t("result.deliver"), icon: "square.and.arrow.up", id: "result.deliver") {
                        session.panel = .delivery
                    }
                    PrimaryButton(title: L.t("result.again"), id: "result.again", secondary: true, action: session.home)
                }
                .padding(.horizontal, 17)
            }
        }
        .padding(.vertical, 5)

    }
}

struct FinalPDF: UIViewRepresentable {
    let document: PDFDocument
    let page: Int

    func makeUIView(context: Context) -> PDFView {
        let pdf = PDFView()
        pdf.displayMode = .singlePage
        pdf.displayBox = .cropBox
        pdf.backgroundColor = UIColor(Theme.well)
        pdf.autoScales = true
        pdf.accessibilityIdentifier = "result.pdf"
        return pdf
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
        if let target = document.page(at: page), view.currentPage !== target {
            view.go(to: target)
        }
    }
}
