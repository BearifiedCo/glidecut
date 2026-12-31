import AVFoundation
import Foundation

/// Strictly offline. Read the synthetic test movie and its saved cursor data
/// through the production editor pipeline, then inspect every exported frame.
@main
enum CheckClicks {
    static let width = 1800, height = 1104, startFrame = 15, endFrame = 534
    static let taps = [54, 150, 255, 360, 465]
    static let points = [(184, 244), (1616, 244), (900, 584), (184, 924), (1616, 924)]

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, let amount = Double(args[3]), [1.0, 1.4, 1.8, 2.2, 2.6].contains(amount)
        else { throw Failure("Expected source MOV, new destination MP4 and zoom amount.") }
        let source = URL(fileURLWithPath: args[1])
        let output = URL(fileURLWithPath: args[2])
        let info = try await MoviePipeline.inspect(url: source)
        let samples = try await RecordingFiles.load(for: source)
        let clicks = samples.filter(\.clicked)
        guard !info.hasAudio, info.size == CGSize(width: width, height: height),
              samples.count == 540, clicks.count == points.count else { throw Failure("Unexpected test fixture.") }
        for (i, click) in clicks.enumerated() {
            guard abs(click.time * 30 - Double(taps[i])) < 0.001,
                  abs(click.x * Double(width) - Double(points[i].0)) < 0.01,
                  abs(click.y * Double(height) - Double(points[i].1)) < 0.01 else {
                throw Failure("Incorrect cursor sidecar for target \(i+1).")
            }
        }
        // Replay a Retina window above and left of a simulated primary display.
        // Supply only the OS observations. Use production sampling, selected-window
        // checks, idle compaction, sidecar writing and reopening before export.
        let bounds = CGRect(x: -1000, y: -220, width: width/2, height: height/2)
        var window = CursorWindow(id: 42)
        var sampler = CursorSampler(canvas: info.size, clickCount: 0)
        var history = CursorHistory()
        var counter: UInt32 = 0
        for sample in samples {
            if sample.clicked { counter += 1 }
            let location = CGPoint(x: bounds.minX + sample.x * bounds.width,
                                   y: 982 - (bounds.minY + sample.y * bounds.height))
            let point = CursorSampler.quartzPoint(location, primaryHeight: 982)
            let visible = window.visibleFrame(time: sample.time, point: point, clicked: counter != sampler.clickCount,
                                              hitTest: { 42 }, readFrame: { bounds })
            history.record(sampler.sample(time: sample.time, point: point, bounds: visible, clicks: counter))
        }
        let scratch = try RecordingFiles.newMovie(in: output.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: RecordingFiles.sidecar(for: scratch)) }
        try await RecordingFiles.save(history.samples, for: scratch)
        let track = try await RecordingFiles.load(for: scratch)
        guard track == history.samples, track.filter(\.clicked).count == taps.count, track.count < samples.count
        else { throw Failure("Cursor replay lost a click or failed to compact.") }
        print("Replayed \(samples.count) observations, saved \(track.count) positions.")
        let plan = ZoomPlan(samples: track, duration: info.duration, amount: amount)
        let trim = TrimRange(start: Double(startFrame) / 30, end: Double(endFrame) / 30)
        let start = ContinuousClock.now
        try await MoviePipeline.export(url: source, to: output, trim: trim, plan: plan, progress: { _ in })
        print("Zoom \(amount)x. Export time \(start.duration(to: .now)).")
        try await decode(output, amount: amount)
    }

    static func decode(_ file: URL, amount: Double) async throws {
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.load(.tracks)
        guard tracks.count == 1, let track = tracks.first, track.mediaType == .video else {
            throw Failure("Expected exactly one video track.")
        }
        let reader = try AVAssetReader(asset: asset)
        let frames = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        frames.alwaysCopiesSampleData = false
        reader.add(frames)
        guard reader.startReading() else { throw Failure("Cannot decode export.") }
        var index = 0
        var before = [Double](repeating: 0, count: taps.count)
        var matched = 0
        while let frame = frames.copyNextSampleBuffer() {
            guard abs(frame.presentationTimeStamp.seconds * 30 - Double(index)) < 0.002,
                  let image = frame.imageBuffer, CVPixelBufferGetWidth(image) == width,
                  CVPixelBufferGetHeight(image) == height else { throw Failure("Timing or size at frame \(index).") }
            let t = startFrame + index
            index += 1
            guard let i = taps.firstIndex(where: { $0 == t || $0 == t + 1 }) else { continue }
            // Predict a fully zoomed, edge-clamped point independently of ZoomPlan.
            func position(_ original: Int, _ edge: Int) -> Int {
                let origin = Double(original) * amount
                let shift = min(Double(edge) * (amount - 1), max(0, origin - Double(edge) / 2))
                return Int((origin - shift).rounded())
            }
            let x = position(points[i].0, width), y = position(points[i].1, height)
            // The pulse brightens a mint/blue disc. Sample the left interior
            // away from the numeral and the simulated cursor at its center.
            let left = x - Int(49 * amount)
            guard left > 6, y > 6, left+6 < width, y+6 < height,
                  CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else {
                throw Failure("Unreadable target.")
            }
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let pixels = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self)
            else { throw Failure("Missing pixels.") }
            var red = 0
            for row in (y-5)...(y+5) {
                for col in (left-5)...(left+5) {
                    red += Int(pixels[row * CVPixelBufferGetBytesPerRow(image) + 4 * col + 2])
                }
            }
            let level = Double(red)/121
            if t < taps[i] { before[i] = level; continue }
            print("Target \(i+1) at frame \(index-1), (\(x),\(y)), red \(Int(before[i])) → \(Int(level))")
            guard level > 185, level - before[i] > 50, before[i] > 25 else {
                throw Failure("Target \(i+1) did not brighten at the expected location and time.")
            }
            matched += 1
        }
        guard reader.status == .completed, index == endFrame - startFrame, matched == taps.count
        else { throw Failure("Incomplete decode or missing click.") }
        print("PASS  \(index) silent frames, \(matched) click pulses.")
    }
}
