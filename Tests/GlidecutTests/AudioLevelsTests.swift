import AVFoundation
import XCTest
@testable import Glidecut

final class AudioLevelsTests: XCTestCase {
    private let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                            presentationTimeStamp: .zero, decodeTimeStamp: .invalid)

    func testPlanarFloatFindsPeakInRightChannelAndSkipsNonFiniteValues() throws {
        let buffer = try packet(.pcmFormatFloat32, interleaved: false) { pcm in
            let data = try XCTUnwrap(pcm.floatChannelData)
            data[0][0] = .nan
            data[0][1] = .infinity
            data[0][2] = 0.25
            data[1][7] = -0.875
        }
        XCTAssertEqual(AudioPeak.measure(buffer), 0.875)
    }

    func testInterleavedSamplesIncludeLastChannelAndNegativeFullScale() throws {
        let stereo = try packet(.pcmFormatInt16, interleaved: true) { pcm in
            let data = try XCTUnwrap(pcm.int16ChannelData)[0]
            data[0] = 1600
            data[15] = -16384
        }
        XCTAssertEqual(AudioPeak.measure(stereo), 0.5)
        let planar = try packet(.pcmFormatInt32, interleaved: false) { pcm in
            let data = try XCTUnwrap(pcm.int32ChannelData)
            data[1][4] = .min
        }
        XCTAssertEqual(AudioPeak.measure(planar), 1)
    }

    func testPackedBigEndian24BitInput() throws {
        let format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian,
            mBytesPerPacket: 3, mFramesPerPacket: 1, mBytesPerFrame: 3,
            mChannelsPerFrame: 1, mBitsPerChannel: 24, mReserved: 0
        )
        let buffer = try CMSampleBuffer(dataBuffer: nil,
                                        formatDescription: CMFormatDescription(audioStreamBasicDescription: format),
                                        numSamples: 2, sampleTimings: [timing], sampleSizes: [])
        let samples: [UInt8] = [0x20, 0, 0, 0xA0, 0, 0] // +0.25, -0.75
        try samples.withUnsafeBytes { bytes in
            let plane = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count),
                                    mData: UnsafeMutableRawPointer(mutating: bytes.baseAddress))
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: plane)
            try buffer.setDataBuffer(fromAudioBufferList: &list)
        }
        XCTAssertEqual(AudioPeak.measure(buffer), 0.75)
    }

    func testOverloadClampsAndSilenceIsDistinctFromInvalidData() throws {
        let overload = try packet(.pcmFormatFloat64, interleaved: true) { pcm in
            let data = try XCTUnwrap(pcm.audioBufferList.pointee.mBuffers.mData)
            data.storeBytes(of: -1.3 as Double, as: Double.self)
        }
        XCTAssertEqual(AudioPeak.measure(overload), 1)
        let silent = try packet(.pcmFormatFloat32, interleaved: false) { _ in }
        XCTAssertEqual(AudioPeak.measure(silent), 0)
        try silent.invalidate()
        XCTAssertNil(AudioPeak.measure(silent))
    }

    func testDecibelsReleasePeakHoldAndStaleTimeout() {
        var meter = MeterEnvelope()
        XCTAssertEqual(meter.reading(at: 0), .idle)
        meter.receive(0.1, at: 0)
        let initial = meter.reading(at: 0)
        XCTAssertTrue(initial.receiving)
        XCTAssertEqual(initial.decibels, -20, accuracy: 1e-9)
        XCTAssertEqual(initial.level, 2 / 3, accuracy: 1e-9)
        XCTAssertEqual(meter.reading(at: 0.033), initial)
        meter.receive(0, at: 0.1)
        let decaying = meter.reading(at: 0.3)
        XCTAssertLessThan(decaying.level, initial.level)
        XCTAssertEqual(decaying.peak, initial.peak)
        XCTAssertLessThan(meter.reading(at: 0.6).peak, initial.peak)
        XCTAssertEqual(meter.reading(at: 1), .idle)
        meter.receive(0, at: 1.1)
        XCTAssertEqual(meter.reading(at: 1.1), MeterReading(level: 0, peak: 0, decibels: -60, receiving: true))
    }

    func testContinuousSilentPacketsReleaseToZeroAndDoNotGoStale() {
        var meter = MeterEnvelope()
        meter.receive(2, at: 0)
        XCTAssertEqual(meter.reading(at: 0).peak, 1)
        for index in 1...90 { meter.receive(0, at: Double(index) / 30) }
        let reading = meter.reading(at: 3)
        XCTAssertTrue(reading.receiving)
        XCTAssertEqual(reading.level, 0)
        XCTAssertEqual(reading.peak, 0)
    }

    @MainActor
    func testObservableMetersHaveIndependentChannelsAndReset() {
        let levels = AudioLevels()
        levels.receive(.system, peak: .nan)
        levels.receive(.microphone, peak: 1)
        XCTAssertEqual(levels.reading(.system), .idle)
        XCTAssertEqual(levels.reading(.microphone).decibels, 0)
        levels.receive(.system, peak: 0.01)
        XCTAssertEqual(levels.reading(.system).decibels, -40, accuracy: 1e-9)
        XCTAssertEqual(levels.reading(.microphone).peak, 1)
        levels.reset()
        XCTAssertEqual(levels.reading(.microphone), .idle)
        XCTAssertEqual(levels.reading(.system), .idle)
    }

    @MainActor
    func testMissingCallbacksReturnMeterToIdleAndNextPacketRestartsIt() async throws {
        let levels = AudioLevels()
        levels.receive(.system, peak: 0.5)
        XCTAssertTrue(levels.reading(.system).receiving)
        let deadline = ContinuousClock.now + .seconds(3)
        while levels.reading(.system).receiving && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(levels.reading(.system), .idle)
        levels.receive(.system, peak: 0)
        XCTAssertTrue(levels.reading(.system).receiving)
        XCTAssertEqual(levels.reading(.system).peak, 0)
        levels.reset()
    }

    private func packet(_ kind: AVAudioCommonFormat, interleaved: Bool,
                        configure: (AVAudioPCMBuffer) throws -> Void) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: kind, sampleRate: 48_000,
                                                 channels: 2, interleaved: interleaved))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8))
        pcm.frameLength = pcm.frameCapacity
        for plane in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList) {
            memset(try XCTUnwrap(plane.mData), 0, Int(plane.mDataByteSize))
        }
        try configure(pcm)
        let buffer = try CMSampleBuffer(dataBuffer: nil, formatDescription: format.formatDescription,
                                        numSamples: Int(pcm.frameLength), sampleTimings: [timing], sampleSizes: [])
        try buffer.setDataBuffer(fromAudioBufferList: pcm.audioBufferList)
        return buffer
    }
}
