import Foundation
import PencilKit
import UIKit

enum Ink: String, Codable, CaseIterable, Hashable {
    case black, blue, red

    var color: UIColor {
        switch self {
        case .black: return UIColor(red: 22/255, green: 29/255, blue: 38/255, alpha: 1)
        case .blue: return UIColor(red: 31/255, green: 78/255, blue: 156/255, alpha: 1)
        case .red: return UIColor(red: 178/255, green: 40/255, blue: 40/255, alpha: 1)
        }
    }

    var title: String {
        switch self {
        case .black: return L.t("ink.black")
        case .blue: return L.t("ink.blue")
        case .red: return L.t("ink.red")
        }
    }
}

enum Weight: String, Codable, CaseIterable {
    case fine, regular, bold

    var width: CGFloat {
        switch self {
        case .fine: return 2
        case .regular: return 3.5
        case .bold: return 5.5
        }
    }

    var title: String {
        switch self {
        case .fine: return L.t("style.fine")
        case .regular: return L.t("style.regular")
        case .bold: return L.t("style.bold")
        }
    }
}

struct FillStyle: Codable, Equatable {
    var ink: Ink = .blue
    var weight: Weight = .regular

    var code: String { "SIGNPDF1:\(ink.rawValue),\(weight.rawValue)" }

    init() {}

    init?(code: String) {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "SIGNPDF1:"
        guard code.utf8.count <= 64, value.hasPrefix(prefix) else { return nil }
        let fields = value.dropFirst(prefix.count).split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 2, let ink = Ink(rawValue: String(fields[0])),
              let weight = Weight(rawValue: String(fields[1])) else { return nil }
        self.ink = ink
        self.weight = weight
    }
}

enum SignatureFont: String, Codable, CaseIterable, Identifiable {
    case snell = "SnellRoundhand-Bold", bradley = "BradleyHandITCTT-Bold", savoye = "SavoyeLetPlain",
         noteworthy = "Noteworthy-Bold", zapfino = "Zapfino"
    var id: String { rawValue }
    func font(size: CGFloat) -> UIFont { UIFont(name: rawValue, size: size) ?? .italicSystemFont(ofSize: size) }

    var title: String { font(size: 26).familyName }
}

struct Signature: Identifiable, Codable, Hashable {
    var id = UUID()
    var strokes: Data
    var ink: Ink
    var typed: String? = nil
    var font: SignatureFont? = nil
    var photo: Data? = nil

    var drawing: PKDrawing? { try? PKDrawing(data: strokes) }

    var aspect: CGFloat {
        if typed != nil || photo != nil, let mask = raster(width: 400), mask.size.height > 0 {
            return max(0.05, mask.size.width / mask.size.height)
        }
        guard let bounds = drawing?.bounds, bounds.height > 0 else { return 3 }
        return max(0.05, bounds.width / bounds.height)
    }

    func image(width: CGFloat) -> UIImage? {
        raster(width: width)?.withTintColor(ink.color, renderingMode: .alwaysOriginal)
    }

    func raster(width: CGFloat) -> UIImage? {
        if let typed, !typed.trimmingCharacters(in: .whitespaces).isEmpty {
            return SignatureMask.typed(typed, font: font ?? .snell, width: width)
        }
        if let photo, let image = UIImage(data: photo) {
            return SignatureMask.scaled(image, width: width)
        }
        guard let drawing, !drawing.strokes.isEmpty,
              drawing.bounds.width > 0, drawing.bounds.height > 0 else { return nil }
        let bounds = drawing.bounds.insetBy(dx: -0.25, dy: -0.25)
        let scale = min(width / bounds.width, 2048 / bounds.height)
        return drawing.image(from: bounds, scale: max(scale, 0.01))
    }
}

enum Tool: String, CaseIterable, Codable, Identifiable {
    case signature, date, check, text, initials
    case highlight, field
    static var allCases: [Tool] { [.signature, .date, .check, .text, .initials] }
    var id: String { rawValue }

    var label: String {
        switch self {
        case .signature: return L.t("tool.signature")
        case .date: return L.t("tool.date")
        case .check: return L.t("tool.check")
        case .text: return L.t("tool.text")
        case .initials: return L.t("tool.initials")
        case .highlight: return L.t("core.highlight")
        case .field: return L.t("core.field")
        }
    }

    var icon: String {
        switch self {
        case .signature: return "signature"
        case .date: return "calendar"
        case .check: return "checkmark"
        case .text: return "textformat"
        case .initials: return "textformat.size"
        case .highlight: return "highlighter"
        case .field: return "signature"
        }
    }
}

struct Mark: Identifiable, Codable, Equatable {
    var id = UUID()
    var page: Int
    var tool: Tool
    var center: CGPoint
    var size: CGSize
    var angle: CGFloat = 0
    var ink: Ink
    var weight: Weight = .regular
    var text: String = ""
    var signature: Signature?
    var batchSource: UUID?

    var rect: CGRect {
        CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    var local: CGRect { CGRect(origin: .zero, size: size) }

    var envelope: CGRect {
        CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
            .applying(CGAffineTransform(rotationAngle: angle))
            .offsetBy(dx: center.x, dy: center.y)
    }

    func pointInMark(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - center.x, y: point.y - center.y)
            .applying(CGAffineTransform(rotationAngle: -angle))
    }

    mutating func fit(in pageSize: CGSize) {
        let bounds = envelope
        guard bounds.width > 0, bounds.height > 0, pageSize.width > 0, pageSize.height > 0 else { return }
        let scale = min(1, pageSize.width / bounds.width, pageSize.height / bounds.height)
        size.width *= scale
        size.height *= scale
        let half = CGSize(width: bounds.width * scale / 2, height: bounds.height * scale / 2)
        center.x = min(max(center.x, half.width), pageSize.width - half.width)
        center.y = min(max(center.y, half.height), pageSize.height - half.height)
    }
}

struct Draft: Codable, Identifiable {
    var id = UUID()
    var name: String
    var page = 0
    var revision = UUID()
    var marks: [Mark] = []
    var keepText = true
    var scanned = false
    var sourceVersion: UUID?
    var lineage: UUID?
    var previousRevisions: [UUID]?
    var audit: AuditTrail?
    var fields: [SigningField]?
    var request: SigningRequest?
    var invitation: SigningInvitation?

    mutating func advanceRevision() {
        previousRevisions = Array(((previousRevisions ?? []) + [revision]).suffix(64))
        revision = UUID()
    }
}

struct SignedFile: Codable, Identifiable {
    var id = UUID()
    var draft: UUID
    var revision: UUID
    var name: String
    var pages: Int
    var date = Date()
    var hasSignature: Bool?
    var audit: AuditTrail?
}

struct ReviewProgress: Codable {
    var exports = 0
    var days: Set<Date> = []
    var milestones: Set<Int> = []
    var ratedVersions: Set<String> = []

    mutating func noteExport() -> Int? {
        exports += 1
        if [10, 50].contains(exports), milestones.insert(exports).inserted { return exports }
        return nil
    }

    mutating func noteUse(on date: Date, calendar: Calendar = .current) {
        days.insert(calendar.startOfDay(for: date))
    }

    func canRate(_ version: String) -> Bool {
        exports >= 1 && !ratedVersions.contains(version)
    }
}

enum FormRules {
    static func date(_ date: Date = .now, locale: Locale = .current,
                     timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale)
        return formatter.string(from: date)
    }

    static func safeStem(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let leaf = (trimmed as NSString).lastPathComponent
        let base = leaf.lowercased().hasSuffix(".pdf") ? String(leaf.dropLast(4)) : leaf
        let cleaned = base.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:")))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var output = ""
        for character in cleaned {
            guard output.utf8.count + String(character).utf8.count <= 180 else { break }
            output.append(character)
        }
        return output.isEmpty ? "PDF" : output
    }

    static func signedName(_ name: String) -> String {
        let suffix = "_signed"
        var stem = safeStem(name)
        if let range = stem.range(of: #"(?i)(?:_signed(?:-\d+)?)+$"#, options: .regularExpression) {
            stem.removeSubrange(range)
        }
        return (stem.isEmpty ? "PDF" : stem) + suffix + ".pdf"
    }

    static func available(_ proposed: String, exists: (String) -> Bool) -> String {
        let stem = safeStem(proposed)
        var candidate = stem + ".pdf"
        var number = 2
        while exists(candidate) {
            candidate = "\(stem)-\(number).pdf"
            number += 1
        }
        return candidate
    }
}

enum SignatureMask {
    static func typed(_ text: String, font: SignatureFont, width: CGFloat) -> UIImage? {
        let attributes: [NSAttributedString.Key: Any] = [.font: font.font(size: 96), .foregroundColor: UIColor.black]
        let measured = (text as NSString).size(withAttributes: attributes)
        guard measured.width > 0, measured.height > 0 else { return nil }
        let pad: CGFloat = 12
        let box = CGSize(width: ceil(measured.width) + pad * 2, height: ceil(measured.height) + pad * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(min(width / box.width, 2048 / box.height), 0.01)
        format.opaque = false
        return UIGraphicsImageRenderer(size: box, format: format).image { _ in
            (text as NSString).draw(at: CGPoint(x: pad, y: pad), withAttributes: attributes)
        }
    }

    static func scaled(_ image: UIImage, width: CGFloat) -> UIImage? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(min(width / image.size.width, 2048 / image.size.height), 0.01)
        format.opaque = false
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }
    }

    static func fromPhoto(_ image: UIImage, maxEdge: CGFloat = 1400) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let ratio = min(1, maxEdge / max(image.size.width * image.scale, image.size.height * image.scale))
        let w = max(1, Int(image.size.width * image.scale * ratio))
        let h = max(1, Int(image.size.height * image.scale * ratio))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let upright = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            image.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        guard let source = upright.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let lum = (0.299 * Double(pixels[i]) + 0.587 * Double(pixels[i + 1]) + 0.114 * Double(pixels[i + 2])) / 255
                let alpha = UInt8(max(0, min(1, (0.65 - lum) / 0.30)) * 255)
                pixels[i] = 0; pixels[i + 1] = 0; pixels[i + 2] = 0; pixels[i + 3] = alpha
                if alpha > 40 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
            }
        }
        guard maxX >= minX, maxY >= minY, let full = context.makeImage() else { return nil }
        let pad = 8
        let left = max(0, minX - pad), top = max(0, minY - pad)
        let crop = CGRect(x: left, y: top, width: min(w, maxX + pad + 1) - left, height: min(h, maxY + pad + 1) - top)
        guard let cut = full.cropping(to: crop) else { return nil }
        return UIImage(cgImage: cut).pngData()
    }
}
