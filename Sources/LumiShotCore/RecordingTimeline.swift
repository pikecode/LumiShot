import CoreMedia

/// Manages pause/resume timing and per-track monotonic PTS for multi-track MP4 recording.
/// Anchors pause intervals to the host clock (the same clock ScreenCaptureKit uses for sample PTS)
/// so pausing on a static screen never drops pause duration or starves audio after resume.
public struct RecordingTimeline: Sendable {
    public enum Track: Sendable {
        case video
        case systemAudio
        case microphone
    }

    public private(set) var sessionStarted = false
    public private(set) var isPaused = false
    public private(set) var totalPausedDuration: CMTime = .zero

    private var firstPTS: CMTime = .invalid
    private var pauseStartTime: CMTime = .invalid
    private var resumeTime: CMTime = .invalid
    private var lastVideoPTS: CMTime = .invalid
    private var lastAudioPTS: CMTime = .invalid
    private var lastMicPTS: CMTime = .invalid

    public init() {}

    public mutating func setPaused(_ paused: Bool, at hostTime: CMTime) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused {
            if sessionStarted && hostTime.isValid {
                pauseStartTime = hostTime
            }
        } else {
            if sessionStarted && pauseStartTime.isValid && hostTime.isValid {
                let delta = CMTimeSubtract(hostTime, pauseStartTime)
                if delta.isValid && delta > .zero {
                    totalPausedDuration = CMTimeAdd(totalPausedDuration, delta)
                }
            }
            pauseStartTime = .invalid
            if sessionStarted && hostTime.isValid {
                resumeTime = hostTime
            }
        }
    }

    /// Computes the retimed presentation timestamp for a sample buffer, or `nil` if the sample should be dropped.
    /// When `startsSession` is `true`, the caller should call `AVAssetWriter.startSession(atSourceTime: .zero)` before appending.
    public mutating func nextPTS(for track: Track, samplePTS pts: CMTime) -> (pts: CMTime, startsSession: Bool)? {
        guard pts.isValid, !isPaused else { return nil }

        if resumeTime.isValid && pts < resumeTime {
            return nil
        }

        var startsSession = false
        if !sessionStarted {
            guard track == .video else { return nil }
            firstPTS = pts
            sessionStarted = true
            startsSession = true
        }

        let adjusted = CMTimeSubtract(CMTimeSubtract(pts, firstPTS), totalPausedDuration)
        guard adjusted.isValid, adjusted >= .zero else { return nil }

        switch track {
        case .video:
            if lastVideoPTS.isValid && adjusted <= lastVideoPTS { return nil }
        case .systemAudio:
            if lastAudioPTS.isValid && adjusted <= lastAudioPTS { return nil }
        case .microphone:
            if lastMicPTS.isValid && adjusted <= lastMicPTS { return nil }
        }

        return (adjusted, startsSession)
    }

    /// Records a successfully appended sample timestamp so the per-track monotonic guard advances only after write succeeds.
    public mutating func recordAppended(track: Track, adjustedPTS: CMTime) {
        switch track {
        case .video:
            lastVideoPTS = adjustedPTS
        case .systemAudio:
            lastAudioPTS = adjustedPTS
        case .microphone:
            lastMicPTS = adjustedPTS
        }
    }
}
