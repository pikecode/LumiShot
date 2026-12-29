import Foundation
import CoreGraphics
import CoreMedia
import ImageIO
import UniformTypeIdentifiers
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

expect(!VideoSaveFormat.gif.supportsMicrophone, "GIF 不请求麦克风权限")
if #available(macOS 15.0, *) {
    expect(VideoSaveFormat.mp4.supportsMicrophone, "macOS 15 及以上支持 MP4 麦克风录制")
} else {
    expect(!VideoSaveFormat.mp4.supportsMicrophone, "macOS 14 禁用麦克风采集")
}

// 同秒并发保存不得覆盖旧文件，也不能残留中间文件。
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let target = dir.appendingPathComponent("截图.png")
    let first = try CaptureOutput.write(Data([255]), to: target)
    expect(first == target, "无冲突时使用首选文件名")
    DispatchQueue.concurrentPerform(iterations: 100) { i in
        _ = try? CaptureOutput.write(Data([UInt8(i)]), to: target)
    }
    let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    let contents = try files.map { try Data(contentsOf: $0) }
    let expected = Set((0..<100).map { Data([UInt8($0)]) } + [Data([255])])
    expect(files.count == 101 && Set(contents) == expected, "100 次并发保存均完成且内容独立")
    expect((try? Data(contentsOf: target)) == Data([255]), "已有同名文件保持不变")
    expect(files.contains { $0.lastPathComponent == "截图_100.png" }, "同名输出保留扩展名并递增编号")
    let invalid = target.appendingPathComponent("不可写.png")
    expect((try? CaptureOutput.write(Data([1]), to: invalid)) == nil, "目录不可用时返回保存失败")
} catch {
    expect(false, "并发保存测试异常 \(error)")
}

// 1. Default Capture Shortcut (Option + A)
do {
    let suiteName = "com.lumishot.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = AppSettingsStore(defaults: defaults)
    expect(store.showCapturePreview, "截图预览默认开启")
    store.showCapturePreview = false
    expect(!AppSettingsStore(defaults: defaults).showCapturePreview, "关闭截图预览的偏好在重启后保留")
    expect(store.combo(for: .repeatCapture)?.displayString == "⌥⇧A", "重复选区默认快捷键")
    expect(Set(ShortcutAction.allCases.map(\.hotKeyID)).count == ShortcutAction.allCases.count, "全局快捷键编号互不重复")
    let previousCombo = ShortcutAction.repeatCapture.defaultCombo
    defaults.set(try! JSONEncoder().encode(["capture": previousCombo]), forKey: "lumishot.shortcuts.v1")
    let upgraded = AppSettingsStore(defaults: defaults)
    expect(upgraded.combo(for: .capture) == previousCombo && upgraded.combo(for: .repeatCapture) == nil, "已有自定义快捷键优先于新增默认键")
    store.setCombo(nil, for: .repeatCapture)
    expect(AppSettingsStore(defaults: defaults).combo(for: .repeatCapture) == nil, "清除重复选区快捷键后不重新绑定")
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
    expect(reloaded.combo(for: .capture) == nil, "被移除的冲突快捷键不在重启后恢复")
}

do {
    let size = CGSize(width: 1440, height: 900)
    let region = CaptureRegion(displayID: 7, screenSize: size, rect: CGRect(x: 12, y: 10, width: 360, height: 220))
    expect(region.matches(displayID: 7, screenSize: size), "同一显示器使用本地点坐标恢复选区")
    expect(!region.matches(displayID: 8, screenSize: size), "不在不同显示器恢复选区")
    expect(!region.matches(displayID: 7, screenSize: CGSize(width: 900, height: 1440)), "屏幕旋转后重新框选")
    let invalid = CaptureRegion(displayID: 7, screenSize: size, rect: CGRect(x: -1, y: 0, width: 5, height: 10))
    expect(!invalid.matches(displayID: 7, screenSize: size), "不恢复越界选区")
}

// 在不同像素倍率下，固定宽高和固定比例都以导出像素为准。
do {
    let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let selection = CGRect(x: 1080, y: 720, width: 120, height: 80)
    for scale: CGFloat in [1, 2] {
        let fixed = SelectionSizing.pixels(801, 601).fit(selection, in: bounds, scale: scale)!
        expect(fixed.width * scale == 801 && fixed.height * scale == 601 && bounds.contains(fixed), "固定奇数像素并在屏幕边缘平移，倍率 \(scale)")
        let wide = SelectionSizing.ratio(16, 9).fit(selection, in: bounds, scale: scale)!
        expect(wide.width * 9 == wide.height * 16 && bounds.contains(wide), "横向比例精确，倍率 \(scale)")
        let tall = SelectionSizing.ratio(9, 16).fit(selection, in: bounds, scale: scale)!
        expect(tall.width * 16 == tall.height * 9 && bounds.contains(tall), "竖向比例精确，倍率 \(scale)")
    }
    let center = CGPoint(x: 600, y: 400)
    for dx: CGFloat in [-1, 1] {
        for dy: CGFloat in [-1, 1] {
            let far = CGPoint(x: center.x + dx * 1000, y: center.y + dy * 1000)
            let rect = SelectionSizing.ratio(4, 3).resize(from: center, to: far, in: bounds, scale: 2)!
            expect(rect.width * 3 == rect.height * 4 && bounds.contains(rect) &&
                   (dx > 0 ? rect.minX : rect.maxX) == center.x && (dy > 0 ? rect.minY : rect.maxY) == center.y,
                   "比例缩放保留对角锚点 \(dx), \(dy)")
        }
    }
    expect(SelectionSizing.pixels(1201, 700).fit(selection, in: bounds, scale: 1) == nil, "拒绝超过屏幕像素的宽高")
    expect(SelectionSizing.pixels(0, 100).fit(selection, in: bounds, scale: 2) == nil, "拒绝零宽度")
    expect(SelectionSizing.ratio(0, 1).fit(selection, in: bounds, scale: 2) == nil, "拒绝无效比例")
    expect(SelectionSizing.free.fit(selection, in: bounds, scale: 2) == selection, "解除锁定后保留现有选区")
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

// 效果生成失败时，矩形和画笔都必须盖住原图，遮挡之外保持不变。
do {
    let base = cgImageFromRGBA([UInt8](repeating: 255, count: 64 * 64 * 4), width: 64, height: 64)
    let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
    for tool in [AnnotationTool.mosaic, .blur] {
        for rectangular in [true, false] {
            let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(base, in: bounds)
            let item = AnnotationItem(tool: tool, startPoint: CGPoint(x: 20, y: 20), endPoint: CGPoint(x: 44, y: 44),
                                      points: [CGPoint(x: 20, y: 32), CGPoint(x: 44, y: 32)], isRectangularMask: rectangular)
            AnnotationRenderer.draw(item: item, in: ctx, selectionSize: bounds.size, baseImage: base, mosaicImage: nil)
            let reader = CGImagePixelReader(cgImage: ctx.makeImage()!)
            let inner = reader.rgb(atX: 32, y: 32)!
            let outer = reader.rgb(atX: 0, y: 0)!
            expect(inner == (0, 0, 0) && outer == (255, 255, 255), "\(tool) 缺失时仅遮挡指定范围，矩形模式 \(rectangular)")
        }
    }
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

// 直接读取导出帧的延时，使用合成时钟避免实际等待。
func frameDelays(_ data: NSMutableData) -> [Double] {
    guard let src = CGImageSourceCreateWithData(data, nil) else { return [] }
    return (0..<CGImageSourceGetCount(src)).compactMap { i -> Double? in
        let properties = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        return gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
    }
}

do {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 0, nil)!
    let writer = GIFRecordingWriter(destination: dest, fps: 10)
    let first = makeSyntheticImage(width: 100, height: 80, yOffset: 0)
    let next = makeSyntheticImage(width: 100, height: 80, yOffset: 50)
    writer.append(first, pts: 100, now: 0)
    writer.append(next, pts: 105.25, now: 5.25)
    writer.setPaused(true, now: 7)
    writer.setPaused(false, now: 17)
    writer.append(first, pts: 119, now: 19)
    writer.setPaused(true, now: 23.5)
    expect(writer.finish(now: 30), "动态 GIF 写入完成")
    let delays = frameDelays(data)
    expect(delays == [5.25, 3.75, 4.5], "静止帧、跨暂停帧和暂停时结束的末帧时长正确")
    expect(delays.reduce(0, +) == 13.5, "GIF 播放总时长不含暂停时间")
}

do {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 0, nil)!
    let writer = GIFRecordingWriter(destination: dest, fps: 10)
    let frame = makeSyntheticImage(width: 64, height: 48, yOffset: 0)
    writer.append(frame, pts: .nan, now: 1)
    writer.setPaused(true, now: 4)
    writer.setPaused(false, now: 14)
    expect(writer.finish(now: 711) && writer.frameCount == 2, "超长末帧拆分为可编码的帧")
    let duration = frameDelays(data).reduce(0, +)
    expect(abs(duration - 700) < 0.02, "恢复后无新画面时保留末帧有效时长")
}

do {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 0, nil)!
    let writer = GIFRecordingWriter(destination: dest, fps: 12)
    let frame = makeSyntheticImage(width: 32, height: 32, yOffset: 0)
    for i in 0..<365 {
        writer.append(frame, pts: Double(i) / 12, now: Double(i) / 12)
    }
    expect(writer.isFull && writer.finish(now: 31) && writer.frameCount == 360, "帧数达到上限后不再追加帧")
    expect(abs(frameDelays(data).reduce(0, +) - 30) < 0.01, "12 帧每秒下连续写入 360 帧，累计误差不超过 0.01 秒")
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

// 长截图达到上限后保留最后一个完整画面。
do {
    let first = makeSyntheticImage(width: 240, height: 300, yOffset: 0)
    let next = makeSyntheticImage(width: 240, height: 300, yOffset: 150)
    let stitcher = ImageStitcher(maxTotalHeight: 400)
    stitcher.appendFrame(first)
    let duplicate = stitcher.appendFrame(first)
    expect(duplicate.wasDuplicate && !duplicate.heightLimitReached, "普通重复帧不会触发高度上限")
    let overflow = stitcher.appendFrame(next)
    expect(overflow.heightLimitReached && overflow.appendedPixels == 0 && stitcher.makeStitchedImage()?.height == 300, "超限时保留已拼接的完整画面")
    let exact = ImageStitcher(maxTotalHeight: 450)
    exact.appendFrame(first)
    let last = exact.appendFrame(next)
    expect(last.heightLimitReached && last.totalHeight == 450 && last.appendedPixels == 150, "刚好达到上限的帧正常写入并提示停止")
    let short = ImageStitcher(maxTotalHeight: 200)
    expect(short.appendFrame(first).heightLimitReached && short.acceptedFrameCount == 0, "首帧超限时拒绝写入")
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

// 8. RecordingTimeline pause/resume on static screen & dual audio alignment
do {
    func t(_ sec: Double) -> CMTime { CMTime(seconds: sec, preferredTimescale: 600) }
    var timeline = RecordingTimeline()

    // Audio before first video frame is ignored
    expect(timeline.nextPTS(for: .systemAudio, samplePTS: t(99.5)) == nil, "Session does not start on system audio")
    expect(timeline.nextPTS(for: .microphone, samplePTS: t(99.8)) == nil, "Session does not start on microphone")

    // First video frame starts session at t=0
    let first = timeline.nextPTS(for: .video, samplePTS: t(100.0))
    expect(first != nil && first!.startsSession && abs(first!.pts.seconds) < 0.0001, "First video frame starts session at 0s")
    timeline.recordAppended(track: .video, adjustedPTS: first!.pts)

    // System audio & mic write cleanly before pause
    let preAudio = timeline.nextPTS(for: .systemAudio, samplePTS: t(105.0))
    expect(preAudio != nil && !preAudio!.startsSession && abs(preAudio!.pts.seconds - 5.0) < 0.001, "Pre-pause system audio at 5.0s")
    timeline.recordAppended(track: .systemAudio, adjustedPTS: preAudio!.pts)

    let preMic = timeline.nextPTS(for: .microphone, samplePTS: t(105.1))
    expect(preMic != nil && abs(preMic!.pts.seconds - 5.1) < 0.001, "Pre-pause mic audio at 5.1s")
    timeline.recordAppended(track: .microphone, adjustedPTS: preMic!.pts)

    // Pause for 10 seconds on a completely static screen (ZERO video frames arrive during pause!)
    timeline.setPaused(true, at: t(105.2))
    expect(timeline.nextPTS(for: .systemAudio, samplePTS: t(108.0)) == nil, "Audio dropped while paused")
    expect(timeline.nextPTS(for: .video, samplePTS: t(110.0)) == nil, "Video dropped while paused")
    timeline.setPaused(false, at: t(115.2))

    // Stale pre-resume buffer is dropped
    expect(timeline.nextPTS(for: .systemAudio, samplePTS: t(115.19)) == nil, "Stale pre-resume audio buffer dropped")

    // Audio resumes immediately WITHOUT waiting for a new .complete video frame, with full 10s pause deducted
    let postAudio = timeline.nextPTS(for: .systemAudio, samplePTS: t(115.25))
    expect(postAudio != nil && abs(postAudio!.pts.seconds - 5.25) < 0.001, "System audio resumes immediately at 5.25s after 10s static pause")
    timeline.recordAppended(track: .systemAudio, adjustedPTS: postAudio!.pts)

    let postMic = timeline.nextPTS(for: .microphone, samplePTS: t(115.26))
    expect(postMic != nil && abs(postMic!.pts.seconds - 5.26) < 0.001, "Mic audio resumes immediately at 5.26s after 10s static pause")
    timeline.recordAppended(track: .microphone, adjustedPTS: postMic!.pts)

    // Video changes 2 seconds later and aligns with audio
    let postVideo = timeline.nextPTS(for: .video, samplePTS: t(117.2))
    expect(postVideo != nil && abs(postVideo!.pts.seconds - 7.2) < 0.001, "Post-pause video aligns at 7.2s")
    timeline.recordAppended(track: .video, adjustedPTS: postVideo!.pts)

    // Strict per-track monotonic guard rejects duplicate/older PTS
    expect(timeline.nextPTS(for: .video, samplePTS: t(117.2)) == nil, "Duplicate video PTS rejected")

    // Second pause/resume cycle accumulates paused duration
    timeline.setPaused(true, at: t(118.0))
    timeline.setPaused(false, at: t(123.0))
    let secondPost = timeline.nextPTS(for: .microphone, samplePTS: t(123.5))
    expect(secondPost != nil && abs(secondPost!.pts.seconds - 8.5) < 0.001, "Multiple pause cycles accumulate 15s total pause")

    // Pause before session starts does not pollute totalPausedDuration
    var fresh = RecordingTimeline()
    fresh.setPaused(true, at: t(10.0))
    fresh.setPaused(false, at: t(20.0))
    let freshStart = fresh.nextPTS(for: .video, samplePTS: t(25.0))
    expect(freshStart != nil && abs(freshStart!.pts.seconds) < 0.0001 && fresh.totalPausedDuration == .zero, "Pause before first frame keeps session start at 0s")
}

// 9. VideoToGIFConverter.Clip formattedLimit truncation
do {
    let tricky = 4.1239
    let formatted = VideoToGIFConverter.Clip.formattedLimit(tricky)
    expect(formatted == "4.123", "Clip.formattedLimit truncates down instead of rounding up (got \(formatted))")
    expect(VideoToGIFConverter.Clip(start: 0, end: Double(formatted)!, duration: tricky) != nil, "Formatted limit is always accepted by Clip.init")
    expect(VideoToGIFConverter.Clip.formattedLimit(30.0) == "30", "Whole seconds drop trailing zeros")
    expect(VideoToGIFConverter.Clip.formattedLimit(12.5001) == "12.5", "Trailing fractional zeros trimmed cleanly")
}

// 10. BeautifyRenderer small image corner clamping
do {
    let tiny = makeSyntheticImage(width: 24, height: 16, yOffset: 0)
    let cfg = BeautifyConfig(padding: 20, cornerRadius: 40, shadowIntensity: 0.5, showWindowChrome: false)
    let out = BeautifyRenderer.render(image: tiny, config: cfg)
    expect(out != nil && out!.width == 64 && out!.height == 56, "BeautifyRenderer clamps large cornerRadius on tiny images cleanly")
}

// 11. ImageStitcher zero-copy takeStitchedImage releases internal state immediately
do {
    let s = ImageStitcher()
    let f1 = makeSyntheticImage(width: 120, height: 200, yOffset: 0)
    let f2 = makeSyntheticImage(width: 120, height: 200, yOffset: 80)
    s.appendFrame(f1)
    s.appendFrame(f2)
    let taken = s.takeStitchedImage()
    expect(taken != nil && taken!.width == 120 && taken!.height == 280, "takeStitchedImage returns exact stitched dimensions (120x280)")
    expect(s.currentSize == .zero && s.acceptedFrameCount == 0, "takeStitchedImage immediately resets internal stitcher buffers")
}

// 12. KeyCombo native NSMenuItem keyEquivalent mapping
do {
    let optA = ShortcutAction.capture.defaultCombo
    expect(optA.menuKeyEquivalent == "a" && optA.menuModifierMask == [.option], "Option+A maps to lowercase 'a' + .option for native right-aligned menu shortcut")
    let optShiftA = ShortcutAction.repeatCapture.defaultCombo
    expect(optShiftA.menuKeyEquivalent == "a" && optShiftA.menuModifierMask == [.option, .shift], "Option+Shift+A maps to 'a' + [.option, .shift]")
    let cmdSpace = KeyCombo(keyCode: 0x31, carbonModifiers: CarbonModifierMask.command)
    expect(cmdSpace.menuKeyEquivalent == " " && cmdSpace.menuModifierMask == [.command], "Cmd+Space maps to space + .command")
}

print("\nSummary: \(passedCount) passed, \(failedCount) failed.")
exit(failedCount == 0 ? 0 : 1)
}
