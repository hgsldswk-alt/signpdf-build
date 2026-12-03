import CoreImage
import CoreImage.CIFilterBuiltins
import PencilKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

struct PaperScanner: UIViewControllerRepresentable {
    let complete: (Result<VNDocumentCameraScan, Error>?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(complete: complete) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let complete: (Result<VNDocumentCameraScan, Error>?) -> Void

        init(complete: @escaping (Result<VNDocumentCameraScan, Error>?) -> Void) {
            self.complete = complete
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { complete(nil) }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFailWithError error: Error) { complete(.failure(error)) }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan) { complete(.success(scan)) }
    }
}

struct ScanPages {
    let count: Int
    let imageAt: (Int) -> UIImage
    var seed: ScanSeed? = nil
}

struct ScanSeed {
    let photo: UIImage
    let corners: [CGPoint]

    private struct Corner: Decodable {
        let x: CGFloat
        let y: CGFloat
    }

    static func load() -> ScanSeed? {
        guard let photo = UIImage(named: "StoreScanPhoto"), let data = NSDataAsset(name: "StoreScanCorners")?.data,
              let positions = try? JSONDecoder().decode([Corner].self, from: data), positions.count == 4 else { return nil }
        return ScanSeed(photo: photo, corners: positions.map { CGPoint(x: $0.x, y: $0.y) })
    }

    func corrected(using corners: [CGPoint]) -> UIImage? {
        guard let input = CIImage(image: photo) else { return nil }
        let extent = input.extent
        func pixel(_ normalized: CGPoint) -> CGPoint {
            CGPoint(x: extent.minX + normalized.x * extent.width, y: extent.maxY - normalized.y * extent.height)
        }
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = input
        filter.topLeft = pixel(corners[0])
        filter.topRight = pixel(corners[1])
        filter.bottomRight = pixel(corners[2])
        filter.bottomLeft = pixel(corners[3])
        guard let output = filter.outputImage, !output.extent.isEmpty, !output.extent.isInfinite,
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

struct ScanReview: View {
    let pages: ScanPages
    let cancel: () -> Void
    let confirm: (ScanPages) -> Void
    @State private var page = 0
    @State private var image: UIImage?
    @State private var corners: [CGPoint]
    @State private var cropFailed = false

    init(pages: ScanPages, cancel: @escaping () -> Void, confirm: @escaping (ScanPages) -> Void) {
        self.pages = pages
        self.cancel = cancel
        self.confirm = confirm
        _corners = State(initialValue: pages.seed?.corners ?? [])
    }

    var body: some View {
        VStack(spacing: 12) {
            AppHeader(title: L.t("home.scan")) {
                IconAction(icon: "xmark", title: L.t("common.cancel"), id: "scan.cancel", action: cancel)
            } trailing: {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
            if cropFailed { IssueBanner(issue: .unreadable) { cropFailed = false } }
            GeometryReader { layout in
                if let image {
                    if let seed = pages.seed {
                        cropPreview(image, seed: seed, available: layout.size)
                    } else {
                        preview(image).scaledToFit().frame(width: layout.size.width, height: layout.size.height)
                    }
                }
            }
            .padding(pages.seed == nil ? 10 : 0)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 18))
            if pages.seed != nil {
                HStack(spacing: 12) {
                    Label(L.t("scan.autoCrop"), systemImage: "crop")
                        .foregroundStyle(Theme.blue)
                    Spacer(minLength: 0)
                    Label(L.t("scan.straightened"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Theme.darkGreen)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 10)
                .paperCard(radius: 12)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("scan.cropStatus")
            }
            if pages.count > 1 {
                Pager(page: page, total: pages.count, id: "scan.pager") { page += $0 }
            }
            PrimaryButton(title: L.t("common.confirm"), icon: "checkmark", id: "scan.confirm", action: finish)
                .disabled(image == nil)
        }
        .padding(17)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper.ignoresSafeArea())
        .task(id: page) { image = pages.imageAt(page) }
    }

    private func preview(_ image: UIImage) -> some View {
        Image(uiImage: image).resizable()
            .accessibilityLabel(Text(L.t("scan.filename")))
            .accessibilityIdentifier("scan.preview")
    }

    private func cropPreview(_ image: UIImage, seed: ScanSeed, available: CGSize) -> some View {
        let scale = min(available.width / image.size.width, available.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let points = corners.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        let blue = Color(red: 0.19, green: 0.57, blue: 1)
        let outline = Path { path in
            path.addLines(points)
            path.closeSubpath()
        }
        return ZStack(alignment: .topLeading) {
            preview(image)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            outline.fill(blue.opacity(0.06)).allowsHitTesting(false)
            outline.stroke(blue, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round)).allowsHitTesting(false)
            ForEach(points.indices, id: \.self) { index in
                Circle().fill(.white)
                    .overlay { Circle().strokeBorder(blue, lineWidth: 3) }
                    .frame(width: 16, height: 16)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(L.t("scan.corner")))
                    .accessibilityIdentifier("scan.corner.\(index)")
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("scan.photo"))
                        .onChanged { drag in
                            let start = seed.corners[index]
                            corners[index] = CGPoint(
                                x: min(start.x + 0.06, max(start.x - 0.06, drag.location.x / size.width)),
                                y: min(start.y + 0.06, max(start.y - 0.06, drag.location.y / size.height))
                            )
                        })
                    .position(points[index])
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "scan.photo")
        .frame(width: available.width, height: available.height)
    }

    private func finish() {
        guard let seed = pages.seed else { confirm(pages); return }
        guard let corrected = seed.corrected(using: corners) else { cropFailed = true; return }
        confirm(ScanPages(count: 1, imageAt: { _ in corrected }))
    }
}

enum ScanWriting {
    static func save(_ pages: ScanPages, to url: URL) throws {
        guard pages.count > 0 else { throw PDFIssue.invalid }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        try renderer.writePDF(to: url) { context in
            for index in 0..<pages.count {
                autoreleasepool {
                    let image = pages.imageAt(index)
                    let scale = 792 / max(image.size.width, image.size.height)
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    let frame = CGRect(origin: .zero, size: size)
                    context.beginPage(withBounds: frame, pageInfo: [:])
                    image.draw(in: frame)
                }
            }
        }
        try Workspace.protect(url)
    }
}

struct FilesWriter: UIViewControllerRepresentable {
    let url: URL
    let complete: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(complete: complete) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let complete: (Bool) -> Void

        init(complete: @escaping (Bool) -> Void) { self.complete = complete }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            complete(!urls.isEmpty)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { complete(false) }
    }
}

struct ActivitySheet: UIViewControllerRepresentable {
    let values: [Any]
    var finished: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let view = UIActivityViewController(activityItems: values, applicationActivities: nil)
        view.completionWithItemsHandler = { _, _, _, _ in finished() }
        return view
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct WritingCanvas: UIViewRepresentable {
    let canvas: PKCanvasView
    let ink: Ink
    let weight: Weight
    var changed: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(changed: changed) }

    func makeUIView(context: Context) -> PKCanvasView {
        canvas.delegate = context.coordinator
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        canvas.backgroundColor = .clear
        canvas.accessibilityIdentifier = "writing.canvas"
        canvas.accessibilityLabel = L.t("writing.canvas")
        canvas.isAccessibilityElement = true
        return canvas
    }

    func updateUIView(_ view: PKCanvasView, context: Context) {
        view.tool = PKInkingTool(.pen, color: ink.color, width: weight.width)
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let changed: (Bool) -> Void

        init(changed: @escaping (Bool) -> Void) { self.changed = changed }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            changed(!canvasView.drawing.strokes.isEmpty)
        }
    }
}

struct MilestoneCard: View {
    let count: Int
    let download: URL?

    var body: some View {
        VStack(spacing: 18) {
            IconBadge(symbol: "checkmark.seal.fill", accent: .mint, size: 62)
            Text(L.count("milestone.title", count))
                .font(.system(.title2, design: .rounded).weight(.bold))
                .multilineTextAlignment(.center)
            Text(L.t("app.name")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.blue)
            if let download, let qr = code(download) {
                Image(uiImage: qr).interpolation(.none).resizable()
                    .frame(width: 86, height: 86).padding(8).background(.white)
                    .accessibilityLabel(Text(L.t("milestone.qr")))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 255)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(LinearGradient(colors: [Theme.blue, Theme.mint], startPoint: .topLeading,
                                             endPoint: .bottomTrailing), lineWidth: 3)
        }
        .padding(3)
        .background(.white)
    }

    private func code(_ url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
import CoreImage.CIFilterBuiltins
