import XCTest
import AppKit
import LumiShotCore
@testable import LumiShot

final class HistoryTests: XCTestCase {
    @MainActor
    func testHistoryLifecycle() async throws {
        let suite = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let settings = AppSettingsStore(defaults: defaults)
        let history = CaptureHistoryManager(directory: directory, settings: settings)
        let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 80, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        _ = NSApplication.shared
        if NSScreen.main != nil {
            let preview = LongImagePreviewController(cgImage: image)
            preview.applyTrim(top: 0.25, bottom: 0.125)
            XCTAssertTrue(history.entries.isEmpty)
            await preview.recordCrop(history: history)?.value
            XCTAssertNil(preview.recordCrop(history: history))
            XCTAssertEqual(history.entries.first?.height, 50)
            preview.close()
            history.clearAll()
        }
        let today = Calendar.current.startOfDay(for: Date())
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: today))
        func add(_ date: Date) -> Task<Void, Never>? {
            history.record(cgImage: image, sourceLabel: "测试", request: history.request(at: date))
        }
        XCTAssertTrue(history.isEnabled)
        await add(today)?.value
        await add(yesterday)?.value
        XCTAssertEqual(history.entries(on: yesterday).count, 1)
        let item = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(history.loadCGImage(for: item)?.height, 80)
        XCTAssertNotNil(history.loadThumbnail(for: item))
        let earlier = add(yesterday)
        let later = add(today)
        history.clear(on: yesterday)
        await earlier?.value
        await later?.value
        XCTAssertEqual(history.entries.count, 2)
        XCTAssertTrue(history.entries(on: yesterday).isEmpty)
        let pending = add(today)
        history.isEnabled = false
        XCTAssertFalse(AppSettingsStore(defaults: defaults).keepCaptureHistory)
        XCTAssertNil(add(today))
        history.isEnabled = true
        await pending?.value
        XCTAssertEqual(history.entries.count, 2)
        let old = history.request()
        let inFlight = add(today)
        history.clearAll()
        await inFlight?.value
        XCTAssertNil(history.record(cgImage: image, sourceLabel: "旧任务", request: old))
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["index.json"])
        for offset in (0..<22).reversed() { await add(today.addingTimeInterval(Double(offset)))?.value }
        let loaded = CaptureHistoryManager(directory: directory, settings: settings)
        XCTAssertEqual(loaded.entries.count, 20)
        XCTAssertEqual(loaded.entries.last?.createdAt, today.addingTimeInterval(2))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 21)

        // Verify startup cleans orphaned .tmp files left by crashes and loads lossless original pixel dimensions
        let orphanTmp = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try Data([1, 2, 3]).write(to: orphanTmp)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanTmp.path))
        let reloaded = CaptureHistoryManager(directory: directory, settings: settings)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanTmp.path))
        let firstEntry = try XCTUnwrap(reloaded.entries.first)
        let decoded = try XCTUnwrap(reloaded.loadCGImage(for: firstEntry))
        XCTAssertEqual(decoded.width, 60)
        XCTAssertEqual(decoded.height, 80)
    }
}
