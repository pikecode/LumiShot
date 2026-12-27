import Foundation
import CoreGraphics
import AppKit

public enum AnnotationTool: String, CaseIterable, Identifiable {
    case none
    case rectangle
    case ellipse
    case arrow
    case line
    case freehand
    case highlighter
    case mosaic
    case counter
    case text

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .none: return "选区"
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .line: return "直线"
        case .freehand: return "画笔"
        case .highlighter: return "荧光笔"
        case .mosaic: return "马赛克"
        case .counter: return "序号"
        case .text: return "文字"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .none: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .freehand: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .mosaic: return "checkerboard.rectangle"
        case .counter: return "1.circle.fill"
        case .text: return "textformat"
        }
    }
}

public struct RGBAColor: Equatable, Codable {
    public var r: CGFloat
    public var g: CGFloat
    public var b: CGFloat
    public var a: CGFloat

    public init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public static let red    = RGBAColor(r: 0.96, g: 0.24, b: 0.24)
    public static let orange = RGBAColor(r: 1.00, g: 0.58, b: 0.00)
    public static let yellow = RGBAColor(r: 0.98, g: 0.80, b: 0.08)
    public static let green  = RGBAColor(r: 0.18, g: 0.78, b: 0.35)
    public static let blue   = RGBAColor(r: 0.05, g: 0.50, b: 1.00)
    public static let purple = RGBAColor(r: 0.69, g: 0.32, b: 0.87)
    public static let white  = RGBAColor(r: 1.00, g: 1.00, b: 1.00)
    public static let black  = RGBAColor(r: 0.10, g: 0.10, b: 0.10)

    public static let palette: [RGBAColor] = [.red, .orange, .yellow, .green, .blue, .purple, .white, .black]
}

/// Coordinates are stored in selection-local coordinates with origin at the bottom-left of the selection
/// (standard AppKit coordinate space matching NSView).
public struct AnnotationItem: Identifiable, Equatable {
    public let id: UUID
    public var tool: AnnotationTool
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var points: [CGPoint]
    public var text: String
    public var fontSize: CGFloat
    public var lineWidth: CGFloat
    public var color: RGBAColor
    public var counterNumber: Int
    public var mosaicBlockSize: CGFloat

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        startPoint: CGPoint = .zero,
        endPoint: CGPoint = .zero,
        points: [CGPoint] = [],
        text: String = "",
        fontSize: CGFloat = 18,
        lineWidth: CGFloat = 3,
        color: RGBAColor = .red,
        counterNumber: Int = 1,
        mosaicBlockSize: CGFloat = 10
    ) {
        self.id = id
        self.tool = tool
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.points = points
        self.text = text
        self.fontSize = fontSize
        self.lineWidth = lineWidth
        self.color = color
        self.counterNumber = counterNumber
        self.mosaicBlockSize = mosaicBlockSize
    }
}

public enum AnnotationRenderer {
    /// Renders an annotation inside an AppKit-coordinate CGContext whose origin is the selection's bottom-left.
    /// `baseImage` is the cropped image corresponding to `selectionSize` (used for real pixelation mosaic).
    public static func draw(
        item: AnnotationItem,
        in ctx: CGContext,
        selectionSize: CGSize,
        baseImage: CGImage?,
        mosaicImage: CGImage?
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch item.tool {
        case .none:
            break

        case .rectangle:
            let rect = normalizedRect(from: item.startPoint, to: item.endPoint)
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineJoin(.round)
            ctx.stroke(rect)

        case .ellipse:
            let rect = normalizedRect(from: item.startPoint, to: item.endPoint)
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.strokeEllipse(in: rect)

        case .line:
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineCap(.round)
            ctx.move(to: item.startPoint)
            ctx.addLine(to: item.endPoint)
            ctx.strokePath()

        case .arrow:
            drawArrow(from: item.startPoint, to: item.endPoint, color: item.color.cgColor, lineWidth: item.lineWidth, in: ctx)

        case .freehand:
            guard item.points.count >= 2 else { break }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: item.points[0])
            for pt in item.points.dropFirst() {
                ctx.addLine(to: pt)
            }
            ctx.strokePath()

        case .highlighter:
            guard item.points.count >= 2 else { break }
            let hiColor = CGColor(srgbRed: item.color.r, green: item.color.g, blue: item.color.b, alpha: 0.35)
            ctx.setStrokeColor(hiColor)
            ctx.setLineWidth(max(item.lineWidth * 4.5, 14))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: item.points[0])
            for pt in item.points.dropFirst() {
                ctx.addLine(to: pt)
            }
            ctx.strokePath()

        case .mosaic:
            drawMosaic(item: item, in: ctx, selectionSize: selectionSize, mosaicImage: mosaicImage ?? baseImage)

        case .counter:
            drawCounter(at: item.startPoint, number: item.counterNumber, color: item.color, size: max(24, item.lineWidth * 6.5), in: ctx)

        case .text:
            guard !item.text.isEmpty else { break }
            drawText(item.text, at: item.startPoint, fontSize: item.fontSize, color: item.color, in: ctx)
        }
    }

    public static func renderFinalImage(
        baseImage: CGImage,
        selectionSize: CGSize,
        annotations: [AnnotationItem]
    ) -> CGImage? {
        let pixelWidth = baseImage.width
        let pixelHeight = baseImage.height
        guard pixelWidth > 0, pixelHeight > 0, selectionSize.width > 0, selectionSize.height > 0 else {
            return baseImage
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Draw base image filling the full pixel canvas
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

        if !annotations.isEmpty {
            let scaleX = CGFloat(pixelWidth) / selectionSize.width
            let scaleY = CGFloat(pixelHeight) / selectionSize.height
            let hasMosaic = annotations.contains(where: { $0.tool == .mosaic })
            let pixelated = hasMosaic ? makePixelatedImage(from: baseImage, blockSize: 12 * max(scaleX, 1)) : nil

            ctx.saveGState()
            ctx.scaleBy(x: scaleX, y: scaleY)
            for item in annotations {
                draw(item: item, in: ctx, selectionSize: selectionSize, baseImage: baseImage, mosaicImage: pixelated)
            }
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    /// Generates a pixelated version of `image` using nearest-neighbor downscale + upscale (fast, pure CoreGraphics).
    public static func makePixelatedImage(from image: CGImage, blockSize: CGFloat = 14) -> CGImage? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }
        let block = max(Int(blockSize.rounded()), 4)
        let smallW = max(1, w / block)
        let smallH = max(1, h / block)

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let smallCtx = CGContext(
            data: nil, width: smallW, height: smallH,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        smallCtx.interpolationQuality = .low
        smallCtx.draw(image, in: CGRect(x: 0, y: 0, width: smallW, height: smallH))
        guard let tiny = smallCtx.makeImage() else { return nil }

        guard let bigCtx = CGContext(
            data: nil, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        bigCtx.interpolationQuality = .none
        bigCtx.draw(tiny, in: CGRect(x: 0, y: 0, width: w, height: h))
        return bigCtx.makeImage()
    }

    public static func normalizedRect(from p1: CGPoint, to p2: CGPoint) -> CGRect {
        CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }

    private static func drawArrow(from start: CGPoint, to end: CGPoint, color: CGColor, lineWidth: CGFloat, in ctx: CGContext) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }

        let headLength = min(max(14, lineWidth * 4.5), length * 0.55)
        let headWidth = headLength * 0.65
        let angle = atan2(dy, dx)

        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.65),
            y: end.y - sin(angle) * (headLength * 0.65)
        )

        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let leftWing = CGPoint(
            x: end.x - cos(angle) * headLength + sin(angle) * (headWidth / 2),
            y: end.y - sin(angle) * headLength - cos(angle) * (headWidth / 2)
        )
        let rightWing = CGPoint(
            x: end.x - cos(angle) * headLength - sin(angle) * (headWidth / 2),
            y: end.y - sin(angle) * headLength + cos(angle) * (headWidth / 2)
        )

        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: leftWing)
        ctx.addLine(to: rightWing)
        ctx.closePath()
        ctx.fillPath()
    }

    private static func drawMosaic(
        item: AnnotationItem,
        in ctx: CGContext,
        selectionSize: CGSize,
        mosaicImage: CGImage?
    ) {
        let path = CGMutablePath()
        if item.points.count >= 2 {
            path.move(to: item.points[0])
            for pt in item.points.dropFirst() {
                path.addLine(to: pt)
            }
            let strokeWidth = max(item.lineWidth * 5.0, 18)
            let stroked = path.copy(strokingWithWidth: strokeWidth, lineCap: .round, lineJoin: .round, miterLimit: 2)
            ctx.addPath(stroked)
            ctx.clip()
        } else {
            let rect = normalizedRect(from: item.startPoint, to: item.endPoint)
            guard rect.width > 1, rect.height > 1 else { return }
            ctx.clip(to: rect)
        }

        if let mosaicImage = mosaicImage {
            ctx.draw(mosaicImage, in: CGRect(origin: .zero, size: selectionSize))
        } else {
            ctx.setFillColor(NSColor.gray.withAlphaComponent(0.75).cgColor)
            ctx.fill(CGRect(origin: .zero, size: selectionSize))
        }
    }

    private static func drawCounter(at center: CGPoint, number: Int, color: RGBAColor, size: CGFloat, in ctx: CGContext) {
        let radius = size / 2
        let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: size, height: size)

        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: circleRect)

        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: circleRect)

        let str = "\(number)" as NSString
        let font = NSFont.systemFont(ofSize: size * 0.56, weight: .bold)
        let textColor: NSColor = (color == .white || color == .yellow) ? .black : .white
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        let textSize = str.size(withAttributes: attrs)
        let drawPoint = CGPoint(
            x: center.x - textSize.width / 2,
            y: center.y - textSize.height / 2
        )

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        str.draw(at: drawPoint, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawText(_ text: String, at point: CGPoint, fontSize: CGFloat, color: RGBAColor, in ctx: CGContext) {
        let nsStr = text as NSString
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2.0

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color.nsColor,
            .shadow: shadow
        ]

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        nsStr.draw(at: point, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }
}
