#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "docs/images", isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func savePNG(_ image: CGImage, to name: String) {
    let url = outDir.appendingPathComponent(name)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    print("Saved \(url.path) (\(image.width)x\(image.height))")
}

func makeContext(width: Int, height: Int) -> CGContext {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    return ctx
}

func drawGradient(in ctx: CGContext, rect: CGRect, colors: [CGColor], start: CGPoint, end: CGPoint) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let step = colors.count > 1 ? 1.0 / CGFloat(colors.count - 1) : 1.0
    let locs = (0..<colors.count).map { CGFloat($0) * step }
    if let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs) {
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(g, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }
}

func drawText(_ text: String, at pt: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .white, mono: Bool = false, in ctx: CGContext) {
    let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    (text as NSString).draw(at: pt, withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
}

func drawRoundedRect(_ rect: CGRect, radius: CGFloat, fill: CGColor?, stroke: CGColor? = nil, lineWidth: CGFloat = 1, in ctx: CGContext) {
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    if let fill = fill {
        ctx.saveGState()
        ctx.setFillColor(fill)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }
    if let stroke = stroke {
        ctx.saveGState()
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(lineWidth)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

func drawMockCodeEditor(in ctx: CGContext, rect: CGRect) {
    // Shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
    drawRoundedRect(rect, radius: 14, fill: CGColor(srgbRed: 0.11, green: 0.12, blue: 0.16, alpha: 1), in: ctx)
    ctx.restoreGState()

    let path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    // Title bar
    let barH: CGFloat = 40
    let barRect = CGRect(x: rect.minX, y: rect.maxY - barH, width: rect.width, height: barH)
    ctx.setFillColor(CGColor(srgbRed: 0.15, green: 0.17, blue: 0.22, alpha: 1))
    ctx.fill(barRect)

    let dots: [CGColor] = [
        CGColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1),
        CGColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
        CGColor(srgbRed: 0.15, green: 0.79, blue: 0.25, alpha: 1)
    ]
    for (i, c) in dots.enumerated() {
        ctx.setFillColor(c)
        ctx.fillEllipse(in: CGRect(x: barRect.minX + 18 + CGFloat(i) * 22, y: barRect.midY - 6, width: 12, height: 12))
    }
    drawText("LumiShot — ImageStitcher.swift", at: CGPoint(x: barRect.midX - 130, y: barRect.midY - 9), size: 14, weight: .medium, color: NSColor(white: 0.78, alpha: 1), in: ctx)

    // Sidebar
    let sideW: CGFloat = 175
    ctx.setFillColor(CGColor(srgbRed: 0.09, green: 0.10, blue: 0.14, alpha: 1))
    ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: sideW, height: rect.height - barH))

    let files = ["LumiShotCore", "  AnnotationModels.swift", "  BeautifyRenderer.swift", "  ImageStitcher.swift", "  ShortcutModel.swift", "LumiShot", "  CaptureOverlayView.swift", "  ScreenRecorder.swift", "  PinWindowManager.swift"]
    for (i, f) in files.enumerated() {
        let y = rect.maxY - barH - 36 - CGFloat(i) * 32
        if i == 3 {
            drawRoundedRect(CGRect(x: rect.minX + 10, y: y - 5, width: sideW - 20, height: 26), radius: 6, fill: CGColor(srgbRed: 0.18, green: 0.42, blue: 0.88, alpha: 0.45), in: ctx)
        }
        drawText(f, at: CGPoint(x: rect.minX + 16, y: y), size: 12, weight: i == 3 ? .semibold : .regular, color: i == 3 ? .white : NSColor(white: 0.68, alpha: 1), in: ctx)
    }

    // Code lines
    let codeLines: [(String, NSColor)] = [
        ("import Foundation", NSColor(srgbRed: 0.99, green: 0.48, blue: 0.65, alpha: 1)),
        ("import CoreGraphics", NSColor(srgbRed: 0.99, green: 0.48, blue: 0.65, alpha: 1)),
        ("", .white),
        ("public final class ImageStitcher {", NSColor(srgbRed: 0.48, green: 0.82, blue: 0.99, alpha: 1)),
        ("    public func appendFrame(_ image: CGImage) -> StitchUpdate {", NSColor(srgbRed: 0.95, green: 0.88, blue: 0.56, alpha: 1)),
        ("        let stickyTop = measureIdenticalTopRows(prev, curr)", NSColor(srgbRed: 0.65, green: 0.92, blue: 0.62, alpha: 1)),
        ("        let shift = findVerticalShift(prev: prev, curr: curr)", NSColor(srgbRed: 0.65, green: 0.92, blue: 0.62, alpha: 1)),
        ("        // API_SECRET_KEY = \"sk-live-98f21a4b-hidden-demo\"", NSColor(srgbRed: 0.62, green: 0.68, blue: 0.78, alpha: 1)),
        ("        appendNewlyRevealedRows(deltaY: shift.deltaY)", NSColor(srgbRed: 0.90, green: 0.92, blue: 0.98, alpha: 1)),
        ("        return StitchUpdate(appendedPixels: deltaY, ok: true)", NSColor(srgbRed: 0.78, green: 0.65, blue: 0.99, alpha: 1)),
        ("    }", NSColor(srgbRed: 0.90, green: 0.92, blue: 0.98, alpha: 1)),
        ("}", NSColor(srgbRed: 0.48, green: 0.82, blue: 0.99, alpha: 1))
    ]
    for (i, (line, col)) in codeLines.enumerated() {
        let y = rect.maxY - barH - 42 - CGFloat(i) * 32
        drawText(String(format: "%2d", i + 1), at: CGPoint(x: rect.minX + sideW + 16, y: y), size: 13, color: NSColor(white: 0.42, alpha: 1), mono: true, in: ctx)
        drawText(line, at: CGPoint(x: rect.minX + sideW + 52, y: y), size: 13.5, weight: .medium, color: col, mono: true, in: ctx)
    }

    ctx.restoreGState()
    drawRoundedRect(rect, radius: 14, fill: nil, stroke: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16), lineWidth: 1, in: ctx)
}

func drawArrow(from s: CGPoint, to e: CGPoint, color: CGColor, lw: CGFloat, in ctx: CGContext) {
    let angle = atan2(e.y - s.y, e.x - s.x)
    let headLen: CGFloat = 22
    let headW: CGFloat = 15
    let shaftEnd = CGPoint(x: e.x - cos(angle) * 14, y: e.y - sin(angle) * 14)
    ctx.saveGState()
    ctx.setStrokeColor(color); ctx.setFillColor(color); ctx.setLineWidth(lw); ctx.setLineCap(.round)
    ctx.move(to: s); ctx.addLine(to: shaftEnd); ctx.strokePath()
    let l = CGPoint(x: e.x - cos(angle) * headLen + sin(angle) * headW / 2, y: e.y - sin(angle) * headLen - cos(angle) * headW / 2)
    let r = CGPoint(x: e.x - cos(angle) * headLen - sin(angle) * headW / 2, y: e.y - sin(angle) * headLen + cos(angle) * headW / 2)
    ctx.beginPath(); ctx.move(to: e); ctx.addLine(to: l); ctx.addLine(to: r); ctx.closePath(); ctx.fillPath()
    ctx.restoreGState()
}

// MARK: - 1. Hero Capture & Annotation Showcase
do {
    let w = 1600, h = 920
    let ctx = makeContext(width: w, height: h)
    let full = CGRect(x: 0, y: 0, width: w, height: h)

    // macOS wallpaper backdrop
    drawGradient(in: ctx, rect: full, colors: [
        CGColor(srgbRed: 0.10, green: 0.15, blue: 0.34, alpha: 1),
        CGColor(srgbRed: 0.22, green: 0.20, blue: 0.48, alpha: 1),
        CGColor(srgbRed: 0.12, green: 0.36, blue: 0.52, alpha: 1)
    ], start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0))

    // Top menu bar
    ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.10, blue: 0.16, alpha: 0.82))
    ctx.fill(CGRect(x: 0, y: h - 34, width: w, height: 34))
    drawText("LumiShot    区域截图 ⌥A    长截图 ⌥S    录屏 ⌥R    OCR ⌥O", at: CGPoint(x: 24, y: h - 25), size: 13, weight: .medium, color: NSColor(white: 0.92, alpha: 1), in: ctx)

    // Code editor window
    let editorRect = CGRect(x: 150, y: 170, width: 1120, height: 610)
    drawMockCodeEditor(in: ctx, rect: editorRect)

    // Selection overlay dimming everything except selection
    let selRect = CGRect(x: 290, y: 245, width: 890, height: 470)
    ctx.saveGState()
    let dimPath = CGMutablePath()
    dimPath.addRect(full)
    dimPath.addRect(selRect)
    ctx.addPath(dimPath)
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.46))
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()

    // Annotations inside selection
    // 1) Red highlight rectangle framing lines 6-7 cleanly
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(srgbRed: 0.98, green: 0.28, blue: 0.28, alpha: 1))
    ctx.setLineWidth(3.5)
    ctx.stroke(CGRect(x: 430, y: 492, width: 490, height: 68))
    ctx.restoreGState()

    // 2) Counter badge "1"
    let cPt = CGPoint(x: 422, y: 560)
    ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.28, blue: 0.28, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: cPt.x - 16, y: cPt.y - 16, width: 32, height: 32))
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.setLineWidth(2.5)
    ctx.strokeEllipse(in: CGRect(x: cPt.x - 16, y: cPt.y - 16, width: 32, height: 32))
    drawText("1", at: CGPoint(x: cPt.x - 5.5, y: cPt.y - 11), size: 17, weight: .bold, color: .white, in: ctx)

    // 3) Arrow + Text Badge
    drawArrow(from: CGPoint(x: 990, y: 625), to: CGPoint(x: 902, y: 550), color: CGColor(srgbRed: 1.0, green: 0.72, blue: 0.14, alpha: 1), lw: 4.5, in: ctx)
    drawRoundedRect(CGRect(x: 945, y: 632, width: 196, height: 36), radius: 8, fill: CGColor(srgbRed: 1.0, green: 0.72, blue: 0.14, alpha: 1), in: ctx)
    drawText("核心滚动拼接引擎", at: CGPoint(x: 963, y: 640), size: 16, weight: .bold, color: .black, in: ctx)

    // 4) Frosted Blur/Mosaic Privacy Mask over secret line
    let secretRect = CGRect(x: 560, y: 465, width: 340, height: 28)
    for bx in stride(from: secretRect.minX, to: secretRect.maxX, by: 10) {
        for by in stride(from: secretRect.minY, to: secretRect.maxY, by: 10) {
            let v = CGFloat((Int(bx * 7 + by * 13) % 40) + 55) / 255.0
            ctx.setFillColor(CGColor(srgbRed: v, green: v + 0.04, blue: v + 0.10, alpha: 0.96))
            ctx.fill(CGRect(x: bx, y: by, width: 10, height: 10))
        }
    }
    drawRoundedRect(CGRect(x: 912, y: 465, width: 184, height: 28), radius: 6, fill: CGColor(srgbRed: 0.12, green: 0.62, blue: 1.0, alpha: 0.92), in: ctx)
    drawText("高斯模糊 / 马赛克打码", at: CGPoint(x: 924, y: 471), size: 13, weight: .semibold, color: .white, in: ctx)

    // Selection cyan-blue border + handles
    ctx.setStrokeColor(CGColor(srgbRed: 0.18, green: 0.68, blue: 1.0, alpha: 1))
    ctx.setLineWidth(2.2)
    ctx.stroke(selRect)
    let handles = [
        CGPoint(x: selRect.minX, y: selRect.minY), CGPoint(x: selRect.midX, y: selRect.minY), CGPoint(x: selRect.maxX, y: selRect.minY),
        CGPoint(x: selRect.minX, y: selRect.midY), CGPoint(x: selRect.maxX, y: selRect.midY),
        CGPoint(x: selRect.minX, y: selRect.maxY), CGPoint(x: selRect.midX, y: selRect.maxY), CGPoint(x: selRect.maxX, y: selRect.maxY)
    ]
    for hp in handles {
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: hp.x - 5, y: hp.y - 5, width: 10, height: 10))
        ctx.setStrokeColor(CGColor(srgbRed: 0.18, green: 0.68, blue: 1.0, alpha: 1))
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: CGRect(x: hp.x - 5, y: hp.y - 5, width: 10, height: 10))
    }

    // Dimension badge
    drawRoundedRect(CGRect(x: selRect.minX, y: selRect.maxY + 10, width: 220, height: 28), radius: 6, fill: CGColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: 0.86), in: ctx)
    drawText("890 × 470  (1780×940px)", at: CGPoint(x: selRect.minX + 12, y: selRect.maxY + 16), size: 13, weight: .medium, color: .white, mono: true, in: ctx)

    // Floating glass toolbar below selection (sized to fit every button cleanly)
    let tbW: CGFloat = 860
    let tbRect = CGRect(x: selRect.maxX - tbW, y: selRect.minY - 58, width: tbW, height: 46)
    drawRoundedRect(tbRect, radius: 11, fill: CGColor(srgbRed: 0.10, green: 0.12, blue: 0.16, alpha: 0.92), stroke: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22), lineWidth: 1, in: ctx)
    let toolLabels = ["□ 矩形", "○ 椭圆", "↗ 箭头", "✎ 画笔", "▦ 马赛克", "💧 模糊", "① 序号", "T 文字", "|", "✨ 美化", "OCR", "长截图", "● 录屏", "📌 贴图", "💾", "✓ 复制"]
    var tx = tbRect.minX + 18
    for lbl in toolLabels {
        let isHighlight = (lbl == "✓ 复制" || lbl == "✨ 美化")
        let color: NSColor = lbl == "✓ 复制" ? .systemGreen : (lbl == "● 录屏" ? .systemRed : (lbl == "✨ 美化" ? .systemYellow : .white))
        drawText(lbl, at: CGPoint(x: tx, y: tbRect.midY - 8), size: 12.5, weight: isHighlight ? .bold : .medium, color: color, in: ctx)
        let advance = (lbl as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: isHighlight ? .bold : .medium)]).width + 13.5
        tx += advance
    }

    // Pixel Loupe Magnifier on right
    let loupeRect = CGRect(x: 1225, y: 470, width: 176, height: 224)
    drawRoundedRect(loupeRect, radius: 12, fill: CGColor(srgbRed: 0.09, green: 0.10, blue: 0.14, alpha: 0.95), stroke: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.30), lineWidth: 1.2, in: ctx)
    let gridOrigin = CGPoint(x: loupeRect.minX + 11, y: loupeRect.maxY - 11 - 154)
    for row in 0..<11 {
        for col in 0..<11 {
            let isAccent = (row == 5 || col == 5)
            let fill = isAccent ? CGColor(srgbRed: 0.18, green: 0.68, blue: 1.0, alpha: 0.85) : CGColor(srgbRed: 0.13 + CGFloat(row) * 0.015, green: 0.16 + CGFloat(col) * 0.015, blue: 0.24, alpha: 1)
            ctx.setFillColor(fill)
            ctx.fill(CGRect(x: gridOrigin.x + CGFloat(col) * 14, y: gridOrigin.y + CGFloat(row) * 14, width: 13, height: 13))
        }
    }
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.setLineWidth(2)
    ctx.stroke(CGRect(x: gridOrigin.x + 5 * 14, y: gridOrigin.y + 5 * 14, width: 14, height: 14))
    drawText("#2EADFF  (C复制)", at: CGPoint(x: loupeRect.minX + 16, y: loupeRect.minY + 32), size: 12, weight: .bold, color: .white, mono: true, in: ctx)
    drawText("X: 1180  Y: 470", at: CGPoint(x: loupeRect.minX + 16, y: loupeRect.minY + 12), size: 11.5, color: NSColor(white: 0.72, alpha: 1), mono: true, in: ctx)

    savePNG(ctx.makeImage()!, to: "hero-capture.png")
}

// MARK: - 2. One-Click Beautify Showcase
do {
    let w = 1600, h = 880
    let ctx = makeContext(width: w, height: h)
    let full = CGRect(x: 0, y: 0, width: w, height: h)

    drawGradient(in: ctx, rect: full, colors: [
        CGColor(srgbRed: 0.25, green: 0.44, blue: 0.96, alpha: 1),
        CGColor(srgbRed: 0.56, green: 0.34, blue: 0.94, alpha: 1),
        CGColor(srgbRed: 0.92, green: 0.38, blue: 0.68, alpha: 1)
    ], start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0))

    drawText("一键截图美化 · 8 款渐变背景 + 圆角阴影 + macOS 窗口栏", at: CGPoint(x: 90, y: h - 70), size: 28, weight: .bold, color: .white, in: ctx)

    let cardRect = CGRect(x: 160, y: 150, width: 1280, height: 610)
    drawMockCodeEditor(in: ctx, rect: cardRect)

    // Bottom preset swatch strip
    let stripRect = CGRect(x: 420, y: 52, width: 760, height: 58)
    drawRoundedRect(stripRect, radius: 14, fill: CGColor(srgbRed: 0.08, green: 0.09, blue: 0.13, alpha: 0.85), stroke: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22), lineWidth: 1, in: ctx)
    drawText("渐变预设：", at: CGPoint(x: stripRect.minX + 22, y: stripRect.midY - 9), size: 14, weight: .semibold, color: .white, in: ctx)

    let swatches: [[CGColor]] = [
        [CGColor(srgbRed: 0.25, green: 0.44, blue: 0.96, alpha: 1), CGColor(srgbRed: 0.92, green: 0.38, blue: 0.68, alpha: 1)],
        [CGColor(srgbRed: 0.06, green: 0.21, blue: 0.48, alpha: 1), CGColor(srgbRed: 0.17, green: 0.82, blue: 0.84, alpha: 1)],
        [CGColor(srgbRed: 0.99, green: 0.46, blue: 0.34, alpha: 1), CGColor(srgbRed: 0.95, green: 0.32, blue: 0.58, alpha: 1)],
        [CGColor(srgbRed: 0.10, green: 0.72, blue: 0.58, alpha: 1), CGColor(srgbRed: 0.56, green: 0.92, blue: 0.70, alpha: 1)],
        [CGColor(srgbRed: 0.99, green: 0.83, blue: 0.72, alpha: 1), CGColor(srgbRed: 0.80, green: 0.73, blue: 0.98, alpha: 1)],
        [CGColor(srgbRed: 0.09, green: 0.10, blue: 0.15, alpha: 1), CGColor(srgbRed: 0.24, green: 0.26, blue: 0.38, alpha: 1)],
        [CGColor(srgbRed: 0.45, green: 0.42, blue: 0.95, alpha: 1), CGColor(srgbRed: 0.78, green: 0.65, blue: 0.98, alpha: 1)],
        [CGColor(srgbRed: 0.93, green: 0.95, blue: 0.97, alpha: 1), CGColor(srgbRed: 0.84, green: 0.87, blue: 0.92, alpha: 1)]
    ]
    for (i, cols) in swatches.enumerated() {
        let r = CGRect(x: stripRect.minX + 118 + CGFloat(i) * 56, y: stripRect.midY - 15, width: 42, height: 30)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 7, cornerHeight: 7, transform: nil))
        ctx.clip()
        drawGradient(in: ctx, rect: r, colors: cols, start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY))
        ctx.restoreGState()
        drawRoundedRect(r, radius: 7, fill: nil, stroke: i == 0 ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28), lineWidth: i == 0 ? 2.5 : 1, in: ctx)
    }
    drawText("边距 · 圆角 · 阴影", at: CGPoint(x: stripRect.maxX - 165, y: stripRect.midY - 9), size: 13.5, weight: .medium, color: NSColor(white: 0.82, alpha: 1), in: ctx)

    savePNG(ctx.makeImage()!, to: "beautify-showcase.png")
}

// MARK: - 3. 4-Card Feature Overview Showcase
do {
    let w = 1600, h = 880
    let ctx = makeContext(width: w, height: h)
    let full = CGRect(x: 0, y: 0, width: w, height: h)

    drawGradient(in: ctx, rect: full, colors: [
        CGColor(srgbRed: 0.07, green: 0.09, blue: 0.14, alpha: 1),
        CGColor(srgbRed: 0.11, green: 0.14, blue: 0.22, alpha: 1)
    ], start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0))

    drawText("LumiShot v1.1  ·  全能原生效率套件", at: CGPoint(x: 72, y: h - 78), size: 32, weight: .bold, color: .white, in: ctx)
    drawText("免费开源 · 100% 本地离线 · Apple Silicon & Intel 通用", at: CGPoint(x: 74, y: h - 114), size: 16, weight: .medium, color: NSColor(white: 0.68, alpha: 1), in: ctx)

    struct CardSpec {
        let title: String
        let tag: String
        let accent: CGColor
        let bullets: [String]
    }

    let cards: [CardSpec] = [
        CardSpec(
            title: "滚动长截图 + 侧边实时预览",
            tag: "⌥S",
            accent: CGColor(srgbRed: 0.18, green: 0.80, blue: 0.45, alpha: 1),
            bullets: [
                "• 自动识别并跳过固定顶栏与底栏",
                "• 侧边实时拼接缩略图，边滚边看对齐",
                "• 支持手动滚动 & 一键自动滚动",
                "• 滚动过快实时提醒，一键复制/贴图/OCR"
            ]
        ),
        CardSpec(
            title: "屏幕录制（MP4 / GIF + 系统内录）",
            tag: "⌥R",
            accent: CGColor(srgbRed: 0.98, green: 0.28, blue: 0.32, alpha: 1),
            bullets: [
                "• 3-2-1 倒计时，支持区域录屏与全屏录屏",
                "• 原生系统内部声音录制（无需虚拟声卡）",
                "• 可选同步录制麦克风 & 暂停/继续无缝衔接",
                "• 录完右下角可拖拽迷你预览卡，直接拖进微信/飞书"
            ]
        ),
        CardSpec(
            title: "桌面置顶贴图 + 离线 OCR / 二维码",
            tag: "⌥O / ⌥V",
            accent: CGColor(srgbRed: 1.0, green: 0.62, blue: 0.14, alpha: 1),
            bullets: [
                "• 悬浮置顶显示，跨桌面空间不丢失",
                "• 滚轮缩放，⌥ + 滚轮调节窗口透明度",
                "• 苹果原生 Vision 高精度中英文离线 OCR",
                "• 二维码一键解析，识别网址直接浏览器打开"
            ]
        ),
        CardSpec(
            title: "标注二次编辑 + 历史记录 + 开机自启",
            tag: "⌥A",
            accent: CGColor(srgbRed: 0.20, green: 0.62, blue: 1.0, alpha: 1),
            bullets: [
                "• 点击已有标注随时拖动、改色、删改文字",
                "• 马赛克 + 高斯模糊双隐私打码 & 底色文字标签",
                "• 自动保存最近 20 条截图历史，不怕剪贴板覆盖",
                "• 支持登录自启 & 菜单栏一键检查 GitHub 新版本"
            ]
        )
    ]

    let cardW: CGFloat = 710
    let cardH: CGFloat = 330
    let gapX: CGFloat = 36
    let gapY: CGFloat = 32
    let startX: CGFloat = 72
    let topY: CGFloat = CGFloat(h) - 150 - cardH

    for (i, card) in cards.enumerated() {
        let col = i % 2
        let row = i / 2
        let r = CGRect(
            x: startX + CGFloat(col) * (cardW + gapX),
            y: topY - CGFloat(row) * (cardH + gapY),
            width: cardW,
            height: cardH
        )
        drawRoundedRect(r, radius: 18, fill: CGColor(srgbRed: 0.14, green: 0.17, blue: 0.24, alpha: 0.92), stroke: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12), lineWidth: 1.2, in: ctx)

        // Top accent bar
        drawRoundedRect(CGRect(x: r.minX + 26, y: r.maxY - 22, width: 64, height: 6), radius: 3, fill: card.accent, in: ctx)

        // Shortcut pill
        drawRoundedRect(CGRect(x: r.maxX - 110, y: r.maxY - 56, width: 84, height: 30), radius: 8, fill: card.accent.copy(alpha: 0.22), stroke: card.accent, lineWidth: 1.2, in: ctx)
        drawText(card.tag, at: CGPoint(x: r.maxX - 96, y: r.maxY - 49), size: 14, weight: .bold, color: .white, mono: true, in: ctx)

        // Title
        drawText(card.title, at: CGPoint(x: r.minX + 26, y: r.maxY - 68), size: 22, weight: .bold, color: .white, in: ctx)

        // Bullets
        for (bi, b) in card.bullets.enumerated() {
            drawText(b, at: CGPoint(x: r.minX + 28, y: r.maxY - 122 - CGFloat(bi) * 44), size: 16.5, weight: .regular, color: NSColor(white: 0.86, alpha: 1), in: ctx)
        }
    }

    savePNG(ctx.makeImage()!, to: "workflow-showcase.png")
}
