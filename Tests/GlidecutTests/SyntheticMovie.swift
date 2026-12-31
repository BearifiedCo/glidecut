import AVFoundation
import XCTest

/// Four seconds of H.264. A white 24×24 target at (75%, 25%) appears one
/// second in. Optional separate audio tracks simulate system and mic audio.
enum SyntheticMovie {
    static let width = 320, height = 192
    static func make(in folder: URL, tones: [Double] = [], sparse: Bool = false) async throws -> URL {
        let video = folder.appendingPathComponent("video.mov")
        try await writeVideo(to: video, sparse: sparse)
        guard !tones.isEmpty else { return video }

        let composition = AVMutableComposition()
        let duration = CMTimeRange(start: .zero, duration: CMTime(seconds: 4, preferredTimescale: 600))

        func add(_ url: URL, type: AVMediaType) async throws {
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: type)
            let source = try XCTUnwrap(tracks.first)
            let destination = try XCTUnwrap(composition.addMutableTrack(
                withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid
            ))
            try destination.insertTimeRange(duration, of: source, at: .zero)
        }

        try await add(video, type: .video)
        for frequency in tones {
            let tone = folder.appendingPathComponent("tone-\(frequency).m4a")
            try writeTone(frequency, to: tone)
            try await add(tone, type: .audio)
        }
        let movie = folder.appendingPathComponent("recording.mov")
        let session = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await session.export(to: movie, as: .mov)
        return movie
    }

    private static func writeTone(_ frequency: Double, to url: URL) throws {
        let rate = 48_000.0
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1
        ])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 192_000))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for i in 0..<Int(buffer.frameLength) {
            samples[i] = Float(0.25 * sin(2 * .pi * frequency * Double(i) / rate))
        }
        try file.write(from: buffer)
        file.close()
    }

    private static func writeVideo(to url: URL, sparse: Bool) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        let blank = try frame(pool, withTarget: false)
        // A gray frame at t=0.25 distinguishes the held frame from the next black one.
        let gray = sparse ? try frame(pool, withTarget: false, background: 0xff606060) : blank
        let fps: Int32 = sparse ? 4 : 24
        let marked = try frame(pool, withTarget: true)
        let deadline = ContinuousClock.now + .seconds(15)
        for i in 0..<(4 * fps) {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(for: .milliseconds(3))
            }
            let buffer = i == 1 ? gray : (i < fps ? blank : marked)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: fps)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 4, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func frame(_ pool: CVPixelBufferPool, withTarget: Bool, background: UInt32 = 0xff000000) throws -> CVPixelBuffer {
        var storage: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &storage)
        let buffer = try XCTUnwrap(storage)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width {
                let inside = (228..<252).contains(x) && (36..<60).contains(y)
                row[x] = withTarget && inside ? 0xffffffff : background
            }
        }
        return buffer
    }
}
