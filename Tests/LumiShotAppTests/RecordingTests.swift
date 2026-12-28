import XCTest
import AppKit
import AVFoundation
import ImageIO
import LumiShotCore
@testable import LumiShot

final class RecordingTests: XCTestCase {
    func testMetersForBothPCMFormats() throws {
        for type in [AVAudioCommonFormat.pcmFormatFloat32, .pcmFormatInt16] {
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: type, sampleRate: 48000, channels: 2, interleaved: false))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
            buffer.frameLength = 4
            for channel in 0..<2 {
                for index in 0..<4 {
                    buffer.floatChannelData?[channel][index] = 0
                    buffer.int16ChannelData?[channel][index] = 0
                }
            }
            buffer.floatChannelData?[1][3] = -0.5
            buffer.int16ChannelData?[1][3] = -16384
            var sample: CMSampleBuffer?
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            XCTAssertEqual(CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false,
                makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription, sampleCount: 4,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
                sampleBufferOut: &sample), noErr)
            let pcm = try XCTUnwrap(sample)
            XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(pcm, blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList), noErr)
            var level = AudioLevel()
            level.append(pcm)
            XCTAssertEqual(level.readAndReset(), 0.8997, accuracy: 0.001)
            XCTAssertEqual(level.readAndReset(), 0)
        }
    }
}

extension RecordingTests {
    func testClipValidation() {
        typealias Clip = VideoToGIFConverter.Clip
        XCTAssertNotNil(Clip(start: 40, end: 70, duration: 70))
        for (a, b) in [(-1.0, 1.0), (0, 31), (4, 2), (4, 4), (49, 51), (.nan, 5), (0, .infinity)] {
            XCTAssertNil(Clip(start: a, end: b, duration: 50))
        }
    }

    // 前一秒黑屏，后一秒白屏，验证导出的实际内容和帧延时。
    func testClipContentAndTiming() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("片段.mp4")
        let writer = try AVAssetWriter(url: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
        ])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adapter.pixelBufferPool)
        for index in 0..<20 {
            let deadline = Date().addingTimeInterval(3)
            while !input.isReadyForMoreMediaData && Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
            guard input.isReadyForMoreMediaData else { return XCTFail("视频写入超时") }
            var buffer: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer), kCVReturnSuccess)
            let frame = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            memset(CVPixelBufferGetBaseAddress(frame), index < 10 ? 0 : 255, CVPixelBufferGetBytesPerRow(frame) * 64)
            CVPixelBufferUnlockBaseAddress(frame, [])
            XCTAssertTrue(adapter.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 10)))
        }
        writer.endSession(atSourceTime: CMTime(value: 2, timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        let original = try Data(contentsOf: url)
        let clip = try XCTUnwrap(VideoToGIFConverter.Clip(start: 1.1, end: 1.93, duration: 2))
        let result = try await VideoToGIFConverter.convert(mp4URL: url, clip: clip)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(result.url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 8)
        var seconds = 0.0
        for index in 0..<CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            seconds += try XCTUnwrap(gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
        }
        XCTAssertEqual(seconds, 0.83, accuracy: 0.005)
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let gray = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        gray.draw(frame, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(try XCTUnwrap(gray.data).load(as: UInt8.self), 230)
        let second = try await VideoToGIFConverter.convert(mp4URL: url, clip: clip)
        XCTAssertNotEqual(second.url, result.url)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testScreenshotPromiseWritesToExistingPlaceholder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("placeholder.png")
        // Simulate receiving app / Finder pre-creating an empty file at destination URL
        try Data().write(to: targetURL)

        let payload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let promise = ScreenshotPromise(png: payload)
        let exp = expectation(description: "promise write")
        var writeError: Error?
        promise.filePromiseProvider(promise, writePromiseTo: targetURL) { err in
            writeError = err
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2)
        XCTAssertNil(writeError)
        XCTAssertEqual(try Data(contentsOf: targetURL), payload)
    }
}
