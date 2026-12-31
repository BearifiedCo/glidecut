// Run ./script/make_launch_video.sh from the repository. This is a motion-graphics
// renderer, not a capture session. The demo is a fresh export of the bundled example.
import AppKit
import AVFoundation
import CoreText
import VideoToolbox

private let fps = 30, seconds = 32
private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
private let bitmap = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
private let white = 0xFAFDFE, mint = 0x6EF2C7, blue = 0x48C8FF, gray = 0xC5D6DF
private let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
private let assets = root.appendingPathComponent("Assets")
private let output = root.appendingPathComponent("dist/Glidecut Launch.mp4")

private func color(_ tint: Int, _ alpha: CGFloat = 1) -> CGColor {
    let components = [16, 8, 0].map { CGFloat((tint >> $0) & 0xFF) / 255 }
    return CGColor(colorSpace: sRGB, components: components + [alpha])!
}

private func mix(_ from: CGFloat, _ to: CGFloat, _ u: CGFloat) -> CGFloat { from + (to - from) * u }
private func ease(_ t: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
    let u = min(1, max(0, (t-start)/(end-start)))
    return u*u*u*(u*(6*u-15)+10)
}

private extension CGRect {
    func tween(_ next: CGRect, _ t: CGFloat) -> CGRect {
        .init(x: mix(minX, next.minX, t), y: mix(minY, next.minY, t),
              width: mix(width, next.width, t), height: mix(height, next.height, t))
    }
    func relative(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        .init(x: minX + x*width, y: minY + y*height, width: w*width, height: h*height)
    }
    func inset(_ amount: CGFloat) -> CGRect { insetBy(dx: amount, dy: amount) }
    func path(_ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: self, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}

private func type(_ text: String, _ size: CGFloat, _ tint: Int, _ weight: NSFont.Weight,
                  _ rounded: Bool = false, _ tracking: CGFloat = -0.035) -> CTLine {
    let plain = NSFont.systemFont(ofSize: size, weight: weight)
    let descriptor = rounded ? plain.fontDescriptor.withDesign(.rounded) : nil
    let font = descriptor.flatMap { NSFont(descriptor: $0, size: size) } ?? plain
    return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        .font: font, .foregroundColor: NSColor(cgColor: color(tint))!, .kern: size*tracking
    ]))
}

private extension CGContext {
    func layer(_ alpha: CGFloat, draw: () -> Void) {
        guard alpha > 0 else { return }
        saveGState()
        if alpha < 1 {
            setAlpha(alpha)
            beginTransparencyLayer(auxiliaryInfo: nil)
        }
        draw()
        if alpha < 1 { endTransparencyLayer() }
        restoreGState()
    }

    func image(_ image: CGImage, _ rect: CGRect, _ radius: CGFloat = 0) {
        saveGState()
        if radius > 0 { addPath(rect.path(radius)); clip() }
        translateBy(x: rect.minX, y: rect.maxY)
        scaleBy(x: 1, y: -1)
        draw(image, in: CGRect(origin: .zero, size: rect.size))
        restoreGState()
    }

    func box(_ bounds: CGRect, _ radius: CGFloat, _ tint: Int, _ opacity: CGFloat = 1) {
        setFillColor(color(tint, opacity))
        addPath(bounds.path(radius))
        fillPath()
    }

    func outline(_ path: CGPath, _ width: CGFloat, _ tint: Int, _ opacity: CGFloat = 1) {
        setStrokeColor(color(tint, opacity))
        setLineWidth(width)
        addPath(path)
        strokePath()
    }

    func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ tint: Int, _ opacity: CGFloat, _ width: CGFloat) {
        outline(CGPath(ellipseIn: .init(x: x-radius, y: y-radius, width: 2*radius, height: 2*radius),
                       transform: nil), width, tint, opacity)
    }

    func line(_ type: CTLine, _ x: CGFloat, _ y: CGFloat) {
        saveGState()
        translateBy(x: x, y: y)
        textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        textPosition = .zero
        CTLineDraw(type, self)
        restoreGState()
    }

    func title(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ phase: CGFloat,
               _ tint: Int = white, _ weight: NSFont.Weight = .bold, centered: Bool = false) {
        guard phase > 0 else { return }
        let label = type(text, size, tint, weight, false, size < 60 ? -0.015 : -0.038)
        let offset = centered ? CTLineGetTypographicBounds(label, nil, nil, nil)/2 : 0
        layer(phase) { line(label, x-offset, y + (1-phase)*size*0.6) }
    }

    func halo(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ tint: Int, _ opacity: CGFloat) {
        let ramp = [color(tint, opacity), color(tint, 0)] as CFArray
        let point = CGPoint(x: x, y: y)
        drawRadialGradient(CGGradient(colorsSpace: sRGB, colors: ramp, locations: nil)!,
                           startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
    }

    func card(_ bounds: CGRect, radius: CGFloat) {
        // Several soft strokes are cheaper than blurring the entire 1080p image for a shadow.
        for i in 1...9 {
            box(bounds.offsetBy(dx: 0, dy: 22).inset(-CGFloat(i*i)*0.86), radius+CGFloat(i*i)*0.86, 0x010713, 0.045)
        }
        box(bounds.inset(-3), radius+3, 0xD6FFFA, 0.19)
        box(bounds, radius, 0x11151B)
    }
}

private func backdrop() -> CGImage {
    let c = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                      space: sRGB, bitmapInfo: bitmap)!
    c.translateBy(x: 0, y: 1080)
    c.scaleBy(x: 1, y: -1)
    c.box(screen, 0, 0x080E19)
    c.halo(1530, -120, 1290, 0x176857, 0.6)
    c.halo(20, 1120, 1030, 0x18478A, 0.64)
    c.halo(1080, 1160, 1350, 0x111B38, 0.75)
    // Nested contours follow the shape of the sail and the G's folded arrow.
    for i in 0..<28 {
        let offset = CGFloat(i)
        let curve = CGMutablePath()
        curve.move(to: .init(x: -100, y: 508 + 26*offset))
        curve.addCurve(to: .init(x: 2030, y: 33 - 15*offset),
                       control1: .init(x: 951, y: 1950 - 7*offset),
                       control2: .init(x: 1474 + 12*offset, y: 888 - 39*offset))
        c.outline(curve, 1.3, 0x7FCCE3, 0.077)
    }
    return c.makeImage()!
}

private func imageAsset(_ name: String) throws -> CGImage {
    let location = assets.appendingPathComponent(name)
    guard let file = CGImageSourceCreateWithURL(location as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(file, 0, nil)
    else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: location]) }
    return image
}

private final class Movie {
    let reader: AVAssetReader
    let output: AVAssetReaderTrackOutput

    init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }

    func next() throws -> CGImage {
        guard let sample = output.copyNextSampleBuffer(), let pixels = CMSampleBufferGetImageBuffer(sample)
        else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        var frame: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &frame) == noErr,
              let frame else { throw CocoaError(.fileReadCorruptFile) }
        return frame
    }
}

private struct Film {
    let mark: CGImage
    let poster: CGImage
    let background = backdrop()
    let editor: CGImage
    let window: CGImage
    let demo: Movie
    let finished: Movie

    init(work: URL) async throws {
        mark = try imageAsset("GlidecutMark.png")
        poster = try imageAsset("Coast.png")
        editor = try imageAsset("EditorPreview.png")
        let url = assets.appendingPathComponent("Example.mov")
        let original = try await Movie(url)
        window = try original.next()
        original.reader.cancelReading()
        let data = try Data(contentsOf: assets.appendingPathComponent("Example.cursor.json"))
        let events = try JSONDecoder().decode([CursorSample].self, from: data)
        let demoURL = work.appendingPathComponent("demo.mp4")
        let finishedURL = work.appendingPathComponent("trimmed.mp4")
        let cameraURL = assets.appendingPathComponent("Example.camera.mov")
        // Export through the actual app renderer so the zoom, timing and camera are exact.
        try await MoviePipeline.export(url: url, to: demoURL, trim: TrimRange(start: 0, end: 11),
            plan: ZoomPlan(samples: events, duration: 11, amount: 1.8),
            camera: CameraOverlay(url: cameraURL, offset: 0)) { _ in }
        try await MoviePipeline.export(url: url, to: finishedURL, trim: TrimRange(start: 8, end: 11),
            plan: ZoomPlan(samples: [], duration: 11, amount: 1),
            camera: CameraOverlay(url: cameraURL, offset: 0, corner: .bottomRight, diameter: 0.32)) { _ in }
        demo = try await Movie(demoURL)
        finished = try await Movie(finishedURL)
    }

    func brand(_ c: CGContext, centerX: CGFloat, centerY: CGFloat, size: CGFloat, reveal: CGFloat = 1) {
        let word = type("Glidecut", size, white, .bold, true)
        let length = CTLineGetTypographicBounds(word, nil, nil, nil)
        let x = centerX - (size*1.3 + length*reveal)/2
        c.image(mark, CGRect(x: x, y: centerY - size*0.55, width: size*1.1, height: size*1.1))
        c.layer(reveal) {
            c.clip(to: CGRect(x: x+size*1.2, y: centerY-size, width: length*reveal+size*0.17, height: size*2))
            c.line(word, x+size*1.3, centerY+size*0.35)
        }
    }

    func opening(_ c: CGContext, _ t: CGFloat) {
        let reveal = ease(t, 0.26, 1.07), move = ease(t, 2.49, 3.38)
        let grow = ease(t, -0.15, 0.56)
        for i in 0...2 {
            let phase = ease(t, CGFloat(i)*0.09, 1.4+CGFloat(i)*0.13)
            c.circle(940, 481, mix(80, 815, phase), mint, (1-phase)*0.35, 1.5)
        }
        c.layer(1 - ease(t, 7.06, 7.57)) {
            brand(c, centerX: mix(960, 212, move), centerY: mix(479, 110, move),
                  size: mix(152+45*grow, 44, move), reveal: reveal)
        }
        c.title("Screen recording for Mac", 960, 681, 59, ease(t, 0.78, 1.36)*(1-ease(t, 2.39, 2.82)),
                mint, .medium, centered: true)
    }

    func capture(_ c: CGContext, _ t: CGFloat, _ player: CGRect) {
        let enter = ease(t, 2.71, 3.62)
        let lift = ease(t, 4.12, 5.17)
        let expand = ease(t, 7.04, 8)
        let display = CGRect(x: 846+(1-enter)*261, y: 205+(1-enter)*113, width: 962, height: 614)
        let windowBox = CGRect(x: display.minX+219, y: display.minY+151, width: 596, height: 335.25)
            .tween(.init(x: 805, y: 301, width: 908, height: 510.75), lift)
            .tween(player, expand)
        let fade = 1-ease(t, 6.93, 7.52)
        c.layer(fade) {
            c.title("Record a display", 106, 416, 88, ease(t, 2.88, 3.52))
            c.title("or a window.", 106, 512, 88, ease(t, 3.40, 4.04), mint)
            c.title("Add your microphone", 110, 626, 47, ease(t, 4.46, 5.08), gray, .medium)
            c.title("and system audio.", 110, 684, 47, ease(t, 4.56, 5.18), gray, .medium)
            for i in 0..<38 {
                let j = CGFloat(i)
                let phase = ease(t, 4.63+j*0.008, 5.3+j*0.008)
                let wave = sin(0.57*j + t*5) + sin(0.22*j - t*7.7)
                let h = (9 + abs(wave) * (8 + 15*sin(j/38 * .pi))) * phase
                c.box(CGRect(x: 112+j*11, y: 774-h/2, width: 6, height: h), 3, mint, phase*0.87)
            }
        }
        c.layer(enter*(1-ease(t, 6.85, 7.65))) {
            c.card(display.inset(-13), radius: 39)
            c.image(poster, display, 27)
            c.box(display, 27, 0x020817, lift*0.36)
            c.outline(display.inset(-19).path(44), 3.2, mint, 1-lift)
        }
        c.layer(enter) {
            c.card(windowBox, radius: 24)
            c.image(window, windowBox, 23)
            c.outline(windowBox.inset(-7).path(29), 4, mint, lift*(1-expand))
        }
    }

    func demoHeadline(_ c: CGContext, _ t: CGFloat) {
        let first = ease(t, 7.47, 8.06)*(1-ease(t, 11.39, 11.85))
        let second = ease(t, 11.71, 12.24)*(1-ease(t, 15.07, 15.66))
        let words = first >= second ? ("Auto zoom", " follows your clicks.") : ("Your camera overlay", " stays put.")
        let a = type(words.0, 76, mint, .bold)
        let b = type(words.1, 76, white, .bold)
        let w = CTLineGetTypographicBounds(a, nil, nil, nil)
        let x = 960 - (w + CTLineGetTypographicBounds(b, nil, nil, nil))/2
        let opacity = max(first, second)
        c.layer(opacity) {
            c.line(a, x, 129+(1-opacity)*36)
            c.line(b, x+w, 129+(1-opacity)*36)
        }
    }

    func editing(_ c: CGContext, _ t: CGFloat) {
        let arrive = ease(t, 18.42, 18.94)
        let trim = ease(t, 21.81, 22.60)
        let leave = ease(t, 24.62, 25.17)
        let frame = CGRect(x: 656, y: 147, width: 1160, height: 783)
            .tween(.init(x: 105, y: -322.25, width: 1710, height: 1154.25), trim)
        let panel = CGRect(x: frame.minX, y: mix(frame.minY, 520, trim), width: frame.width,
                           height: frame.maxY - mix(frame.minY, 520, trim))
        c.layer((1-ease(t, 21.56, 21.96))*arrive) {
            brand(c, centerX: 212, centerY: 110, size: 44)
            c.title("Move or", 107, 381, 90, ease(t, 18.74, 19.31))
            c.title("resize the", 107, 478, 90, ease(t, 18.82, 19.39))
            c.title("overlay.", 107, 575, 90, ease(t, 18.90, 19.47), mint)
            c.title("Even after recording.", 110, 686, 43, ease(t, 19.28, 19.88), gray, .medium)
        }
        c.layer(arrive*(1-leave)) {
            c.card(panel, radius: 23)
            c.addPath(panel.path(23))
            c.clip()
            c.image(editor, frame)
            let focus = ease(t, 19.42, 19.86)*(1-ease(t, 21.54, 21.87))
            c.outline(frame.relative(0.802, 0.209, 0.188, 0.133).path(12), 3, mint, focus)
        }
        c.layer(1-leave) {
            c.title("Trim your take.", 960, 289, 113, ease(t, 22.22, 22.71), white, .bold, centered: true)
            c.title("Keep the original.", 960, 380, 59, ease(t, 22.38, 22.91), mint, .medium, centered: true)
            for i in 0...1 {
                let u = ease(t, 22.78 + CGFloat(i)*0.44, 23.68+CGFloat(i)*0.44)
                c.circle(i==0 ? 258 : 1662, 754, 19+51*u, mint, sin(u * .pi), 4*(1-u)+1)
            }
        }
    }

    func endCard(_ c: CGContext, _ t: CGFloat) {
        let bloom = ease(t, 27.76, 28.61)
        c.layer(bloom) {
            brand(c, centerX: 960, centerY: 433, size: 169, reveal: ease(t, 27.87, 28.75))
        }
        c.title("Open Glidecut on your Mac", 960, 631, 52, ease(t, 28.33, 28.94), gray, .medium, centered: true)
        c.title("Choose “Try example”", 960, 726, 68, ease(t, 28.57, 29.18), mint, .bold, centered: true)
        let u = ease(t, 27.8, 29.9)
        c.circle(960, 442, mix(137, 810, u), blue, 0.2*sin(u * .pi), 1.6)
    }

    func draw(_ c: CGContext, frame: Int) throws {
        let t = CGFloat(frame)/CGFloat(fps)
        c.translateBy(x: 0, y: 1080)
        c.scaleBy(x: 1, y: -1)
        c.interpolationQuality = .medium
        let drift = sin(t*0.41)
        c.image(background, CGRect(x: -84+drift*69, y: -46+cos(t*0.39)*42, width: 2088, height: 1174.5))
        let player = CGRect(x: 248, y: 196, width: 1424, height: 801)
        if t < 8 { opening(c, t) }
        if t >= 2.7, t < 8 { capture(c, t, player) }
        if t >= 18.40, t < 25.2 { editing(c, t) }
        if t >= 8, t < 19 {
            let video = try demo.next()
            let full = ease(t, 15.01, 16.06)
            let arrive = ease(t, 18.24, 18.93)
            let target = CGRect(x: 674, y: 230, width: 883.5, height: 497)
            let bounds = player.tween(screen, full).tween(target, arrive)
            c.layer(1-ease(t, 18.80, 19)) {
                if full < 1 { c.card(bounds, radius: 24) }
                c.image(video, bounds, 24*(1-full))
                let pulse = ease(t, 12.04, 13.05)
                c.circle(376, 869, 99+35*pulse, mint, sin(.pi*pulse)*0.97, 5)
            }
        }
        if t >= 7.47, t < 15.67 { demoHeadline(c, t) }
        if t >= 25, t < 28 {
            let video = try finished.next()
            let grow = ease(t, 24.99, 25.53)
            let exit = ease(t, 27.48, 28)
            let final = CGRect(x: 676, y: 219.375, width: 1140, height: 641.25)
            let card = final.offsetBy(dx: 138*(1-grow), dy: 20*(1-grow))
            c.layer((1-exit)*grow) {
                c.card(card, radius: 25)
                c.image(video, card, 24)
                c.title("Export", 107, 485, 117, grow)
                c.title("MP4.", 107, 615, 130, grow, mint)
                c.title("H.264 video", 110, 712, 45, ease(t, 25.46, 25.97), gray, .medium)
            }
        }
        if t > 27.74 { endCard(c, t) }
    }
}

@main
private enum LaunchVideo {
    static func main() async throws {
        let work = URL(fileURLWithPath: CommandLine.arguments[1])
        let film = try await Film(work: work)
        let file = work.appendingPathComponent("Launch.mp4")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 6_000_000, AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let count = seconds*fps
        for index in 0..<count {
            let deadline = Date().addingTimeInterval(15)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < deadline else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            try autoreleasepool {
                var storage: CVPixelBuffer?
                guard let pool = adaptor.pixelBufferPool,
                      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &storage) == kCVReturnSuccess,
                      let pixels = storage else { throw CocoaError(.fileWriteUnknown) }
                do {
                    CVPixelBufferLockBaseAddress(pixels, [])
                    defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
                    guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: 1920, height: 1080,
                                            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                                            space: sRGB, bitmapInfo: bitmap) else { throw CocoaError(.fileWriteUnknown) }
                    try film.draw(c, frame: index)
                }
                let stamp = CMTime(value: Int64(index), timescale: CMTimeScale(fps))
                guard adaptor.append(pixels, withPresentationTime: stamp) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(count), timescale: CMTimeScale(fps)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: file, options: .mappedIfSafe).write(to: output, options: .atomic)
        print("Rendered \(count) silent H.264 frames to \(output.path)")
    }
}
