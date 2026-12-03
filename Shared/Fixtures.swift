import Foundation
import PencilKit
import UIKit

#if DEBUG
enum Fixtures {
    static func signature() -> Signature {
        let points: [CGPoint] = [
            CGPoint(x: 4, y: 36), CGPoint(x: 14, y: 11), CGPoint(x: 26, y: 4),
            CGPoint(x: 19, y: 35), CGPoint(x: 43, y: 14), CGPoint(x: 39, y: 31),
            CGPoint(x: 57, y: 17), CGPoint(x: 64, y: 28), CGPoint(x: 95, y: 20)
        ]
        let controls = points.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.04,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 1,
                          azimuth: 0, altitude: .pi / 2)
        }
        let path = PKStrokePath(controlPoints: controls, creationDate: .now)
        let stroke = PKStroke(ink: PKInk(.pen, color: Ink.blue.color), path: path)
        return Signature(strokes: PKDrawing(strokes: [stroke]).dataRepresentation(), ink: .blue)
    }

    static func typedSignature() -> Signature {
        Signature(strokes: Data(), ink: .blue, typed: "Mia Chen", font: .snell)
    }

    static func lease(at url: URL, bundle: Bundle = .main) throws {
        let page = CGRect(x: 0, y: 0, width: 420, height: 555)
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: url) { output in
            for index in 0..<2 {
                output.beginPage()
                func label(_ key: String, x: CGFloat, y: CGFloat, size: CGFloat = 12, bold: Bool = false) {
                    let text = bundle.localizedString(forKey: key, value: nil, table: nil)
                    (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                        .font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular),
                        .foregroundColor: Ink.black.color
                    ])
                }
                let context = output.cgContext
                let ink = UIColor(red: 0.30, green: 0.37, blue: 0.46, alpha: 1)
                label("sample.subtitle", x: 30, y: 30)
                label(index == 0 ? "sample.lease" : "sample.checklist", x: 30, y: 54, size: 24, bold: true)
                label("sample.purpose", x: 30, y: 112, bold: true)
                label("sample.residential", x: 144, y: 112)
                label("sample.terms", x: 30, y: 175, bold: true)
                for y in [102, 138, 215, 236, 257, 278] {
                    context.setFillColor(UIColor.systemGray4.cgColor)
                    context.fill(CGRect(x: 30, y: y, width: 360, height: 1))
                }
                context.setFillColor(ink.cgColor)
                if index == 0 {
                    label("sample.sign", x: 30, y: 377, bold: true)
                    context.fill(CGRect(x: 112, y: 395, width: 275, height: 2))
                    label("sample.date", x: 30, y: 443, bold: true)
                    context.fill(CGRect(x: 112, y: 463, width: 136, height: 1))
                } else {
                    label("sample.confirm", x: 112, y: 366, bold: true)
                    context.setStrokeColor(ink.cgColor)
                    context.stroke(CGRect(x: 69, y: 360, width: 26, height: 26), width: 1)
                }
                ("\(index + 1)" as NSString).draw(at: CGPoint(x: 206, y: 519),
                                                withAttributes: [.font: UIFont.systemFont(ofSize: 11)])
            }
        }
    }
}
#endif
