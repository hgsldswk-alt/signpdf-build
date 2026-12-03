import PencilKit
import PhotosUI
import StoreKit
import SwiftUI
import UIKit

struct Panels: View {
    @ObservedObject var session: Session
    let panel: Panel
    @State private var fields = ""
    @State private var previewStyle: FillStyle?
    @State private var invalidStyle = false
    @State private var includeLink = false
    @State private var confirmClear = false
    @State private var cardImage: UIImage?
    @State private var fontSignatureID: UUID?

    @Environment(\.requestReview) private var requestReview
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            switch panel {
            case .saveFile:
                if let file = session.result {
                    FilesWriter(url: session.workspace.output(file)) { saved in
                        session.savedToFiles = saved
                        session.panel = nil
                    }
                }
            case .shareFile:
                if let file = session.result {
                    if session.attachLink, let text = Distribution.shareText {
                        let item = PDFShareItem(text: text)
                        ActivitySheet(values: [session.workspace.output(file), item]) { session.panel = nil }
                    } else {
                        ActivitySheet(values: [session.workspace.output(file)]) { session.panel = nil }
                    }
                }
            case .shareCard:
                if let count = session.milestone {
                    let view = MilestoneCard(count: count, download: Distribution.storeURL)
                    if let cardImage {
                        ActivitySheet(values: [cardImage, L.t("milestone.caption")]) { session.panel = nil }
                    } else {
                        ProgressView().task {
                            let renderer = ImageRenderer(content: view.frame(width: 360))
                            renderer.scale = 3
                            cardImage = renderer.uiImage
                            if cardImage == nil { session.panel = nil }
                        }
                    }
                }
            case .shareStyle:
                ActivitySheet(values: [session.data.style.code]) { session.panel = .library }
            case .writing:
                WritingPanel(session: session)
            case .sharePrepared:
                ActivitySheet(values: session.sharedURLs) { session.clearPrepared(); session.panel = nil }
            case .templates, .pages, .signing, .audit, .formats, .transfer, .transferReview, .importPreview, .nearby:
                CorePanels(session: session, panel: panel)
            default:
                standard
            }
        }
        .tint(Theme.blue)
    }

    private var standard: some View {
        VStack(spacing: 10) {
            AppHeader(title: title) {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            } trailing: {
                IconAction(icon: "xmark", title: L.t("common.close"), id: "panel.close", action: close)
                    .disabled(session.busy)
            }
            if let issue = session.issue {
                IssueBanner(issue: issue) { session.issue = nil }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch panel {
                    case .sample:
                        PrimaryButton(title: L.t("sample.open"), icon: "doc", id: "sample.open") {
                            if let url = session.seedURL {
                                session.panel = nil
                                Task { await session.importPDF(url) }
                            }
                        }
                    case .settings: settings
                    case .library: library
                    case .history: history
                    case .entry:
                        textEntry(title: session.entryTool.label, id: "entry.value", commit: "entry.confirm") {
                            session.finishEntry(fields)
                        }
                    case .dateValue:
                        textEntry(title: L.t("tool.date"), id: "entry.dateValue", commit: "entry.confirm") {
                            session.customDate = String(fields.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
                            session.panel = nil
                        }
                    case .editMark:
                        textEntry(title: L.t("editor.changeText"), id: "entry.editValue", commit: "entry.confirm") {
                            if var mark = session.selectedMark {
                                mark.text = String(fields.prefix(mark.tool == .initials ? 8 : 160))
                                session.replace(mark)
                            }
                            session.panel = nil
                        }
                    case .password: password
                    case .delivery: delivery
                    case .rename:
                        textEntry(title: L.t("result.filename"), id: "rename.value", commit: "rename.confirm") {
                            session.rename(fields)
                        }
                    case .style: style
                    case .milestone: milestone
                    default: EmptyView()
                    }
                }
                .padding(.vertical, 7)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(17)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper.ignoresSafeArea())
        .onAppear {
            switch panel {
            case .entry: fields = ""
            case .dateValue: fields = session.customDate ?? FormRules.date()
            case .rename: fields = session.result?.name ?? ""
            case .editMark: fields = session.selectedMark?.text ?? ""
            case .library: fields = session.data.initials
            case .style:
                #if DEBUG
                fields = session.seed ? ProcessInfo.processInfo.environment["SIGNPDF_TEST_CODE"] ?? "" : ""
                #else
                fields = ""
                #endif
            default: break
            }
        }
    }

    private var title: String {
        switch panel {
        case .sample: return L.t("home.choose")
        case .settings: return L.t("settings.title")
        case .library: return L.t("library.title")
        case .history: return L.t("history.all")
        case .entry: return session.entryTool.label
        case .dateValue: return L.t("editor.dateValue")
        case .editMark: return L.t("editor.changeText")
        case .password: return L.t("password.title")
        case .delivery: return L.t("result.deliver")
        case .rename: return L.t("result.rename")
        case .style: return L.t("style.import")
        case .milestone: return L.t("milestone.card")
        default: return ""
        }
    }

    private func close() {
        if panel == .password { session.cancelPassword() }
        else if panel == .style { session.panel = .library }
        else { session.dismissCorePanel(); session.panel = nil }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(L.t("editor.snap"), isOn: Binding(get: { session.data.snap }, set: session.toggleSnap))
                .frame(minHeight: 44).accessibilityIdentifier("settings.snap")
            Label(L.t("privacy.full"), systemImage: "lock.shield")
                .font(.subheadline).foregroundStyle(Theme.muted)
                .accessibilityIdentifier("settings.privacy")
            PrimaryButton(title: L.t("settings.rate"), icon: "star", id: "settings.rate", secondary: true) {
                if let url = Distribution.ratingURL { openURL(url) }
                else { requestReview() }
            }
            if !session.data.drafts.isEmpty {
                if confirmClear {
                    Text(L.t("settings.clearScope")).font(.footnote)
                    HStack {
                        InlineAction(title: L.t("common.cancel"), id: "settings.cancelClear") { confirmClear = false }
                        InlineAction(title: L.t("common.delete"), id: "settings.confirmClear") {
                            session.clearDrafts()
                            confirmClear = false
                        }
                    }
                } else {
                    PrimaryButton(title: L.t("settings.clear"), icon: "trash", id: "settings.clear", secondary: true) {
                        confirmClear = true
                    }
                }
            }
            if let url = Distribution.contactURL {
                Link(destination: url) {
                    HStack(spacing: 10) {
                        IconBadge(symbol: "envelope")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L.t("settings.contact")).font(.subheadline.weight(.semibold))
                            Text(String(format: L.t("settings.contactDetail"), Distribution.contactEmail))
                                .font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.contact")
            }
        }
        .padding(14).paperCard()
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 10) {
            if session.data.signatures.isEmpty {
                Label(L.t("library.empty"), systemImage: "signature")
                    .font(.subheadline).foregroundStyle(Theme.muted)
            }
            ForEach(Array(session.data.signatures.enumerated()), id: \.element.id) { index, signature in
                HStack(spacing: 8) {
                    IconBadge(symbol: "signature")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(signatureKind(signature))
                            .font(.subheadline.weight(.semibold))
                            .accessibilityIdentifier("library.kind.\(index)")
                        Text(session.defaultSignature?.id == signature.id ? L.t("library.default") : L.count("library.item", index + 1))
                            .font(.caption).foregroundStyle(Theme.muted)
                        Text(signature.ink.title).font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                    if let image = signature.image(width: 320) {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(maxWidth: signature.typed == nil ? 120 : 106, maxHeight: 44)
                            .accessibilityHidden(true)
                    }
                    if signature.typed != nil {
                        IconAction(icon: "textformat.size", title: L.t("writing.fonts"), id: "library.fonts.\(index)") {
                            fontSignatureID = fontSignatureID == signature.id ? nil : signature.id
                        }
                        .accessibilityAddTraits(fontSignatureID == signature.id ? .isSelected : [])
                    }
                    Menu {
                        Button(L.t("library.setDefault")) { session.setDefault(signature) }
                            .accessibilityIdentifier("library.default.\(index)")
                        Button(L.t("library.rewrite")) { session.beginWriting(signature) }
                            .accessibilityIdentifier("library.rewrite.\(index)")
                        Button(Ink.black.title) { session.recolor(signature, ink: .black) }
                            .accessibilityIdentifier("library.black.\(index)")
                        Button(Ink.blue.title) { session.recolor(signature, ink: .blue) }
                            .accessibilityIdentifier("library.blue.\(index)")
                        Button(Ink.red.title) { session.recolor(signature, ink: .red) }
                            .accessibilityIdentifier("library.red.\(index)")
                        Button(L.t("common.delete"), role: .destructive) { session.removeSignature(signature) }
                            .accessibilityIdentifier("library.delete.\(index)")
                    } label: {
                        IconBadge(symbol: "ellipsis", size: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text(L.t("library.manage")))
                    .accessibilityIdentifier("library.menu.\(index)")
                }
                .padding(9).paperCard()
            }
            HStack(spacing: 10) {
                IconBadge(symbol: "textformat")
                Text(L.t("library.initials"))
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                TextField(L.t("tool.initials"), text: $fields)
                    .textFieldStyle(.roundedBorder).frame(minWidth: 64, maxWidth: 118, minHeight: 44)
                    .multilineTextAlignment(.center)
                    .font(.headline)
                    .accessibilityIdentifier("library.initials")
                InlineAction(title: L.t("common.save"), id: "library.saveInitials") { session.setInitials(fields) }
            }
            .padding(9).paperCard()
            if let signature = session.data.signatures.first(where: { $0.id == fontSignatureID }), let name = signature.typed {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L.t("writing.fonts")).font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    SignatureFontPicker(sample: name, ink: signature.ink, selection: Binding(
                        get: { signature.font ?? .snell },
                        set: { session.setSignatureFont($0, for: signature.id) }
                    ))
                }
                .padding(12).paperCard()
            }
            PrimaryButton(title: L.t("library.empty"), icon: "signature", id: "library.add") { session.beginWriting() }
                .disabled(!session.canSaveSignature || session.data.signatures.count >= 3)
            VStack(alignment: .leading, spacing: 6) {
                Text(L.t("style.current")).font(.subheadline.bold())
                HStack {
                    Menu {
                        ForEach(Ink.allCases, id: \.rawValue) { ink in
                            Button(ink.title) { session.updateStyle(ink: ink) }
                                .accessibilityIdentifier("library.style." + ink.rawValue)
                        }
                    } label: {
                        Text(session.data.style.ink.title)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("library.style.ink")
                    Spacer(minLength: 8)
                    Menu {
                        ForEach(Weight.allCases, id: \.rawValue) { weight in
                            Button(weight.title) { session.updateStyle(weight: weight) }
                                .accessibilityIdentifier("library.style." + weight.rawValue)
                        }
                    } label: {
                        Text(session.data.style.weight.title)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("library.style.weight")
                }
                .foregroundStyle(Theme.blue)
            }
            .padding(.horizontal, 10).padding(.top, 8).paperCard()
            PrimaryButton(title: L.t("style.import"), icon: "tray.and.arrow.down", id: "library.importStyle", secondary: true) {
                session.panel = .style
            }
            PrimaryButton(title: L.t("style.share"), icon: "square.and.arrow.up", id: "library.shareStyle", secondary: true) {
                session.panel = .shareStyle
            }
        }
    }

    private func signatureKind(_ signature: Signature) -> String {
        if signature.typed != nil { return L.t("library.typed") }
        if signature.photo != nil { return L.t("library.photo") }
        return L.t("library.handwritten")
    }

    private var history: some View {
        VStack(spacing: 8) {
            if session.data.files.isEmpty {
                HStack { EmptyIllustration(); Text(L.t("history.empty")); Spacer() }
            }
            ForEach(Array(session.data.files.enumerated()), id: \.element.id) { index, file in
                SignedRow(file: file, id: "history.file.\(index)") { session.show(file) }
                if index + 1 < session.data.files.count { Divider() }
            }
            ForEach(session.openDrafts) { item in
                DraftRow(item: item, id: "history.draft." + item.id.uuidString) {
                    session.panel = nil
                    Task { await session.resume(item) }
                }
            }
        }
        .padding(.horizontal, 10)
        .paperCard()
    }

    private func textEntry(title: String, id: String, commit: String, apply: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            TextField(title, text: $fields)
                .textFieldStyle(.roundedBorder)
                .frame(minHeight: 44).accessibilityIdentifier(id)
            PrimaryButton(title: L.t("common.confirm"), id: commit, action: apply)
                .disabled(fields.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var password: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("issue.password")).font(.subheadline).foregroundStyle(Theme.muted)
            SecureField(L.t("password.title"), text: $fields)
                .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                .accessibilityIdentifier("password.value")
            PrimaryButton(title: L.t("password.unlock"), icon: "lock.open", id: "password.unlock") {
                let password = fields
                fields = ""
                Task { await session.unlock(password) }
            }
            .disabled(session.busy)
            if session.busy { ProgressView() }
        }
    }

    private var delivery: some View {
        VStack(spacing: 10) {
            PrimaryButton(title: L.t("result.saveFiles"), icon: "folder", id: "delivery.save") {
                session.panel = .saveFile
            }
            PrimaryButton(title: L.t("common.share"), icon: "square.and.arrow.up", id: "delivery.share", secondary: true) {
                session.attachLink = includeLink
                session.panel = .shareFile
            }
            PrimaryButton(title: L.t("core.formats"), icon: "photo.on.rectangle", id: "delivery.formats", secondary: true) {
                session.panel = .formats
            }
            if Distribution.storeURL != nil {
                Toggle(L.t("share.include"), isOn: $includeLink).frame(minHeight: 44)
                    .accessibilityIdentifier("delivery.include")
            }
        }
    }

    private var style: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(L.t("style.code"), text: $fields)
                .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("style.value")
                .onChange(of: fields) { _, _ in previewStyle = nil; invalidStyle = false }
            PasteButton(payloadType: String.self) { pasted in
                if let code = pasted.first { fields = code }
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("style.paste")
            PrimaryButton(title: L.t("editor.preview"), id: "style.preview") {
                previewStyle = FillStyle(code: fields)
                invalidStyle = previewStyle == nil
            }
            .disabled(fields.isEmpty)
            if invalidStyle { Text(L.t("style.invalid")).font(.footnote).foregroundStyle(Theme.darkGold) }
            if let previewStyle {
                VStack(alignment: .leading, spacing: 7) {
                    Text(previewStyle.ink.title + " · " + previewStyle.weight.title)
                        .font(.headline).accessibilityIdentifier("style.summary")
                    Text(L.t("style.about")).font(.footnote).foregroundStyle(Theme.muted)
                    PrimaryButton(title: L.t("style.apply"), id: "style.apply") { session.apply(previewStyle) }
                }
                .padding(11).paperCard()
            }
        }
    }

    @ViewBuilder private var milestone: some View {
        if let count = session.milestone {
            MilestoneCard(count: count, download: Distribution.storeURL)
            PrimaryButton(title: L.t("common.share"), icon: "square.and.arrow.up", id: "milestone.share") {
                session.panel = .shareCard
            }
        }
    }
}

private final class PDFShareItem: NSObject, UIActivityItemSource {

    let text: String

    init(text: String) {
        self.text = text
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { text }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        guard let activityType, [.message, .mail, .airDrop].contains(activityType) else { return nil }
        return text
    }
}

struct WritingPanel: View {
    @ObservedObject var session: Session
    @State private var canvas = PKCanvasView()
    @State private var ink = Ink.blue
    @State private var hasStrokes = false
    @State private var permanent = true
    @State private var configured = false
    enum Mode: String, CaseIterable { case draw, type, photo }
    @State private var mode = Mode.draw
    @State private var typed = ""
    @State private var font = SignatureFont.snell
    @State private var photoItem: PhotosPickerItem?
    @State private var photoMask: Data?

    private var canConfirm: Bool {
        switch mode {
        case .draw: return hasStrokes
        case .type: return !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .photo: return photoMask != nil
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            AppHeader(title: L.t("writing.title")) {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            } trailing: {
                IconAction(icon: "xmark", title: L.t("common.close"), id: "writing.close") {
                    session.dismissCorePanel()
                    session.panel = session.route == .home ? .library : nil
                }
            }
            if let issue = session.issue {
                IssueBanner(issue: issue) { session.issue = nil }
            }
            Picker(L.t("writing.mode"), selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { item in Text(L.t("writing." + item.rawValue)).tag(item) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("writing.mode")
            HStack {
                ForEach(Ink.allCases, id: \.self) { color in
                    Button {
                        ink = color
                        canvas.drawing = recolor(canvas.drawing, to: color)
                    } label: {
                        Label(color.title, systemImage: ink == color ? "circle.inset.filled" : "circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(uiColor: color.color))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("writing." + color.rawValue)
                }
                Spacer()
                if mode == .draw {
                    IconAction(icon: "arrow.uturn.backward", title: L.t("common.undo"), id: "writing.undo") {
                        canvas.undoManager?.undo()
                    }
                    IconAction(icon: "eraser", title: L.t("writing.clear"), id: "writing.clear") {
                        canvas.drawing = PKDrawing()
                        hasStrokes = false
                    }
                }
            }
            switch mode {
            case .draw:
                ZStack(alignment: .bottom) {
                    WritingCanvas(canvas: canvas, ink: ink, weight: session.data.style.weight) { hasStrokes = $0 }
                    Rectangle().fill(Theme.blue.opacity(0.22)).frame(height: 1)
                        .padding(.horizontal, 19).padding(.bottom, 29)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .frame(minHeight: 110, maxHeight: 340)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .paperCard()
            case .type:
                typeEditor
            case .photo:
                photoEditor
            }
            if session.writingForSpot {
                Toggle(L.t("writing.oneFile"), isOn: Binding(get: { !permanent }, set: { permanent = !$0 }))
                    .disabled(!session.canSaveSignature)
                    .frame(minHeight: 44).accessibilityIdentifier("writing.oneFile")
            }
            PrimaryButton(title: L.t("writing.confirm"), icon: "checkmark", id: "writing.confirm") {
                switch mode {
                case .draw: session.finishWriting(canvas.drawing, ink: ink, saveInLibrary: permanent)
                case .type: session.finishTyped(typed, font: font, ink: ink, saveInLibrary: permanent)
                case .photo: if let photoMask { session.finishPhoto(photoMask, ink: ink, saveInLibrary: permanent) }
                }
            }
            .disabled(!canConfirm)
            Spacer(minLength: 0)
        }
        .padding(17)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper.ignoresSafeArea())
        .onAppear {
            guard !configured else { return }
            configured = true
            ink = session.writingSignature?.ink ?? session.data.style.ink
            permanent = session.canSaveSignature
            if let editing = session.writingSignature {
                if let text = editing.typed {
                    mode = .type
                    typed = text
                    font = editing.font ?? .snell
                } else if let mask = editing.photo {
                    mode = .photo
                    photoMask = mask
                } else if let drawing = editing.drawing {
                    canvas.drawing = drawing
                    hasStrokes = !drawing.strokes.isEmpty
                }
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
                      let mask = SignatureMask.fromPhoto(image) else {
                    session.issue = .unreadable
                    return
                }
                photoMask = mask
            }
        }
    }

    private var typeEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(L.t("writing.typePlaceholder"), text: $typed)
                .textContentType(.name)
                .font(.title3)
                .padding(.horizontal, 12).frame(minHeight: 48)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink.opacity(0.15)) }
                .accessibilityIdentifier("writing.typed")
            SignatureFontPicker(sample: typed.isEmpty ? L.t("writing.typeSample") : typed, ink: ink, selection: $font)
        }
        .padding(12)
        .paperCard()
    }

    private var photoEditor: some View {
        VStack(spacing: 12) {
            if let photoMask, let preview = Signature(strokes: Data(), ink: ink, photo: photoMask).image(width: 600) {
                Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 150)
                    .accessibilityIdentifier("writing.photoPreview")
            } else {
                Text(L.t("writing.photoHint")).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.7))
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 90)
            }
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label(L.t("writing.photoPick"), systemImage: "photo.on.rectangle")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("writing.photoPick")
        }
        .padding(12)
        .paperCard()
    }

    private func recolor(_ drawing: PKDrawing, to color: Ink) -> PKDrawing {
        PKDrawing(strokes: drawing.strokes.map { stroke in
            PKStroke(ink: PKInk(.pen, color: color.color), path: stroke.path,
                     transform: stroke.transform, mask: stroke.mask)
        })
    }
}

private struct SignatureFontPicker: View {
    let sample: String
    let ink: Ink
    @Binding var selection: SignatureFont

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
            ForEach(SignatureFont.allCases) { item in
                let selected = selection == item
                Button { selection = item } label: {
                    Text(sample)
                        .font(Font(item.font(size: 26) as CTFont))
                        .foregroundStyle(Color(uiColor: ink.color))
                        .lineLimit(1).minimumScaleFactor(0.45)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(selected ? Theme.tint : .white, in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(selected ? Theme.blue : Theme.ink.opacity(0.12), lineWidth: selected ? 2 : 1)
                                .allowsHitTesting(false)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(item.title))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("writing.font.\(item.rawValue)")
            }
        }
    }
}
