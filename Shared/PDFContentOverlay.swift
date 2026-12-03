import Compression
import CoreGraphics
import Foundation
import UIKit

enum PDFContentOverlay {
    fileprivate enum Layer {
        case drawing(Int)
        case signature(Mark, Signature)
    }

    static func write(_ source: CGPDFDocument, marks: [Int: [Mark]], to target: URL) throws {
        guard let catalog = source.catalog else { throw failure("CGPDFDocument.catalog returned nil") }
        var drawings: [(bounds: CGRect, marks: [Mark])] = []
        let pages = try marks.keys.sorted().map { index in
            guard let page = source.page(at: index + 1), let dictionary = page.dictionary,
                  let geometry = PageGeometry(page) else {
                throw failure("CGPDFDocument.page(at: \(index + 1)), page dictionary or geometry is unavailable")
            }
            var layers: [Layer] = []
            for mark in marks[index, default: []] {
                if mark.tool == .signature {
                    if let signature = mark.signature { layers.append(.signature(mark, signature)) }
                } else if case let .drawing(offset)? = layers.last {
                    drawings[offset].marks.append(mark)
                } else {
                    layers.append(.drawing(drawings.count))
                    drawings.append((geometry.bounds, [mark]))
                }
            }
            return (dictionary, geometry, layers)
        }

        var overlay: CGPDFDocument?
        if let first = drawings.first {
            let data = UIGraphicsPDFRenderer(bounds: first.bounds).pdfData { context in
                for (bounds, marks) in drawings {
                    context.beginPage(withBounds: bounds, pageInfo: [:])
                    for mark in marks { MarkDrawing.draw(mark, in: context.cgContext) }
                }
            }
            guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else {
                throw failure("CGPDFDocument(provider: marksPDF) returned nil")
            }
            overlay = document
        }
        guard FileManager.default.createFile(atPath: target.path, contents: nil,
                                             attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw failure("FileManager.createFile(atPath: target, protection: .complete) returned false")
        }
        let file: FileHandle
        do { file = try FileHandle(forWritingTo: target) }
        catch { throw PDFIssue.exportFailure("FileHandle(forWritingTo: target)", causedBy: error) }
        defer { try? file.close() }
        let writer = OverlayPDFWriter(file: file)
        try withExtendedLifetime((source, overlay)) {
            for (page, geometry, layers) in pages {
                try writer.appendOverlay(layers, from: overlay, to: page, geometry: geometry)
            }
            try writer.finish(source, catalog: catalog)
        }
    }

    fileprivate static func failure(_ detail: String) -> PDFIssue {
        .export(details: [detail], cause: .write)
    }
}

private final class OverlayPDFWriter {
    private enum ObjectReference: Hashable {
        case array(CGPDFArrayRef)
        case dictionary(CGPDFDictionaryRef)
        case stream(CGPDFStreamRef)
    }

    private let file: FileHandle
    private var objects: [(OverlayPDFWriter) throws -> Void] = []
    private var references: [ObjectReference: String] = [:]
    private var pageEdits: [CGPDFDictionaryRef: [String: String]] = [:]

    init(file: FileHandle) { self.file = file }

    private func drawingForm(_ overlay: CGPDFDictionaryRef, bounds: String) throws -> String {
        let overlayStreams = try Self.contents(of: overlay)
        guard !overlayStreams.isEmpty else { throw PDFContentOverlay.failure("marksPDF page /Contents has no drawing stream") }
        var form = [
            "/Type": "/XObject",
            "/Subtype": "/Form",
            "/BBox": bounds,
            "/Resources": "<< >>",
        ]
        if let resources = try Self.resources(of: overlay) {
            form["/Resources"] = dictionaryRef(resources)
        }
        if let group = Self.entries(of: overlay)["/Group"] {
            form["/Group"] = try object(group)
        }
        let formFields = form
        return enqueue { writer in
            var commands = Data()
            for stream in overlayStreams {
                var format = CGPDFDataFormat.raw
                guard let bytes = CGPDFStreamCopyData(stream, &format), format == .raw else {
                    throw PDFContentOverlay.failure("CGPDFStreamCopyData(marksPDF /Contents) did not return decoded commands")
                }
                commands.append(bytes as Data)
                commands.append(0x0A)
            }
            try writer.writeStream(formFields, commands)
        }
    }

    func appendOverlay(_ layers: [PDFContentOverlay.Layer], from overlay: CGPDFDocument?,
                       to page: CGPDFDictionaryRef, geometry: PageGeometry) throws {
        let bounds = "[0 0 \(Self.number(geometry.size.width)) \(Self.number(geometry.size.height))]"
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: geometry.size.height)
        var commands = ""
        var layerObjects: [String: String] = [:]
        for (index, layer) in layers.enumerated() {
            let name = "/Mark\(index)"
            switch layer {
            case let .drawing(offset):
                guard let graphics = overlay?.page(at: offset + 1)?.dictionary else {
                    throw PDFContentOverlay.failure("marksPDF.page(at: \(offset + 1)) has no dictionary")
                }
                layerObjects[name] = try drawingForm(graphics, bounds: bounds)
                commands += "\(name) Do\n"
            case let .signature(mark, signature):
                let rasterWidth = min(2048, max(256, mark.size.width * 4))
                layerObjects[name] = signatureImage(signature, rasterWidth: rasterWidth)
                let size = mark.size
                let imageToLocal = CGAffineTransform(a: size.width, b: 0, c: 0, d: -size.height,
                                                     tx: -size.width / 2, ty: size.height / 2)
                let transform = imageToLocal.concatenating(CGAffineTransform(rotationAngle: mark.angle))
                    .concatenating(CGAffineTransform(translationX: mark.center.x, y: mark.center.y))
                    .concatenating(flip)
                commands += "q\n\(Self.matrix(transform)) cm\n\(name) Do\nQ\n"
            }
        }
        let form = [
            "/Type": "/XObject", "/Subtype": "/Form", "/BBox": bounds,
            "/Resources": Self.dictionary(["/XObject": Self.dictionary(layerObjects)]),
        ]
        let formContent = Data(commands.utf8)
        let formRef = enqueue { try $0.writeStream(form, formContent) }

        let resourceEntries = Self.entries(of: try Self.resources(of: page))
        var resources = try fields(resourceEntries, excluding: ["/XObject"])
        var originalXObjects: CGPDFDictionaryRef?
        if let xObjects = resourceEntries["/XObject"], CGPDFObjectGetType(xObjects) != .null,
           !CGPDFObjectGetValue(xObjects, .dictionary, &originalXObjects) {
            throw PDFContentOverlay.failure("page /Resources /XObject is not a dictionary")
        }
        var xObjects = try fields(Self.entries(of: originalXObjects))
        var suffix = 1
        while xObjects["/SignPDF\(suffix)"] != nil { suffix += 1 }
        let name = "/SignPDF\(suffix)"
        xObjects[name] = formRef
        resources["/XObject"] = Self.dictionary(xObjects)

        let matrix = Self.matrix(flip.concatenating(geometry.displayToPDF))
        let original = try Self.contents(of: page).map { stream($0) }
        let prefix = enqueue { try $0.writeStream([:], Data("q\n".utf8)) }
        let suffixRef = enqueue { try $0.writeStream([:], Data("Q\nq\n\(matrix) cm\n\(name) Do\nQ\n".utf8)) }
        pageEdits[page] = [
            "/Resources": Self.dictionary(resources),
            "/Contents": "[" + ([prefix] + original + [suffixRef]).joined(separator: " ") + "]",
        ]
    }

    private func signatureImage(_ signature: Signature, rasterWidth: CGFloat) -> String {
        var width = 1, height = 1
        let maskRef = enqueue { writer in
            var alpha = Data([0])
            if let bitmap = signature.raster(width: rasterWidth)?.cgImage {
                width = bitmap.width
                height = bitmap.height
                alpha = try Self.signatureAlpha(bitmap)
            }
            let fields = Self.imageFields(width: width, height: height, colorSpace: "/DeviceGray")
            try writer.writeStream(fields, alpha)
        }
        return enqueue { writer in
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, opacity: CGFloat = 0
            guard signature.ink.color.getRed(&red, green: &green, blue: &blue, alpha: &opacity) else {
                throw PDFContentOverlay.failure("cannot read signature ink RGB")
            }
            let r = UInt8((red * 255).rounded()), g = UInt8((green * 255).rounded()), b = UInt8((blue * 255).rounded())
            var rgb = Data(count: width * height * 3)
            rgb.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for index in stride(from: 0, to: bytes.count, by: 3) {
                    bytes[index] = r
                    bytes[index + 1] = g
                    bytes[index + 2] = b
                }
            }
            var fields = Self.imageFields(width: width, height: height, colorSpace: "/DeviceRGB")
            fields["/SMask"] = maskRef
            try writer.writeStream(fields, rgb)
        }
    }

    private static func signatureAlpha(_ bitmap: CGImage) throws -> Data {
        let width = bitmap.width, height = bitmap.height
        let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags) else {
            throw PDFContentOverlay.failure("cannot allocate signature raster buffer")
        }
        context.setBlendMode(.copy)
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
        return try withExtendedLifetime(context) {
            guard let rgba = context.data?.assumingMemoryBound(to: UInt8.self) else {
                throw PDFContentOverlay.failure("cannot read signature raster alpha")
            }
            var alpha = Data(count: width * height)
            alpha.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for index in 0..<bytes.count { bytes[index] = rgba[index * 4 + 3] }
            }
            return alpha
        }
    }

    private static func imageFields(width: Int, height: Int, colorSpace: String) -> [String: String] {
        [
            "/Type": "/XObject", "/Subtype": "/Image", "/BitsPerComponent": "8",
            "/Width": String(width), "/Height": String(height), "/ColorSpace": colorSpace,
        ]
    }

    func finish(_ source: CGPDFDocument, catalog: CGPDFDictionaryRef) throws {
        let root = dictionaryRef(catalog)
        let info = source.info.map { "/Info \(dictionaryRef($0)) " } ?? ""
        let identifier = try source.fileIdentifier.map { "/ID \(try arrayBody($0)) " } ?? ""
        var major: Int32 = 0
        var minor: Int32 = 0
        source.getVersion(majorVersion: &major, minorVersion: &minor)
        let version = major >= 2 ? "\(major).\(minor)" : "1.\(max(7, minor))"
        try write("%PDF-\(version)\n")
        try write(Data([0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]))
        var offsets = [UInt64]()
        while offsets.count < objects.count {
            let body = objects[offsets.count]
            offsets.append(try offset())
            try write("\(offsets.count) 0 obj\n")
            try autoreleasepool { try body(self) }
            try write("\nendobj\n")
        }
        guard pageEdits.isEmpty else {
            throw PDFContentOverlay.failure("CGPDFDocument.catalog page tree did not reference every signed page dictionary")
        }
        let xref = try offset()
        var table = "xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            let digits = String(offset)
            guard digits.count <= 10 else { throw PDFContentOverlay.failure("classic PDF xref offset exceeds ten digits") }
            table += String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n"
        }
        try write(table + "trailer\n<< /Size \(offsets.count + 1) /Root \(root) \(info)\(identifier)>>\nstartxref\n\(xref)\n%%EOF\n")
        do { try file.close() }
        catch { throw PDFIssue.exportFailure("FileHandle.close(target)", causedBy: error) }
    }

    private func enqueue(_ body: @escaping (OverlayPDFWriter) throws -> Void) -> String {
        objects.append(body)
        return "\(objects.count) 0 R"
    }

    private func reference(_ key: ObjectReference, _ body: @escaping (OverlayPDFWriter) throws -> Void) -> String {
        if let existing = references[key] { return existing }
        let ref = enqueue(body)
        references[key] = ref
        return ref
    }

    private func dictionaryRef(_ dictionary: CGPDFDictionaryRef) -> String {
        reference(.dictionary(dictionary)) { writer in
            let edits = writer.pageEdits.removeValue(forKey: dictionary) ?? [:]
            let fields = try writer.fields(Self.entries(of: dictionary), excluding: Set(edits.keys))
            try writer.write(Self.dictionary(fields.merging(edits) { _, edit in edit }))
        }
    }

    private func stream(_ stream: CGPDFStreamRef) -> String {
        reference(.stream(stream)) { writer in
            guard let dictionary = CGPDFStreamGetDictionary(stream) else {
                throw PDFContentOverlay.failure("CGPDFStreamGetDictionary returned nil")
            }
            let entries = Self.entries(of: dictionary)
            guard entries["/F"] == nil else { throw PDFContentOverlay.failure("stream uses an external /F file") }
            var format = CGPDFDataFormat.raw
            guard let bytes = CGPDFStreamCopyData(stream, &format) else {
                throw PDFContentOverlay.failure("CGPDFStreamCopyData returned nil for an original or overlay stream")
            }
            var fields = try writer.fields(entries, excluding: ["/Length", "/Filter", "/DecodeParms"])
            switch format {
            case .raw: break
            case .jpegEncoded, .JPEG2000:
                let filter = format == .jpegEncoded ? "/DCTDecode" : "/JPXDecode"
                fields["/Filter"] = filter
                fields["/DecodeParms"] = try writer.finalFilterParameters(dictionary, expectedFilter: filter)
            @unknown default:
                throw PDFContentOverlay.failure("CGPDFStreamCopyData returned an unknown format \(format.rawValue)")
            }
            try writer.writeStream(fields, bytes as Data)
        }
    }

    private func finalFilterParameters(_ dictionary: CGPDFDictionaryRef, expectedFilter: String) throws -> String? {
        var filters: CGPDFArrayRef?
        var name: UnsafePointer<CChar>?
        if CGPDFDictionaryGetName(dictionary, "Filter", &name), let name, Self.name(name) == expectedFilter {
            var value: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(dictionary, "DecodeParms", &value), let value { return try object(value) }
            return nil
        }
        guard CGPDFDictionaryGetArray(dictionary, "Filter", &filters), let filters else {
            throw PDFContentOverlay.failure("CGPDFStreamCopyData returned encoded data without \(expectedFilter)")
        }
        let count = CGPDFArrayGetCount(filters)
        guard count > 0, CGPDFArrayGetName(filters, count - 1, &name), let name, Self.name(name) == expectedFilter else {
            throw PDFContentOverlay.failure("stream /Filter does not end in \(expectedFilter)")
        }
        var value: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dictionary, "DecodeParms", &value), let value,
              CGPDFObjectGetType(value) != .null else { return nil }
        var parameters: CGPDFArrayRef?
        var final: CGPDFObjectRef?
        guard CGPDFObjectGetValue(value, .array, &parameters), let parameters,
              CGPDFArrayGetCount(parameters) == count, CGPDFArrayGetObject(parameters, count - 1, &final) else {
            throw PDFContentOverlay.failure("stream /DecodeParms does not match /Filter")
        }
        return try final.map(object)
    }

    private func arrayBody(_ array: CGPDFArrayRef) throws -> String {
        let values = try (0..<CGPDFArrayGetCount(array)).map { index in
            var value: CGPDFObjectRef?
            guard CGPDFArrayGetObject(array, index, &value), let value else {
                throw PDFContentOverlay.failure("CGPDFArrayGetObject(index: \(index)) returned no value")
            }
            return try object(value)
        }
        return "[" + values.joined(separator: " ") + "]"
    }

    private func object(_ object: CGPDFObjectRef) throws -> String {
        let type = CGPDFObjectGetType(object)
        switch type {
        case .null: return "null"
        case .boolean:
            var value: CGPDFBoolean = 0
            if CGPDFObjectGetValue(object, type, &value) { return value == 0 ? "false" : "true" }
        case .integer:
            var value: CGPDFInteger = 0
            if CGPDFObjectGetValue(object, type, &value) { return String(value) }
        case .real:
            var value: CGPDFReal = 0
            if CGPDFObjectGetValue(object, type, &value), value.isFinite { return Self.number(value) }
        case .name:
            var value: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(object, type, &value), let value { return Self.name(value) }
        case .string:
            var value: CGPDFStringRef?
            if CGPDFObjectGetValue(object, type, &value), let value {
                let count = CGPDFStringGetLength(value)
                if count == 0 { return "<>" }
                if let bytes = CGPDFStringGetBytePtr(value) {
                    return "<" + UnsafeBufferPointer(start: bytes, count: count).map(Self.hex).joined() + ">"
                }
            }
        case .array:
            var value: CGPDFArrayRef?
            if CGPDFObjectGetValue(object, type, &value), let value {
                return reference(.array(value)) { try $0.write($0.arrayBody(value)) }
            }
        case .dictionary:
            var value: CGPDFDictionaryRef?
            if CGPDFObjectGetValue(object, type, &value), let value { return dictionaryRef(value) }
        case .stream:
            var value: CGPDFStreamRef?
            if CGPDFObjectGetValue(object, type, &value), let value { return stream(value) }
        @unknown default: break
        }
        throw PDFContentOverlay.failure("CGPDFObjectGetValue(type: \(type.rawValue)) returned an unsupported value")
    }

    private func fields(_ entries: [String: CGPDFObjectRef], excluding: Set<String> = []) throws -> [String: String] {
        var result: [String: String] = [:]
        for key in entries.keys.sorted() where !excluding.contains(key) {
            if let value = entries[key] { result[key] = try object(value) }
        }
        return result
    }

    private static func entries(of dictionary: CGPDFDictionaryRef?) -> [String: CGPDFObjectRef] {
        guard let dictionary else { return [:] }
        var result: [String: CGPDFObjectRef] = [:]
        CGPDFDictionaryApplyBlock(dictionary, { key, value, _ in
            var resolved: CGPDFObjectRef?
            CGPDFDictionaryGetObject(dictionary, key, &resolved)
            result[name(key)] = resolved ?? value
            return true
        }, nil)
        return result
    }

    private static func resources(of page: CGPDFDictionaryRef) throws -> CGPDFDictionaryRef? {
        var current: CGPDFDictionaryRef? = page
        var visited: Set<CGPDFDictionaryRef> = []
        while let dictionary = current {
            guard visited.insert(dictionary).inserted else { throw PDFContentOverlay.failure("cyclic page /Parent chain") }
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources) { return resources }
            current = nil
            if !CGPDFDictionaryGetDictionary(dictionary, "Parent", &current) { break }
        }
        return nil
    }

    private static func contents(of page: CGPDFDictionaryRef) throws -> [CGPDFStreamRef] {
        var stream: CGPDFStreamRef?
        if CGPDFDictionaryGetStream(page, "Contents", &stream), let stream { return [stream] }
        var array: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(page, "Contents", &array), let array {
            return try (0..<CGPDFArrayGetCount(array)).map { index in
                var stream: CGPDFStreamRef?
                guard CGPDFArrayGetStream(array, index, &stream), let stream else {
                    throw PDFContentOverlay.failure("CGPDFArrayGetStream(/Contents, index: \(index)) returned no stream")
                }
                return stream
            }
        }
        var value: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(page, "Contents", &value), let value, CGPDFObjectGetType(value) != .null {
            throw PDFContentOverlay.failure("page /Contents is neither a stream nor an array")
        }
        return []
    }

    private func write(_ text: String) throws { try write(Data(text.utf8)) }

    private func write(_ bytes: Data) throws {
        do { try file.write(contentsOf: bytes) }
        catch { throw PDFIssue.exportFailure("FileHandle.write(contentsOf: \(bytes.count) PDF bytes)", causedBy: error) }
    }

    private func offset() throws -> UInt64 {
        do { return try file.offset() }
        catch { throw PDFIssue.exportFailure("FileHandle.offset(target)", causedBy: error) }
    }

    private func writeStream(_ fields: [String: String], _ bytes: Data) throws {
        var fields = fields
        let contents: Data
        if fields["/Filter"] == nil, let compressed = Self.flate(bytes) {
            fields["/Filter"] = "/FlateDecode"
            contents = compressed
        } else {
            contents = bytes
        }
        fields["/Length"] = String(contents.count)
        try write(Self.dictionary(fields) + "\nstream\n")
        try write(contents)
        try write("\nendstream")
    }

    private static func flate(_ input: Data) -> Data? {
        guard input.count > 256 else { return nil }
        let bufferSize = min(input.count, 8 * 1024 * 1024)
        var output = Data(count: bufferSize)
        let capacity = bufferSize - 6
        let count = output.withUnsafeMutableBytes { (encoded: UnsafeMutableRawBufferPointer) in
            input.withUnsafeBytes { (decoded: UnsafeRawBufferPointer) in
                guard let destination = encoded.bindMemory(to: UInt8.self).baseAddress,
                      let source = decoded.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(destination + 2, capacity, source, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard count > 0, count < capacity else { return nil }
        output[0] = 0x78
        output[1] = 0x9C
        output.removeSubrange((count + 2)..<output.count)
        let modulus: UInt32 = 65_521
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in input {
            a += UInt32(byte)
            if a >= modulus { a -= modulus }
            b += a
            if b >= modulus { b -= modulus }
        }
        var checksum = ((b << 16) | a).bigEndian
        withUnsafeBytes(of: &checksum) { output.append(contentsOf: $0) }
        return output
    }

    private static func dictionary(_ fields: [String: String]) -> String {
        "<< " + fields.keys.sorted().map { "\($0) \(fields[$0, default: "null"])" }.joined(separator: " ") + " >>"
    }

    private static func name(_ bytes: UnsafePointer<CChar>) -> String {
        let delimiters: Set<UInt8> = [35, 37, 40, 41, 47, 60, 62, 91, 93, 123, 125]
        var result = "/"
        var index = 0
        while bytes[index] != 0 {
            let byte = UInt8(bitPattern: bytes[index])
            result += (33...126).contains(byte) && !delimiters.contains(byte)
                ? String(UnicodeScalar(byte)) : "#" + hex(byte)
            index += 1
        }
        return result
    }

    private static func hex(_ byte: UInt8) -> String { String(format: "%02X", Int(byte)) }

    private static func matrix(_ transform: CGAffineTransform) -> String {
        [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty]
            .map(number).joined(separator: " ")
    }

    private static func number(_ value: CGFloat) -> String {
        let text = String(Double(value))
        let pieces = text.split(separator: "e")
        guard pieces.count == 2, let exponent = Int(pieces[1]) else { return text }
        let mantissa = pieces[0].split(separator: ".")
        let sign = value < 0 ? "-" : ""
        let whole = mantissa[0].dropFirst(sign.count)
        let fraction = mantissa.count == 2 ? mantissa[1] : ""
        let digits = String(whole) + String(fraction)
        let point = whole.count + exponent
        if point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + digits }
        if point >= digits.count { return sign + digits + String(repeating: "0", count: point - digits.count) }
        return sign + String(digits.prefix(point)) + "." + String(digits.dropFirst(point))
    }
}
