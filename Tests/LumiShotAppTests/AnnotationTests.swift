import AppKit
import XCTest
import LumiShotCore
@testable import LumiShot

final class AnnotationTests: XCTestCase {
    @MainActor
    private func display() throws -> NSScreen {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("需要 macOS 图形会话") }
        return screen
    }

    private func image(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    @MainActor
    func testFixedPixelExport() throws {
        let screen = try display()
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let id = ScreenCoordinateConverter.displayID(for: screen)
        let source = try image(width: Int(bounds.width), height: Int(bounds.height))
        let snapshot = DisplaySnapshot(screen: screen, displayID: id, cgImage: source, backingScaleFactor: 1)
        var result: CaptureOverlayResult?
        let overlay = CaptureOverlayView(frame: bounds, snapshot: snapshot, windows: [], mode: .screenshot) { result = $0 }
        let corner = CGRect(x: bounds.maxX - 40, y: bounds.maxY - 40, width: 40, height: 40)
        XCTAssertTrue(overlay.restoreSelection(CaptureRegion(displayID: id, screenSize: bounds.size, rect: corner)))
        overlay.applySizing(.pixels(301, 201))
        overlay.applySizing(.pixels(Int.max, 20))
        overlay.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36)))
        guard case .copied(let image, let region) = result else { return XCTFail("应生成截图") }
        XCTAssertEqual(image.width, 301)
        XCTAssertEqual(image.height, 201)
        XCTAssertTrue(bounds.contains(region.rect))
    }

    @MainActor
    func testEditorViewport() throws {
        let screen = try display()
        for height in [303, 8001] {
            let window = try ImageAnnotationWindow(cgImage: image(width: 501, height: height), screen: screen)
            defer { window.close() }
            let host = try XCTUnwrap(window.contentView)
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(host.subviews.compactMap { $0 as? NSScrollView }.first)
            let canvas = try XCTUnwrap(scroll.documentView as? CaptureOverlayView)
            XCTAssertTrue(window.initialFirstResponder === canvas)
            let viewport = scroll.contentView.bounds
            XCTAssertEqual(viewport.midX, canvas.bounds.midX, accuracy: 1)
            if viewport.height < canvas.bounds.height {
                XCTAssertEqual(viewport.maxY, canvas.bounds.maxY, accuracy: 1)
            } else {
                XCTAssertEqual(viewport.midY, canvas.bounds.midY, accuracy: 1)
            }
        }
    }

    @MainActor
    func testEditCopyUndoAndCancel() throws {
        let screen = try display()
        let source = try image(width: 501, height: 303)
        let original = try XCTUnwrap(source.dataProvider?.data) as Data
        let snapshot = DisplaySnapshot(screen: screen, displayID: ScreenCoordinateConverter.displayID(for: screen),
                                       cgImage: source, backingScaleFactor: 2)
        var result: CaptureOverlayResult?
        let frame = CGRect(x: 0, y: 0, width: 250.5, height: 151.5)
        let editor = CaptureOverlayView(frame: frame, snapshot: snapshot, windows: [], mode: .imageEditor) { result = $0 }
        let host = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        host.contentView = editor
        func press(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            editor.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code)))
        }
        // 只截获回调，避免操作真实剪贴板和历史目录。
        func copyPixels() throws -> Data {
            result = nil
            try press("\r", 36)
            guard case .copied(let image, _) = result else {
                XCTFail("未收到复制回调")
                return Data()
            }
            XCTAssertEqual(image.width, source.width)
            XCTAssertEqual(image.height, source.height)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        try press("n", 45)
        editor.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 80, y: 70),
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        let edited = try copyPixels()
        XCTAssertNotEqual(edited, original)
        try press("z", 6, .command)
        XCTAssertEqual(try copyPixels(), original)
        try press("z", 6, [.command, .shift])
        XCTAssertEqual(try copyPixels(), edited)
        try press("\u{1b}", 53)
        guard case .cancelled = result else { return XCTFail("取消不应导出图片") }
        XCTAssertEqual(try XCTUnwrap(source.dataProvider?.data) as Data, original)
    }

    @MainActor
    func testBeautifyWindowDoesNotExpandFor4KImage() throws {
        let screen = try display()
        let huge = try image(width: 3840, height: 2160)
        let controller = BeautifyWindowController(cgImage: huge, screen: screen)
        let win = try XCTUnwrap(controller.window)
        defer { win.close() }
        win.contentView?.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(win.frame.width, min(940, screen.visibleFrame.width))
        XCTAssertLessThanOrEqual(win.frame.height, min(740, screen.visibleFrame.height))
        XCTAssertGreaterThanOrEqual(win.frame.width, 680)
    }

    @MainActor
    func testPinWindowClosesViaButtonEscAndCmdW() throws {
        _ = try display()
        let img = try image(width: 240, height: 160)

        var closedCount = 0
        let w1 = PinWindow(cgImage: img, frame: CGRect(x: 100, y: 100, width: 240, height: 160)) { _ in closedCount += 1 }
        let closeBtn = try XCTUnwrap(w1.contentView?.subviews.compactMap { $0 as? NSButton }.first)
        closeBtn.performClick(nil)
        XCTAssertEqual(closedCount, 1)

        let w2 = PinWindow(cgImage: img, frame: CGRect(x: 100, y: 100, width: 240, height: 160)) { _ in closedCount += 1 }
        let esc = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53))
        w2.keyDown(with: esc)
        XCTAssertEqual(closedCount, 2)

        let w3 = PinWindow(cgImage: img, frame: CGRect(x: 100, y: 100, width: 240, height: 160)) { _ in closedCount += 1 }
        let cmdW = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "w", charactersIgnoringModifiers: "w",
            isARepeat: false, keyCode: 13))
        XCTAssertTrue(w3.performKeyEquivalent(with: cmdW))
        XCTAssertEqual(closedCount, 3)
    }

    @MainActor
    func testBeautifyWindowShortcutsViaPerformKeyEquivalentAndEsc() throws {
        let screen = try display()
        let img = try image(width: 240, height: 160)

        let c1 = BeautifyWindowController(cgImage: img, screen: screen)
        let w1 = try XCTUnwrap(c1.window)
        w1.orderFront(nil)
        XCTAssertTrue(w1.isVisible)
        let cmdW = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "w", charactersIgnoringModifiers: "w",
            isARepeat: false, keyCode: 13))
        XCTAssertTrue(w1.performKeyEquivalent(with: cmdW))
        XCTAssertFalse(w1.isVisible)

        let c2 = BeautifyWindowController(cgImage: img, screen: screen)
        let w2 = try XCTUnwrap(c2.window)
        w2.orderFront(nil)
        XCTAssertTrue(w2.isVisible)
        w2.cancelOperation(nil)
        XCTAssertFalse(w2.isVisible)
    }

    @MainActor
    func testOverlayPerformKeyEquivalentHandlesUndoRedoAndCopy() throws {
        let screen = try display()
        let source = try image(width: 300, height: 200)
        let original = try XCTUnwrap(source.dataProvider?.data) as Data
        let snapshot = DisplaySnapshot(screen: screen, displayID: ScreenCoordinateConverter.displayID(for: screen),
                                       cgImage: source, backingScaleFactor: 2)
        var result: CaptureOverlayResult?
        let frame = CGRect(x: 0, y: 0, width: 150, height: 100)
        let editor = CaptureOverlayView(frame: frame, snapshot: snapshot, windows: [], mode: .imageEditor) { result = $0 }
        let host = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        host.contentView = editor

        // Place a counter annotation
        let nKey = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: "n", charactersIgnoringModifiers: "n",
            isARepeat: false, keyCode: 45))
        editor.keyDown(with: nKey)
        editor.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 50, y: 50),
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))

        let cmdC = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c",
            isARepeat: false, keyCode: 8))
        let cmdZ = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "z", charactersIgnoringModifiers: "z",
            isARepeat: false, keyCode: 6))
        let cmdShiftZ = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: 0, context: nil, characters: "Z", charactersIgnoringModifiers: "z",
            isARepeat: false, keyCode: 6))

        XCTAssertTrue(editor.performKeyEquivalent(with: cmdC))
        guard case .copied(let editedImg, _) = result else { return XCTFail("Cmd+C should copy via performKeyEquivalent") }
        let editedData = try XCTUnwrap(editedImg.dataProvider?.data) as Data
        XCTAssertNotEqual(editedData, original)

        // Undo via performKeyEquivalent
        result = nil
        XCTAssertTrue(editor.performKeyEquivalent(with: cmdZ))
        XCTAssertTrue(editor.performKeyEquivalent(with: cmdC))
        guard case .copied(let undoneImg, _) = result else { return XCTFail("Expected copy after undo") }
        XCTAssertEqual(try XCTUnwrap(undoneImg.dataProvider?.data) as Data, original)

        // Redo via performKeyEquivalent
        result = nil
        XCTAssertTrue(editor.performKeyEquivalent(with: cmdShiftZ))
        XCTAssertTrue(editor.performKeyEquivalent(with: cmdC))
        guard case .copied(let redoneImg, _) = result else { return XCTFail("Expected copy after redo") }
        XCTAssertEqual(try XCTUnwrap(redoneImg.dataProvider?.data) as Data, editedData)
    }

    @MainActor
    func testSettingsWindowSidebarNavigationAndKeyboardShortcuts() throws {
        _ = try display()
        let controller = SettingsWindowController.shared
        let win = try XCTUnwrap(controller.window)
        defer { win.orderOut(nil) }

        controller.selectPane(.general, animated: false)
        XCTAssertEqual(controller.selectedPane, .general)

        // Cmd+2 switches to Shortcuts pane
        let cmd2 = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "2", charactersIgnoringModifiers: "2",
            isARepeat: false, keyCode: 19))
        XCTAssertTrue(win.performKeyEquivalent(with: cmd2))
        XCTAssertEqual(controller.selectedPane, .shortcuts)

        // Cmd+3 switches to Recording pane
        let cmd3 = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "3", charactersIgnoringModifiers: "3",
            isARepeat: false, keyCode: 20))
        XCTAssertTrue(win.performKeyEquivalent(with: cmd3))
        XCTAssertEqual(controller.selectedPane, .recording)

        // Cmd+4 switches to Privacy & About pane
        let cmd4 = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "4", charactersIgnoringModifiers: "4",
            isARepeat: false, keyCode: 21))
        XCTAssertTrue(win.performKeyEquivalent(with: cmd4))
        XCTAssertEqual(controller.selectedPane, .permissions)
        win.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(win.frame.width, 720)
    }

}
