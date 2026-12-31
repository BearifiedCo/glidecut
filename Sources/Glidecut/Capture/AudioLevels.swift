import CoreAudio
import CoreMedia
import Foundation
import Observation

/// Shared by the ScreenCaptureKit and AVCapture output queues. Only the scalar
/// peak leaves the callback. No sample data is retained or played back.
enum AudioPeak {
    static func measure(_ sampleBuffer: CMSampleBuffer) -> Double? {
        guard sampleBuffer.isValid, sampleBuffer.dataReadiness == .ready,
              sampleBuffer.numSamples > 0,
              let description = sampleBuffer.formatDescription, description.mediaType == .audio,
              let format = description.audioStreamBasicDescription,
              format.mFormatID == kAudioFormatLinearPCM, format.mChannelsPerFrame > 0 else { return nil }

        let frames = sampleBuffer.numSamples
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let channels = planar ? 1 : Int(format.mChannelsPerFrame)
        let frameSize = Int(format.mBytesPerFrame)
        guard frameSize > 0, frameSize.isMultiple(of: channels),
              let pcm = PCM(format, width: frameSize / channels) else { return nil }

        return try? sampleBuffer.withAudioBufferList { buffers, _ -> Double? in
            guard buffers.count == (planar ? Int(format.mChannelsPerFrame) : 1) else { return nil }
            var peak: Double?
            for buffer in buffers {
                guard let base = buffer.mData, buffer.mNumberChannels == channels,
                      Int(buffer.mDataByteSize) / frameSize >= frames else { return nil }
                for offset in stride(from: 0, to: frames * frameSize, by: pcm.width) {
                    let value = pcm.value(at: base.advanced(by: offset))
                    guard value.isFinite else { continue }
                    peak = max(peak ?? 0, abs(value))
                }
            }
            return peak.map { min(1, $0) }
        }
    }

    /// Float32/64, signed or unsigned integer PCM up to 32 bits, including
    /// packed 24-bit samples and 24-bit samples in 32-bit USB input frames.
    private struct PCM {
        let width: Int
        let floating: Bool
        let bigEndian: Bool
        let shift: Int
        let mask: UInt32
        let sign: UInt32
        let midpoint: Double

        init?(_ format: AudioStreamBasicDescription, width: Int) {
            let flags = format.mFormatFlags
            let bits = Int(format.mBitsPerChannel)
            self.width = width
            floating = flags & kAudioFormatFlagIsFloat != 0
            bigEndian = flags & kAudioFormatFlagIsBigEndian != 0
            if floating {
                guard (width == 4 || width == 8), bits == width * 8 else { return nil }
            } else {
                guard (1...4).contains(width), (1...(width * 8)).contains(bits) else { return nil }
            }
            shift = flags & kAudioFormatFlagIsAlignedHigh != 0 ? width * 8 - bits : 0
            mask = UInt32.max >> max(0, 32 - bits)
            let half: UInt32 = floating ? 0 : 1 << (bits - 1)
            sign = flags & kAudioFormatFlagIsSignedInteger != 0 ? half : 0
            midpoint = Double(half)
        }

        func value(at pointer: UnsafeRawPointer) -> Double {
            let raw: UInt32
            switch width {
            case 1:
                raw = UInt32(pointer.load(as: UInt8.self))
            case 2:
                let word = pointer.loadUnaligned(as: UInt16.self)
                raw = UInt32(bigEndian ? UInt16(bigEndian: word) : UInt16(littleEndian: word))
            case 3:
                let a = UInt32(pointer.load(as: UInt8.self))
                let b = UInt32(pointer.load(fromByteOffset: 1, as: UInt8.self))
                let c = UInt32(pointer.load(fromByteOffset: 2, as: UInt8.self))
                raw = bigEndian ? a << 16 | b << 8 | c : c << 16 | b << 8 | a
            case 4:
                let word = pointer.loadUnaligned(as: UInt32.self)
                raw = bigEndian ? UInt32(bigEndian: word) : UInt32(littleEndian: word)
                if floating { return Double(Float(bitPattern: raw)) }
            default: // Float64
                let word = pointer.loadUnaligned(as: UInt64.self)
                return Double(bitPattern: bigEndian ? UInt64(bigEndian: word) : UInt64(littleEndian: word))
            }
            // Flip the sign bit to center two's-complement and unsigned data
            // on the same midpoint. This also handles the most negative Int.
            return Double(((raw >> shift) & mask) ^ sign) / midpoint - 1
        }
    }
}

struct MeterReading: Equatable, Sendable {
    let level: Double
    let peak: Double
    let decibels: Double
    let receiving: Bool

    static let idle = MeterReading(level: 0, peak: 0, decibels: -60, receiving: false)
}

/// Instant attack, 42 dB/s release and a short peak hold. Use elapsed time so
/// different devices, sample rates and UI refresh rates have the same decay.
struct MeterEnvelope {
    private var lastInput = -Double.infinity
    private var levelDB = -60.0
    private var levelTime = -Double.infinity
    private var peakDB = -60.0
    private var peakTime = -Double.infinity

    mutating func receive(_ amplitude: Double, at time: Double) {
        guard amplitude.isFinite, amplitude >= 0, time.isFinite, time >= lastInput else { return }
        let input = 20 * log10(max(0.001, min(1, amplitude)))
        let previous = reading(at: time)
        lastInput = time
        if input >= previous.decibels {
            levelDB = input
            levelTime = time
        }
        if !previous.receiving || input >= heldPeak(at: time) {
            peakDB = input
            peakTime = time
        }
    }

    func reading(at time: Double) -> MeterReading {
        let age = time - lastInput
        guard age >= 0, age < 0.75 else { return .idle }
        // Bridge the normal gap between two 30 Hz updates without flicker.
        let current = max(-60, levelDB - max(0, time - levelTime - 0.045) * 42)
        let held = max(current, heldPeak(at: time))
        return MeterReading(level: (current + 60) / 60, peak: (held + 60) / 60,
                            decibels: current, receiving: true)
    }

    private func heldPeak(at time: Double) -> Double {
        peakDB - max(0, time - peakTime - 0.4) * 30
    }
}

@MainActor @Observable
final class AudioLevels {
    @ObservationIgnored private var envelopes: [AudioChannel: MeterEnvelope] = [:]
    @ObservationIgnored private var timer: Task<Void, Never>?
    private var readings: [AudioChannel: MeterReading] = [:]

    func reading(_ channel: AudioChannel) -> MeterReading { readings[channel] ?? .idle }

    func receive(_ channel: AudioChannel, peak: Double) {
        guard peak.isFinite, peak >= 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        envelopes[channel, default: MeterEnvelope()].receive(peak, at: now)
        // Publish attacks immediately. Decay is driven only by the timer.
        if let next = envelopes[channel]?.reading(at: now) {
            let current = reading(channel)
            if !current.receiving || next.level > current.level { readings[channel] = next }
        }
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(34)) } catch { return }
                guard let self else { return }
                self.update(at: ProcessInfo.processInfo.systemUptime)
                if self.envelopes.isEmpty {
                    self.timer = nil
                    return
                }
            }
        }
    }

    private func update(at time: Double) {
        for (channel, envelope) in envelopes {
            let value = envelope.reading(at: time)
            if reading(channel) != value { readings[channel] = value }
            if !value.receiving { envelopes[channel] = nil }
        }
    }

    func reset() {
        timer?.cancel()
        timer = nil
        envelopes.removeAll()
        readings.removeAll()
    }
}
