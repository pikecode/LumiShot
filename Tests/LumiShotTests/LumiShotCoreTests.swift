import Foundation
import CoreGraphics
import LumiShotCore

var passedCount = 0
var failedCount = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if condition() {
        passedCount += 1
        print("  [PASS] \(message)")
    } else {
        failedCount += 1
        print("  [FAIL] \(message)")
    }
}

func cgImageFromRGBA(_ bytes: [UInt8], width: Int, height: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let data = Data(bytes)
    let provider = CGDataProvider(data: data as CFData)!
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: cs,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )!
}

func makeSyntheticImage(width: Int, height: Int, yOffset: Int) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        let docY = y + yOffset
        let blockId = docY / 28
        let inBlockY = docY % 28
        for x in 0..<width {
            let idx = (y * width + x) * 4
            let hash = ((blockId &* 2654435761) ^ ((x / 12) &* 40503)) & 0xFF
            let isTextBand = (inBlockY >= 6 && inBlockY <= 20) && (x >= 16 && x < width - 16)
            if isTextBand && (hash % 3 != 0) {
                bytes[idx]     = UInt8((hash &* 3) & 0xFF)
                bytes[idx + 1] = UInt8(((docY * 5 + x * 2) % 210) + 20)
                bytes[idx + 2] = UInt8(((blockId * 47 + x) % 220) + 15)
                bytes[idx + 3] = 255
            } else {
                bytes[idx]     = 248
                bytes[idx + 1] = 249
                bytes[idx + 2] = 252
                bytes[idx + 3] = 255
            }
        }
    }
    return cgImageFromRGBA(bytes, width: width, height: height)
}

func makeSyntheticImageWithStickyBars(
    width: Int,
    viewportHeight: Int,
    headerHeight: Int,
    footerHeight: Int,
    bodyYOffset: Int
) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * viewportHeight * 4)
    for y in 0..<viewportHeight {
        for x in 0..<width {
            let idx = (y * width + x) * 4
            if y < headerHeight {
                bytes[idx] = 35; bytes[idx + 1] = 42; bytes[idx + 2] = 56; bytes[idx + 3] = 255
            } else if y >= viewportHeight - footerHeight {
                bytes[idx] = 230; bytes[idx + 1] = 234; bytes[idx + 2] = 240; bytes[idx + 3] = 255
            } else {
                let docY = (y - headerHeight) + bodyYOffset
                let blockId = docY / 24
                let inBlockY = docY % 24
                let hash = ((blockId &* 1103515245) ^ ((x / 10) &* 12345)) & 0xFF
                if inBlockY >= 5 && inBlockY <= 17 && x >= 14 && x < width - 14 && (hash % 3 != 0) {
                    bytes[idx]     = UInt8((hash &* 7) & 0xFF)
                    bytes[idx + 1] = UInt8(((docY * 3 + x) % 200) + 20)
                    bytes[idx + 2] = UInt8(((blockId * 61) % 200) + 30)
                    bytes[idx + 3] = 255
                } else {
                    bytes[idx] = 250; bytes[idx + 1] = 250; bytes[idx + 2] = 252; bytes[idx + 3] = 255
                }
            }
        }
    }
    return cgImageFromRGBA(bytes, width: width, height: viewportHeight)
}

@main
enum LumiShotSelfTestMain {
    static func main() {
        runAllTests()
    }
}

func runAllTests() {
print("Running LumiShotCore Self-Test Suite...")

// 1. Default Capture Shortcut (Option + A)
do {
    let suiteName = "com.lumishot.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = AppSettingsStore(defaults: defaults)
    let combo = store.combo(for: .capture)
    expect(combo?.keyCode == 0x00, "Default capture keyCode is ANSI A (0x00)")
    expect(combo?.carbonModifiers == CarbonModifierMask.option, "Default capture modifier is Option")
    expect(combo?.displayString == "⌥A", "Default capture display string is ⌥A")

    // Persistence & conflict resolution
    let custom = KeyCombo(keyCode: 0x15, carbonModifiers: CarbonModifierMask.command | CarbonModifierMask.shift)
    expect(custom.displayString == "⇧⌘4", "Custom combo formats as ⇧⌘4")
    store.setCombo(custom, for: .capture)
    store.setCombo(custom, for: .scrollingCapture)
    expect(store.combo(for: .capture) == nil, "Conflicting shortcut cleared from previous action")
    let reloaded = AppSettingsStore(defaults: defaults)
    expect(reloaded.combo(for: .scrollingCapture) == custom, "Custom shortcut persists across reload")
}

// 2. Annotation Rendering + Mosaic + Gaussian Blur + HitTest + Translate
do {
    let base = makeSyntheticImage(width: 240, height: 150, yOffset: 0)
    var arrow = AnnotationItem(tool: .arrow, startPoint: CGPoint(x: 20, y: 20), endPoint: CGPoint(x: 140, y: 100), lineWidth: 4, color: .blue)
    expect(AnnotationRenderer.hitTest(point: CGPoint(x: 80, y: 60), item: arrow), "HitTest detects point on arrow shaft")
    expect(!AnnotationRenderer.hitTest(point: CGPoint(x: 200, y: 20), item: arrow), "HitTest rejects distant point from arrow")
    arrow.translate(dx: 15, dy: -10)
    expect(arrow.startPoint == CGPoint(x: 35, y: 10) && arrow.endPoint == CGPoint(x: 155, y: 90), "Annotation translate shifts start/end accurately")

    let textBadge = AnnotationItem(tool: .text, startPoint: CGPoint(x: 40, y: 50), text: "LumiShot", fontSize: 18, color: .red, hasTextBackground: true)
    expect(AnnotationRenderer.hitTest(point: CGPoint(x: 60, y: 58), item: textBadge), "HitTest detects point inside text badge")

    let items: [AnnotationItem] = [
        AnnotationItem(tool: .rectangle, startPoint: CGPoint(x: 10, y: 10), endPoint: CGPoint(x: 90, y: 60), lineWidth: 3, color: .red),
        arrow,
        AnnotationItem(tool: .counter, startPoint: CGPoint(x: 150, y: 40), color: .green, counterNumber: 1),
        AnnotationItem(tool: .mosaic, points: [CGPoint(x: 30, y: 80), CGPoint(x: 120, y: 80)], lineWidth: 4),
        AnnotationItem(tool: .blur, points: [CGPoint(x: 40, y: 110), CGPoint(x: 180, y: 110)], lineWidth: 5),
        textBadge
    ]
    let blurred = AnnotationRenderer.makeBlurredImage(from: base, radius: 12)
    expect(blurred != nil && blurred?.width == 240 && blurred?.height == 150, "Gaussian blur generates exact same dimensions")

    let rendered = AnnotationRenderer.renderFinalImage(baseImage: base, selectionSize: CGSize(width: 240, height: 150), annotations: items)
    expect(rendered != nil && rendered?.width == 240 && rendered?.height == 150, "Annotation + mosaic + blur + text badge renders exact output size")

    // Handle hit-test & endpoint resizing + rectangular blur mask
    let arrowHandle = AnnotationRenderer.hitTestHandle(point: arrow.endPoint, item: arrow)
    expect(arrowHandle == .end, "Arrow endpoint handle detected accurately")
    AnnotationRenderer.applyHandleDrag(item: &arrow, handle: .end, to: CGPoint(x: 190, y: 120))
    expect(arrow.endPoint == CGPoint(x: 190, y: 120), "Arrow endpoint drag updates endPoint")

    var rectBlur = AnnotationItem(tool: .blur, startPoint: CGPoint(x: 20, y: 20), endPoint: CGPoint(x: 100, y: 80), isRectangularMask: true)
    expect(AnnotationRenderer.handles(for: rectBlur).count == 4, "Rectangular blur mask exposes 4 corner handles")
    expect(AnnotationRenderer.hitTest(point: CGPoint(x: 50, y: 50), item: rectBlur), "HitTest detects interior of rectangular mask")
    AnnotationRenderer.applyHandleDrag(item: &rectBlur, handle: .topRight, to: CGPoint(x: 150, y: 110))
    expect(rectBlur.endPoint == CGPoint(x: 150, y: 110), "Corner handle drag resizes rectangular mask")

    // Shift-constrained shapes (1:1 square & 45-degree arrow snap)
    let sqEnd = AnnotationRenderer.constrainedEndPoint(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 90, y: 40), tool: .rectangle)
    expect(abs((sqEnd.x - 10) - (sqEnd.y - 10)) < 0.01 && abs(sqEnd.x - 90) < 0.01, "Shift-constrained rectangle snaps to 1:1 square")
    let arrowSnap = AnnotationRenderer.constrainedEndPoint(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 10), tool: .arrow)
    expect(abs(arrowSnap.y) < 0.01 && arrowSnap.x > 99, "Shift-constrained arrow snaps near-horizontal to 0 degrees")

    // Multiline text bounding box & rendering
    let multiline = AnnotationItem(tool: .text, startPoint: CGPoint(x: 20, y: 30), text: "Line 1\nLine 2\nLine 3", fontSize: 16, color: .blue, hasTextBackground: true)
    let singleLine = AnnotationItem(tool: .text, startPoint: CGPoint(x: 20, y: 30), text: "Line 1", fontSize: 16, color: .blue, hasTextBackground: true)
    expect(AnnotationRenderer.boundingRect(of: multiline).height > AnnotationRenderer.boundingRect(of: singleLine).height * 2.0, "Multiline text expands bounding box vertically")
    let mlRendered = AnnotationRenderer.renderFinalImage(baseImage: base, selectionSize: CGSize(width: 240, height: 150), annotations: [multiline])
    expect(mlRendered != nil && mlRendered?.width == 240, "Multiline text renders cleanly")

    // Snapshot-based AnnotationHistory (add, mutate, delete, undo delete, redo delete)
    var hist = AnnotationHistory()
    let a1 = AnnotationItem(tool: .rectangle, startPoint: CGPoint(x: 10, y: 10), endPoint: CGPoint(x: 50, y: 50), color: .red)
    let a2 = AnnotationItem(tool: .counter, startPoint: CGPoint(x: 80, y: 80), color: .blue, counterNumber: 1)
    hist.append(a1)
    hist.append(a2)
    expect(hist.items.count == 2 && hist.nextCounterNumber == 2, "AnnotationHistory appends items and tracks next counter")
    hist.mutate(id: a1.id) { $0.color = .green }
    expect(hist.items.first?.color == .green, "AnnotationHistory mutates item color")
    hist.remove(id: a1.id)
    expect(hist.items.count == 1 && hist.items.first?.id == a2.id, "AnnotationHistory removes specific item")
    expect(hist.undo() && hist.items.count == 2 && hist.items.first?.color == .green, "Undo restores deleted item with mutated color")
    expect(hist.undo() && hist.items.first?.color == .red, "Second undo reverts color mutation")
    expect(hist.redo() && hist.items.first?.color == .green, "Redo reapplies color mutation")
    expect(hist.redo() && hist.items.count == 1, "Second redo reapplies deletion")
}

// 2b. Vertical Image Cropper + GIF Writer
do {
    let tall = makeSyntheticImage(width: 200, height: 400, yOffset: 0)
    let trimmed = ImageCropper.cropVertical(image: tall, trimTopRatio: 0.1, trimBottomRatio: 0.15)
    expect(trimmed != nil && trimmed?.width == 200 && trimmed?.height == 300, "Vertical cropper trims 10% top and 15% bottom to exact 300px height")

    let tmpGIF = FileManager.default.temporaryDirectory.appendingPathComponent("lumishot_test_\(UUID().uuidString).gif")
    defer { try? FileManager.default.removeItem(at: tmpGIF) }
    let f1 = makeSyntheticImage(width: 100, height: 80, yOffset: 0)
    let f2 = makeSyntheticImage(width: 100, height: 80, yOffset: 40)
    let gifOK = VideoToGIFConverter.writeGIF(frames: [f1, f2], fps: 8, to: tmpGIF)
    let gifSize = (try? FileManager.default.attributesOfItem(atPath: tmpGIF.path)[.size] as? Int) ?? 0
    expect(gifOK && gifSize > 100, "GIF writer creates valid animated GIF (\(gifSize) bytes)")

    // Zero-copy CGImagePixelReader: test both RGBA (big-endian) and BGRA (little-endian ScreenCaptureKit)
    let rgbaImg = cgImageFromRGBA([12, 34, 56, 255, 200, 100, 50, 255], width: 2, height: 1)
    let rgbaReader = CGImagePixelReader(cgImage: rgbaImg)
    let p0 = rgbaReader.rgb(atX: 0, y: 0)
    let p1 = rgbaReader.rgb(atX: 1, y: 0)
    expect(p0?.r == 12 && p0?.g == 34 && p0?.b == 56, "Zero-copy PixelReader reads RGBA pixel 0 accurately")
    expect(p1?.r == 200 && p1?.g == 100 && p1?.b == 50, "Zero-copy PixelReader reads RGBA pixel 1 accurately")

    // BGRA little-endian (memory order B,G,R,A for R=210, G=90, B=45)
    let bgraBytes: [UInt8] = [45, 90, 210, 255]
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let bgraData = Data(bgraBytes)
    let bgraProvider = CGDataProvider(data: bgraData as CFData)!
    let bgraImg = CGImage(
        width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
        space: cs,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
        provider: bgraProvider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
    let bgraReader = CGImagePixelReader(cgImage: bgraImg)
    let bp = bgraReader.rgb(atX: 0, y: 0)
    expect(bp?.r == 210 && bp?.g == 90 && bp?.b == 45, "Zero-copy PixelReader reads ScreenCaptureKit BGRA little-endian accurately")
}

// 3. One-Click Beautify Renderer
do {
    let base = makeSyntheticImage(width: 300, height: 200, yOffset: 0)
    let cfg = BeautifyConfig(preset: BeautifyGradientPreset.presets[0], padding: 48, cornerRadius: 16, shadowIntensity: 0.7, showWindowChrome: true, darkWindowChrome: true)
    let out = BeautifyRenderer.render(image: base, config: cfg)
    expect(out != nil && (out?.width ?? 0) > 300 && (out?.height ?? 0) > 200, "Beautify renderer expands canvas with gradient, padding and window chrome")
}

// 4. Semantic Version Comparator, Trusted Release URL & Bilingual L10n
do {
    expect(SemanticVersionComparator.isNewer(remote: "v1.1.0", than: "1.0.0"), "v1.1.0 is newer than 1.0.0")
    expect(SemanticVersionComparator.isNewer(remote: "1.10.0", than: "1.2.9"), "1.10.0 is newer than 1.2.9")
    expect(!SemanticVersionComparator.isNewer(remote: "v1.1.0", than: "1.1.0"), "v1.1.0 is not newer than 1.1.0")
    expect(!SemanticVersionComparator.isNewer(remote: "v1.0.9", than: "1.1.0"), "v1.0.9 is not newer than 1.1.0")

    expect(SemanticVersionComparator.isTrustedReleaseURL(URL(string: "https://github.com/pikecode/LumiShot/releases")!), "HTTPS GitHub release URL is trusted")
    expect(SemanticVersionComparator.isTrustedReleaseURL(URL(string: "https://objects.githubusercontent.com/file.dmg")!), "HTTPS GitHub CDN URL is trusted")
    expect(!SemanticVersionComparator.isTrustedReleaseURL(URL(string: "http://github.com/pikecode/LumiShot")!), "Non-HTTPS URL is rejected")
    expect(!SemanticVersionComparator.isTrustedReleaseURL(URL(string: "https://evil.example.com/LumiShot.dmg")!), "Untrusted host URL is rejected")

    let savedLang = L10n.currentLanguage
    defer { L10n.currentLanguage = savedLang }
    L10n.currentLanguage = .zhHans
    expect(L10n.tr("设置", "Settings") == "设置", "L10n returns Chinese when zhHans selected")
    L10n.currentLanguage = .en
    expect(L10n.tr("设置", "Settings") == "Settings", "L10n returns English when en selected")
}

// 5. Scrolling Stitcher (Standard Document + Thumbnail)
do {
    let stitcher = ImageStitcher()
    let offsets = [0, 150, 320, 500]
    for (idx, off) in offsets.enumerated() {
        let frame = makeSyntheticImage(width: 240, height: 300, yOffset: off)
        let update = stitcher.appendFrame(frame)
        expect(!update.wasDuplicate && !update.matchFailed, "Scroll frame \(idx) accepted (delta=\(update.appendedPixels))")
        if idx > 0 {
            let expected = off - offsets[idx - 1]
            expect(abs(update.appendedPixels - expected) <= 2, "Frame \(idx) shift \(update.appendedPixels) matches expected \(expected)")
        }
    }
    let dup = stitcher.appendFrame(makeSyntheticImage(width: 240, height: 300, yOffset: 500))
    expect(dup.wasDuplicate && dup.appendedPixels == 0, "Duplicate static frame skipped")

    let finalImg = stitcher.makeStitchedImage()
    expect(finalImg != nil && abs((finalImg?.height ?? 0) - 800) <= 4, "Final stitched height \(finalImg?.height ?? 0) matches expected 800")

    let thumb = stitcher.makePreviewThumbnail(maxWidth: 120)
    expect(thumb != nil && (thumb?.width ?? 0) == 120, "Live sidebar preview thumbnail downscales cleanly to 120px width")
}

// 6. Scrolling Stitcher with Sticky Header & Sticky Footer
do {
    let stitcher = ImageStitcher()
    for off in [0, 140, 290] {
        let frame = makeSyntheticImageWithStickyBars(width: 240, viewportHeight: 320, headerHeight: 36, footerHeight: 32, bodyYOffset: off)
        stitcher.appendFrame(frame)
    }
    let finalImg = stitcher.makeStitchedImage()
    let expectedH = 320 + 290 // 610
    expect(finalImg != nil && abs((finalImg?.height ?? 0) - expectedH) <= 6, "Sticky-bar stitched height \(finalImg?.height ?? 0) matches expected \(expectedH)")
}

// 7. Scrolling Stitcher Thread Safety (Concurrent append + thumbnail + read)
do {
    let stitcher = ImageStitcher()
    let group = DispatchGroup()
    let frames = [0, 120, 240, 360].map { makeSyntheticImage(width: 200, height: 260, yOffset: $0) }
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        for f in frames {
            stitcher.appendFrame(f)
        }
        group.leave()
    }
    group.enter()
    DispatchQueue.global(qos: .utility).async {
        for _ in 0..<20 {
            _ = stitcher.currentSize
            _ = stitcher.makePreviewThumbnail(maxWidth: 120)
        }
        group.leave()
    }
    group.wait()
    let img = stitcher.makeStitchedImage()
    expect(img != nil && (img?.height ?? 0) >= 260, "Thread-safe ImageStitcher survives concurrent reads/writes cleanly")
    stitcher.reset()
    expect(stitcher.currentSize == .zero && stitcher.acceptedFrameCount == 0, "ImageStitcher reset clears state cleanly")
}

print("\nSummary: \(passedCount) passed, \(failedCount) failed.")
exit(failedCount == 0 ? 0 : 1)
}
