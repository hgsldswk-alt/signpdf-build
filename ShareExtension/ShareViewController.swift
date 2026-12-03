import PDFKit
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController, UIDocumentPickerDelegate {
    private let status = UILabel()
    private let progress = UIActivityIndicatorView(style: .medium)
    private let action = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private var staged: URL?
    private var folder: URL?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.text = L.t("extension.loading")
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        status.textAlignment = .center
        status.numberOfLines = 0
        status.accessibilityIdentifier = "extension.status"
        action.setTitle(L.t("extension.choose"), for: .normal)
        action.addTarget(self, action: #selector(choose), for: .touchUpInside)
        action.accessibilityIdentifier = "extension.export"
        action.isHidden = true
        close.setTitle(L.t("common.close"), for: .normal)
        close.addTarget(self, action: #selector(finish), for: .touchUpInside)
        close.accessibilityIdentifier = "extension.close"
        progress.hidesWhenStopped = true
        progress.startAnimating()
        let stack = UIStackView(arrangedSubviews: [progress, status, action, close])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            action.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard providers.count == 1, let provider = providers.first,
              provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) else {
            failed()
            return
        }
        do {
            let root = FileManager.default.temporaryDirectory
            let spool = root.appending(path: "SignPDF-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: false,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            folder = spool
            let names = [provider.suggestedName, L.t("extension.pdf")]
            let proposed = names.compactMap { $0 }.first(where: { !$0.isEmpty }) ?? "PDF"
            let leaf = (proposed as NSString).lastPathComponent
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            let safe = leaf.isEmpty ? "PDF" : String(leaf.prefix(70))
            let filename = safe.lowercased().hasSuffix(".pdf") ? safe : safe + ".pdf"
            let target = spool.appending(path: filename)
            provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { [weak self] url, _ in
                let result = Result {
                    guard let url else { throw CocoaError(.fileReadUnknown) }
                    try FileManager.default.copyItem(at: url, to: target)
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
                    guard let document = PDFDocument(url: target), document.isLocked || document.pageCount > 0 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
                DispatchQueue.main.async {
                    guard let self, self.folder == spool else {
                        try? FileManager.default.removeItem(at: spool)
                        return
                    }
                    switch result {
                    case .success:
                        self.staged = target
                        self.progress.stopAnimating()
                        self.status.text = L.t("extension.instructions")
                        self.action.isHidden = false
                    case .failure:
                        self.failed()
                    }
                    UIAccessibility.post(notification: .layoutChanged, argument: self.status)
                }
            }
        } catch {
            failed()
        }
    }

    @objc private func choose() {
        guard let staged else { return }
        let picker = UIDocumentPickerViewController(forExporting: [staged], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !urls.isEmpty else { return }
        clean()
        status.text = L.t("extension.done")
        action.isHidden = true
        UIAccessibility.post(notification: .layoutChanged, argument: status)
    }

    private func failed() {
        clean()
        progress.stopAnimating()
        status.text = L.t("extension.failed")
    }

    private func clean() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        staged = nil
    }

    @objc private func finish() {
        clean()
        extensionContext?.completeRequest(returningItems: nil)
    }
}
