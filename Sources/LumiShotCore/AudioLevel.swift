import CoreMedia
import AudioToolbox
import Accelerate
import Foundation

/// 复用录屏已收到的 PCM 数据，按通道取峰值，不保留声音样本。
public struct AudioLevel: Sendable {
    private var peak: Float = 0

    public init() {}

    public mutating func append(_ sample: CMSampleBuffer) {
        guard let description = sample.formatDescription,
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { return }
        try? sample.withAudioBufferList { buffers, _ in
            for buffer in buffers {
                guard let data = buffer.mData, buffer.mDataByteSize > 0 else { continue }
                if format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 {
                    var value: Float = 0
                    vDSP_maxmgv(data.assumingMemoryBound(to: Float.self), 1, &value, vDSP_Length(buffer.mDataByteSize / 4))
                    if value.isFinite { peak = max(peak, value) }
                } else if format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0, format.mBitsPerChannel == 16 {
                    let values = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Int16.self), count: Int(buffer.mDataByteSize) / 2)
                    for value in values { peak = max(peak, abs(Float(value)) / 32768) }
                }
            }
        }
    }

    /// 将 -60 至 0 dBFS 映射到 0 至 1，读取后重新计量。
    public mutating func readAndReset() -> Double {
        defer { peak = 0 }
        guard peak > 0 else { return 0 }
        return min(1, max(0, 1 + log10(Double(peak)) / 3))
    }
}
