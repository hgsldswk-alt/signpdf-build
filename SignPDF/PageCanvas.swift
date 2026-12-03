import PDFKit
import SwiftUI

struct PageCanvas: UIViewRepresentable {
    let page: CGPDFPage
    let marks: [Mark]
    let selected: UUID?
    let showControls: Bool
    let snap: Bool
    var tap: (CGPoint, CGFloat, [GuideLine]) -> Void
    var select: (UUID?) -> Void
    var commit: (Mark) -> Void

    func makeUIView(context: Context) -> PageScroll {
        PageScroll()
    }

    func updateUIView(_ view: PageScroll, context: Context) {
        view.update(self)
    }
}

final class PageScroll: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let paper = PaperSurface()
    private var model: PageCanvas?
    private var geometry: PageGeometry?
    private var pageID: CGPDFPage?
    private var viewport: CGSize = .zero
    private var fit: CGFloat = 1
    private var moving: Mark?
    private var baseMark: Mark?
    private var handle = false
    private var scale: CGFloat = 1
    private var angle: CGFloat = 0
    private var activeTransforms: Set<ObjectIdentifier> = []

    private lazy var move = UIPanGestureRecognizer(target: self, action: #selector(drag))
    private lazy var resize = UIPinchGestureRecognizer(target: self, action: #selector(transformMark))
    private lazy var rotate = UIRotationGestureRecognizer(target: self, action: #selector(transformMark))

    init() {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 5
        minimumZoomScale = 1
        delaysContentTouches = false
        backgroundColor = .clear
        contentInsetAdjustmentBehavior = .never
        addSubview(paper)
        paper.isAccessibilityElement = true
        paper.accessibilityIdentifier = "editor.page"
        paper.accessibilityLabel = L.t("editor.page")
        paper.accessibilityTraits = .image
        paper.backgroundColor = .white
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        addGestureRecognizer(tap)
        move.maximumNumberOfTouches = 1
        for gesture in [move, resize, rotate] as [UIGestureRecognizer] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        panGestureRecognizer.require(toFail: move)
        pinchGestureRecognizer?.require(toFail: resize)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ value: PageCanvas) {
        model = value
        if pageID != value.page {
            pageID = value.page
            geometry = PageGeometry(value.page)
            if let geometry {
                let image = geometry.image(value.page, maxEdge: 1800)
                paper.source = image
                paper.guides = Alignment.lines(in: image, pageSize: geometry.size)
            }
            viewport = .zero
            setNeedsLayout()
        }
        redraw()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let geometry, bounds.width > 1, bounds.height > 1 else { return }
        if viewport != bounds.size {
            viewport = bounds.size
            setZoomScale(1, animated: false)
            fit = max(0.01, min((bounds.width - 12) / geometry.size.width, (bounds.height - 12) / geometry.size.height))
            paper.frame = CGRect(x: 0, y: 0, width: geometry.size.width * fit, height: geometry.size.height * fit)
            contentSize = paper.frame.size
            paper.fit = fit
            centerPage()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
            redraw()
        }
        centerPage()
    }

    private func centerPage() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        let next = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if next != contentInset { contentInset = next }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { paper }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerPage()
        redraw()
    }

    private func point(for gesture: UIGestureRecognizer) -> CGPoint {
        let local = gesture.location(in: paper)
        return CGPoint(x: local.x / fit, y: local.y / fit)
    }

    private var zoom: CGFloat { fit * zoomScale }

    private func hit(_ point: CGPoint) -> Mark? {
        guard let model, model.showControls else { return nil }
        let pad = 8 / zoom
        return model.marks.reversed().first {
            let local = $0.pointInMark(point)
            return abs(local.x) <= $0.size.width / 2 + pad && abs(local.y) <= $0.size.height / 2 + pad
        }
    }

    private func corner(_ point: CGPoint, mark: Mark) -> Bool {
        let local = mark.pointInMark(point)
        let x = abs(local.x) - mark.size.width / 2
        let y = abs(local.y) - mark.size.height / 2
        return hypot(x, y) <= 13 / zoom
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === move || gestureRecognizer === resize || gestureRecognizer === rotate {
            let location = point(for: gestureRecognizer)
            if gestureRecognizer === move {
                if let selected = model?.marks.first(where: { $0.id == model?.selected }),
                   corner(location, mark: selected), model?.showControls == true { return true }
                return hit(location) != nil
            }
            if baseMark != nil { return !activeTransforms.isEmpty }
            guard let target = hit(location) else { return false }
            return target.id == model?.selected
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (gestureRecognizer === resize && other === rotate) || (gestureRecognizer === rotate && other === resize)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard let model, model.showControls else { return }
        let location = point(for: gesture)
        guard let geometry, geometry.bounds.contains(location) else {
            model.select(nil)
            return
        }
        if let mark = hit(location) { model.select(mark.id) }
        else { model.tap(location, zoom, paper.guides) }
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        guard let model else { return }
        let location = point(for: gesture)
        switch gesture.state {
        case .began:
            let delta = gesture.translation(in: paper)
            let origin = CGPoint(x: location.x - delta.x / fit, y: location.y - delta.y / fit)
            let selected = model.marks.first { $0.id == model.selected }
            handle = selected.map { corner(origin, mark: $0) } ?? false
            baseMark = handle ? selected : hit(origin)
            if let baseMark { model.select(baseMark.id) }
        case .changed:
            guard var mark = baseMark else { return }
            let delta = gesture.translation(in: paper)
            if handle {
                let before = CGPoint(x: location.x - delta.x / fit, y: location.y - delta.y / fit)
                let distance = hypot(before.x - mark.center.x, before.y - mark.center.y)
                resizeMark(&mark, by: hypot(location.x - mark.center.x, location.y - mark.center.y) / max(1, distance))
            } else {
                mark.center.x += delta.x / fit
                mark.center.y += delta.y / fit
            }
            updateMove(mark, snap: true)
        case .ended:
            finishMove(commit: true)
        case .cancelled, .failed:
            finishMove(commit: false)
        default:
            break
        }
    }

    @objc private func transformMark(_ gesture: UIGestureRecognizer) {
        let identifier = ObjectIdentifier(gesture)
        switch gesture.state {
        case .began:
            if activeTransforms.isEmpty {
                baseMark = hit(point(for: gesture))
                scale = 1
                angle = 0
            }
            activeTransforms.insert(identifier)
        case .changed:
            guard var mark = baseMark else { return }
            if let gesture = gesture as? UIPinchGestureRecognizer { scale = gesture.scale }
            if let gesture = gesture as? UIRotationGestureRecognizer { angle = gesture.rotation }
            resizeMark(&mark, by: scale)
            mark.angle += angle
            updateMove(mark, snap: true)
        case .ended, .cancelled, .failed:
            activeTransforms.remove(identifier)
            if activeTransforms.isEmpty { finishMove(commit: gesture.state == .ended) }
        default:
            break
        }
    }

    private func resizeMark(_ mark: inout Mark, by raw: CGFloat) {
        let ratio = max(raw, max(6 / mark.size.width, 4 / mark.size.height))
        mark.size.width *= ratio
        mark.size.height *= ratio
    }

    private func updateMove(_ value: Mark, snap: Bool) {
        guard let geometry else { return }
        var mark = value
        mark.fit(in: geometry.size)
        if snap, model?.snap == true, mark.tool == .signature,
           let target = Alignment.guide(for: mark, lines: paper.guides, zoom: zoom) {
            mark.center.y += target.y - mark.envelope.maxY
            mark.fit(in: geometry.size)
        }
        moving = mark
        redraw()
    }

    private func finishMove(commit: Bool) {
        let final = moving
        moving = nil
        baseMark = nil
        redraw()
        if commit, let final { model?.commit(final) }
    }

    private func redraw() {
        guard let model else { return }
        paper.marks = model.marks.map { $0.id == moving?.id ? moving ?? $0 : $0 }
        paper.selected = model.showControls ? moving?.id ?? model.selected : nil
        paper.screenScale = zoom
        paper.snap = model.snap
        paper.setNeedsDisplay()
    }
}

private final class PaperSurface: UIView {
    var source: UIImage?
    var marks: [Mark] = []
    var guides: [GuideLine] = []
    var selected: UUID?
    var fit: CGFloat = 1
    var screenScale: CGFloat = 1
    var snap = true
    private var inkImages: [Signature: UIImage] = [:]

    private func cachedImage(_ signature: Signature?) -> UIImage? {
        guard let signature else { return nil }
        if let cached = inkImages[signature] { return cached }
        if inkImages.count >= 8 { inkImages.removeAll() }
        let image = signature.image(width: 640)
        inkImages[signature] = image
        return image
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        source?.draw(in: bounds)
        context.scaleBy(x: fit, y: fit)
        for mark in marks {
            MarkDrawing.draw(mark, in: context, image: cachedImage(mark.signature))
        }
        guard let mark = marks.first(where: { $0.id == selected }) else { return }
        let unit = 1 / max(screenScale, 0.01)
        let tint = Ink.blue.color.cgColor
        context.setStrokeColor(tint)
        context.setLineWidth(unit)
        if snap, mark.tool == .signature, let guide = Alignment.guide(for: mark, lines: guides, zoom: screenScale),
           abs(guide.y - mark.envelope.maxY) * screenScale <= 1 {
            context.setLineDash(phase: 0, lengths: [4 * unit, 4 * unit])
            context.move(to: CGPoint(x: guide.start, y: guide.y))
            context.addLine(to: CGPoint(x: guide.end, y: guide.y))
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
        }
        context.translateBy(x: mark.center.x, y: mark.center.y)
        context.rotate(by: mark.angle)
        let frame = CGRect(x: -mark.size.width / 2, y: -mark.size.height / 2,
                           width: mark.size.width, height: mark.size.height)
        context.stroke(frame)
        context.setFillColor(UIColor.white.cgColor)
        for x in [frame.minX, frame.maxX] {
            for y in [frame.minY, frame.maxY] {
                let corner = CGRect(x: x - 3 * unit, y: y - 3 * unit, width: 6 * unit, height: 6 * unit)
                context.fill(corner)
                context.stroke(corner)
            }
        }
    }
}
