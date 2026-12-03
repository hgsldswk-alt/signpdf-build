import Foundation

struct LocalState: Codable {
    var drafts: [Draft] = []
    var files: [SignedFile] = []
    var signatures: [Signature] = []
    var defaultSignature: UUID?
    var initials = ""
    var style = FillStyle()
    var snap = true
    var progress = ReviewProgress()
    var verifiedSources: Set<String>?
    var templates: [SigningTemplate]?
}

struct Workspace {
    let root: URL
    let incoming: URL

    init(root: URL? = nil) {
        let manager = FileManager.default
        let privateRoot = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "SignPDF", directoryHint: .isDirectory)
        self.root = root ?? privateRoot
        let documents = manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.incoming = (root ?? documents).appending(path: "Inbox", directoryHint: .isDirectory)
    }

    var stateURL: URL { root.appending(path: "state.json") }
    var sources: URL { root.appending(path: "Sources", directoryHint: .isDirectory) }
    var exports: URL { root.appending(path: "Exports", directoryHint: .isDirectory) }
    var temporary: URL { root.appending(path: "Temporary", directoryHint: .isDirectory) }
    var templates: URL { root.appending(path: "Templates", directoryHint: .isDirectory) }

    func prepare() throws {
        let fm = FileManager.default
        for folder in [root, sources, exports, temporary, templates, incoming] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.complete])
            try Self.protect(folder)
            var local = folder
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try local.setResourceValues(flags)
        }
    }

    static func protect(_ url: URL) throws {
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
    }

    func source(_ id: UUID) -> URL { sources.appending(path: id.uuidString + ".pdf") }
    func source(_ draft: Draft) -> URL { source(draft.sourceVersion ?? draft.id) }
    func template(_ id: UUID) -> URL { templates.appending(path: id.uuidString + ".pdf") }
    func output(_ file: SignedFile) -> URL { exports.appending(path: file.name) }
    func scratch() -> URL { temporary.appending(path: UUID().uuidString + ".pdf") }

    func save(_ state: LocalState) throws {
        let encoded = try JSONEncoder().encode(state)
        try encoded.write(to: stateURL, options: [.atomic, .completeFileProtection])
    }

    func load() throws -> LocalState {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return LocalState() }
        return try JSONDecoder().decode(LocalState.self, from: Data(contentsOf: stateURL))
    }

    func reconcile(_ state: LocalState) {
        let recognizedSources = Set(state.drafts.map { source($0).lastPathComponent })
        let recognizedOutputs = Set(state.files.map(\.name))
        let recognizedTemplates = Set((state.templates ?? []).map { template($0.id).lastPathComponent })
        for (folder, names) in [(temporary, Set<String>()), (sources, recognizedSources),
                                (exports, recognizedOutputs), (templates, recognizedTemplates)] {
            for item in contents(folder) where !names.contains(item.lastPathComponent) {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }

    func contents(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    var incomingPDFs: [URL] {
        contents(incoming).filter {
            $0.pathExtension.lowercased() == "pdf" && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
