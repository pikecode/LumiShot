import Foundation
import AVFoundation
import CoreMedia

/// Mixes multiple audio tracks in an MP4 file (e.g. system audio + microphone) into a single
/// stereo AAC track while copying the H.264 video track losslessly (passthrough, zero re-encoding).
/// This guarantees universal playback across QuickTime, browsers, WeChat, Feishu, and Slack,
/// many of which only play the first audio track when an MP4 contains two separate audio tracks.
public enum AudioTrackMixer {
    /// If the MP4 at `url` contains 2 or more audio tracks, writes a single-audio-track mixed copy
    /// alongside it and atomically replaces `url`. Returns `true` if mixing occurred.
    @discardableResult
    public static func mixDualAudioTracksIfNeeded(at url: URL) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.count >= 2 else { return false }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else { return false }

        let dir = url.deletingLastPathComponent()
        let mixedURL = dir.appendingPathComponent(".LumiShot_mix_\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: mixedURL) }

        try await mix(asset: asset, videoTrack: videoTrack, audioTracks: audioTracks, to: mixedURL)

        _ = try FileManager.default.replaceItemAt(url, withItemAt: mixedURL)
        return true
    }

    private static func mix(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        audioTracks: [AVAssetTrack],
        to outputURL: URL
    ) async throws {
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)

        // 1. Lossless video passthrough (no re-encoding!)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(videoOutput)

        let formatDescriptions = try await videoTrack.load(.formatDescriptions)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: nil,
            sourceFormatHint: formatDescriptions.first
        )
        videoInput.transform = preferredTransform
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(videoInput)

        // 2. Hardware-mixed linear PCM across all audio tracks -> single stereo AAC track
        let pcmSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcmSettings)
        audioOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(audioOutput) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(audioOutput)

        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioInput) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(audioInput)

        guard writer.startWriting() else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? CocoaError(.fileReadUnknown)
        }
        writer.startSession(atSourceTime: .zero)

        // Pump video and audio concurrently so AVAssetWriter never stalls waiting for interleaved media.
        // Each track's reader/writer pair is exclusively owned by its dedicated serial queue until group.notify.
        let vInBox = UncheckedSendableBox(videoInput)
        let vOutBox = UncheckedSendableBox(videoOutput)
        let aInBox = UncheckedSendableBox(audioInput)
        let aOutBox = UncheckedSendableBox(audioOutput)
        let readerBox = UncheckedSendableBox(reader)
        let writerBox = UncheckedSendableBox(writer)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()
            let videoQueue = DispatchQueue(label: "com.lumishot.mixer.video", qos: .userInitiated)
            let audioQueue = DispatchQueue(label: "com.lumishot.mixer.audio", qos: .userInitiated)

            group.enter()
            var videoDone = false
            vInBox.value.requestMediaDataWhenReady(on: videoQueue) {
                let vIn = vInBox.value
                let vOut = vOutBox.value
                while !videoDone && vIn.isReadyForMoreMediaData {
                    if let sample = vOut.copyNextSampleBuffer() {
                        if !vIn.append(sample) {
                            videoDone = true
                            vIn.markAsFinished()
                            group.leave()
                            return
                        }
                    } else {
                        videoDone = true
                        vIn.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }

            group.enter()
            var audioDone = false
            aInBox.value.requestMediaDataWhenReady(on: audioQueue) {
                let aIn = aInBox.value
                let aOut = aOutBox.value
                while !audioDone && aIn.isReadyForMoreMediaData {
                    if let sample = aOut.copyNextSampleBuffer() {
                        if !aIn.append(sample) {
                            audioDone = true
                            aIn.markAsFinished()
                            group.leave()
                            return
                        }
                    } else {
                        audioDone = true
                        aIn.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }

            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                let r = readerBox.value
                let w = writerBox.value
                if r.status == .failed {
                    w.cancelWriting()
                    continuation.resume(throwing: r.error ?? CocoaError(.fileReadUnknown))
                    return
                }
                w.finishWriting {
                    let finishedWriter = writerBox.value
                    if finishedWriter.status == .completed {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: finishedWriter.error ?? CocoaError(.fileWriteUnknown))
                    }
                }
            }
        }
    }
}

private struct UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
