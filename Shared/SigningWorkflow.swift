import CryptoKit
import PDFKit
import UIKit

enum SigningJSON {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

struct AuditTrail: Codable, Equatable {
    enum Action: String, Codable { case opened, edited, layout, requested, signed, selfSigned, received, exported }

    struct Entry: Codable, Equatable {
        let date: Date
        let action: Action
        let signer: String?
        let revision: UUID
        let sourceHash: String
        let outputHash: String?
        let previous: String?
    }

    private(set) var entries: [Entry] = []
    private(set) var digest: String?

    mutating func record(_ action: Action, revision: UUID, source: String, signer: String? = nil,
                         output: String? = nil, on date: Date = .now) throws {
        let entry = Entry(date: date, action: action, signer: signer, revision: revision,
                          sourceHash: source, outputHash: output, previous: digest)
        digest = try SigningJSON.hash(SigningJSON.encode(entry))
        entries.append(entry)
    }

    func verifies(output: String? = nil) -> Bool {
        var previous: String?
        for entry in entries {
            guard entry.previous == previous, let bytes = try? SigningJSON.encode(entry) else { return false }
            previous = SigningJSON.hash(bytes)
        }
        guard previous == digest else { return false }
        if let output { return entries.last?.outputHash == output }
        return true
    }
}

struct SigningField: Identifiable, Codable, Equatable {
    var id = UUID()
    var page: Int
    var tool: Tool
    var frame: CGRect
    var angle: CGFloat = 0
    var recipient: UUID?

    init(_ mark: Mark, pageSize: CGSize, recipient: UUID? = nil) {
        page = mark.page
        tool = mark.tool
        frame = CGRect(x: mark.rect.minX / pageSize.width, y: mark.rect.minY / pageSize.height,
                       width: mark.size.width / pageSize.width, height: mark.size.height / pageSize.height)
        angle = mark.angle
        self.recipient = recipient
    }

    var isValid: Bool {
        let values = [frame.minX, frame.minY, frame.width, frame.height, angle]
        return page >= 0 && Tool.allCases.contains(tool) && values.allSatisfy(\.isFinite)
            && (0...1).contains(frame.midX) && (0...1).contains(frame.midY)
            && (0...4).contains(frame.width) && (0...4).contains(frame.height)
            && frame.width > 0 && frame.height > 0 && abs(angle) <= 1000
    }

    func mark(on size: CGSize, tool kind: Tool, ink: Ink = .blue, text: String = "",
              signature: Signature? = nil) -> Mark {
        var bounds = CGSize(width: frame.width * size.width, height: frame.height * size.height)
        if let signature {
            let width = min(bounds.width, bounds.height * signature.aspect)
            bounds = CGSize(width: width, height: width / signature.aspect)
        }
        var mark = Mark(id: id, page: page, tool: kind,
                        center: CGPoint(x: frame.midX * size.width, y: frame.midY * size.height),
                        size: bounds, angle: angle, ink: signature?.ink ?? ink, text: text, signature: signature)
        mark.fit(in: size)
        return mark
    }
}

struct SigningTemplate: Identifiable, Codable {
    var id = UUID()
    let name: String
    let layout: String
    let fields: [SigningField]

    static func layout(of document: PDFDocument) throws -> String {
        var pages: [String] = []
        for index in 0..<document.pageCount {
            let fingerprint = try autoreleasepool {
                guard let ref = document.page(at: index)?.pageRef,
                      let geometry = PageGeometry(ref),
                      let image = geometry.image(ref, maxEdge: 384).pngData() else { throw PDFIssue.invalid }
                return "\(geometry.size.width),\(geometry.size.height):" + SigningJSON.hash(image)
            }
            pages.append(fingerprint)
        }
        return SigningJSON.hash(Data(pages.joined(separator: "\n").utf8))
    }
}

struct SigningRecipient: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let secret: Data
    var prepared: Date?
    var signed: Date?

    init(_ name: String) {
        id = UUID()
        self.name = name
        let key = SymmetricKey(size: .bits256)
        secret = key.withUnsafeBytes { Data($0) }
    }
}

struct SigningRequest: Codable {
    var id = UUID()
    var recipients: [SigningRecipient] = []
    var complete: Bool { !recipients.isEmpty && recipients.allSatisfy { $0.signed != nil } }
}

struct SigningInvitation: Codable {
    let request: UUID
    let recipient: UUID
    let name: String
    let secret: Data
    let documentHash: String
    let contextHash: String
    let fields: [SigningField]

    var isValid: Bool {
        secret.count == 32 && !name.isEmpty && name.count <= 80
            && documentHash.count == 64 && contextHash.count == 64
            && !fields.isEmpty && fields.count <= 500 && Set(fields.map(\.id)).count == fields.count
            && fields.allSatisfy { $0.isValid && $0.tool == .signature && $0.recipient == recipient }
    }
}

struct SigningReply: Codable {
    struct Payload: Codable {
        let request: UUID
        let recipient: UUID
        let documentHash: String
        let contextHash: String
        let fields: [SigningField]
        let signature: Signature
        let date: Date
    }

    let payload: Payload
    let authentication: Data

    init(invitation: SigningInvitation, signature: Signature, on date: Date = .now) throws {
        payload = Payload(request: invitation.request, recipient: invitation.recipient,
                          documentHash: invitation.documentHash, contextHash: invitation.contextHash, fields: invitation.fields,
                          signature: signature, date: date)
        authentication = Data(HMAC<SHA256>.authenticationCode(for: try SigningJSON.encode(payload),
                                                              using: SymmetricKey(data: invitation.secret)))
    }

    func matches(_ invitation: SigningInvitation) -> Bool {
        guard invitation.isValid, payload.request == invitation.request, payload.recipient == invitation.recipient,
              payload.documentHash == invitation.documentHash, payload.contextHash == invitation.contextHash,
              payload.fields == invitation.fields,
              payload.signature.hasTransferInk, let bytes = try? SigningJSON.encode(payload) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(authentication, authenticating: bytes,
                                                      using: SymmetricKey(data: invitation.secret))
    }
}

extension Signature {
    var hasTransferInk: Bool {
        guard strokes.count + (photo?.count ?? 0) <= 6_000_000,
              (typed?.count ?? 0) <= 60 else { return false }
        if let typed, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return image(width: 96) != nil
    }
}

struct SigningTransfer: Codable {
    struct Snapshot: Codable {
        let draft: Draft?
        let output: SignedFile?
        let source: Data?
        let finalPDF: Data?
        let sourceHash: String?
        let outputHash: String?

        init(draft: Draft?, output: SignedFile?, source: Data?, finalPDF: Data?) {
            self.draft = draft
            self.output = output
            self.source = source
            self.finalPDF = finalPDF
            sourceHash = source.map(SigningJSON.hash)
            outputHash = finalPDF.map(SigningJSON.hash)
        }

        var isValid: Bool {
            guard source.map(SigningJSON.hash) == sourceHash, finalPDF.map(SigningJSON.hash) == outputHash,
                  (draft == nil) == (source == nil), (output == nil) == (finalPDF == nil),
                  draft != nil || output != nil else { return false }
            if let draft {
                guard draft.audit?.verifies() != false else { return false }
                if let output, (output.draft != draft.id || output.revision != draft.revision) { return false }
            }
            return output?.audit?.verifies(output: outputHash) != false
        }
    }

    enum Content: Codable {
        case snapshot(Snapshot)
        case invitation(SigningInvitation, String, Data, [Mark])
        case reply(SigningReply)
    }

    let version = 1
    let content: Content

    private enum CodingKeys: String, CodingKey { case version, content }

    init(_ content: Content) { self.content = content }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == version else { throw PDFIssue.transferInvalid }
        content = try container.decode(Content.self, forKey: .content)
    }

    static let maximumBytes = 128 * 1024 * 1024

    static func read(_ url: URL) throws -> SigningTransfer {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...maximumBytes).contains(size) else { throw PDFIssue.transferInvalid }
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url, options: .mappedIfSafe)) }
        catch { throw PDFIssue.transferInvalid }
    }
}

enum BatchSigning {
    static func copies(of mark: Mark, sizes: [CGSize], startingAt start: Int) -> [Mark] {
        guard mark.tool == .signature, let signature = mark.signature, sizes.indices.contains(mark.page),
              mark.size.width > 0, mark.size.height > 0, (0...sizes.count).contains(start) else { return [] }
        let field = SigningField(mark, pageSize: sizes[mark.page])
        return sizes.indices.dropFirst(start).filter { $0 != mark.page }.map { index in
            var destination = field
            destination.id = UUID()
            destination.page = index
            var copy = destination.mark(on: sizes[index], tool: .signature, signature: signature)
            copy.size.height = copy.size.width * mark.size.height / mark.size.width
            copy.batchSource = mark.id
            copy.fit(in: sizes[index])
            return copy
        }
    }
}
