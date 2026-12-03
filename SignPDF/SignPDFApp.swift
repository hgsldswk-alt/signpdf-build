import AVFoundation
import StoreKit
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

@main
@MainActor
struct SignPDFApp: App {
    var body: some Scene {
        WindowGroup { RootScreen().preferredColorScheme(.light) }
    }
}

@MainActor
struct RootScreen: View {
    @StateObject private var session = Session()
    @Environment(\.scenePhase) private var phase
    @Environment(\.requestReview) private var requestReview
    @State private var choosing = false
    @State private var scanning = false
    @State private var scanPages: ScanPages?

    private var canRate: Bool {
        session.route == .home && session.panel == nil && !session.busy && session.issue == nil
            && !choosing && !scanning && phase == .active
            && session.pending.isEmpty && session.data.progress.canRate(Distribution.version) && !session.seed
    }

    var body: some View {
        VStack(spacing: 4) {
            if let issue = session.issue, session.panel == nil {
                IssueBanner(issue: issue) { session.issue = nil }.padding(.horizontal, 17)
            }
            Group {
                switch session.route {
                case .home: HomeScreen(session: session, choose: choosePDF, scan: openScanner)
                case .editor: EditorScreen(session: session)
                case .result: ResultScreen(session: session)
                }
            }
            .disabled(session.busy)
        }
        .foregroundStyle(Theme.ink)
        .tint(Theme.blue)
        .background(Theme.paper.ignoresSafeArea())
        .overlay {
            if session.busy {
                ProgressView(L.t("common.working"))
                    .padding(20).paperCard()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.ink.opacity(0.12))
                    .accessibilityIdentifier("app.busy")
            }
        }
        .overlay {
            if phase == .background {
                Theme.paper.ignoresSafeArea().accessibilityHidden(true)
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf, .image, .signingTransfer] + OfficeImport.types) { (selection: Result<URL, Error>) in
            switch selection {
            case .success(let url):
                let suffix = url.pathExtension.lowercased()
                if suffix == "signpdf" { session.stageIncomingTransfer(url) }
                else if OfficeImport.extensions.contains(suffix) { Task { await session.previewOffice(url) } }
                else if UTType(filenameExtension: suffix)?.conforms(to: .image) == true { importImage(url) }
                else { Task { await session.importPDF(url) } }
            case .failure(let failure):
                if (failure as NSError).code != NSUserCancelledError { session.issue = .unreadable }
            }
        }
        .fullScreenCover(isPresented: $scanning, onDismiss: { scanPages = nil }) {
            if let scanPages {
                ScanReview(pages: scanPages, cancel: { scanning = false }, confirm: { importScan($0) })
            } else {
                PaperScanner(complete: reviewScan).ignoresSafeArea()
            }
        }
        .sheet(isPresented: Binding(get: { session.panel != nil }, set: {
            if !$0 {
                if session.panel == .password { session.cancelPassword() }
                else { session.dismissCorePanel(); session.panel = nil }
            }
        })) {
            if let panel = session.panel {
                Panels(session: session, panel: panel)
                    .id(panel)
                    .interactiveDismissDisabled(panel == .password || session.busy)
            }
        }
        .onOpenURL(perform: session.receive)
        .task { session.start() }
        .onChange(of: phase) { _, value in
            if value == .active { session.activate() }
        }
        .task(id: canRate) {
            guard canRate else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, canRate, session.consumeRating(version: Distribution.version) { requestReview() }
        }
    }

    private func choosePDF() {
        if session.seed, session.seedURL != nil { session.panel = .sample }
        else { choosing = true }
    }

    private func openScanner() {
        #if DEBUG
        if session.seed, session.mockScan {
            guard let seed = ScanSeed.load() else {
                session.issue = .unreadable
                return
            }
            scanPages = ScanPages(count: 1, imageAt: { _ in seed.photo }, seed: seed)
            scanning = true
            return
        }
        #endif
        if AVCaptureDevice.authorizationStatus(for: .video) == .denied
            || AVCaptureDevice.authorizationStatus(for: .video) == .restricted {
            session.issue = .cameraDenied
        } else if VNDocumentCameraViewController.isSupported {
            scanning = true
        } else {
            session.issue = .cameraUnavailable
        }
    }

    private func reviewScan(_ result: Result<VNDocumentCameraScan, Error>?) {
        if case let .success(scan)? = result, scan.pageCount > 0 {
            scanPages = ScanPages(count: scan.pageCount, imageAt: { scan.imageOfPage(at: $0) })
        } else {
            scanning = false
            if result != nil { session.issue = .unreadable }
        }
    }

    private func importImage(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            session.issue = .unreadable
            return
        }
        importScan(ScanPages(count: 1, imageAt: { _ in image }),
                   name: FormRules.safeStem(url.lastPathComponent), scanned: false)
    }

    private func importScan(_ pages: ScanPages, name: String? = nil, scanned: Bool = true) {
        scanning = false
        Task {
            let staged = session.workspace.temporary.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: staged) }
            do {
                try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true,
                                                        attributes: [.protectionKey: FileProtectionType.complete])
                let output = staged.appending(path: (name ?? L.t("scan.filename")) + ".pdf")
                try ScanWriting.save(pages, to: output)
                await session.importPDF(output, scanned: scanned)
            } catch {
                session.issue = PDFIssue.storage(error)
            }
        }
    }
}

enum Distribution {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    static let contactEmail = "2522855586@qq.com"

    static var contactURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = contactEmail
        components.queryItems = [URLQueryItem(name: "subject", value: "Sign PDF \(version) Feedback")]
        return components.url
    }

    static var storeURL: URL? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "APP_STORE_ID") as? String,
              !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return URL(string: "https://apps.apple.com/app/id" + id)
    }

    static var ratingURL: URL? { storeURL?.appending(queryItems: [URLQueryItem(name: "action", value: "write-review")]) }

    static var shareText: String? {
        storeURL.map { L.t("share.footer") + " " + $0.absoluteString }
    }
}
