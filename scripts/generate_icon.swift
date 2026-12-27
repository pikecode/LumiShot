#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.iconset_dir>\n", stderr)
    exit(1)
}

let iconsetDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> CGImage? {
    let s = CGFloat(size)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil, width: size, height: size,
        bitsPerComponent: 8, bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS squircle-like rounded background
    let inset = s * 0.08
    let bgRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = bgRect.width * 0.225
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    // Deep indigo -> vibrant cyan-blue gradient
    let colors = [
        CGColor(srgbRed: 0.08, green: 0.14, blue: 0.36, alpha: 1.0),
        CGColor(srgbRed: 0.12, green: 0.44, blue: 0.88, alpha: 1.0),
        CGColor(srgbRed: 0.16, green: 0.78, blue: 0.86, alpha: 1.0)
    ] as CFArray
    let locs: [CGFloat] = [0.0, 0.58, 1.0]
    if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: locs) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: bgRect.minX, y: bgRect.minY),
            end: CGPoint(x: bgRect.maxX, y: bgRect.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle glass rim
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28))
    ctx.setLineWidth(max(1.0, s * 0.014))
    ctx.addPath(bgPath)
    ctx.strokePath()

    // Viewfinder corner brackets (white)
    let vfInset = s * 0.255
    let vfRect = CGRect(x: vfInset, y: vfInset, width: s - vfInset * 2, height: s - vfInset * 2)
    let arm = vfRect.width * 0.25
    let strokeW = max(1.5, s * 0.055)

    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.96))
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Bottom-left
    ctx.move(to: CGPoint(x: vfRect.minX, y: vfRect.minY + arm))
    ctx.addLine(to: CGPoint(x: vfRect.minX, y: vfRect.minY))
    ctx.addLine(to: CGPoint(x: vfRect.minX + arm, y: vfRect.minY))
    // Bottom-right
    ctx.move(to: CGPoint(x: vfRect.maxX - arm, y: vfRect.minY))
    ctx.addLine(to: CGPoint(x: vfRect.maxX, y: vfRect.minY))
    ctx.addLine(to: CGPoint(x: vfRect.maxX, y: vfRect.minY + arm))
    // Top-right
    ctx.move(to: CGPoint(x: vfRect.maxX, y: vfRect.maxY - arm))
    ctx.addLine(to: CGPoint(x: vfRect.maxX, y: vfRect.maxY))
    ctx.addLine(to: CGPoint(x: vfRect.maxX - arm, y: vfRect.maxY))
    // Top-left
    ctx.move(to: CGPoint(x: vfRect.minX + arm, y: vfRect.maxY))
    ctx.addLine(to: CGPoint(x: vfRect.minX, y: vfRect.maxY))
    ctx.addLine(to: CGPoint(x: vfRect.minX, y: vfRect.maxY - arm))
    ctx.strokePath()

    // Center glowing lens ring + aperture dot
    let center = CGPoint(x: s / 2, y: s / 2)
    let outerR = s * 0.14
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
    ctx.setLineWidth(max(1.2, s * 0.036))
    ctx.strokeEllipse(in: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))

    let innerR = s * 0.055
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.36, blue: 0.36, alpha: 1.0))
    ctx.fillEllipse(in: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2))

    return ctx.makeImage()
}

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, name) in specs {
    guard let img = renderIcon(size: px) else { continue }
    let outURL = iconsetDir.appendingPathComponent(name)
    guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else { continue }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}
print("Generated iconset in \(iconsetDir.path)")
