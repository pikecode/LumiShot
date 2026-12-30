import Foundation
import CoreGraphics

/// Preset gradient backgrounds and options for one-click screenshot beautification.
public struct BeautifyGradientPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let startColor: RGBAColor
    public let midColor: RGBAColor?
    public let endColor: RGBAColor

    public init(id: String, name: String, startColor: RGBAColor, midColor: RGBAColor? = nil, endColor: RGBAColor) {
        self.id = id
        self.name = name
        self.startColor = startColor
        self.midColor = midColor
        self.endColor = endColor
    }

    public static let presets: [BeautifyGradientPreset] = [
        BeautifyGradientPreset(
            id: "aurora", name: "极光蓝紫",
            startColor: RGBAColor(r: 0.25, g: 0.44, b: 0.96),
            midColor:   RGBAColor(r: 0.56, g: 0.34, b: 0.94),
            endColor:   RGBAColor(r: 0.92, g: 0.38, b: 0.68)
        ),
        BeautifyGradientPreset(
            id: "ocean", name: "深海青蓝",
            startColor: RGBAColor(r: 0.06, g: 0.21, b: 0.48),
            midColor:   RGBAColor(r: 0.09, g: 0.52, b: 0.80),
            endColor:   RGBAColor(r: 0.17, g: 0.82, b: 0.84)
        ),
        BeautifyGradientPreset(
            id: "sunset", name: "日落珊瑚",
            startColor: RGBAColor(r: 0.99, g: 0.46, b: 0.34),
            midColor:   RGBAColor(r: 0.97, g: 0.65, b: 0.32),
            endColor:   RGBAColor(r: 0.95, g: 0.32, b: 0.58)
        ),
        BeautifyGradientPreset(
            id: "mint", name: "青柠薄荷",
            startColor: RGBAColor(r: 0.10, g: 0.72, b: 0.58),
            midColor:   RGBAColor(r: 0.24, g: 0.83, b: 0.72),
            endColor:   RGBAColor(r: 0.56, g: 0.92, b: 0.70)
        ),
        BeautifyGradientPreset(
            id: "peach", name: "柔雾暖杏",
            startColor: RGBAColor(r: 0.99, g: 0.83, b: 0.72),
            midColor:   RGBAColor(r: 0.97, g: 0.71, b: 0.76),
            endColor:   RGBAColor(r: 0.80, g: 0.73, b: 0.98)
        ),
        BeautifyGradientPreset(
            id: "obsidian", name: "暗夜曜石",
            startColor: RGBAColor(r: 0.09, g: 0.10, b: 0.15),
            midColor:   RGBAColor(r: 0.16, g: 0.19, b: 0.27),
            endColor:   RGBAColor(r: 0.24, g: 0.26, b: 0.38)
        ),
        BeautifyGradientPreset(
            id: "lavender", name: "薰衣草雾",
            startColor: RGBAColor(r: 0.45, g: 0.42, b: 0.95),
            endColor:   RGBAColor(r: 0.78, g: 0.65, b: 0.98)
        ),
        BeautifyGradientPreset(
            id: "clean", name: "极简浅灰",
            startColor: RGBAColor(r: 0.93, g: 0.95, b: 0.97),
            endColor:   RGBAColor(r: 0.84, g: 0.87, b: 0.92)
        )
    ]
}

public struct BeautifyConfig: Equatable, Sendable {
    public var preset: BeautifyGradientPreset
    public var padding: CGFloat
    public var cornerRadius: CGFloat
    public var shadowIntensity: CGFloat // 0.0 ... 1.0
    public var showWindowChrome: Bool
    public var darkWindowChrome: Bool

    public init(
        preset: BeautifyGradientPreset = BeautifyGradientPreset.presets[0],
        padding: CGFloat = 64,
        cornerRadius: CGFloat = 18,
        shadowIntensity: CGFloat = 0.65,
        showWindowChrome: Bool = true,
        darkWindowChrome: Bool = true
    ) {
        self.preset = preset
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadowIntensity = shadowIntensity
        self.showWindowChrome = showWindowChrome
        self.darkWindowChrome = darkWindowChrome
    }
}

public enum BeautifyRenderer {
    /// Computes the exact exported pixel dimensions for `imageWidth` x `imageHeight` with `config`.
    public static func outputPixelSize(imageWidth: Int, imageHeight: Int, config: BeautifyConfig) -> (width: Int, height: Int) {
        let imgW = CGFloat(imageWidth)
        let imgH = CGFloat(imageHeight)
        guard imgW > 0, imgH > 0 else { return (0, 0) }
        let scale = max(1.0, min(2.5, max(imgW, imgH) / 900.0))
        let pad = (config.padding * scale).rounded()
        let chromeH: CGFloat = config.showWindowChrome ? (32.0 * scale).rounded() : 0
        let outW = Int((imgW + pad * 2).rounded())
        let outH = Int((imgH + chromeH + pad * 2).rounded())
        return (outW, outH)
    }

    /// Renders a screenshot onto a stylish gradient canvas with rounded corners, soft drop shadow,
    /// and optional macOS traffic-light window header.
    public static func render(image: CGImage, config: BeautifyConfig) -> CGImage? {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        guard imgW > 0, imgH > 0 else { return nil }

        // Scale visual metrics proportionally if image is very large (Retina)
        let scale = max(1.0, min(2.5, max(imgW, imgH) / 900.0))
        let pad = (config.padding * scale).rounded()
        let chromeH: CGFloat = config.showWindowChrome ? (32.0 * scale).rounded() : 0

        let cardW = imgW
        let cardH = imgH + chromeH
        let corner = min((config.cornerRadius * scale).rounded(), floor(min(cardW, cardH) / 2.0))
        let outW = Int((cardW + pad * 2).rounded())
        let outH = Int((cardH + pad * 2).rounded())

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        let fullRect = CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH))

        // 1. Draw diagonal gradient background
        var cgColors: [CGColor] = [config.preset.startColor.cgColor]
        var locs: [CGFloat] = [0.0]
        if let mid = config.preset.midColor {
            cgColors.append(mid.cgColor)
            locs.append(0.52)
        }
        cgColors.append(config.preset.endColor.cgColor)
        locs.append(1.0)

        if let gradient = CGGradient(colorsSpace: cs, colors: cgColors as CFArray, locations: locs) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: fullRect.maxY),
                end: CGPoint(x: fullRect.maxX, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // 2. Draw card drop shadow
        let cardRect = CGRect(x: pad, y: pad, width: cardW, height: cardH)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

        if config.shadowIntensity > 0.01 {
            ctx.saveGState()
            let blur = (28.0 + 36.0 * config.shadowIntensity) * scale
            let offsetY = -(10.0 + 14.0 * config.shadowIntensity) * scale
            let shadowAlpha = 0.22 + 0.36 * config.shadowIntensity
            ctx.setShadow(
                offset: CGSize(width: 0, height: offsetY),
                blur: blur,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: shadowAlpha)
            )
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
            ctx.addPath(cardPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // 3. Clip to rounded card & render content
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        // Draw screenshot in bottom part of card
        let imgRect = CGRect(x: cardRect.minX, y: cardRect.minY, width: imgW, height: imgH)
        ctx.draw(image, in: imgRect)

        // Optional macOS window chrome header at top of card
        if config.showWindowChrome && chromeH > 0 {
            let barRect = CGRect(x: cardRect.minX, y: cardRect.maxY - chromeH, width: cardW, height: chromeH)
            let barBG = config.darkWindowChrome
                ? CGColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 1.0)
                : CGColor(srgbRed: 0.94, green: 0.94, blue: 0.96, alpha: 1.0)
            ctx.setFillColor(barBG)
            ctx.fill(barRect)

            // Subtle hairline divider
            let sepColor = config.darkWindowChrome
                ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08)
                : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.08)
            ctx.setFillColor(sepColor)
            ctx.fill(CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width, height: max(1, scale)))

            // Traffic light dots (red, yellow, green)
            let dotR = 5.5 * scale
            let dotY = barRect.midY
            let startX = barRect.minX + 16.0 * scale
            let spacing = 19.0 * scale
            let dotColors: [CGColor] = [
                CGColor(srgbRed: 1.00, green: 0.37, blue: 0.34, alpha: 1),
                CGColor(srgbRed: 1.00, green: 0.74, blue: 0.18, alpha: 1),
                CGColor(srgbRed: 0.15, green: 0.79, blue: 0.25, alpha: 1)
            ]
            for (i, c) in dotColors.enumerated() {
                let cx = startX + CGFloat(i) * spacing
                ctx.setFillColor(c)
                ctx.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
            }
        }

        ctx.restoreGState()

        // 4. Crisp subtle highlight border around card
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.25))
        ctx.setLineWidth(max(1.0, 1.2 * scale))
        ctx.addPath(cardPath)
        ctx.strokePath()
        ctx.restoreGState()

        return ctx.makeImage()
    }
}
