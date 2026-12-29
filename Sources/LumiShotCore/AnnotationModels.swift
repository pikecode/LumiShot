import Foundation
import CoreGraphics
import CoreImage
import AppKit

public enum AnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case none
    case rectangle
    case ellipse
    case arrow
    case line
    case freehand
    case highlighter
    case mosaic
    case blur
    case counter
    case text

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .none: return L10n.tr("选择 / 移动标注 (V)", "Select / Move (V)")
        case .rectangle: return L10n.tr("矩形 (R)", "Rectangle (R)")
        case .ellipse: return L10n.tr("椭圆 (E)", "Ellipse (E)")
        case .arrow: return L10n.tr("箭头 (A)", "Arrow (A)")
        case .line: return L10n.tr("直线 (L)", "Line (L)")
        case .freehand: return L10n.tr("画笔 (P)", "Freehand (P)")
        case .highlighter: return L10n.tr("荧光笔 (H)", "Highlighter (H)")
        case .mosaic: return L10n.tr("马赛克 (M)", "Mosaic (M)")
        case .blur: return L10n.tr("高斯模糊 (B)", "Gaussian Blur (B)")
        case .counter: return L10n.tr("序号 (N)", "Step Counter (N)")
        case .text: return L10n.tr("文字 (T)", "Text (T)")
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
        case .blur: return "drop.halffull"
        case .counter: return "1.circle.fill"
        case .text: return "textformat"
        }
    }
}

public struct RGBAColor: Equatable, Codable, Sendable {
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
public struct AnnotationItem: Identifiable, Equatable, Sendable {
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
    public var hasTextBackground: Bool
    public var isRectangularMask: Bool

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
        mosaicBlockSize: CGFloat = 10,
        hasTextBackground: Bool = false,
        isRectangularMask: Bool = false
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
        self.hasTextBackground = hasTextBackground
        self.isRectangularMask = isRectangularMask
    }

    public mutating func translate(dx: CGFloat, dy: CGFloat) {
        startPoint.x += dx
        startPoint.y += dy
        endPoint.x += dx
        endPoint.y += dy
        for i in 0..<points.count {
            points[i].x += dx
            points[i].y += dy
        }
    }
}

/// Snapshot-based Undo/Redo stack for all annotation edits (add, delete, move, resize, restyle, text edit).
public struct AnnotationHistory: Sendable {
    public private(set) var items: [AnnotationItem] = []
    private var undoStack: [[AnnotationItem]] = []
    private var redoStack: [[AnnotationItem]] = []
    private let maxDepth: Int

    public init(maxDepth: Int = 80) {
        self.maxDepth = maxDepth
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// Records the current `items` snapshot before mutating.
    public mutating func recordSnapshot() {
        if undoStack.last == items { return }
        undoStack.append(items)
        if undoStack.count > maxDepth {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    public mutating func append(_ item: AnnotationItem) {
        recordSnapshot()
        items.append(item)
    }

    @discardableResult
    public mutating func remove(id: UUID) -> AnnotationItem? {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return nil }
        recordSnapshot()
        return items.remove(at: idx)
    }

    public mutating func mutate(id: UUID, recordUndo: Bool = true, _ body: (inout AnnotationItem) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if recordUndo {
            recordSnapshot()
        }
        body(&items[idx])
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(items)
        items = previous
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items)
        items = next
        return true
    }

    public mutating func reset() {
        items.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
    }

    public var nextCounterNumber: Int {
        (items.filter { $0.tool == .counter }.map { $0.counterNumber }.max() ?? 0) + 1
    }
}

public enum AnnotationHandle: Equatable, Sendable {
    case start
    case end
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

public enum AnnotationRenderer {
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Renders an annotation inside an AppKit-coordinate CGContext whose origin is the selection's bottom-left.
    public static func draw(
        item: AnnotationItem,
        in ctx: CGContext,
        selectionSize: CGSize,
        baseImage _: CGImage?,
        mosaicImage: CGImage?,
        blurredImage: CGImage? = nil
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
            drawMaskedOverlay(item: item, in: ctx, selectionSize: selectionSize, overlayImage: mosaicImage)

        case .blur:
            drawMaskedOverlay(item: item, in: ctx, selectionSize: selectionSize, overlayImage: blurredImage)

        case .counter:
            drawCounter(at: item.startPoint, number: item.counterNumber, color: item.color, size: max(24, item.lineWidth * 6.5), in: ctx)

        case .text:
            guard !item.text.isEmpty else { break }
            drawText(item.text, at: item.startPoint, fontSize: item.fontSize, color: item.color, hasBackground: item.hasTextBackground, in: ctx)
        }
    }

    /// Draws a dashed blue selection outline and draggable corner/endpoint handles around a selected annotation.
    public static func drawSelectionHighlight(for item: AnnotationItem, in ctx: CGContext) {
        let box = boundingRect(of: item).insetBy(dx: -5, dy: -5)
        ctx.saveGState()
        let path = CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [5, 3])
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        // Draw interactive handles
        let hs: CGFloat = 8.5
        for (_, pt) in handles(for: item) {
            let hr = CGRect(x: pt.x - hs / 2, y: pt.y - hs / 2, width: hs, height: hs)
            ctx.saveGState()
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: hr)
            ctx.setStrokeColor(NSColor.systemBlue.cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: hr)
            ctx.restoreGState()
        }
    }

    /// Returns draggable resize/endpoint handles for editable annotations.
    public static func handles(for item: AnnotationItem) -> [(AnnotationHandle, CGPoint)] {
        switch item.tool {
        case .arrow, .line:
            return [(.start, item.startPoint), (.end, item.endPoint)]
        case .rectangle, .ellipse:
            let r = normalizedRect(from: item.startPoint, to: item.endPoint)
            return [
                (.topLeft, CGPoint(x: r.minX, y: r.maxY)),
                (.topRight, CGPoint(x: r.maxX, y: r.maxY)),
                (.bottomLeft, CGPoint(x: r.minX, y: r.minY)),
                (.bottomRight, CGPoint(x: r.maxX, y: r.minY))
            ]
        case .mosaic where item.isRectangularMask, .blur where item.isRectangularMask:
            let r = normalizedRect(from: item.startPoint, to: item.endPoint)
            return [
                (.topLeft, CGPoint(x: r.minX, y: r.maxY)),
                (.topRight, CGPoint(x: r.maxX, y: r.maxY)),
                (.bottomLeft, CGPoint(x: r.minX, y: r.minY)),
                (.bottomRight, CGPoint(x: r.maxX, y: r.minY))
            ]
        default:
            return []
        }
    }

    public static func hitTestHandle(point: CGPoint, item: AnnotationItem, radius: CGFloat = 10.0) -> AnnotationHandle? {
        for (handle, pt) in handles(for: item) {
            if hypot(point.x - pt.x, point.y - pt.y) <= radius {
                return handle
            }
        }
        return nil
    }

    public static func applyHandleDrag(item: inout AnnotationItem, handle: AnnotationHandle, to point: CGPoint) {
        switch handle {
        case .start:
            item.startPoint = point
        case .end:
            item.endPoint = point
        case .topLeft:
            let r = normalizedRect(from: item.startPoint, to: item.endPoint)
            item.startPoint = CGPoint(x: point.x, y: r.minY)
            item.endPoint = CGPoint(x: r.maxX, y: point.y)
        case .topRight:
            let r = normalizedRect(from: item.startPoint, to: item.endPoint)
            item.startPoint = CGPoint(x: r.minX, y: r.minY)
            item.endPoint = point
        case .bottomLeft:
            let r = normalizedRect(from: item.startPoint, to: item.endPoint)
            item.startPoint = point
            item.endPoint = CGPoint(x: r.maxX, y: r.maxY)
        case .bottomRight:
            let r = normalizedRect(from: item.startPoint, to: item.endPoint)
            item.startPoint = CGPoint(x: r.minX, y: point.y)
            item.endPoint = CGPoint(x: point.x, y: r.maxY)
        }
    }

    /// Computes selection-local bounding box for an annotation item.
    public static func boundingRect(of item: AnnotationItem) -> CGRect {
        switch item.tool {
        case .none:
            return .zero
        case .rectangle, .ellipse, .arrow, .line:
            let r = normalizedRect(from: item.startPoint, to: item.endPoint)
            return r.insetBy(dx: -max(4, item.lineWidth), dy: -max(4, item.lineWidth))
        case .freehand, .highlighter, .mosaic, .blur:
            if (item.tool == .mosaic || item.tool == .blur) && item.isRectangularMask {
                return normalizedRect(from: item.startPoint, to: item.endPoint)
            }
            if item.points.count >= 2 {
                var minX = CGFloat.greatestFiniteMagnitude
                var minY = CGFloat.greatestFiniteMagnitude
                var maxX = -CGFloat.greatestFiniteMagnitude
                var maxY = -CGFloat.greatestFiniteMagnitude
                for p in item.points {
                    minX = min(minX, p.x); minY = min(minY, p.y)
                    maxX = max(maxX, p.x); maxY = max(maxY, p.y)
                }
                let pad = max(8, item.lineWidth * 2.5)
                return CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
            } else {
                return normalizedRect(from: item.startPoint, to: item.endPoint)
            }
        case .counter:
            let size = max(24, item.lineWidth * 6.5)
            return CGRect(x: item.startPoint.x - size / 2, y: item.startPoint.y - size / 2, width: size, height: size)
        case .text:
            let sz = measureMultilineTextSize(item.text, fontSize: item.fontSize)
            if item.hasTextBackground {
                return CGRect(x: item.startPoint.x - 8, y: item.startPoint.y - 4, width: sz.width + 16, height: sz.height + 8)
            }
            return CGRect(x: item.startPoint.x, y: item.startPoint.y, width: max(20, sz.width), height: max(18, sz.height))
        }
    }

    /// Hit-tests whether a selection-local point hits the given annotation (for click-to-select & drag-to-move).
    public static func hitTest(point: CGPoint, item: AnnotationItem, tolerance: CGFloat = 8.0) -> Bool {
        switch item.tool {
        case .none:
            return false
        case .counter, .text:
            return boundingRect(of: item).insetBy(dx: -4, dy: -4).contains(point)
        case .rectangle:
            let r = normalizedRect(from: item.startPoint, to: item.endPoint)
            let outer = r.insetBy(dx: -tolerance, dy: -tolerance)
            let inner = r.insetBy(dx: tolerance, dy: tolerance)
            if inner.width > 0 && inner.height > 0 {
                return outer.contains(point) && !inner.contains(point)
            }
            return outer.contains(point)
        case .ellipse:
            let r = normalizedRect(from: item.startPoint, to: item.endPoint)
            guard r.width > 1, r.height > 1 else { return false }
            let cx = r.midX, cy = r.midY
            let rx = r.width / 2, ry = r.height / 2
            let dx = (point.x - cx) / max(1, rx)
            let dy = (point.y - cy) / max(1, ry)
            let d = hypot(dx, dy)
            let band = tolerance / max(1, min(rx, ry))
            return abs(d - 1.0) <= max(0.18, band)
        case .arrow, .line:
            return distanceFromPointToSegment(point, item.startPoint, item.endPoint) <= max(tolerance, item.lineWidth + 5)
        case .freehand, .highlighter, .mosaic, .blur:
            if (item.tool == .mosaic || item.tool == .blur) && item.isRectangularMask {
                return normalizedRect(from: item.startPoint, to: item.endPoint).insetBy(dx: -4, dy: -4).contains(point)
            }
            if item.points.count >= 2 {
                let threshold = (item.tool == .freehand) ? max(tolerance, item.lineWidth + 5) : max(12, item.lineWidth * 2.5)
                for i in 0..<(item.points.count - 1) {
                    if distanceFromPointToSegment(point, item.points[i], item.points[i + 1]) <= threshold {
                        return true
                    }
                }
                return false
            }
            return normalizedRect(from: item.startPoint, to: item.endPoint).insetBy(dx: -4, dy: -4).contains(point)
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
            return nil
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

        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

        if !annotations.isEmpty {
            let scaleX = CGFloat(pixelWidth) / selectionSize.width
            let scaleY = CGFloat(pixelHeight) / selectionSize.height
            let hasMosaic = annotations.contains(where: { $0.tool == .mosaic })
            let hasBlur = annotations.contains(where: { $0.tool == .blur })
            let pixelated = hasMosaic ? makePixelatedImage(from: baseImage, blockSize: 12 * max(scaleX, 1)) : nil
            let blurred = hasBlur ? makeBlurredImage(from: baseImage, radius: 14 * max(scaleX, 1)) : nil

            ctx.saveGState()
            ctx.scaleBy(x: scaleX, y: scaleY)
            for item in annotations {
                draw(
                    item: item,
                    in: ctx,
                    selectionSize: selectionSize,
                    baseImage: baseImage,
                    mosaicImage: pixelated,
                    blurredImage: blurred
                )
            }
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    /// Generates a pixelated version of `image` using nearest-neighbor downscale + upscale.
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

    /// Generates a smooth Gaussian-blurred version of `image` using CoreImage (clamped edges to prevent edge bleed).
    public static func makeBlurredImage(from image: CGImage, radius: CGFloat = 16) -> CGImage? {
        let ciInput = CIImage(cgImage: image)
        let extent = ciInput.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let clamped = ciInput.clampedToExtent()
        guard let blurFilter = CIFilter(name: "CIGaussianBlur") else { return nil }
        blurFilter.setValue(clamped, forKey: kCIInputImageKey)
        blurFilter.setValue(max(4, radius), forKey: kCIInputRadiusKey)
        guard let output = blurFilter.outputImage?.cropped(to: extent) else { return nil }
        return sharedCIContext.createCGImage(output, from: extent)
    }

    public static func normalizedRect(from p1: CGPoint, to p2: CGPoint) -> CGRect {
        CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }

    /// Constrains an end point when Shift is held:
    /// - rectangle / ellipse / rectangular mask -> 1:1 square
    /// - line / arrow -> snap angle to nearest 45° increment
    public static func constrainedEndPoint(from start: CGPoint, to end: CGPoint, tool: AnnotationTool) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        switch tool {
        case .rectangle, .ellipse, .mosaic, .blur:
            let side = max(abs(dx), abs(dy))
            return CGPoint(
                x: start.x + (dx >= 0 ? side : -side),
                y: start.y + (dy >= 0 ? side : -side)
            )
        case .line, .arrow:
            let length = hypot(dx, dy)
            guard length > 0.5 else { return end }
            let angle = atan2(dy, dx)
            let snapped = (angle / (.pi / 4.0)).rounded() * (.pi / 4.0)
            return CGPoint(
                x: start.x + cos(snapped) * length,
                y: start.y + sin(snapped) * length
            )
        default:
            return end
        }
    }

    public static func measureMultilineTextSize(_ text: String, fontSize: CGFloat) -> CGSize {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let lines = text.components(separatedBy: .newlines)
        let lineHeight = ceil(font.ascender - font.descender + font.leading) + 3
        var maxW: CGFloat = 0
        for line in lines {
            let w = (line as NSString).size(withAttributes: [.font: font]).width
            if w > maxW { maxW = w }
        }
        let totalH = max(lineHeight, CGFloat(max(1, lines.count)) * lineHeight)
        return CGSize(width: max(16, ceil(maxW)), height: ceil(totalH))
    }

    private static func distanceFromPointToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 0.001 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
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

    private static func drawMaskedOverlay(
        item: AnnotationItem,
        in ctx: CGContext,
        selectionSize: CGSize,
        overlayImage: CGImage?
    ) {
        if item.isRectangularMask {
            let rect = normalizedRect(from: item.startPoint, to: item.endPoint)
            guard rect.width > 1, rect.height > 1 else { return }
            ctx.clip(to: rect)
        } else if item.points.count >= 2 {
            let path = CGMutablePath()
            path.move(to: item.points[0])
            for pt in item.points.dropFirst() {
                path.addLine(to: pt)
            }
            let strokeWidth = max(item.lineWidth * 5.0, 20)
            let stroked = path.copy(strokingWithWidth: strokeWidth, lineCap: .round, lineJoin: .round, miterLimit: 2)
            ctx.addPath(stroked)
            ctx.clip()
        } else {
            let rect = normalizedRect(from: item.startPoint, to: item.endPoint)
            guard rect.width > 1, rect.height > 1 else { return }
            ctx.clip(to: rect)
        }

        if let overlayImage = overlayImage {
            ctx.draw(overlayImage, in: CGRect(origin: .zero, size: selectionSize))
        } else {
            // 效果图生成失败时用不透明黑色遮挡，避免回绘原图。
            ctx.setFillColor(gray: 0, alpha: 1)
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

    private static func drawText(_ text: String, at point: CGPoint, fontSize: CGFloat, color: RGBAColor, hasBackground: Bool, in ctx: CGContext) {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let lines = text.components(separatedBy: .newlines)
        let lineHeight = ceil(font.ascender - font.descender + font.leading) + 3
        let totalSize = measureMultilineTextSize(text, fontSize: fontSize)

        let attrs: [NSAttributedString.Key: Any]
        if hasBackground {
            let padX: CGFloat = 8
            let padY: CGFloat = 4
            let pillRect = CGRect(
                x: point.x - padX,
                y: point.y - padY,
                width: totalSize.width + padX * 2,
                height: totalSize.height + padY * 2
            )
            let path = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.setFillColor(color.cgColor)
            ctx.addPath(path)
            ctx.fillPath()

            let fgColor: NSColor = (color == .white || color == .yellow) ? .black : .white
            attrs = [
                .font: font,
                .foregroundColor: fgColor
            ]
        } else {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 2.0

            attrs = [
                .font: font,
                .foregroundColor: color.nsColor,
                .shadow: shadow
            ]
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        // AppKit non-flipped Y grows upward: first line draws at top of block
        let count = lines.count
        for (i, line) in lines.enumerated() {
            let lineY = point.y + CGFloat(count - 1 - i) * lineHeight
            (line as NSString).draw(at: CGPoint(x: point.x, y: lineY), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
