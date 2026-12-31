
// Run ./Tests/ScreenAnalysis/make_click_fixture.sh from the project root. The launcher
// prepends the two original drawing classes. No app, window or player is run.
private let fps = 30
private let duration = 18
private let width = 1800, height = 1104
private let titleBar: CGFloat = 32
private let clicks = [54, 150, 255, 360, 465]

private extension ClickTargetView {
    // Pause briefly over each target before clicking. Vary travel time and
    // arc direction while always landing the pointer tip on its exact center.
    func pointer(at frame: Int) -> CGPoint {
        let lengths = [29, 37, 27, 30, 39]
        let arcs: [CGFloat] = [19, 35, -26, 22, -38]
        for (index, click) in clicks.enumerated() where frame <= click {
            let start = index == 0 ? CGPoint(x: 386, y: 303) : points[index - 1]
            let end = points[index]
            let length = lengths[index]
            let elapsed = frame - (click - length - 4)
            if elapsed <= 0 { return start }
            if elapsed >= length { return end }
            let u = CGFloat(elapsed) / CGFloat(length)
            let t = u * u * (3 - 2 * u)
            return CGPoint(x: start.x + (end.x - start.x) * t + 7 * sin(2 * .pi * t),
                           y: start.y + (end.y - start.y) * t + arcs[index] * sin(.pi * t))
        }
        return points[4]
    }

    func render(_ frame: Int, into buffer: CVPixelBuffer) throws -> CursorSample {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let layout = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let bytes = CVPixelBufferGetBaseAddress(buffer),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: space, bitmapInfo: layout) else { throw CocoaError(.fileWriteUnknown) }
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 2, y: -2)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)

        // This frame is synthetic. Keep that fact visible in the title bar.
        bar(0, 0, 900, titleBar, NSColor(white: 0.16, alpha: 1))
        for (i, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            dot(CGFloat(19 + i * 20), 16, 6, color)
        }
        label("Glidecut Sync Target", at: 450, 16, size: 13, weight: .semibold)
        label("SYNTHETIC", at: 844, 16, size: 11, color: muted, mono: true)
        context.translateBy(x: 0, y: titleBar)
        elapsed = Double(frame) / Double(fps)
        let point = pointer(at: frame)
        let click = clicks.firstIndex(of: frame)
        if let index = click {
            precondition(point == points[index])
            lastIndex = index
            lastTime = elapsed
            hits += 1
        }
        draw(bounds)

        context.translateBy(x: point.x, y: point.y)
        let arrow = NSBezierPath()
        arrow.move(to: .zero)
        for p in [CGPoint(x: 0, y: 19), CGPoint(x: 5, y: 14), CGPoint(x: 9, y: 22),
                  CGPoint(x: 13, y: 20), CGPoint(x: 9, y: 12), CGPoint(x: 16, y: 12)] {
            arrow.line(to: p)
        }
        arrow.close()
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 2.8
        NSColor.white.setStroke()
        arrow.stroke()
        NSColor.black.setFill()
        arrow.fill()
        return CursorSample(time: elapsed, x: point.x / 900, y: (point.y + titleBar) / 552, clicked: click != nil)
    }
}

@main
private struct ClickFixture {
    @MainActor static func main() throws {
        precondition(NSApp == nil)
        let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let output = scratch.deletingLastPathComponent().appendingPathComponent("fixture", isDirectory: true)
        let movie = scratch.appendingPathComponent("ClickTest.mov")
        let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 5_000_000, AVVideoMaxKeyFrameIntervalKey: fps
            ]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(video)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
        let scene = ClickTargetView(frame: CGRect(x: 0, y: 0, width: 900, height: 520))
        var samples: [CursorSample] = []
        let limit = Date().addingTimeInterval(120)
        for frame in 0..<(duration * fps) {
            while !video.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < limit else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
            try autoreleasepool {
                var storage: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &storage) == kCVReturnSuccess,
                      let buffer = storage else { throw CocoaError(.fileWriteUnknown) }
                samples.append(try scene.render(frame, into: buffer))
                let timestamp = CMTime(value: Int64(frame), timescale: Int32(fps))
                guard adaptor.append(buffer, withPresentationTime: timestamp) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
            }
        }
        video.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(duration), timescale: 1))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        guard done.wait(timeout: .now() + 30) == .success, writer.status == .completed else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }

        precondition(NSApp == nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(samples)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try Data(contentsOf: movie).write(to: output.appendingPathComponent("ClickTest.mov"), options: .atomic)
        try json.write(to: output.appendingPathComponent("ClickTest.cursor.json"), options: .atomic)
        print("Saved \(samples.count) synthetic frames and cursor samples in \(output.path)")
    }
}
