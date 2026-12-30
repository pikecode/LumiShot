import Foundation
import AppKit
import LumiShotCore

public enum CaptureOverlayMode {
    case screenshot
    case imageEditor
    case scrolling
    case recording
    case quickOCR
}

public enum CaptureOverlayResult {
    case copied(CGImage, CaptureRegion)
    case saved(CGImage, CaptureRegion)
    case quickSaved(CGImage, CaptureRegion)
    case pinned(CGImage, CGRect)      // image + global AppKit frame
    case ocr(CGImage)
    case qrCode(CGImage)
    case beautify(CGImage)
    case startScrolling(CGRect)       // global AppKit rect
    case startRecording(CGRect)       // global AppKit rect
    case cancelled
}

/// Interactive full-screen overlay view providing:
/// - Auto window detection & hover highlight
/// - Real-time pixel loupe magnifier & HEX color picker (press C to copy color)
/// - Selection dragging, 8-handle resizing, keyboard nudging
/// - Complete annotation drawing (rect, ellipse, arrow, line, brush, highlighter, mosaic, counter, inline text)
/// - Floating glass toolbar anchored cleanly to selection
public final class CaptureOverlayView: NSView, NSTextFieldDelegate {
    private let snapshot: DisplaySnapshot
    private let localWindows: [DetectedWindowInfo]
    private let mode: CaptureOverlayMode
    private let onComplete: (CaptureOverlayResult) -> Void
    public var onSelectionStarted: (() -> Void)?

    private enum SelectionState {
        case idle
        case draggingNew(start: CGPoint)
        case selected
        case movingSelection(startMouse: CGPoint, initialRect: CGRect)
        case resizingSelection(handle: ResizeHandle, startMouse: CGPoint, initialRect: CGRect)
        case drawingAnnotation
        case movingAnnotation(id: UUID, lastLocalPoint: CGPoint)
        case resizingAnnotationHandle(id: UUID, handle: AnnotationHandle)
    }

    private enum ResizeHandle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private var state: SelectionState = .idle
    private var selectionRect: CGRect = .zero
    private weak var sizingButton: ToolbarIconButton?
    private var sizing: SelectionSizing = .free {
        didSet {
            sizingButton?.isActive = (sizing != .free)
        }
    }
    private var resizeHandles: [ResizeHandle] {
        guard mode != .imageEditor else { return [] }
        switch sizing {
        case .free: return ResizeHandle.allCases
        case .ratio: return [.topLeft, .topRight, .bottomRight, .bottomLeft]
        case .pixels: return []
        }
    }
    private var captureRegion: CaptureRegion {
        CaptureRegion(displayID: snapshot.displayID, screenSize: bounds.size, rect: selectionRect)
    }
    private var hoveredWindowRect: CGRect?
    private var mouseLocation: CGPoint = .zero
    private var isMouseInside: Bool = false

    // Annotation state (persisted defaults + full snapshot Undo/Redo)
    private var activeTool: AnnotationTool = .none
    private var activeColor: RGBAColor
    private var activeLineWidth: CGFloat
    private var activeTextHasBackground: Bool
    private var activeRectMaskMode: Bool
    private var history = AnnotationHistory() {
        didSet { refreshHistoryButtons() }
    }
    private var currentAnnotation: AnnotationItem?
    private var selectedAnnotationID: UUID?
    private var editingExistingTextID: UUID?
    private var didRecordDragUndoSnapshot = false
    private var isActivelyAdjustingSelection = false

    private var annotations: [AnnotationItem] { history.items }

    // Cached cropped + mosaic + blur images for live preview
    private var cachedSelectionRectForEffects: CGRect = .zero
    private var cachedSelectionBaseImage: CGImage?
    private var cachedSelectionMosaicImage: CGImage?
    private var cachedSelectionBlurImage: CGImage?

    // Inline text editor
    private var activeTextField: NSTextField?
    private var activeTextPointLocal: CGPoint = .zero

    // Floating toolbar container
    private var toolbarContainer: NSVisualEffectView?
    private var subToolbarContainer: NSVisualEffectView?
    private var toolButtons: [AnnotationTool: ToolbarIconButton] = [:]
    private var undoButton: ToolbarIconButton?
    private var redoButton: ToolbarIconButton?
    private var colorButtons: [NSButton] = []
    private var widthButtons: [NSButton] = []
    private var textBgToggleButton: NSButton?
    private var rectMaskToggleButton: NSButton?
    private var deleteSelectedButton: NSButton?

    // Zero-copy pixel reader for instant color picking & loupe (saves 60-120MB peak RAM on Retina displays)
    private lazy var pixelReader = CGImagePixelReader(cgImage: snapshot.cgImage)

    // Toast feedback inside overlay (e.g. "已复制色值 #FF3B30")
    private var toastMessage: String?
    private var toastTimer: Timer?

    private var trackingArea: NSTrackingArea?

    public init(
        frame: NSRect,
        snapshot: DisplaySnapshot,
        windows: [DetectedWindowInfo],
        mode: CaptureOverlayMode,
        onComplete: @escaping (CaptureOverlayResult) -> Void
    ) {
        self.snapshot = snapshot
        self.mode = mode
        self.onComplete = onComplete

        // Convert global window frames to local screen coordinates
        let origin = snapshot.screen.frame.origin
        let screenLocalBounds = CGRect(origin: .zero, size: snapshot.screen.frame.size)
        self.localWindows = windows.compactMap { win in
            let local = CGRect(
                x: win.appKitFrame.origin.x - origin.x,
                y: win.appKitFrame.origin.y - origin.y,
                width: win.appKitFrame.width,
                height: win.appKitFrame.height
            ).intersection(screenLocalBounds)
            guard local.width >= 20, local.height >= 20 else { return nil }
            return DetectedWindowInfo(windowID: win.windowID, ownerName: win.ownerName, title: win.title, appKitFrame: local)
        }

        let settings = AppSettingsStore.shared
        self.activeColor = RGBAColor.palette[settings.lastAnnotationColorIndex]
        self.activeLineWidth = settings.lastAnnotationLineWidth
        self.activeTextHasBackground = settings.lastTextHasBackground
        self.activeRectMaskMode = settings.lastRectMaskMode

        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        buildFloatingToolbars()
        if mode == .imageEditor {
            selectionRect = bounds
            state = .selected
        }
    }

    deinit {
        toastTimer?.invalidate()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Zero-Copy Color Picker

    private func colorAt(viewPoint: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8, hex: String)? {
        guard pixelReader.width > 0, pixelReader.height > 0 else { return nil }
        let scaleX = CGFloat(pixelReader.width) / bounds.width
        let scaleY = CGFloat(pixelReader.height) / bounds.height
        let px = Int((viewPoint.x * scaleX).rounded())
        let py = Int(((bounds.height - viewPoint.y) * scaleY).rounded())
        guard let (r, g, b) = pixelReader.rgb(atX: px, y: py) else { return nil }
        let hex = String(format: "#%02X%02X%02X", r, g, b)
        return (r, g, b, hex)
    }

    // MARK: - Drawing

    public override var isOpaque: Bool { false }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Background screenshot is composited on the underlying GPU CALayer (no per-frame full-screen redraw!)
        ctx.clear(dirtyRect)
        if mode == .imageEditor { ctx.draw(snapshot.cgImage, in: bounds) }

        // 2. Determine highlight rect (either active selection or hovered window)
        let activeRect: CGRect
        if !selectionRect.isEmpty {
            activeRect = selectionRect
        } else if let hovered = hoveredWindowRect, case .idle = state {
            activeRect = hovered
        } else {
            activeRect = .zero
        }

        // 3. Draw dark dimmed overlay everywhere EXCEPT inside activeRect
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        if activeRect != .zero {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(activeRect)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        // 4. Draw annotations inside selectionRect
        if !selectionRect.isEmpty {
            ensureEffectCacheIfNeeded()

            ctx.saveGState()
            ctx.clip(to: selectionRect)
            ctx.translateBy(x: selectionRect.origin.x, y: selectionRect.origin.y)

            for item in annotations {
                AnnotationRenderer.draw(
                    item: item,
                    in: ctx,
                    selectionSize: selectionRect.size,
                    baseImage: cachedSelectionBaseImage,
                    mosaicImage: cachedSelectionMosaicImage,
                    blurredImage: cachedSelectionBlurImage
                )
                if item.id == selectedAnnotationID {
                    AnnotationRenderer.drawSelectionHighlight(for: item, in: ctx)
                }
            }
            if let live = currentAnnotation {
                AnnotationRenderer.draw(
                    item: live,
                    in: ctx,
                    selectionSize: selectionRect.size,
                    baseImage: cachedSelectionBaseImage,
                    mosaicImage: cachedSelectionMosaicImage,
                    blurredImage: cachedSelectionBlurImage
                )
            }
            ctx.restoreGState()

            guard mode != .imageEditor else { return }
            // Selection border
            let borderColor: NSColor
            switch mode {
            case .recording: borderColor = NSColor(srgbRed: 0.98, green: 0.25, blue: 0.28, alpha: 1)
            case .scrolling: borderColor = NSColor(srgbRed: 0.16, green: 0.78, blue: 0.45, alpha: 1)
            case .quickOCR:  borderColor = NSColor(srgbRed: 0.65, green: 0.40, blue: 1.0, alpha: 1)
            case .screenshot, .imageEditor: borderColor = NSColor(srgbRed: 0.15, green: 0.62, blue: 1.0, alpha: 1)
            }

            ctx.saveGState()
            ctx.setStrokeColor(borderColor.cgColor)
            ctx.setLineWidth(1.8)
            ctx.stroke(selectionRect.insetBy(dx: -0.9, dy: -0.9))
            ctx.restoreGState()

            // Resize handles (only when tool == .none and in selected state)
            if activeTool == .none {
                drawResizeHandles(in: ctx, rect: selectionRect, accent: borderColor)
            }

            // Dimension badge above selection
            drawDimensionBadge(in: ctx, rect: selectionRect)
        } else if let hovered = hoveredWindowRect, case .idle = state {
            // Highlight hovered window border
            ctx.saveGState()
            ctx.setStrokeColor(NSColor(srgbRed: 0.15, green: 0.68, blue: 1.0, alpha: 0.95).cgColor)
            ctx.setLineWidth(2.5)
            ctx.stroke(hovered.insetBy(dx: 1, dy: 1))
            ctx.restoreGState()
            drawDimensionBadge(in: ctx, rect: hovered)
        }

        // 5. Draw Loupe Magnifier when idle or dragging new selection or resizing
        let shouldShowLoupe: Bool
        switch state {
        case .idle, .draggingNew, .resizingSelection:
            shouldShowLoupe = isMouseInside
        default:
            shouldShowLoupe = false
        }
        if shouldShowLoupe {
            drawLoupeMagnifier(in: ctx, at: mouseLocation)
        }

        // 6. Top mode hint banner when idle
        if case .idle = state, isMouseInside {
            drawModeBanner(in: ctx)
        }

        // 7. Toast message if present
        if let msg = toastMessage {
            drawToast(msg, in: ctx)
        }
    }

    private func drawResizeHandles(in ctx: CGContext, rect: CGRect, accent: NSColor) {
        let size: CGFloat = 8
        for handle in resizeHandles {
            let pt = handlePoint(handle, in: rect)
            let hRect = CGRect(x: pt.x - size / 2, y: pt.y - size / 2, width: size, height: size)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: hRect)
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: hRect)
        }
    }

    private func drawDimensionBadge(in ctx: CGContext, rect: CGRect) {
        let scale = snapshot.backingScaleFactor
        let pw = Int((rect.width * scale).rounded())
        let ph = Int((rect.height * scale).rounded())
        let text = "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))  (\(pw)×\(ph)px)" as NSString

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attrs)
        let padX: CGFloat = 8
        let padY: CGFloat = 4
        let badgeW = size.width + padX * 2
        let badgeH = size.height + padY * 2

        var bx = rect.minX
        var by = rect.maxY + 6
        if by + badgeH > bounds.height - 6 {
            by = rect.maxY - badgeH - 6
        }
        bx = min(max(6, bx), bounds.width - badgeW - 6)

        let badgeRect = CGRect(x: bx, y: by, width: badgeW, height: badgeH)
        let rounded = CGPath(roundedRect: badgeRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.75).cgColor)
        ctx.addPath(rounded)
        ctx.fillPath()
        ctx.restoreGState()

        text.draw(at: CGPoint(x: bx + padX, y: by + padY), withAttributes: attrs)
    }

    private func drawModeBanner(in ctx: CGContext) {
        let hint: String
        switch mode {
        case .screenshot, .imageEditor: hint = L10n.tr("拖拽框选区域或点击高亮窗口  •  按住 Shift 等比框选  •  按 C 复制色值  •  ESC 取消", "Drag to select or click a window  •  Hold Shift for square  •  Press C to copy HEX  •  ESC to cancel")
        case .scrolling:  hint = L10n.tr("框选需要滚动长截图的区域  •  松开后进入滚动拼接  •  ESC 取消", "Select the scrollable area  •  Release to start stitching  •  ESC to cancel")
        case .recording:  hint = L10n.tr("框选需要录屏的区域  •  松开后开始录制  •  ESC 取消", "Select the area to record  •  Release to start recording  •  ESC to cancel")
        case .quickOCR:   hint = L10n.tr("框选需要识别文字的区域  •  松开后自动离线 OCR  •  ESC 取消", "Select the text region  •  Release for offline OCR  •  ESC to cancel")
        }
        let nsStr = hint as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = nsStr.size(withAttributes: attrs)
        let padX: CGFloat = 14
        let padY: CGFloat = 7
        let w = textSize.width + padX * 2
        let h = textSize.height + padY * 2
        let rect = CGRect(x: (bounds.width - w) / 2, y: bounds.height - h - 22, width: w, height: h)

        ctx.saveGState()
        let path = CGPath(roundedRect: rect, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)
        ctx.setFillColor(NSColor(white: 0.08, alpha: 0.80).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        nsStr.draw(at: CGPoint(x: rect.minX + padX, y: rect.minY + padY), withAttributes: attrs)
    }

    private func loupeContainerRect(at pt: CGPoint) -> CGRect {
        let gridCount = 11
        let cellSize: CGFloat = 11
        let zoomSize = CGFloat(gridCount) * cellSize // 121
        let infoHeight: CGFloat = 42
        let totalW = zoomSize
        let totalH = zoomSize + infoHeight

        var lx = pt.x + 22
        var ly = pt.y - totalH - 22
        if lx + totalW > bounds.width - 10 { lx = pt.x - totalW - 22 }
        if ly < 10 { ly = pt.y + 22 }
        return CGRect(x: lx, y: ly, width: totalW, height: totalH)
    }

    private func drawLoupeMagnifier(in ctx: CGContext, at pt: CGPoint) {
        let gridCount = 11 // 11x11 pixels zoomed
        let cellSize: CGFloat = 11
        let zoomSize = CGFloat(gridCount) * cellSize // 121
        let infoHeight: CGFloat = 42

        let containerRect = loupeContainerRect(at: pt)
        let lx = containerRect.minX
        let ly = containerRect.minY
        let zoomRect = CGRect(x: lx, y: ly + infoHeight, width: zoomSize, height: zoomSize)

        ctx.saveGState()
        let clipPath = CGPath(roundedRect: containerRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()

        // Fill dark panel background
        ctx.setFillColor(NSColor(white: 0.10, alpha: 0.92).cgColor)
        ctx.fill(containerRect)

        // Draw zoomed 11x11 pixel region in a single nearest-neighbor CGImage draw call
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(zoomRect)

        let imgW = snapshot.cgImage.width
        let imgH = snapshot.cgImage.height
        let scaleX = CGFloat(imgW) / bounds.width
        let scaleY = CGFloat(imgH) / bounds.height
        let centerPX = Int((pt.x * scaleX).rounded())
        let centerPY = Int(((bounds.height - pt.y) * scaleY).rounded())
        let half = gridCount / 2

        let srcX0 = centerPX - half
        let srcY0 = centerPY - half
        let cropX0 = max(0, srcX0)
        let cropY0 = max(0, srcY0)
        let cropX1 = min(imgW, srcX0 + gridCount)
        let cropY1 = min(imgH, srcY0 + gridCount)

        if cropX1 > cropX0 && cropY1 > cropY0,
           let cropped = snapshot.cgImage.cropping(to: CGRect(x: cropX0, y: cropY0, width: cropX1 - cropX0, height: cropY1 - cropY0)) {
            let colStart = cropX0 - srcX0
            let rowStart = cropY0 - srcY0
            let rowCount = cropY1 - cropY0
            let destRect = CGRect(
                x: zoomRect.minX + CGFloat(colStart) * cellSize,
                y: zoomRect.maxY - CGFloat(rowStart + rowCount) * cellSize,
                width: CGFloat(cropX1 - cropX0) * cellSize,
                height: CGFloat(rowCount) * cellSize
            )
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.draw(cropped, in: destRect)
            ctx.restoreGState()
        }

        // Subtle pixel grid lines
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(0.5)
        for i in 1..<gridCount {
            let x = zoomRect.minX + CGFloat(i) * cellSize
            ctx.move(to: CGPoint(x: x, y: zoomRect.minY))
            ctx.addLine(to: CGPoint(x: x, y: zoomRect.maxY))
            let y = zoomRect.minY + CGFloat(i) * cellSize
            ctx.move(to: CGPoint(x: zoomRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: zoomRect.maxX, y: y))
        }
        ctx.strokePath()

        // Center pixel highlight square
        let centerCell = CGRect(
            x: zoomRect.minX + CGFloat(half) * cellSize,
            y: zoomRect.maxY - CGFloat(half + 1) * cellSize,
            width: cellSize,
            height: cellSize
        )
        ctx.setStrokeColor(NSColor(srgbRed: 0.15, green: 0.72, blue: 1.0, alpha: 1).cgColor)
        ctx.setLineWidth(1.8)
        ctx.stroke(centerCell)

        // Color info text
        if let info = colorAt(viewPoint: pt) {
            let swatchRect = CGRect(x: lx + 8, y: ly + 22, width: 12, height: 12)
            ctx.setFillColor(CGColor(srgbRed: CGFloat(info.r)/255, green: CGFloat(info.g)/255, blue: CGFloat(info.b)/255, alpha: 1))
            ctx.fill(swatchRect)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.5).cgColor)
            ctx.setLineWidth(0.8)
            ctx.stroke(swatchRect)

            let hexStr = L10n.tr("\(info.hex)  (C复制)", "\(info.hex) (C copy)") as NSString
            let hexAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            hexStr.draw(at: CGPoint(x: lx + 25, y: ly + 22), withAttributes: hexAttrs)

            let coordStr = "X:\(Int(pt.x)) Y:\(Int(bounds.height - pt.y))" as NSString
            let coordAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.72)
            ]
            coordStr.draw(at: CGPoint(x: lx + 8, y: ly + 6), withAttributes: coordAttrs)
        }

        ctx.restoreGState()

        // Outer border
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(clipPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawToast(_ text: String, in ctx: CGContext) {
        let nsStr = text as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sz = nsStr.size(withAttributes: attrs)
        let padX: CGFloat = 16
        let padY: CGFloat = 9
        let rect = CGRect(
            x: (bounds.width - sz.width - padX * 2) / 2,
            y: bounds.height * 0.52,
            width: sz.width + padX * 2,
            height: sz.height + padY * 2
        )
        let path = CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.84).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
        nsStr.draw(at: CGPoint(x: rect.minX + padX, y: rect.minY + padY), withAttributes: attrs)
    }

    func showToast(_ text: String) {
        if mode == .imageEditor {
            FloatingHUDToast.show(text)
            return
        }
        toastMessage = text
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in
            self?.toastMessage = nil
            self?.needsDisplay = true
        }
        needsDisplay = true
    }

    // MARK: - Mouse Events

    public override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        mouseLocation = convert(event.locationInWindow, from: nil)
        updateHoveredWindow()
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        needsDisplay = true
    }

    public override func mouseMoved(with event: NSEvent) {
        let wasInside = isMouseInside
        let prevMouse = mouseLocation
        isMouseInside = true
        mouseLocation = convert(event.locationInWindow, from: nil)
        if case .idle = state {
            let prevHovered = hoveredWindowRect
            updateHoveredWindow()
            NSCursor.crosshair.set()
            if !wasInside || hoveredWindowRect != prevHovered {
                needsDisplay = true
            } else {
                setNeedsDisplay(loupeContainerRect(at: prevMouse).insetBy(dx: -4, dy: -4))
                setNeedsDisplay(loupeContainerRect(at: mouseLocation).insetBy(dx: -4, dy: -4))
            }
        } else if case .selected = state {
            updateCursorForSelectedState(at: mouseLocation)
        }
    }

    public override func mouseDown(with event: NSEvent) {
        commitActiveTextFieldIfNeeded()
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocation = pt

        // Double click inside selection:
        // 1) If double-clicking an existing text annotation -> re-edit text inline
        // 2) Otherwise -> copy immediately (in screenshot mode with no drawing tool)
        if event.clickCount == 2, case .selected = state, selectionRect.contains(pt), activeTool == .none {
            let localPt = CGPoint(x: pt.x - selectionRect.minX, y: pt.y - selectionRect.minY)
            if let hit = annotations.reversed().first(where: { $0.tool == .text && AnnotationRenderer.hitTest(point: localPt, item: $0) }) {
                selectedAnnotationID = hit.id
                beginInlineTextInput(
                    at: CGPoint(x: selectionRect.minX + hit.startPoint.x, y: selectionRect.minY + hit.startPoint.y + 8),
                    localPoint: CGPoint(x: hit.startPoint.x, y: hit.startPoint.y + 8),
                    existingItem: hit
                )
                return
            }
            performCopyAction()
            return
        }

        switch state {
        case .idle:
            onSelectionStarted?()
            state = .draggingNew(start: pt)
            selectionRect = CGRect(origin: pt, size: .zero)
            hideToolbars()
            needsDisplay = true

        case .selected:
            // If an annotation tool is active and click is inside selection, start drawing
            if activeTool != .none, selectionRect.contains(pt) {
                selectedAnnotationID = nil
                let localPt = CGPoint(x: pt.x - selectionRect.minX, y: pt.y - selectionRect.minY)
                if activeTool == .text {
                    beginInlineTextInput(at: pt, localPoint: localPt, existingItem: nil)
                    return
                } else if activeTool == .counter {
                    let item = AnnotationItem(
                        tool: .counter,
                        startPoint: localPt,
                        lineWidth: activeLineWidth,
                        color: activeColor,
                        counterNumber: history.nextCounterNumber
                    )
                    history.append(item)
                    needsDisplay = true
                    return
                } else {
                    let useRectMask = (activeTool == .mosaic || activeTool == .blur) &&
                        (activeRectMaskMode || event.modifierFlags.contains(.shift))
                    state = .drawingAnnotation
                    currentAnnotation = AnnotationItem(
                        tool: activeTool,
                        startPoint: localPt,
                        endPoint: localPt,
                        points: useRectMask ? [] : [localPt],
                        lineWidth: activeLineWidth,
                        color: activeColor,
                        hasTextBackground: activeTextHasBackground,
                        isRectangularMask: useRectMask
                    )
                    needsDisplay = true
                    return
                }
            }

            // Check selected annotation's corner/endpoint handles FIRST (so handles inside selection work smoothly)
            if activeTool == .none, let selID = selectedAnnotationID,
               let selItem = annotations.first(where: { $0.id == selID }) {
                let localPt = CGPoint(x: pt.x - selectionRect.minX, y: pt.y - selectionRect.minY)
                if let annHandle = AnnotationRenderer.hitTestHandle(point: localPt, item: selItem) {
                    didRecordDragUndoSnapshot = false
                    state = .resizingAnnotationHandle(id: selID, handle: annHandle)
                    return
                }
            }

            // Check selection resize handles
            if activeTool == .none, let handle = hitTestResizeHandle(at: pt) {
                selectedAnnotationID = nil
                isActivelyAdjustingSelection = true
                state = .resizingSelection(handle: handle, startMouse: pt, initialRect: selectionRect)
                hideToolbars()
                return
            }

            // Check if clicking an existing annotation to select & drag-move it
            if activeTool == .none, selectionRect.contains(pt) {
                let localPt = CGPoint(x: pt.x - selectionRect.minX, y: pt.y - selectionRect.minY)
                if let hit = annotations.reversed().first(where: { AnnotationRenderer.hitTest(point: localPt, item: $0) }) {
                    selectedAnnotationID = hit.id
                    activeColor = hit.color
                    activeLineWidth = hit.lineWidth
                    if hit.tool == .text {
                        activeTextHasBackground = hit.hasTextBackground
                    }
                    didRecordDragUndoSnapshot = false
                    state = .movingAnnotation(id: hit.id, lastLocalPoint: localPt)
                    refreshSubToolbarHighlights()
                    positionAndShowToolbars()
                    needsDisplay = true
                    return
                } else {
                    if selectedAnnotationID != nil {
                        selectedAnnotationID = nil
                        positionAndShowToolbars()
                    }
                    guard mode != .imageEditor else {
                        needsDisplay = true
                        return
                    }
                    isActivelyAdjustingSelection = true
                    state = .movingSelection(startMouse: pt, initialRect: selectionRect)
                    hideToolbars()
                    return
                }
            }

            // Click outside selection -> start a fresh selection (if no annotations yet)
            if annotations.isEmpty, sizing == .free, mode != .imageEditor {
                state = .draggingNew(start: pt)
                selectionRect = CGRect(origin: pt, size: .zero)
                hideToolbars()
                needsDisplay = true
            }

        default:
            break
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        mouseLocation = pt

        let shiftPressed = event.modifierFlags.contains(.shift)

        switch state {
        case .draggingNew(let start):
            let effectiveEnd: CGPoint
            if shiftPressed {
                let constrained = AnnotationRenderer.constrainedEndPoint(from: start, to: pt, tool: .rectangle)
                effectiveEnd = clampToBounds(constrained)
            } else {
                effectiveEnd = pt
            }
            selectionRect = AnnotationRenderer.normalizedRect(from: start, to: effectiveEnd)
            needsDisplay = true

        case .movingSelection(let startMouse, let initialRect):
            let dx = pt.x - startMouse.x
            let dy = pt.y - startMouse.y
            var moved = initialRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = min(max(0, moved.origin.x), bounds.width - moved.width)
            moved.origin.y = min(max(0, moved.origin.y), bounds.height - moved.height)
            selectionRect = moved
            needsDisplay = true

        case .resizingSelection(let handle, let startMouse, let initialRect):
            selectionRect = applyResize(handle: handle, initial: initialRect, deltaX: pt.x - startMouse.x, deltaY: pt.y - startMouse.y)
            needsDisplay = true

        case .drawingAnnotation:
            guard var item = currentAnnotation else { return }
            var localPt = CGPoint(
                x: min(max(0, pt.x - selectionRect.minX), selectionRect.width),
                y: min(max(0, pt.y - selectionRect.minY), selectionRect.height)
            )
            if shiftPressed && (item.tool == .rectangle || item.tool == .ellipse || item.tool == .line || item.tool == .arrow || ((item.tool == .mosaic || item.tool == .blur) && item.isRectangularMask)) {
                let snapped = AnnotationRenderer.constrainedEndPoint(from: item.startPoint, to: localPt, tool: item.tool)
                localPt = CGPoint(
                    x: min(max(0, snapped.x), selectionRect.width),
                    y: min(max(0, snapped.y), selectionRect.height)
                )
            }
            item.endPoint = localPt
            if (item.tool == .freehand || item.tool == .highlighter || ((item.tool == .mosaic || item.tool == .blur) && !item.isRectangularMask)) {
                if let last = item.points.last, hypot(last.x - localPt.x, last.y - localPt.y) >= 2.0 {
                    item.points.append(localPt)
                }
            }
            currentAnnotation = item
            needsDisplay = true

        case .movingAnnotation(let id, let lastLocal):
            let localPt = CGPoint(x: pt.x - selectionRect.minX, y: pt.y - selectionRect.minY)
            let dx = localPt.x - lastLocal.x
            let dy = localPt.y - lastLocal.y
            if abs(dx) > 0.1 || abs(dy) > 0.1 {
                if !didRecordDragUndoSnapshot {
                    history.recordSnapshot()
                    didRecordDragUndoSnapshot = true
                }
                history.mutate(id: id, recordUndo: false) { $0.translate(dx: dx, dy: dy) }
                state = .movingAnnotation(id: id, lastLocalPoint: localPt)
                needsDisplay = true
            }

        case .resizingAnnotationHandle(let id, let handle):
            let localPt = CGPoint(
                x: min(max(0, pt.x - selectionRect.minX), selectionRect.width),
                y: min(max(0, pt.y - selectionRect.minY), selectionRect.height)
            )
            if !didRecordDragUndoSnapshot {
                history.recordSnapshot()
                didRecordDragUndoSnapshot = true
            }
            history.mutate(id: id, recordUndo: false) { item in
                AnnotationRenderer.applyHandleDrag(item: &item, handle: handle, to: localPt)
            }
            needsDisplay = true

        default:
            break
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        mouseLocation = pt

        switch state {
        case .draggingNew:
            if selectionRect.width < 6 || selectionRect.height < 6 {
                // Single click -> select hovered window if available!
                if let hovered = hoveredWindowRect {
                    selectionRect = hovered
                } else {
                    state = .idle
                    selectionRect = .zero
                    needsDisplay = true
                    return
                }
            }
            state = .selected
            handleSelectionFinalizedIfDirectMode()

        case .movingSelection, .resizingSelection, .movingAnnotation, .resizingAnnotationHandle:
            isActivelyAdjustingSelection = false
            didRecordDragUndoSnapshot = false
            state = .selected
            positionAndShowToolbars()
            needsDisplay = true

        case .drawingAnnotation:
            if let finished = currentAnnotation {
                let valid: Bool
                switch finished.tool {
                case .freehand, .highlighter, .mosaic, .blur:
                    valid = finished.points.count >= 2 || hypot(finished.endPoint.x - finished.startPoint.x, finished.endPoint.y - finished.startPoint.y) >= 4
                default:
                    valid = hypot(finished.endPoint.x - finished.startPoint.x, finished.endPoint.y - finished.startPoint.y) >= 4
                }
                if valid {
                    history.append(finished)
                }
            }
            currentAnnotation = nil
            state = .selected
            needsDisplay = true

        default:
            break
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        if case .selected = state {
            if activeTool != .none {
                selectTool(.none)
            } else if mode != .imageEditor {
                // Right-click resets selection if selected, or cancels if idle
                resetToIdle()
            }
        } else {
            onComplete(.cancelled)
        }
    }

    func restoreSelection(_ region: CaptureRegion) -> Bool {
        guard mode == .screenshot, region.matches(displayID: snapshot.displayID, screenSize: bounds.size) else { return false }
        selectionRect = region.rect
        state = .selected
        positionAndShowToolbars()
        needsDisplay = true
        return true
    }

    private func handleSelectionFinalizedIfDirectMode() {
        switch mode {
        case .scrolling:
            let global = globalRect(fromLocal: selectionRect)
            onComplete(.startScrolling(global))
        case .recording:
            let global = globalRect(fromLocal: selectionRect)
            onComplete(.startRecording(global))
        case .quickOCR:
            if let img = renderFinalCroppedImage() {
                onComplete(.ocr(img))
            } else {
                onComplete(.cancelled)
            }
        case .screenshot, .imageEditor:
            positionAndShowToolbars()
            needsDisplay = true
        }
    }

    // MARK: - Keyboard Events

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Let the inline text editor receive native Edit menu shortcuts (⌘C/V/X/A/Z) while editing text
        guard activeTextField == nil else {
            return super.performKeyEquivalent(with: event)
        }
        if handleCommandShortcut(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handleCommandShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command),
              let ch = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        // Cmd+Z / Cmd+Shift+Z -> Undo / Redo
        if ch == "z" {
            if flags.contains(.shift) {
                performRedo()
            } else {
                performUndo()
            }
            return true
        }

        guard case .selected = state else { return false }

        // Cmd+Shift+S -> Quick Save directly to default directory; Cmd+S -> Save dialog
        if ch == "s" {
            if flags.contains(.shift) {
                performQuickSaveAction()
            } else {
                performSaveAction()
            }
            return true
        }

        // Cmd+C -> Copy
        if ch == "c" {
            performCopyAction()
            return true
        }

        return false
    }

    public override func keyDown(with event: NSEvent) {
        // ESC
        if event.keyCode == 53 {
            if activeTextField != nil {
                cancelActiveTextField()
                return
            }
            onComplete(.cancelled)
            return
        }

        // Return / Enter -> Copy & finish
        if (event.keyCode == 36 || event.keyCode == 76), case .selected = state {
            commitActiveTextFieldIfNeeded()
            performCopyAction()
            return
        }

        if handleCommandShortcut(event) {
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Plain 'C' -> Copy hovered color HEX when idle or loupe visible
        if flags.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if let info = colorAt(viewPoint: mouseLocation) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(info.hex, forType: .string)
                showToast(L10n.tr("已复制色值 \(info.hex)", "Copied color \(info.hex)"))
                return
            }
        }

        if flags.isEmpty, case .selected = state, mode == .screenshot || mode == .imageEditor, activeTextField == nil,
           let ch = event.charactersIgnoringModifiers?.lowercased() {
            if ch == "d", mode == .screenshot {
                showSizingMenu()
                return
            }
            let toolShortcutMap: [String: AnnotationTool] = [
                "v": .none,
                "r": .rectangle,
                "e": .ellipse,
                "a": .arrow,
                "l": .line,
                "p": .freehand,
                "h": .highlighter,
                "m": .mosaic,
                "b": .blur,
                "n": .counter,
                "t": .text
            ]
            if let mapped = toolShortcutMap[ch] {
                selectTool(mapped == activeTool && mapped != .none ? .none : mapped)
                return
            }
        }

        // Delete / Backspace -> remove currently selected annotation
        if (event.keyCode == 51 || event.keyCode == 117), selectedAnnotationID != nil {
            deleteSelectedAnnotation()
            return
        }

        // Arrow keys -> 1px selection nudge (or nudge selected annotation) when selected and tool == .none
        if case .selected = state, activeTool == .none {
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            if let selID = selectedAnnotationID, annotations.contains(where: { $0.id == selID }) {
                switch event.keyCode {
                case 123: history.mutate(id: selID) { $0.translate(dx: -step, dy: 0) }; needsDisplay = true; return
                case 124: history.mutate(id: selID) { $0.translate(dx: step, dy: 0) }; needsDisplay = true; return
                case 125: history.mutate(id: selID) { $0.translate(dx: 0, dy: -step) }; needsDisplay = true; return
                case 126: history.mutate(id: selID) { $0.translate(dx: 0, dy: step) }; needsDisplay = true; return
                default: break
                }
            } else if mode != .imageEditor {
                switch event.keyCode {
                case 123: selectionRect.origin.x = max(0, selectionRect.origin.x - step); positionAndShowToolbars(); needsDisplay = true
                case 124: selectionRect.origin.x = min(bounds.width - selectionRect.width, selectionRect.origin.x + step); positionAndShowToolbars(); needsDisplay = true
                case 125: selectionRect.origin.y = max(0, selectionRect.origin.y - step); positionAndShowToolbars(); needsDisplay = true
                case 126: selectionRect.origin.y = min(bounds.height - selectionRect.height, selectionRect.origin.y + step); positionAndShowToolbars(); needsDisplay = true
                default: break
                }
            }
        }
    }

    // MARK: - Inline Text Editing

    private func beginInlineTextInput(at viewPoint: CGPoint, localPoint: CGPoint, existingItem: AnnotationItem?) {
        commitActiveTextFieldIfNeeded()

        let fieldW = min(250, bounds.width)
        let fieldH = min(54, bounds.height)
        let clampedX = min(max(8, viewPoint.x), bounds.width - fieldW)
        let clampedY = min(max(8, viewPoint.y - 24), bounds.height - fieldH)

        let tf = NSTextField(frame: CGRect(x: clampedX, y: clampedY, width: fieldW, height: fieldH))
        let fSize = existingItem?.fontSize ?? max(16, activeLineWidth * 5.5)
        let color = existingItem?.color ?? activeColor
        let useBg = existingItem?.hasTextBackground ?? activeTextHasBackground
        tf.font = NSFont.systemFont(ofSize: fSize, weight: .semibold)
        tf.usesSingleLineMode = false
        tf.cell?.wraps = true
        tf.cell?.isScrollable = false
        tf.isBezeled = false
        tf.drawsBackground = true
        tf.focusRingType = .none
        tf.placeholderString = L10n.tr("输入文字，回车确认（Shift+回车换行）", "Type text, Enter to confirm (Shift+Enter newline)")
        tf.stringValue = existingItem?.text ?? ""
        tf.delegate = self
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 5
        tf.layer?.borderColor = NSColor.white.withAlphaComponent(0.6).cgColor
        tf.layer?.borderWidth = 1
        applyStyle(to: tf, color: color, hasBackground: useBg, fontSize: fSize)

        editingExistingTextID = existingItem?.id
        addSubview(tf)
        window?.makeFirstResponder(tf)
        activeTextField = tf
        activeTextPointLocal = localPoint
    }

    private func applyStyle(to tf: NSTextField, color: RGBAColor, hasBackground: Bool, fontSize: CGFloat) {
        tf.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        tf.textColor = (hasBackground && (color == .white || color == .yellow)) ? .black : (hasBackground ? .white : color.nsColor)
        tf.backgroundColor = hasBackground ? color.nsColor : NSColor.black.withAlphaComponent(0.38)
    }

    private func commitActiveTextFieldIfNeeded() {
        guard let tf = activeTextField else { return }
        let trimmed = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editID = editingExistingTextID, annotations.contains(where: { $0.id == editID }) {
            if trimmed.isEmpty {
                history.remove(id: editID)
                selectedAnnotationID = nil
            } else {
                history.mutate(id: editID) { item in
                    item.text = trimmed
                    item.color = activeColor
                    item.lineWidth = activeLineWidth
                    item.fontSize = max(16, activeLineWidth * 5.5)
                    item.hasTextBackground = activeTextHasBackground
                }
            }
        } else if !trimmed.isEmpty {
            let item = AnnotationItem(
                tool: .text,
                startPoint: CGPoint(x: activeTextPointLocal.x, y: activeTextPointLocal.y - 8),
                text: trimmed,
                fontSize: max(16, activeLineWidth * 5.5),
                lineWidth: activeLineWidth,
                color: activeColor,
                hasTextBackground: activeTextHasBackground
            )
            history.append(item)
        }
        tf.removeFromSuperview()
        activeTextField = nil
        editingExistingTextID = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func cancelActiveTextField() {
        activeTextField?.removeFromSuperview()
        activeTextField = nil
        editingExistingTextID = nil
        window?.makeFirstResponder(self)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            commitActiveTextFieldIfNeeded()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelActiveTextField()
            return true
        }
        return false
    }

    // MARK: - Floating Toolbars

    private func showSizingMenu() {
        guard let button = sizingButton else { return }
        let menu = NSMenu()
        func add(_ title: String, _ value: SelectionSizing) {
            let item = menu.addItem(withTitle: title, action: #selector(chooseSizing(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = sizing == value ? .on : .off
        }
        add(L10n.tr("自由调整", "Free Selection"), .free)
        menu.addItem(.separator())
        for (w, h) in [(1, 1), (4, 3), (3, 2), (16, 9), (9, 16)] {
            add("\(w):\(h)", .ratio(w, h))
        }
        menu.addItem(.separator())
        for (w, h) in [(800, 600), (1280, 720), (1920, 1080)] {
            add("\(w) × \(h) px", .pixels(w, h))
        }
        let custom = menu.addItem(withTitle: L10n.tr("自定义宽高…", "Custom Size…"), action: #selector(customSize), keyEquivalent: "")
        custom.target = self
        menu.popUp(positioning: nil, at: .zero, in: button)
    }

    @objc private func chooseSizing(_ sender: NSMenuItem) {
        if let value = sender.representedObject as? SelectionSizing { applySizing(value) }
    }

    @objc private func customSize() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("固定宽高（像素）", "Fixed Size (pixels)")
        let scale = snapshot.backingScaleFactor
        func field(_ length: CGFloat, label: String) -> NSTextField {
            let input = NSTextField(string: String(Int((length * scale).rounded())))
            input.setAccessibilityLabel(label)
            input.widthAnchor.constraint(equalToConstant: 96).isActive = true
            return input
        }
        let width = field(selectionRect.width, label: L10n.tr("宽度", "Width"))
        let height = field(selectionRect.height, label: L10n.tr("高度", "Height"))
        let row = NSStackView(views: [width, NSTextField(labelWithString: "×"), height])
        row.setFrameSize(row.fittingSize)
        alert.accessoryView = row
        alert.addButton(withTitle: L10n.tr("应用", "Apply"))
        alert.addButton(withTitle: L10n.tr("取消", "Cancel"))
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        alert.window.initialFirstResponder = width
        defer {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let w = Int(width.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let h = Int(height.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        applySizing(.pixels(w, h))
    }

    func applySizing(_ value: SelectionSizing) {
        guard mode == .screenshot, case .selected = state else { return }
        guard let rect = value.fit(selectionRect, in: bounds, scale: snapshot.backingScaleFactor) else {
            showToast(L10n.tr("宽高须为正整数，且不能超出当前屏幕", "Use positive whole pixels within this display"))
            return
        }
        sizing = value
        selectionRect = rect
        selectTool(.none)
    }

    private func buildFloatingToolbars() {
        // Main Toolbar — always Dark HUD appearance + subtle shadow so crisp icons pop on BOTH Light & Dark screens
        let mainBar = makeDarkGlassBar(cornerRadius: 12)
        mainBar.isHidden = true

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
        stack.translatesAutoresizingMaskIntoConstraints = false
        mainBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: mainBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: mainBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: mainBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: mainBar.bottomAnchor)
        ])

        if mode == .screenshot {
            let button = makeToolbarButton(symbol: "ruler", tooltip: L10n.tr("选区尺寸与比例 (D)", "Selection Size and Ratio (D)"), tint: nil) { [weak self] in
                self?.showSizingMenu()
            }
            stack.addArrangedSubview(button)
            sizingButton = button
        }

        // Annotation tools
        let drawTools: [AnnotationTool] = [.rectangle, .ellipse, .arrow, .line, .freehand, .highlighter, .mosaic, .blur, .counter, .text]
        for tool in drawTools {
            let btn = makeToolbarButton(symbol: tool.sfSymbol, tooltip: tool.label, tint: nil) { [weak self] in
                guard let self else { return }
                self.selectTool(self.activeTool == tool ? .none : tool)
            }
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }

        stack.addArrangedSubview(makeSeparator())

        // Undo & Redo
        let uBtn = makeToolbarButton(symbol: "arrow.uturn.backward", tooltip: L10n.tr("撤销 (⌘Z)", "Undo (⌘Z)"), tint: nil) { [weak self] in
            self?.performUndo()
        }
        undoButton = uBtn
        stack.addArrangedSubview(uBtn)

        let rBtn = makeToolbarButton(symbol: "arrow.uturn.forward", tooltip: L10n.tr("重做 (⇧⌘Z)", "Redo (⇧⌘Z)"), tint: nil) { [weak self] in
            self?.performRedo()
        }
        redoButton = rBtn
        stack.addArrangedSubview(rBtn)

        stack.addArrangedSubview(makeSeparator())

        if mode != .imageEditor {
            stack.addArrangedSubview(makeToolbarButton(symbol: "sparkles", tooltip: L10n.tr("一键截图美化", "Beautify"), tint: NSColor(srgbRed: 1.0, green: 0.84, blue: 0.28, alpha: 1)) { [weak self] in
                self?.performBeautifyAction()
            })
            stack.addArrangedSubview(makeToolbarButton(symbol: "text.viewfinder", tooltip: L10n.tr("OCR 文字识别", "OCR Text"), tint: NSColor(srgbRed: 0.56, green: 0.84, blue: 1.0, alpha: 1)) { [weak self] in
                self?.performOCRAction()
            })
            stack.addArrangedSubview(makeToolbarButton(symbol: "qrcode.viewfinder", tooltip: L10n.tr("识别二维码", "Scan QR Code"), tint: nil) { [weak self] in
                self?.performQRAction()
            })
            stack.addArrangedSubview(makeToolbarButton(symbol: "arrow.up.and.down.text.horizontal", tooltip: L10n.tr("以此选区滚动长截图", "Scrolling Capture"), tint: NSColor(srgbRed: 0.30, green: 0.88, blue: 0.52, alpha: 1)) { [weak self] in
                self?.performScrollingAction()
            })
            stack.addArrangedSubview(makeToolbarButton(symbol: "record.circle.fill", tooltip: L10n.tr("以此选区录屏", "Record Region"), tint: NSColor(srgbRed: 1.0, green: 0.34, blue: 0.34, alpha: 1)) { [weak self] in
                self?.performRecordAction()
            })
        }
        stack.addArrangedSubview(makeToolbarButton(symbol: "pin.fill", tooltip: L10n.tr("桌面置顶贴图", "Pin to Screen"), tint: NSColor(srgbRed: 1.0, green: 0.66, blue: 0.22, alpha: 1)) { [weak self] in
            self?.performPinAction()
        })

        stack.addArrangedSubview(makeSeparator())

        // Save, Quick Save, Cancel, Done/Copy
        stack.addArrangedSubview(makeToolbarButton(symbol: "square.and.arrow.down", tooltip: L10n.tr("另存为 (⌘S) · ⇧⌘S 快速保存", "Save As (⌘S) · ⇧⌘S Quick Save"), tint: nil) { [weak self] in
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                self?.performQuickSaveAction()
            } else {
                self?.performSaveAction()
            }
        })
        stack.addArrangedSubview(makeToolbarButton(symbol: "xmark", tooltip: L10n.tr("取消 (ESC)", "Cancel (ESC)"), tint: NSColor(srgbRed: 1.0, green: 0.42, blue: 0.42, alpha: 1), symbolWeight: .semibold) { [weak self] in
            self?.onComplete(.cancelled)
        })
        stack.addArrangedSubview(makePrimaryDoneButton(tooltip: L10n.tr("复制到剪贴板 (Enter)", "Copy to Clipboard (Enter)")) { [weak self] in
            self?.performCopyAction()
        })

        addSubview(mainBar)
        toolbarContainer = mainBar

        // Sub-Toolbar (Colors + Line Widths)
        let subBar = makeDarkGlassBar(cornerRadius: 10)
        subBar.isHidden = true

        let subStack = NSStackView()
        subStack.orientation = .horizontal
        subStack.alignment = .centerY
        subStack.spacing = 7
        subStack.edgeInsets = NSEdgeInsets(top: 6, left: 11, bottom: 6, right: 11)
        subStack.translatesAutoresizingMaskIntoConstraints = false
        subBar.addSubview(subStack)
        NSLayoutConstraint.activate([
            subStack.leadingAnchor.constraint(equalTo: subBar.leadingAnchor),
            subStack.trailingAnchor.constraint(equalTo: subBar.trailingAnchor),
            subStack.topAnchor.constraint(equalTo: subBar.topAnchor),
            subStack.bottomAnchor.constraint(equalTo: subBar.bottomAnchor)
        ])

        // Line widths
        let widths: [(CGFloat, CGFloat, String)] = [(2.0, 6, L10n.tr("细", "Thin")), (3.5, 10, L10n.tr("中", "Medium")), (6.0, 14, L10n.tr("粗", "Thick"))]
        for (lw, dotSize, tip) in widths {
            let btn = ActionButton(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
            btn.isBordered = false
            btn.title = ""
            btn.toolTip = L10n.tr("粗细：\(tip)", "Width: \(tip)")
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 13
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 26),
                btn.heightAnchor.constraint(equalToConstant: 26)
            ])
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.backgroundColor = NSColor.white.cgColor
            dot.layer?.cornerRadius = dotSize / 2
            dot.translatesAutoresizingMaskIntoConstraints = false
            btn.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: dotSize),
                dot.heightAnchor.constraint(equalToConstant: dotSize)
            ])
            btn.tag = Int(lw * 10)
            btn.onClick = { [weak self] in
                guard let self else { return }
                self.activeLineWidth = lw
                AppSettingsStore.shared.lastAnnotationLineWidth = lw
                if let tf = self.activeTextField {
                    self.applyStyle(to: tf, color: self.activeColor, hasBackground: self.activeTextHasBackground, fontSize: max(16, lw * 5.5))
                }
                if let selID = self.selectedAnnotationID {
                    self.history.mutate(id: selID) { item in
                        item.lineWidth = lw
                        if item.tool == .text {
                            item.fontSize = max(16, lw * 5.5)
                        }
                    }
                    self.needsDisplay = true
                }
                self.refreshSubToolbarHighlights()
            }
            widthButtons.append(btn)
            subStack.addArrangedSubview(btn)
        }

        subStack.addArrangedSubview(makeSeparator())

        // Color swatches
        for (idx, color) in RGBAColor.palette.enumerated() {
            let btn = ActionButton(frame: NSRect(x: 0, y: 0, width: 21, height: 21))
            btn.isBordered = false
            btn.title = ""
            btn.wantsLayer = true
            btn.layer?.backgroundColor = color.cgColor
            btn.layer?.cornerRadius = 10.5
            btn.layer?.borderWidth = 1.5
            btn.layer?.borderColor = NSColor.white.withAlphaComponent(0.45).cgColor
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 21),
                btn.heightAnchor.constraint(equalToConstant: 21)
            ])
            btn.tag = idx
            btn.onClick = { [weak self] in
                guard let self else { return }
                self.activeColor = color
                AppSettingsStore.shared.lastAnnotationColorIndex = idx
                if let tf = self.activeTextField {
                    self.applyStyle(to: tf, color: color, hasBackground: self.activeTextHasBackground, fontSize: max(16, self.activeLineWidth * 5.5))
                }
                if let selID = self.selectedAnnotationID {
                    self.history.mutate(id: selID) { $0.color = color }
                    self.needsDisplay = true
                }
                self.refreshSubToolbarHighlights()
            }
            colorButtons.append(btn)
            subStack.addArrangedSubview(btn)
        }

        // Text badge background toggle (visible for text tool / selected text)
        let bgToggle = ActionButton()
        bgToggle.isBordered = false
        bgToggle.title = L10n.tr("底色标签", "Badge BG")
        bgToggle.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        bgToggle.contentTintColor = .white
        bgToggle.wantsLayer = true
        bgToggle.layer?.cornerRadius = 6
        bgToggle.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bgToggle.heightAnchor.constraint(equalToConstant: 25),
            bgToggle.widthAnchor.constraint(greaterThanOrEqualToConstant: 64)
        ])
        bgToggle.onClick = { [weak self] in
            guard let self else { return }
            self.activeTextHasBackground.toggle()
            AppSettingsStore.shared.lastTextHasBackground = self.activeTextHasBackground
            if let tf = self.activeTextField {
                self.applyStyle(to: tf, color: self.activeColor, hasBackground: self.activeTextHasBackground, fontSize: max(16, self.activeLineWidth * 5.5))
            }
            if let selID = self.selectedAnnotationID, self.annotations.first(where: { $0.id == selID })?.tool == .text {
                self.history.mutate(id: selID) { $0.hasTextBackground = self.activeTextHasBackground }
                self.needsDisplay = true
            }
            self.refreshSubToolbarHighlights()
        }
        textBgToggleButton = bgToggle
        subStack.addArrangedSubview(bgToggle)

        // Rectangular mask toggle for mosaic / blur (or hold Shift while dragging)
        let rectMaskBtn = ActionButton()
        rectMaskBtn.isBordered = false
        rectMaskBtn.title = L10n.tr("矩形打码", "Rect Mask")
        rectMaskBtn.toolTip = L10n.tr("开启后拖拉规整矩形隐私框（也可按住 Shift 拖拽）", "Drag a rectangular privacy mask (or hold Shift)")
        rectMaskBtn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        rectMaskBtn.contentTintColor = .white
        rectMaskBtn.wantsLayer = true
        rectMaskBtn.layer?.cornerRadius = 6
        rectMaskBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            rectMaskBtn.heightAnchor.constraint(equalToConstant: 25),
            rectMaskBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 64)
        ])
        rectMaskBtn.onClick = { [weak self] in
            guard let self else { return }
            self.activeRectMaskMode.toggle()
            AppSettingsStore.shared.lastRectMaskMode = self.activeRectMaskMode
            self.refreshSubToolbarHighlights()
        }
        rectMaskToggleButton = rectMaskBtn
        subStack.addArrangedSubview(rectMaskBtn)

        // Delete selected annotation button
        let delBtn = ActionButton()
        delBtn.isBordered = false
        delBtn.title = L10n.tr("删除", "Delete")
        delBtn.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        delBtn.contentTintColor = .white
        delBtn.wantsLayer = true
        delBtn.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.88).cgColor
        delBtn.layer?.cornerRadius = 6
        delBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            delBtn.heightAnchor.constraint(equalToConstant: 25),
            delBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 46)
        ])
        delBtn.onClick = { [weak self] in
            self?.deleteSelectedAnnotation()
        }
        deleteSelectedButton = delBtn
        subStack.addArrangedSubview(delBtn)

        addSubview(subBar)
        subToolbarContainer = subBar
        refreshSubToolbarHighlights()
        refreshHistoryButtons()
        mainBar.setFrameSize(mainBar.fittingSize)
        subBar.setFrameSize(subBar.fittingSize)
    }

    private func makeDarkGlassBar(cornerRadius: CGFloat) -> NSVisualEffectView {
        let bar = NSVisualEffectView()
        // Force dark HUD appearance so icons remain crisp & high-contrast even over bright Light Mode screens
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.material = .hudWindow
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.88).cgColor
        bar.layer?.cornerRadius = cornerRadius
        bar.layer?.masksToBounds = true
        bar.layer?.borderWidth = 0.8
        bar.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        return bar
    }

    private func refreshHistoryButtons() {
        undoButton?.isEnabled = history.canUndo
        undoButton?.alphaValue = history.canUndo ? 1.0 : 0.34
        redoButton?.isEnabled = history.canRedo
        redoButton?.alphaValue = history.canRedo ? 1.0 : 0.34
    }

    private func makeToolbarButton(
        symbol: String,
        tooltip: String,
        tint: NSColor?,
        symbolWeight: NSFont.Weight = .medium,
        action: @escaping () -> Void
    ) -> ToolbarIconButton {
        let btn = ToolbarIconButton(
            symbol: symbol,
            tooltip: tooltip,
            tint: tint ?? NSColor.white.withAlphaComponent(0.95),
            pointSize: 17.5,
            weight: symbolWeight,
            size: NSSize(width: 34, height: 34)
        )
        btn.onClick = action
        return btn
    }

    private func makePrimaryDoneButton(tooltip: String, action: @escaping () -> Void) -> ToolbarIconButton {
        let btn = ToolbarIconButton(
            symbol: "checkmark",
            tooltip: tooltip,
            tint: .white,
            pointSize: 16.5,
            weight: .bold,
            size: NSSize(width: 40, height: 32),
            filledBackground: NSColor.systemGreen
        )
        btn.onClick = action
        return btn
    }

    private func makeSeparator() -> NSView {
        let wrap = NSView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let sep = NSView()
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
        sep.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(sep)
        NSLayoutConstraint.activate([
            wrap.widthAnchor.constraint(equalToConstant: 9),
            wrap.heightAnchor.constraint(equalToConstant: 22),
            sep.centerXAnchor.constraint(equalTo: wrap.centerXAnchor),
            sep.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            sep.widthAnchor.constraint(equalToConstant: 1),
            sep.heightAnchor.constraint(equalToConstant: 20)
        ])
        return wrap
    }

    private func selectTool(_ tool: AnnotationTool) {
        commitActiveTextFieldIfNeeded()
        activeTool = tool
        if tool != .none {
            selectedAnnotationID = nil
        }
        for (t, btn) in toolButtons {
            btn.isActive = (t == tool)
        }
        refreshSubToolbarHighlights()
        positionAndShowToolbars()
        needsDisplay = true
    }

    private func refreshSubToolbarHighlights() {
        for btn in widthButtons {
            let isMatch = abs(CGFloat(btn.tag) / 10.0 - activeLineWidth) < 0.2
            btn.layer?.backgroundColor = isMatch ? NSColor.systemBlue.withAlphaComponent(0.65).cgColor : NSColor.clear.cgColor
        }
        for (idx, btn) in colorButtons.enumerated() {
            let isMatch = RGBAColor.palette[idx] == activeColor
            btn.layer?.borderWidth = isMatch ? 2.5 : 1.0
            btn.layer?.borderColor = isMatch ? NSColor.systemBlue.cgColor : NSColor.white.withAlphaComponent(0.45).cgColor
        }

        let selectedItem = selectedAnnotationID.flatMap { id in annotations.first(where: { $0.id == id }) }
        let showTextToggle = (activeTool == .text) || (selectedItem?.tool == .text)
        textBgToggleButton?.isHidden = !showTextToggle
        textBgToggleButton?.layer?.backgroundColor = activeTextHasBackground
            ? NSColor.systemBlue.withAlphaComponent(0.75).cgColor
            : NSColor.white.withAlphaComponent(0.14).cgColor

        let showMaskToggle = (activeTool == .mosaic || activeTool == .blur)
        rectMaskToggleButton?.isHidden = !showMaskToggle
        rectMaskToggleButton?.layer?.backgroundColor = activeRectMaskMode
            ? NSColor.systemBlue.withAlphaComponent(0.75).cgColor
            : NSColor.white.withAlphaComponent(0.14).cgColor

        deleteSelectedButton?.isHidden = (selectedAnnotationID == nil)
    }

    func installEditorToolbars(in host: NSView) {
        guard mode == .imageEditor, let main = toolbarContainer, let sub = subToolbarContainer else { return }
        for bar in [main, sub] {
            host.addSubview(bar)
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.centerXAnchor.constraint(equalTo: host.centerXAnchor).isActive = true
        }
        main.topAnchor.constraint(equalTo: host.topAnchor, constant: 6).isActive = true
        sub.topAnchor.constraint(equalTo: main.bottomAnchor, constant: 4).isActive = true
        positionAndShowToolbars()
    }

    private func positionAndShowToolbars() {
        guard let mainBar = toolbarContainer, let subBar = subToolbarContainer else { return }
        let showSub = activeTool != .none || selectedAnnotationID != nil
        if mode == .imageEditor {
            mainBar.isHidden = false
            subBar.isHidden = !showSub
            return
        }
        let mainSize = mainBar.fittingSize
        let subSize = subBar.fittingSize

        let totalHeightNeeded = mainSize.height + (showSub ? (subSize.height + 6) : 0) + 10

        var mx = selectionRect.maxX - mainSize.width
        mx = min(max(8, mx), bounds.width - mainSize.width - 8)

        var my = selectionRect.minY - mainSize.height - 8
        var subBelowMain = true
        if my - (showSub ? subSize.height + 6 : 0) < 8 {
            // Place above selection if not enough room below
            if selectionRect.maxY + totalHeightNeeded < bounds.height - 8 {
                my = selectionRect.maxY + 8
                subBelowMain = false
            } else {
                // Place inside selection bottom
                my = max(8, selectionRect.minY + 8)
                subBelowMain = false
            }
        }

        mainBar.frame = CGRect(x: mx, y: my, width: mainSize.width, height: mainSize.height)
        mainBar.isHidden = false

        if showSub {
            let sx = min(max(8, mx), bounds.width - subSize.width - 8)
            let sy = subBelowMain ? (my - subSize.height - 6) : (my + mainSize.height + 6)
            subBar.frame = CGRect(x: sx, y: sy, width: subSize.width, height: subSize.height)
            subBar.isHidden = false
        } else {
            subBar.setFrameSize(subSize)
            subBar.isHidden = true
        }

        mainBar.layoutSubtreeIfNeeded()
        if showSub {
            subBar.layoutSubtreeIfNeeded()
        }
    }

    private func hideToolbars() {
        toolbarContainer?.isHidden = true
        subToolbarContainer?.isHidden = true
    }

    // MARK: - Actions

    private func performUndo() {
        guard history.undo() else { return }
        if let selID = selectedAnnotationID, !annotations.contains(where: { $0.id == selID }) {
            selectedAnnotationID = nil
            refreshSubToolbarHighlights()
            positionAndShowToolbars()
        }
        needsDisplay = true
    }

    private func performRedo() {
        guard history.redo() else { return }
        if let selID = selectedAnnotationID, !annotations.contains(where: { $0.id == selID }) {
            selectedAnnotationID = nil
            refreshSubToolbarHighlights()
            positionAndShowToolbars()
        }
        needsDisplay = true
    }

    private func outputImage() -> CGImage? {
        commitActiveTextFieldIfNeeded()
        if let image = renderFinalCroppedImage() { return image }
        if mode == .imageEditor {
            showToast(L10n.tr("无法生成标注图片", "Could not render annotations"))
        } else {
            onComplete(.cancelled)
        }
        return nil
    }

    private func performCopyAction() {
        guard let finalImg = outputImage() else { return }
        onComplete(.copied(finalImg, captureRegion))
    }

    private func performSaveAction() {
        guard let finalImg = outputImage() else { return }
        onComplete(.saved(finalImg, captureRegion))
    }

    private func performQuickSaveAction() {
        guard let finalImg = outputImage() else { return }
        onComplete(.quickSaved(finalImg, captureRegion))
    }

    private func performPinAction() {
        guard let finalImg = outputImage() else { return }
        onComplete(.pinned(finalImg, globalRect(fromLocal: selectionRect)))
    }

    private func performOCRAction() {
        commitActiveTextFieldIfNeeded()
        guard let finalImg = renderFinalCroppedImage() else {
            onComplete(.cancelled)
            return
        }
        onComplete(.ocr(finalImg))
    }

    private func deleteSelectedAnnotation() {
        guard let id = selectedAnnotationID else { return }
        history.remove(id: id)
        selectedAnnotationID = nil
        refreshSubToolbarHighlights()
        positionAndShowToolbars()
        needsDisplay = true
    }

    private func performBeautifyAction() {
        commitActiveTextFieldIfNeeded()
        guard let finalImg = renderFinalCroppedImage() else {
            onComplete(.cancelled)
            return
        }
        onComplete(.beautify(finalImg))
    }

    private func performQRAction() {
        commitActiveTextFieldIfNeeded()
        guard let finalImg = renderFinalCroppedImage() else {
            onComplete(.cancelled)
            return
        }
        onComplete(.qrCode(finalImg))
    }

    private func performScrollingAction() {
        commitActiveTextFieldIfNeeded()
        onComplete(.startScrolling(globalRect(fromLocal: selectionRect)))
    }

    private func performRecordAction() {
        commitActiveTextFieldIfNeeded()
        onComplete(.startRecording(globalRect(fromLocal: selectionRect)))
    }

    public func clearSelectionFromSibling() {
        if case .idle = state, selectionRect == .zero { return }
        resetToIdle()
    }

    private func resetToIdle() {
        commitActiveTextFieldIfNeeded()
        selectionRect = .zero
        sizing = .free
        history.reset()
        selectedAnnotationID = nil
        activeTool = .none
        isActivelyAdjustingSelection = false
        state = .idle
        hideToolbars()
        needsDisplay = true
    }

    // MARK: - Helpers

    private func selectionBaseImage() -> CGImage? {
        if mode == .imageEditor { return snapshot.cgImage }
        return ScreenCaptureService.cropSnapshot(snapshot, localAppKitRect: selectionRect)
    }

    private func renderFinalCroppedImage() -> CGImage? {
        guard let cropped = selectionBaseImage() else {
            return nil
        }
        if annotations.isEmpty { return cropped }
        return AnnotationRenderer.renderFinalImage(
            baseImage: cropped,
            selectionSize: selectionRect.size,
            annotations: annotations
        )
    }

    private func ensureEffectCacheIfNeeded() {
        let needsMosaic = (activeTool == .mosaic) || annotations.contains(where: { $0.tool == .mosaic })
        let needsBlur = (activeTool == .blur) || annotations.contains(where: { $0.tool == .blur })
        guard needsMosaic || needsBlur else { return }

        // Defer expensive CoreImage Gaussian blur recomputation while user is actively dragging/resizing selection
        if isActivelyAdjustingSelection && cachedSelectionBaseImage != nil {
            return
        }

        if cachedSelectionRectForEffects != selectionRect {
            cachedSelectionRectForEffects = selectionRect
            cachedSelectionBaseImage = selectionBaseImage()
            cachedSelectionMosaicImage = nil
            cachedSelectionBlurImage = nil
        }
        if needsMosaic && cachedSelectionMosaicImage == nil, let base = cachedSelectionBaseImage {
            cachedSelectionMosaicImage = AnnotationRenderer.makePixelatedImage(from: base, blockSize: 12 * snapshot.backingScaleFactor)
        }
        if needsBlur && cachedSelectionBlurImage == nil, let base = cachedSelectionBaseImage {
            cachedSelectionBlurImage = AnnotationRenderer.makeBlurredImage(from: base, radius: 14 * snapshot.backingScaleFactor)
        }
    }

    private func globalRect(fromLocal local: CGRect) -> CGRect {
        let origin = snapshot.screen.frame.origin
        return CGRect(x: origin.x + local.origin.x, y: origin.y + local.origin.y, width: local.width, height: local.height)
    }

    private func updateHoveredWindow() {
        if let match = localWindows.first(where: { $0.appKitFrame.contains(mouseLocation) }) {
            hoveredWindowRect = match.appKitFrame
        } else {
            hoveredWindowRect = bounds
        }
    }

    private func clampToBounds(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, pt.x), bounds.width), y: min(max(0, pt.y), bounds.height))
    }

    private func handlePoint(_ handle: ResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft:     return CGPoint(x: rect.minX, y: rect.maxY)
        case .top:         return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight:    return CGPoint(x: rect.maxX, y: rect.maxY)
        case .right:       return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottom:      return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomLeft:  return CGPoint(x: rect.minX, y: rect.minY)
        case .left:        return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func hitTestResizeHandle(at pt: CGPoint) -> ResizeHandle? {
        for handle in resizeHandles {
            let hp = handlePoint(handle, in: selectionRect)
            if hypot(pt.x - hp.x, pt.y - hp.y) <= 9 {
                return handle
            }
        }
        return nil
    }

    private func updateCursorForSelectedState(at pt: CGPoint) {
        if activeTool != .none {
            if selectionRect.contains(pt) {
                (activeTool == .text ? NSCursor.iBeam : NSCursor.crosshair).set()
            } else {
                NSCursor.arrow.set()
            }
            return
        }
        if let selID = selectedAnnotationID, let selItem = annotations.first(where: { $0.id == selID }), selectionRect.contains(pt) {
            let localPt = CGPoint(x: pt.x - selectionRect.minX, y: pt.y - selectionRect.minY)
            if AnnotationRenderer.hitTestHandle(point: localPt, item: selItem) != nil {
                NSCursor.crosshair.set()
                return
            }
            if AnnotationRenderer.hitTest(point: localPt, item: selItem) {
                NSCursor.openHand.set()
                return
            }
        }
        if let handle = hitTestResizeHandle(at: pt) {
            switch handle {
            case .left, .right: NSCursor.resizeLeftRight.set()
            case .top, .bottom: NSCursor.resizeUpDown.set()
            default: NSCursor.crosshair.set()
            }
        } else if selectionRect.contains(pt) {
            let localPt = CGPoint(x: pt.x - selectionRect.minX, y: pt.y - selectionRect.minY)
            if annotations.contains(where: { AnnotationRenderer.hitTest(point: localPt, item: $0) }) {
                NSCursor.pointingHand.set()
            } else {
                (mode == .imageEditor ? NSCursor.arrow : NSCursor.openHand).set()
            }
        } else {
            NSCursor.crosshair.set()
        }
    }

    private func applyResize(handle: ResizeHandle, initial: CGRect, deltaX: CGFloat, deltaY: CGFloat) -> CGRect {
        if case .ratio = sizing {
            let corner = handlePoint(handle, in: initial)
            let anchor = CGPoint(x: 2 * initial.midX - corner.x, y: 2 * initial.midY - corner.y)
            let point = CGPoint(x: corner.x + deltaX, y: corner.y + deltaY)
            return sizing.resize(from: anchor, to: point, in: bounds, scale: snapshot.backingScaleFactor) ?? initial
        }
        var minX = initial.minX
        var maxX = initial.maxX
        var minY = initial.minY
        var maxY = initial.maxY

        switch handle {
        case .left:        minX += deltaX
        case .right:       maxX += deltaX
        case .top:         maxY += deltaY
        case .bottom:      minY += deltaY
        case .topLeft:     minX += deltaX; maxY += deltaY
        case .topRight:    maxX += deltaX; maxY += deltaY
        case .bottomLeft:  minX += deltaX; minY += deltaY
        case .bottomRight: maxX += deltaX; minY += deltaY
        }

        let x1 = min(max(0, min(minX, maxX)), bounds.width)
        let x2 = min(max(0, max(minX, maxX)), bounds.width)
        let y1 = min(max(0, min(minY, maxY)), bounds.height)
        let y2 = min(max(0, max(minY, maxY)), bounds.height)
        return CGRect(x: x1, y: y1, width: max(12, x2 - x1), height: max(12, y2 - y1))
    }
}

/// Tactile hover-aware icon button used inside the floating screenshot & annotation toolbar.
final class ToolbarIconButton: ActionButton {
    var isActive = false {
        didSet { updateAppearance() }
    }
    private let filledBackground: NSColor?
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(
        symbol: String,
        tooltip: String,
        tint: NSColor,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        size: NSSize,
        filledBackground: NSColor? = nil
    ) {
        self.filledBackground = filledBackground
        super.init(frame: NSRect(origin: .zero, size: size))
        isBordered = false
        bezelStyle = .regularSquare
        title = ""
        toolTip = tooltip
        setAccessibilityLabel(tooltip)
        wantsLayer = true
        layer?.cornerRadius = 8
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) {
            let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            image = img.withSymbolConfiguration(cfg) ?? img
        }
        contentTintColor = tint
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height)
        ])
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    private func updateAppearance() {
        if let fill = filledBackground {
            layer?.backgroundColor = (isHovered ? fill.blended(withFraction: 0.14, of: .white) ?? fill : fill).cgColor
        } else if isActive {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.88).cgColor
        } else if isHovered && isEnabled {
            layer?.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

/// Simple closure-backed NSButton subclass for concise toolbar wiring.
class ActionButton: NSButton {
    var onClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(handleClick)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleClick() {
        onClick?()
    }
}
