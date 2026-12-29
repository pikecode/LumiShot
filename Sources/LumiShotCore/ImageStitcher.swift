import Foundation
import CoreGraphics

/// Thread-safe, high-precision vertical scrolling screenshot stitcher.
/// Handles fixed headers/footers (e.g. sticky navbars or status bars), skips duplicate frames,
/// ignores scrollbar margins, and stitches newly revealed bottom content smoothly.
public final class ImageStitcher: @unchecked Sendable {
    public struct StitchUpdate: Sendable {
        public let appendedPixels: Int
        public let totalHeight: Int
        public let frameCount: Int
        public let wasDuplicate: Bool
        public let matchFailed: Bool
        public let matchConfidence: Double
        public fileprivate(set) var heightLimitReached = false
    }

    private struct GrayFrame {
        let width: Int
        let height: Int
        let pixels: [UInt8]
    }

    private let lock = NSLock()

    /// Accumulated stitched strips (top-to-bottom in CGImage coordinates: row 0 is top).
    /// Stored as Foundation Data so bridging to CFData for CGImage creation is zero-copy.
    private var stitchedRGBA = Data()
    private var canvasWidth: Int = 0
    private var canvasHeight: Int = 0

    /// Previous raw grayscale frame for overlap detection & sticky header/footer estimation.
    private var lastFrameGray: GrayFrame?
    private var lastFrameHeight: Int = 0

    /// Detected sticky footer height in pixels (kept at the very bottom when exporting).
    private var detectedFooterHeight: Int = 0

    /// Incremental lightweight thumbnail buffer so live sidebar previews never copy the full-resolution stitchedRGBA.
    private var thumbRGBA = Data()
    private var thumbWidth: Int = 0
    private var thumbHeight: Int = 0
    private var thumbFooterRows: Int = 0
    private let previewMaxWidth: Int = 240

    private var _acceptedFrameCount: Int = 0
    public var acceptedFrameCount: Int {
        lock.withLock { _acceptedFrameCount }
    }
    public let maxTotalHeight: Int

    public init(maxTotalHeight: Int = 32_000) {
        self.maxTotalHeight = maxTotalHeight
    }

    public func reset() {
        lock.withLock {
            resetLocked()
        }
    }

    private func resetLocked() {
        stitchedRGBA = Data()
        canvasWidth = 0
        canvasHeight = 0
        lastFrameGray = nil
        lastFrameHeight = 0
        detectedFooterHeight = 0
        thumbRGBA = Data()
        thumbWidth = 0
        thumbHeight = 0
        thumbFooterRows = 0
        _acceptedFrameCount = 0
    }

    /// Appends a new vertically scrolled frame. Returns update metadata.
    @discardableResult
    public func appendFrame(_ image: CGImage) -> StitchUpdate {
        lock.withLock {
            appendFrameLocked(image)
        }
    }

    private func appendFrameLocked(_ image: CGImage) -> StitchUpdate {
        let width = image.width
        let height = image.height
        let limit = StitchUpdate(appendedPixels: 0, totalHeight: canvasHeight, frameCount: _acceptedFrameCount,
                                 wasDuplicate: false, matchFailed: false, matchConfidence: 0, heightLimitReached: true)
        guard height <= maxTotalHeight, canvasHeight < maxTotalHeight else { return limit }
        guard width >= 16, height >= 24 else {
            return StitchUpdate(appendedPixels: 0, totalHeight: canvasHeight, frameCount: _acceptedFrameCount, wasDuplicate: true, matchFailed: false, matchConfidence: 0)
        }

        guard let rgba = extractRGBA(from: image) else {
            return StitchUpdate(appendedPixels: 0, totalHeight: canvasHeight, frameCount: _acceptedFrameCount, wasDuplicate: true, matchFailed: false, matchConfidence: 0)
        }
        let gray = makeGrayscale(fromRGBA: rgba, width: width, height: height)

        // First frame initializes canvas
        if lastFrameGray == nil || width != canvasWidth {
            canvasWidth = width
            canvasHeight = height
            stitchedRGBA = Data(rgba)
            lastFrameGray = gray
            lastFrameHeight = height
            detectedFooterHeight = 0
            _acceptedFrameCount = 1

            // Initialize incremental thumbnail buffer
            thumbWidth = min(width, previewMaxWidth)
            thumbRGBA = Data()
            thumbHeight = 0
            thumbFooterRows = 0
            appendDownsampledRowsToThumbnail(fromRGBA: rgba, srcWidth: width, startRow: 0, endRow: height)

            return StitchUpdate(appendedPixels: height, totalHeight: canvasHeight, frameCount: _acceptedFrameCount, wasDuplicate: false, matchFailed: false, matchConfidence: 1.0, heightLimitReached: canvasHeight == maxTotalHeight)
        }

        guard let prevGray = lastFrameGray else {
            return StitchUpdate(appendedPixels: 0, totalHeight: canvasHeight, frameCount: _acceptedFrameCount, wasDuplicate: true, matchFailed: false, matchConfidence: 0)
        }

        // Ignore left/right 6% margins to avoid scrollbars and subtle window border noise
        let marginX = max(2, width / 16)
        let xStart = marginX
        let xEnd = max(xStart + 4, width - marginX)

        // 1. Detect sticky header & sticky footer by comparing identical top/bottom rows
        let minH = min(prevGray.height, gray.height)
        let rawStickyTop = measureIdenticalTopRows(prev: prevGray, curr: gray, xStart: xStart, xEnd: xEnd, maxRows: minH / 3)
        let rawStickyBottom = measureIdenticalBottomRows(prev: prevGray, curr: gray, xStart: xStart, xEnd: xEnd, maxRows: minH / 3)

        // Avoid misidentifying uniform blank white margins as sticky headers/footers:
        // Require a real boundary or internal texture/contrast before treating identical rows as sticky chrome.
        let stickyTop = (rawStickyTop > 0 && hasNonUniformContent(frame: gray, startRow: 0, rowCount: rawStickyTop, xStart: xStart, xEnd: xEnd)) ? rawStickyTop : 0
        let stickyBottom = (rawStickyBottom > 0 && hasNonUniformContent(frame: gray, startRow: gray.height - rawStickyBottom, rowCount: rawStickyBottom, xStart: xStart, xEnd: xEnd)) ? rawStickyBottom : 0

        // If almost the whole frame is identical, user hasn't scrolled (or reached bottom)
        let bodyStart = stickyTop
        let bodyEnd = minH - stickyBottom
        if bodyEnd - bodyStart < 16 {
            return StitchUpdate(appendedPixels: 0, totalHeight: canvasHeight, frameCount: _acceptedFrameCount, wasDuplicate: true, matchFailed: false, matchConfidence: 1.0)
        }

        let fullDiff = meanAbsDiff(
            prev: prevGray, prevStartRow: bodyStart,
            curr: gray, currStartRow: bodyStart,
            rowCount: bodyEnd - bodyStart,
            xStart: xStart, xEnd: xEnd
        )
        if fullDiff < 1.8 {
            return StitchUpdate(appendedPixels: 0, totalHeight: canvasHeight, frameCount: _acceptedFrameCount, wasDuplicate: true, matchFailed: false, matchConfidence: 1.0)
        }

        // 2. Find vertical downward scroll offset `deltaY` such that:
        //    prev[row + deltaY] ~= curr[row]  for rows in the overlap body region.
        //    That is: content that was near the bottom of prev moved UP by deltaY in curr.
        let searchResult = findVerticalShift(
            prev: prevGray,
            curr: gray,
            stickyTop: stickyTop,
            stickyBottom: stickyBottom,
            xStart: xStart,
            xEnd: xEnd
        )

        guard let shift = searchResult, shift.deltaY > 0 else {
            return StitchUpdate(appendedPixels: 0, totalHeight: canvasHeight, frameCount: _acceptedFrameCount, wasDuplicate: false, matchFailed: true, matchConfidence: 0)
        }

        let deltaY = shift.deltaY
        // 在修改画布前计入固定底栏的高度变化。
        let newContentEndRow = height - stickyBottom
        let newContentStartRow = max(stickyTop, newContentEndRow - deltaY)
        let actualAppended = max(0, newContentEndRow - newContentStartRow)
        let oldFooter = _acceptedFrameCount == 1 ? stickyBottom : detectedFooterHeight
        guard canvasHeight - oldFooter + actualAppended + stickyBottom <= maxTotalHeight else { return limit }

        // 3. Stitch newly revealed rows into canvas
        let rowBytes = width * 4

        // If previous canvas ended with a sticky footer, trim it before appending new scrolling body rows
        if detectedFooterHeight > 0, detectedFooterHeight < canvasHeight {
            let trimBytes = detectedFooterHeight * rowBytes
            stitchedRGBA.removeLast(trimBytes)
            canvasHeight -= detectedFooterHeight
            if thumbFooterRows > 0, thumbFooterRows < thumbHeight {
                thumbRGBA.removeLast(thumbFooterRows * thumbWidth * 4)
                thumbHeight -= thumbFooterRows
                thumbFooterRows = 0
            }
        } else if stickyBottom > 0, _acceptedFrameCount == 1, stickyBottom < canvasHeight {
            // First scroll detected a sticky footer that was part of frame 1
            let trimBytes = stickyBottom * rowBytes
            stitchedRGBA.removeLast(trimBytes)
            canvasHeight -= stickyBottom
            let estThumbFooter = max(1, Int((Double(stickyBottom) * Double(thumbWidth) / Double(width)).rounded()))
            if estThumbFooter < thumbHeight {
                thumbRGBA.removeLast(estThumbFooter * thumbWidth * 4)
                thumbHeight -= estThumbFooter
            }
        }

        // The newly revealed body rows in `curr` are the last `deltaY` rows before `stickyBottom`
        if actualAppended > 0 {
            let startByte = newContentStartRow * rowBytes
            let endByte = newContentEndRow * rowBytes
            stitchedRGBA.append(contentsOf: rgba[startByte..<endByte])
            canvasHeight += actualAppended
            appendDownsampledRowsToThumbnail(fromRGBA: rgba, srcWidth: width, startRow: newContentStartRow, endRow: newContentEndRow)
        }

        // Preserve sticky footer (if any) at the bottom
        detectedFooterHeight = stickyBottom
        if stickyBottom > 0 {
            let footerStartByte = (height - stickyBottom) * rowBytes
            stitchedRGBA.append(contentsOf: rgba[footerStartByte..<(height * rowBytes)])
            canvasHeight += stickyBottom
            let beforeFooterThumbH = thumbHeight
            appendDownsampledRowsToThumbnail(fromRGBA: rgba, srcWidth: width, startRow: height - stickyBottom, endRow: height)
            thumbFooterRows = thumbHeight - beforeFooterThumbH
        } else {
            thumbFooterRows = 0
        }

        lastFrameGray = gray
        lastFrameHeight = height
        _acceptedFrameCount += 1

        return StitchUpdate(
            appendedPixels: actualAppended,
            totalHeight: canvasHeight,
            frameCount: _acceptedFrameCount,
            wasDuplicate: false,
            matchFailed: false,
            matchConfidence: shift.confidence,
            heightLimitReached: canvasHeight == maxTotalHeight
        )
    }

    public func makeStitchedImage() -> CGImage? {
        lock.withLock {
            buildCGImage(from: stitchedRGBA, width: canvasWidth, height: canvasHeight)
        }
    }

    /// Exports the final stitched CGImage and immediately transfers/releases internal pixel buffers
    /// so peak memory does not double during finalization of tall Retina captures.
    public func takeStitchedImage() -> CGImage? {
        lock.withLock {
            let width = canvasWidth
            let height = canvasHeight
            let data = stitchedRGBA
            resetLocked()
            return buildCGImage(from: data, width: width, height: height)
        }
    }

    private func buildCGImage(from data: Data, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, data.count == width * height * 4 else {
            return nil
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    public var currentSize: CGSize {
        lock.withLock {
            CGSize(width: canvasWidth, height: canvasHeight)
        }
    }

    /// Creates a fast preview thumbnail directly from the incremental thumbnail buffer (zero full-canvas copy!).
    public func makePreviewThumbnail(maxWidth: Int = 240) -> CGImage? {
        lock.withLock {
            guard thumbWidth > 0, thumbHeight > 0, thumbRGBA.count == thumbWidth * thumbHeight * 4 else {
                return nil
            }
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard let provider = CGDataProvider(data: thumbRGBA as CFData),
                  let thumbImg = CGImage(
                    width: thumbWidth,
                    height: thumbHeight,
                    bitsPerComponent: 8,
                    bitsPerPixel: 32,
                    bytesPerRow: thumbWidth * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo,
                    provider: provider,
                    decode: nil,
                    shouldInterpolate: true,
                    intent: .defaultIntent
                  ) else { return nil }

            if thumbWidth <= maxWidth { return thumbImg }
            let ratio = CGFloat(maxWidth) / CGFloat(thumbWidth)
            let targetW = max(16, maxWidth)
            let targetH = max(16, Int((CGFloat(thumbHeight) * ratio).rounded()))
            guard let ctx = CGContext(
                data: nil, width: targetW, height: targetH,
                bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return thumbImg }
            ctx.interpolationQuality = .medium
            ctx.draw(thumbImg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            return ctx.makeImage()
        }
    }

    private func appendDownsampledRowsToThumbnail(fromRGBA rgba: [UInt8], srcWidth: Int, startRow: Int, endRow: Int) {
        let srcRows = endRow - startRow
        guard srcRows > 0, thumbWidth > 0, srcWidth > 0 else { return }
        let scale = Double(thumbWidth) / Double(srcWidth)
        let dstRows = max(1, Int((Double(srcRows) * scale).rounded()))
        let invScale = 1.0 / scale

        var strip = [UInt8](repeating: 0, count: thumbWidth * dstRows * 4)
        for dy in 0..<dstRows {
            let sy = min(endRow - 1, startRow + Int(Double(dy) * invScale))
            let srcRowBase = sy * srcWidth * 4
            let dstRowBase = dy * thumbWidth * 4
            for dx in 0..<thumbWidth {
                let sx = min(srcWidth - 1, Int(Double(dx) * invScale))
                let sIdx = srcRowBase + sx * 4
                let dIdx = dstRowBase + dx * 4
                strip[dIdx]     = rgba[sIdx]
                strip[dIdx + 1] = rgba[sIdx + 1]
                strip[dIdx + 2] = rgba[sIdx + 2]
                strip[dIdx + 3] = rgba[sIdx + 3]
            }
        }
        thumbRGBA.append(contentsOf: strip)
        thumbHeight += dstRows
    }

    // MARK: - Private Helpers

    private struct ShiftMatch {
        let deltaY: Int
        let confidence: Double
    }

    private func findVerticalShift(
        prev: GrayFrame,
        curr: GrayFrame,
        stickyTop: Int,
        stickyBottom: Int,
        xStart: Int,
        xEnd: Int
    ) -> ShiftMatch? {
        let bodyTop = stickyTop
        let bodyBottom = min(prev.height, curr.height) - stickyBottom
        let bodyHeight = bodyBottom - bodyTop
        guard bodyHeight >= 32 else { return nil }

        // Choose a high-texture anchor band near the bottom of `prev`'s scrollable body.
        // Using a band height around 18%-25% of bodyHeight (clamped to 24...96 px) gives strong uniqueness
        // while allowing scroll steps up to ~75% of viewport height per frame.
        let bandHeight = min(max(24, bodyHeight / 5), 96)
        let maxAnchorTop = bodyBottom - bandHeight
        let minAnchorTop = max(bodyTop, bodyBottom - bandHeight * 2)

        // Pick the band with the highest vertical+horizontal variance (avoids matching blank white margins)
        var anchorRowInPrev = maxAnchorTop
        var bestEnergy: Double = -1
        var probe = maxAnchorTop
        while probe >= minAnchorTop {
            let energy = bandEdgeEnergy(frame: prev, startRow: probe, height: bandHeight, xStart: xStart, xEnd: xEnd)
            if energy > bestEnergy {
                bestEnergy = energy
                anchorRowInPrev = probe
            }
            probe -= 8
        }

        // We search for `anchorRowInPrev` inside `curr` at `currRow = anchorRowInPrev - deltaY`.
        // Since user scrolled down, `deltaY >= 2` and `currRow >= bodyTop`.
        let maxDelta = anchorRowInPrev - bodyTop
        guard maxDelta >= 2 else { return nil }

        // Coarse pass (step 2 pixels vertically, stride 2 horizontally)
        var bestDelta = 0
        var bestMAD = Double.greatestFiniteMagnitude

        var d = 2
        while d <= maxDelta {
            let currRow = anchorRowInPrev - d
            let mad = meanAbsDiff(
                prev: prev, prevStartRow: anchorRowInPrev,
                curr: curr, currStartRow: currRow,
                rowCount: bandHeight,
                xStart: xStart, xEnd: xEnd,
                xStride: 2, yStride: 2
            )
            if mad < bestMAD {
                bestMAD = mad
                bestDelta = d
            }
            d += 2
        }

        // Fine pass around bestDelta (±4 px at full 1px resolution)
        let fineMin = max(1, bestDelta - 4)
        let fineMax = min(maxDelta, bestDelta + 4)
        var refinedDelta = bestDelta
        var refinedMAD = Double.greatestFiniteMagnitude

        for candidate in fineMin...fineMax {
            let currRow = anchorRowInPrev - candidate
            let mad = meanAbsDiff(
                prev: prev, prevStartRow: anchorRowInPrev,
                curr: curr, currStartRow: currRow,
                rowCount: bandHeight,
                xStart: xStart, xEnd: xEnd,
                xStride: 1, yStride: 1
            )
            if mad < refinedMAD {
                refinedMAD = mad
                refinedDelta = candidate
            }
        }

        // Full overlap verification across the entire overlapping body region
        let overlapRows = bodyHeight - refinedDelta
        if overlapRows >= 16 {
            let verifyMAD = meanAbsDiff(
                prev: prev, prevStartRow: bodyTop + refinedDelta,
                curr: curr, currStartRow: bodyTop,
                rowCount: overlapRows,
                xStart: xStart, xEnd: xEnd,
                xStride: 2, yStride: 2
            )
            // Accept if either anchor band or full overlap matches cleanly
            let effectiveMAD = min(refinedMAD, verifyMAD)
            if effectiveMAD > 18.0 {
                return nil
            }
            let confidence = max(0, min(1, 1.0 - (effectiveMAD / 40.0)))
            return ShiftMatch(deltaY: refinedDelta, confidence: confidence)
        } else {
            if refinedMAD > 15.0 { return nil }
            let confidence = max(0, min(1, 1.0 - (refinedMAD / 40.0)))
            return ShiftMatch(deltaY: refinedDelta, confidence: confidence)
        }
    }

    private func hasNonUniformContent(frame: GrayFrame, startRow: Int, rowCount: Int, xStart: Int, xEnd: Int) -> Bool {
        guard rowCount >= 4 else { return false }
        let endRow = min(frame.height, startRow + rowCount)
        var minLum = 255
        var maxLum = 0
        var y = startRow
        while y < endRow {
            let base = y * frame.width
            var x = xStart
            while x < xEnd {
                let lum = Int(frame.pixels[base + x])
                if lum < minLum { minLum = lum }
                if lum > maxLum { maxLum = lum }
                if maxLum - minLum >= 12 {
                    return true
                }
                x += 3
            }
            y += 2
        }
        // Also check boundary contrast against adjacent body row (for solid-color header/footer bars like dark navbars)
        let adjacentRow = (startRow == 0) ? min(frame.height - 1, endRow + 1) : max(0, startRow - 2)
        let insideRow = (startRow == 0) ? max(0, endRow - 2) : min(frame.height - 1, startRow + 1)
        let boundaryDiff = rowDiff(prev: frame, prevRow: insideRow, curr: frame, currRow: adjacentRow, xStart: xStart, xEnd: xEnd)
        return boundaryDiff >= 10.0
    }

    private func measureIdenticalTopRows(prev: GrayFrame, curr: GrayFrame, xStart: Int, xEnd: Int, maxRows: Int) -> Int {
        var count = 0
        for row in 0..<maxRows {
            let diff = rowDiff(prev: prev, prevRow: row, curr: curr, currRow: row, xStart: xStart, xEnd: xEnd)
            if diff <= 1.2 {
                count += 1
            } else {
                break
            }
        }
        // Only treat as sticky header if at least 12px tall (otherwise could just be uniform background)
        return count >= 12 ? count : 0
    }

    private func measureIdenticalBottomRows(prev: GrayFrame, curr: GrayFrame, xStart: Int, xEnd: Int, maxRows: Int) -> Int {
        var count = 0
        for offset in 0..<maxRows {
            let pRow = prev.height - 1 - offset
            let cRow = curr.height - 1 - offset
            let diff = rowDiff(prev: prev, prevRow: pRow, curr: curr, currRow: cRow, xStart: xStart, xEnd: xEnd)
            if diff <= 1.2 {
                count += 1
            } else {
                break
            }
        }
        return count >= 12 ? count : 0
    }

    private func rowDiff(prev: GrayFrame, prevRow: Int, curr: GrayFrame, currRow: Int, xStart: Int, xEnd: Int) -> Double {
        let pOffset = prevRow * prev.width
        let cOffset = currRow * curr.width
        var sum = 0
        var count = 0
        var x = xStart
        while x < xEnd {
            let a = Int(prev.pixels[pOffset + x])
            let b = Int(curr.pixels[cOffset + x])
            sum += abs(a - b)
            count += 1
            x += 2
        }
        return count > 0 ? Double(sum) / Double(count) : 0
    }

    private func meanAbsDiff(
        prev: GrayFrame, prevStartRow: Int,
        curr: GrayFrame, currStartRow: Int,
        rowCount: Int,
        xStart: Int, xEnd: Int,
        xStride: Int = 2,
        yStride: Int = 1
    ) -> Double {
        guard rowCount > 0 else { return 255.0 }
        var total = 0
        var samples = 0
        var y = 0
        while y < rowCount {
            let pBase = (prevStartRow + y) * prev.width
            let cBase = (currStartRow + y) * curr.width
            var x = xStart
            while x < xEnd {
                total += abs(Int(prev.pixels[pBase + x]) - Int(curr.pixels[cBase + x]))
                samples += 1
                x += xStride
            }
            y += yStride
        }
        return samples > 0 ? Double(total) / Double(samples) : 255.0
    }

    private func bandEdgeEnergy(frame: GrayFrame, startRow: Int, height: Int, xStart: Int, xEnd: Int) -> Double {
        var energy = 0
        var samples = 0
        let endRow = min(frame.height - 1, startRow + height)
        var y = startRow
        while y < endRow {
            let base = y * frame.width
            let nextBase = (y + 1) * frame.width
            var x = xStart
            while x < xEnd - 1 {
                let p = Int(frame.pixels[base + x])
                let right = Int(frame.pixels[base + x + 1])
                let down = Int(frame.pixels[nextBase + x])
                energy += abs(p - right) + abs(p - down)
                samples += 1
                x += 3
            }
            y += 2
        }
        return samples > 0 ? Double(energy) / Double(samples) : 0
    }

    private func extractRGBA(from image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let ok = buffer.withUnsafeMutableBytes { rawPtr -> Bool in
            guard let ptr = rawPtr.baseAddress,
                  let ctx = CGContext(
                    data: ptr,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? buffer : nil
    }

    private func makeGrayscale(fromRGBA rgba: [UInt8], width: Int, height: Int) -> GrayFrame {
        let total = width * height
        var gray = [UInt8](repeating: 0, count: total)
        for i in 0..<total {
            let idx = i * 4
            // Fast luminance approximation (0.299R + 0.587G + 0.114B)
            let r = Int(rgba[idx])
            let g = Int(rgba[idx + 1])
            let b = Int(rgba[idx + 2])
            gray[i] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
        }
        return GrayFrame(width: width, height: height, pixels: gray)
    }
}
