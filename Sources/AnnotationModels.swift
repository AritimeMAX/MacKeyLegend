import Cocoa
import CoreImage

enum AnnotationTool: Int, CaseIterable {
    case none = 0
    case rect
    case arrow
    case pen
    case mosaic
    case text
}

struct AnnotationItem {
    var tool: AnnotationTool
    var color: NSColor
    var lineWidth: CGFloat
    var startPoint: CGPoint = .zero
    var endPoint: CGPoint = .zero
    var points: [CGPoint] = []
    var text: String = ""
    var fontSize: CGFloat = 18
}

enum AnnotationRenderer {
    static let presetColors: [NSColor] = [
        .systemRed,
        .systemYellow,
        .systemBlue,
        .systemGreen,
        .white,
        .black,
    ]

    static func makeMosaicImage(from baseCGImage: CGImage, pixelScale: CGFloat) -> CGImage? {
        let ciInput = CIImage(cgImage: baseCGImage)
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(max(12.0, 14.0 * pixelScale), forKey: kCIInputScaleKey)
        guard let output = filter.outputImage else { return nil }
        let ciContext = CIContext()
        return ciContext.createCGImage(output, from: ciInput.extent)
    }

    static func drawAnnotations(
        _ annotations: [AnnotationItem],
        in context: CGContext,
        baseCGImage: CGImage?,
        cachedMosaicImage: CGImage? = nil,
        viewBounds: CGRect,
        pixelScale: CGFloat = 1.0,
        offset: CGPoint = .zero
    ) {
        let mosaicImage: CGImage? = {
            if let cachedMosaicImage { return cachedMosaicImage }
            guard annotations.contains(where: { $0.tool == .mosaic }),
                  let baseCGImage else { return nil }
            return makeMosaicImage(from: baseCGImage, pixelScale: pixelScale)
        }()

        for item in annotations {
            context.saveGState()
            switch item.tool {
            case .none:
                break

            case .rect:
                let rect = normalizedRect(from: item.startPoint, to: item.endPoint)
                    .offsetBy(dx: -offset.x, dy: -offset.y)
                context.setStrokeColor(item.color.cgColor)
                context.setLineWidth(item.lineWidth)
                context.setLineJoin(.round)
                context.stroke(rect)

            case .arrow:
                let p1 = CGPoint(x: item.startPoint.x - offset.x, y: item.startPoint.y - offset.y)
                let p2 = CGPoint(x: item.endPoint.x - offset.x, y: item.endPoint.y - offset.y)
                drawArrow(from: p1, to: p2, color: item.color, lineWidth: item.lineWidth, in: context)

            case .pen:
                guard item.points.count > 1 else { break }
                context.setStrokeColor(item.color.cgColor)
                context.setLineWidth(item.lineWidth)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.beginPath()
                let first = item.points[0]
                context.move(to: CGPoint(x: first.x - offset.x, y: first.y - offset.y))
                for pt in item.points.dropFirst() {
                    context.addLine(to: CGPoint(x: pt.x - offset.x, y: pt.y - offset.y))
                }
                context.strokePath()

            case .mosaic:
                guard let mosaicImage, item.points.count > 1 else { break }
                let path = CGMutablePath()
                let first = item.points[0]
                path.move(to: CGPoint(x: first.x - offset.x, y: first.y - offset.y))
                for pt in item.points.dropFirst() {
                    path.addLine(to: CGPoint(x: pt.x - offset.x, y: pt.y - offset.y))
                }
                let stroked = path.copy(
                    strokingWithWidth: max(18, item.lineWidth * 5),
                    lineCap: .round,
                    lineJoin: .round,
                    miterLimit: 1
                )
                context.addPath(stroked)
                context.clip()

                let drawRect = CGRect(
                    x: -offset.x,
                    y: -offset.y,
                    width: viewBounds.width,
                    height: viewBounds.height
                )
                drawTopLeftCGImage(mosaicImage, in: drawRect, context: context)

            case .text:
                guard !item.text.isEmpty else { break }
                let point = CGPoint(x: item.startPoint.x - offset.x, y: item.startPoint.y - offset.y)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: item.fontSize, weight: .semibold),
                    .foregroundColor: item.color,
                ]
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                (item.text as NSString).draw(at: point, withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
            context.restoreGState()
        }
    }

    static func renderCroppedImage(
        baseCGImage: CGImage,
        cropRectInView: CGRect,
        viewSize: CGSize,
        annotations: [AnnotationItem]
    ) -> (nsImage: NSImage, cgImage: CGImage)? {
        let scaleX = CGFloat(baseCGImage.width) / max(1, viewSize.width)
        let scaleY = CGFloat(baseCGImage.height) / max(1, viewSize.height)

        let pixelRect = CGRect(
            x: floor(cropRectInView.origin.x * scaleX),
            y: floor(cropRectInView.origin.y * scaleY),
            width: max(1, round(cropRectInView.width * scaleX)),
            height: max(1, round(cropRectInView.height * scaleY))
        ).intersection(CGRect(x: 0, y: 0, width: baseCGImage.width, height: baseCGImage.height))

        guard pixelRect.width >= 1, pixelRect.height >= 1,
              let cropped = baseCGImage.cropping(to: pixelRect) else {
            return nil
        }

        let outWidth = Int(pixelRect.width)
        let outHeight = Int(pixelRect.height)
        guard let colorSpace = baseCGImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: outWidth,
                  height: outHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        // Draw cropped background (bottom-left CGContext coordinates)
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))

        // Flip to top-left coordinate system matching flipped NSView, scaled to view points
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(outHeight))
        ctx.scaleBy(x: scaleX, y: -scaleY)

        drawAnnotations(
            annotations,
            in: ctx,
            baseCGImage: baseCGImage,
            viewBounds: CGRect(origin: .zero, size: viewSize),
            pixelScale: scaleX,
            offset: cropRectInView.origin
        )
        ctx.restoreGState()

        guard let finalCG = ctx.makeImage() else { return nil }
        let logicalSize = NSSize(width: cropRectInView.width, height: cropRectInView.height)
        let nsImage = NSImage(cgImage: finalCG, size: logicalSize)
        return (nsImage, finalCG)
    }

    static func normalizedRect(from p1: CGPoint, to p2: CGPoint) -> CGRect {
        CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }

    private static func drawTopLeftCGImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private static func drawArrow(
        from start: CGPoint,
        to end: CGPoint,
        color: NSColor,
        lineWidth: CGFloat,
        in context: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2 else { return }

        let angle = atan2(dy, dx)
        let headLength = max(12, lineWidth * 4.2)
        let headAngle: CGFloat = .pi / 6.5

        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.65),
            y: end.y - sin(angle) * (headLength * 0.65)
        )

        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.move(to: start)
        context.addLine(to: shaftEnd)
        context.strokePath()

        let leftWing = CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        )
        let rightWing = CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        )

        context.beginPath()
        context.move(to: end)
        context.addLine(to: leftWing)
        context.addLine(to: rightWing)
        context.closePath()
        context.fillPath()
    }
}
