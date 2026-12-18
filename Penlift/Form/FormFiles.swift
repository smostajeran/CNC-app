import CNCCore
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Turns a PDF page or a picture into the form behind the page.
enum FormReader {
    enum Failure: Error, Equatable {
        case unreadable
        case locked
        case noSuchPage
    }

    /// Enough detail to read small print on screen without making the project heavy.
    static let dotsPerMm = 6.0
    static let longestSidePx = 2200
    static let mmPerPoint = 25.4 / 72

    /// One page of a PDF, with the fields a fillable form declares on it.
    static func form(pdf data: Data, name: String, page number: Int = 1) throws -> PageForm {
        guard let document = PDFDocument(data: data) else { throw Failure.unreadable }
        guard !document.isLocked else { throw Failure.locked }
        guard let page = document.page(at: number - 1) else { throw Failure.noSuchPage }
        let box = page.bounds(for: .cropBox)
        let sideways = page.rotation % 180 != 0
        let widthMm = Double(sideways ? box.height : box.width) * mmPerPoint
        let heightMm = Double(sideways ? box.width : box.height) * mmPerPoint
        guard widthMm > 5, heightMm > 5 else { throw Failure.unreadable }

        let scale = min(dotsPerMm, Double(longestSidePx) / max(widthMm, heightMm))
        let size = CGSize(width: (widthMm * scale).rounded(), height: (heightMm * scale).rounded())
        let picture = page.thumbnail(of: size, for: .cropBox)
        #if os(macOS)
        let drawn = picture.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let drawn = picture.cgImage
        #endif
        guard let drawn, let image = jpeg(onWhite: drawn) else { throw Failure.unreadable }

        // Where the page's own coordinates land once it is cropped and turned for reading.
        let shown = page.transform(for: .cropBox)
        var fields: [FormField] = []
        for annotation in page.annotations where annotation.type == "Widget" {
            let kind: FormField.Kind
            if annotation.widgetFieldType == .text {
                kind = .text
            } else if annotation.widgetFieldType == .button, annotation.widgetControlType == .checkBoxControl {
                kind = .checkbox
            } else {
                continue
            }
            let rect = annotation.bounds.applying(shown).standardized
            guard rect.width > 1, rect.height > 1 else { continue }
            let label = (annotation.fieldName ?? annotation.userName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            fields.append(FormField(
                id: fields.count,
                name: label.isEmpty ? (kind == .text ? "Field \(fields.count + 1)" : "Box \(fields.count + 1)") : label,
                kind: kind,
                xMm: Double(rect.minX) * mmPerPoint, yMm: Double(rect.minY) * mmPerPoint,
                widthMm: Double(rect.width) * mmPerPoint, heightMm: Double(rect.height) * mmPerPoint,
                multiline: kind == .text && annotation.isMultiline
            ))
        }
        // Top to bottom, then left to right: the order a person fills a form in.
        fields.sort { ($0.yMm + $0.heightMm, -$0.xMm) > ($1.yMm + $1.heightMm, -$1.xMm) }
        for index in fields.indices { fields[index].id = index }
        return PageForm(
            name: name, image: image, widthMm: widthMm, heightMm: heightMm, fields: fields,
            pageNumber: number, pageCount: document.pageCount
        )
    }

    /// A photo or scan of a form. It is taken to show the whole sheet, edge to edge.
    static func form(picture data: Data, name: String, paper: FormPaper? = nil) throws -> PageForm {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.unreadable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSidePx,
            // Photos from a phone are stored sideways with a note saying which way is up.
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let image = jpeg(onWhite: picture) else { throw Failure.unreadable }
        let portrait = picture.height >= picture.width
        let paper = paper ?? FormPaper.nearest(to: Double(max(picture.width, picture.height)) / Double(max(1, min(picture.width, picture.height))))
        return PageForm(
            name: name, image: image,
            widthMm: portrait ? paper.shortMm : paper.longMm, heightMm: portrait ? paper.longMm : paper.shortMm
        )
    }

    private static func jpeg(onWhite image: CGImage) -> Data? {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let flat = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// The paper a picture of a form is taken to show.
enum FormPaper: String, CaseIterable, Identifiable {
    case a4, letter, a5

    var id: String { rawValue }

    var title: String {
        switch self {
        case .a4: return "A4"
        case .letter: return "US Letter"
        case .a5: return "A5"
        }
    }

    var shortMm: Double {
        switch self {
        case .a4: return 210
        case .letter: return 215.9
        case .a5: return 148
        }
    }

    var longMm: Double {
        switch self {
        case .a4: return 297
        case .letter: return 279.4
        case .a5: return 210
        }
    }

    /// A4 or Letter, whichever the picture's shape is closer to.
    static func nearest(to ratio: Double) -> FormPaper {
        abs(ratio - FormPaper.letter.longMm / FormPaper.letter.shortMm) < abs(ratio - FormPaper.a4.longMm / FormPaper.a4.shortMm)
            ? .letter : .a4
    }

    static func matching(_ form: PageForm) -> FormPaper? {
        allCases.first {
            abs(min(form.widthMm, form.heightMm) - $0.shortMm) < 0.5 && abs(max(form.widthMm, form.heightMm) - $0.longMm) < 0.5
        }
    }
}

/// The form's picture, decoded once and kept while the same form is shown.
@MainActor
enum FormPicture {
    private static var kept: (data: Data, image: CGImage)?

    static func image(for data: Data) -> CGImage? {
        if let kept, kept.data == data { return kept.image }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        kept = (data, image)
        return image
    }
}

/// A filled copy of the form: its page with the writing drawn on it.
@MainActor
enum FormExport {
    static let pointsPerMm = 72 / 25.4

    /// The form as a one-page PDF with what was written on it. `source` is the PDF the
    /// form came from, drawn as it is; without it the form's picture is used.
    static func pdf(page: PageDocument, source: Data?, profile: MachineProfile) -> Data? {
        guard let form = page.form else { return nil }
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: form.widthMm * pointsPerMm, height: form.heightMm * pointsPerMm)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)

        if let source, let provider = CGDataProvider(data: source as CFData),
           let original = CGPDFDocument(provider), let sheet = original.page(at: form.pageNumber) {
            context.saveGState()
            context.concatenate(sheet.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(sheet)
            context.restoreGState()
        } else if let picture = FormPicture.image(for: form.image) {
            context.draw(picture, in: box)
        }

        let pens = Dictionary(uniqueKeysWithValues: page.layers.map { ($0.id, $0) })
        let cache = StudioShapeCache()
        for element in page.elements.sorted(by: { $0.zOrder < $1.zOrder }) where element.visible {
            guard let layer = pens[element.layerID], layer.visible else { continue }
            func point(_ x: Double, _ y: Double) -> CGPoint {
                let upright = form.upright(ElementGeometry.paperPoint(element, localX: x, localY: y))
                return CGPoint(x: upright.x * pointsPerMm, y: upright.y * pointsPerMm)
            }
            let origin = point(0, 0)
            let alongX = point(1, 0)
            let alongY = point(0, 1)
            var placed = CGAffineTransform(
                a: alongX.x - origin.x, b: alongX.y - origin.y,
                c: alongY.x - origin.x, d: alongY.y - origin.y,
                tx: origin.x, ty: origin.y
            )
            guard let path = cache.outline(for: element, profile: profile).path.cgPath.copy(using: &placed) else { continue }
            context.addPath(path)
            context.setStrokeColor(Self.color(hex: layer.pen.colorHex))
            context.setLineWidth(max(0.2, layer.pen.tipWidthMm) * pointsPerMm)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private static func color(hex: String) -> CGColor {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            return CGColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1)
        }
        return CGColor(
            red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: 1
        )
    }
}
