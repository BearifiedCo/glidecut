import AVFoundation
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import Glidecut

final class AudioMonitorTests: XCTestCase {
    /// Exercise the complete PCM → tap → observable channel → drawn bar path.
    /// A short, quiet microphone packet must never light the longer system bar.
    @MainActor
    func testBothMeterBarsRenderIndependentSampleLevels() async throws {
        let inputs = LiveInputs()
        let tap = AudioSampleTap(levels: inputs.handler())
        defer {
            tap.invalidate()
            inputs.resetLevels()
        }
        let quiet = try packet(0.01)    // −40 dBFS
        let loud = try packet(-0.5)     // −6 dBFS
        tap.queue.sync {
            tap.consume(quiet, type: .microphone)
            tap.consume(loud, type: .audio)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while AudioChannel.allCases.contains(where: { !inputs.levels.reading($0).receiving }),
              ContinuousClock.now < deadline {
            await Task.yield()
        }
        func litWidth(_ channel: AudioChannel, enabled: Bool = true) throws -> Int {
            let meter = InputMeter(inputs: inputs, channel: channel, enabled: enabled)
                .frame(width: 240, height: 16)
                .background(Color.glidePanel)
            let image = try XCTUnwrap(ImageRenderer(content: meter).cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            // Inspect the colored segments only. The dB readout begins after x = 183.
            return (0..<180).filter { x in
                guard let color = bitmap.colorAt(x: x, y: 8)?.usingColorSpace(.sRGB) else { return false }
                return color.greenComponent > 0.58
            }.count
        }
        let mic = try litWidth(.microphone)
        let system = try litWidth(.system)
        XCTAssertGreaterThan(mic, 15)
        XCTAssertGreaterThan(system, mic * 2)
        XCTAssertEqual(try litWidth(.microphone, enabled: false), 0)
        inputs.resetLevels()
        XCTAssertEqual(try litWidth(.system), 0)
    }

    func testSyntheticPacketsReachSeparateRecordingChannels() throws {
        let system = expectation(description: "System signal")
        let mic = expectation(description: "Microphone signal")
        let tap = AudioSampleTap { channel, peak in
            switch channel {
            case .system:
                XCTAssertEqual(peak, 0.75)
                system.fulfill()
            case .microphone:
                XCTAssertEqual(peak, 0.25)
                mic.fulfill()
            }
        }
        let output = try packet(-0.75)
        let input = try packet(0.25)
        tap.queue.sync {
            tap.consume(input, type: .screen)
            tap.consume(output, type: .audio)
            tap.consume(input, type: .microphone)
        }
        tap.invalidate()
        wait(for: [system, mic], timeout: 1)
    }

    private func packet(_ sample: Float) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        pcm.frameLength = 1
        try XCTUnwrap(pcm.floatChannelData)[0][0] = sample
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        let buffer = try CMSampleBuffer(dataBuffer: nil, formatDescription: format.formatDescription,
                                        numSamples: 1, sampleTimings: [timing], sampleSizes: [])
        try buffer.setDataBuffer(fromAudioBufferList: pcm.audioBufferList)
        return buffer
    }

    func testPublicationRetainsInterveningPeakThenReportsSilence() {
        var window = AudioPeakWindow()
        XCTAssertEqual(window.add(0, at: 0), 0)
        XCTAssertNil(window.add(0.92, at: 0.01))
        XCTAssertNil(window.add(0.1, at: 0.02))
        XCTAssertEqual(window.add(0, at: 0.04), 0.92)
        XCTAssertEqual(window.add(0, at: 0.08), 0)
        XCTAssertNil(window.add(.nan, at: 1))
        XCTAssertEqual(window.add(1.3, at: 1), 1)
    }

    @MainActor
    func testStopWaitsForInFlightHardwareStart() async {
        let monitor = AudioMonitor()
        let hardware = MeterProbe(blocks: true)
        let starting = Task { await monitor.replace(with: hardware) }
        await fulfillment(of: [hardware.didStart], timeout: 2)
        let stopping = Task { await monitor.stop() }
        await fulfillment(of: [hardware.invalidated], timeout: 2)
        XCTAssertFalse(hardware.stopped)
        hardware.release()
        await starting.value
        await stopping.value
        XCTAssertTrue(hardware.stopped)
    }

    @MainActor
    func testSupersededSelectionDoesNotOpenDevice() async {
        let monitor = AudioMonitor()
        let first = MeterProbe(blocks: true)
        let stale = MeterProbe()
        let latest = MeterProbe()
        let starting = Task { await monitor.replace(with: first) }
        await fulfillment(of: [first.didStart], timeout: 2)
        let switching = Task { await monitor.replace(with: stale) }
        await fulfillment(of: [first.invalidated], timeout: 2)
        let switchedAgain = Task { await monitor.replace(with: latest) }
        await fulfillment(of: [stale.invalidated], timeout: 2)
        first.release()
        await starting.value
        await switching.value
        await switchedAgain.value
        XCTAssertTrue(first.stopped)
        XCTAssertFalse(stale.started)
        XCTAssertTrue(latest.started)
        XCTAssertFalse(latest.stopped)
        await monitor.stop()
        XCTAssertTrue(latest.stopped)
    }

    @MainActor
    func testCancelledStartReleasesSession() async {
        let monitor = AudioMonitor()
        let hardware = MeterProbe(blocks: true)
        let starting = Task { await monitor.replace(with: hardware) }
        await fulfillment(of: [hardware.didStart], timeout: 2)
        starting.cancel()
        hardware.release()
        await starting.value
        XCTAssertTrue(hardware.stopped)
    }
}

/// Deterministically pause an in-flight hardware start without touching devices.
@MainActor
private final class MeterProbe: MeterSession {
    let didStart = XCTestExpectation(description: "Input started")
    let invalidated = XCTestExpectation(description: "Input invalidated")
    private(set) var started = false
    private(set) var stopped = false
    private var gate: CheckedContinuation<Void, Never>?
    private let blocks: Bool

    init(blocks: Bool = false) { self.blocks = blocks }

    func start() async {
        started = true
        didStart.fulfill()
        if blocks { await withCheckedContinuation { gate = $0 } }
    }

    func release() {
        gate?.resume()
        gate = nil
    }

    func invalidate() { invalidated.fulfill() }

    func stop() async { stopped = true }
}
