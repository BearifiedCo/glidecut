// Run with swift script/make_sample.swift to regenerate the bundled demo.
// All imagery is drawn locally. This never opens a capture device or reads the screen.
import AppKit
import AVFoundation
import CoreText
import ImageIO
import UniformTypeIdentifiers

let width = 1280, height = 720, fps = 30
let assets = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Assets")
let bounds = CGRect(x: 0, y: 0, width: width, height: height)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let ink = 0x243447, muted = 0x6F7B8B, accent = 0x355DF3, white = 0xFFFFFF
typealias Point = CGPoint

func paint(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let rgb = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: sRGB, components: rgb + [alpha])!
}

extension CGContext {
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ tint: Int, _ radius: CGFloat = 0) {
        let rect = CGRect(x: x, y: y, width: w, height: h)
        addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        setFillColor(paint(tint))
        fillPath()
    }

    func disk(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ tint: Int, _ opacity: CGFloat = 1) {
        setFillColor(paint(tint, opacity))
        fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
    }

    func shape(_ xy: [CGFloat], _ tint: Int, stroke: CGFloat? = nil, opacity: CGFloat = 1) {
        move(to: Point(x: xy[0], y: xy[1]))
        for i in stride(from: 2, to: xy.count, by: 2) { addLine(to: Point(x: xy[i], y: xy[i+1])) }
        if let stroke {
            setLineWidth(stroke)
            setLineJoin(.round)
            setLineCap(.round)
            setStrokeColor(paint(tint, opacity))
            strokePath()
        } else {
            closePath()
            setFillColor(paint(tint, opacity))
            fillPath()
        }
    }

    func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
               _ weight: NSFont.Weight = .medium, _ tint: Int = ink) {
        saveGState()
        translateBy(x: x, y: y)
        textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        textPosition = .zero
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(cgColor: paint(tint))!
        ])
        CTLineDraw(CTLineCreateWithAttributedString(attributed), self)
        restoreGState()
    }

    func fade(_ shades: [Int], _ start: CGFloat, _ end: CGFloat) {
        let colors = shades.map { paint($0) }
        drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: nil)!,
                           start: Point(x: 0, y: start), end: Point(x: 0, y: end),
                           options: [.drawsAfterEndLocation])
    }

    // A 16:9 travel poster, painted from the sky toward the foreground.
    func coast(sunset: Bool, sail: Bool) {
        let light = sunset ? 0xFFF2B4 : 0xFFF7D4
        let hills = sunset ? [0xEC8176, 0xB95771, 0x723C67, 0x432C56, 0x221E40]
                           : [0x82C7C2, 0x49AAAE, 0x247E8F, 0x1C546A, 0x102E43]
        fade(sunset ? [0xF15C7D, 0xFF9165, 0xFFDC90] : [0x2F9FC6, 0x87DCCD, 0xFFEEBA], 0, 244)
        disk(497, 186, 101, light)
        for (x, y, length): (CGFloat, CGFloat, CGFloat) in [(72, 74, 93), (117, 65, 85), (205, 74, 35),
                                                          (354, 136, 120), (318, 142, 85), (632, 97, 113)] {
            shape([x, y, x + length, y], light, stroke: 3, opacity: 0.52)
        }
        shape([0,190, 115,176, 201,130, 247,144, 275,127, 403,223, 489,194, 554,208,
               664,139, 730,154, 800,115, 800,300, 0,300], hills[0])
        shape([0,177, 83,137, 165,174, 202,165, 300,207, 375,229, 491,250, 527,242, 594,233,
               688,175, 756,169, 800,140, 800,299, 0,299], hills[1])
        shape([0,133, 98,188, 149,194, 255,237, 361,254, 457,273, 523,264, 610,251,
               726,203, 800,187, 800,302, 0,302], hills[2])
        fade(sunset ? [0xFFAD75, 0xF47772, 0x80416D] : [0x85E5D2, 0x4CB2BF, 0x1D647E], 275, 450)
        for i in 0..<34 {
            let y = CGFloat(280 + i * 5), wave = sin(CGFloat(i) * 2.4)
            let span = 58 + wave * 19 - CGFloat(i)
            shape([497 - span + wave * 23, y, 497 + span + wave * 23, y], light,
                  stroke: 3, opacity: 0.7 - CGFloat(i) * 0.016)
            let x = 103 + CGFloat((i * 143) % 562)
            shape([x, y+2, x + 12 + wave * 10, y+2], light, stroke: 1.5, opacity: 0.5)
        }
        shape([0,199, 84,228, 197,260, 262,282, 281,289, 260,300, 326,311, 310,314, 0,323], hills[3])
        shape([800,212, 740,229, 674,255, 629,271, 574,290, 656,297, 632,305, 800,309], hills[3])
        for i in 0..<40 {
            let x = CGFloat(i * 6)
            fir(x, 252 + x * 0.22, 46 + CGFloat(i*41 % 37) - x * 0.15, hills[3])
            fir(800 - x * 0.68, 247 + x * 0.2, 43 + CGFloat(i*31 % 30) - x * 0.18, hills[3])
        }
        for (x, y, r): (CGFloat, CGFloat, CGFloat) in [(305,75,12), (340,91,8), (291,108,7), (377,74,6)] {
            shape([x-r,y-3, x-3,y-1, x,y+2, x+4,y-2, x+r,y-4], hills[3], stroke: 2)
        }
        if sail {
            shape([342,347, 422,347, 408,359, 353,359], hills[4])
            shape([381,263, 381,342, 344,342], white)
            shape([386,281, 386,342, 418,342], light)
            for i in 0..<5 {
                let y = CGFloat(365 + i*5), inset = CGFloat(i*4)
                shape([355+inset, y, 406-inset, y], hills[3], stroke: 3, opacity: 0.44-inset/52)
            }
        }
        shape([0,301, 77,309, 141,337, 195,345, 235,374, 315,396, 247,404, 130,450, 0,450], hills[4])
        shape([800,303, 702,350, 676,364, 696,372, 612,407, 527,431, 463,450, 800,450], hills[4])
        for (x, y, h): (CGFloat, CGFloat, CGFloat) in [
            (4,344,219), (53,355,165), (99,361,119), (140,393,142), (168,397,106), (213,390,72),
            (654,411,65), (684,403,95), (721,393,156), (749,362,92), (783,370,200), (804,363,130)
        ] { fir(x, y, h, hills[4]) }
    }

    func fir(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat, _ tint: Int) {
        let top = y - height
        for i in 0..<5 {
            let width = height * (0.08 + CGFloat(i) * 0.02)
            let point = top + CGFloat(i) * height * 0.135
            shape([x,point, x-width,point+height*0.36, x+width,point+height*0.36], tint)
        }
        box(x-height/55, top+0.7*height, height/27, 0.33*height, tint)
    }
}

extension CGContext {
    func editor(sunset: Bool, sail: Bool, preview: Bool) {
        translateBy(x: 0, y: CGFloat(height))
        scaleBy(x: 1, y: -1)
        if preview {
            scaleBy(x: 1.6, y: 1.6)
            coast(sunset: sunset, sail: sail)
            return
        }
        box(0, 0, 1280, 720, 0xF1F3F6)
        for x in stride(from: 16, to: 989, by: 24) {
            for y in stride(from: 79, to: 720, by: 24) { disk(CGFloat(x), CGFloat(y), 1, 0xD9DDE4) }
        }
        box(0, 0, 1280, 68, white)
        disk(26, 34, 7, 0xFF6359)
        disk(49, 34, 7, 0xFFBC31)
        disk(72, 34, 7, 0x25CA42)
        box(106, 19, 1, 30, 0xE4E6EB)
        shape([133,46, 146,21, 159,46], accent)
        shape([150,46, 160,29, 170,46], 0x79B7FE)
        label("Vista", 179, 42, 22, .bold)
        label("North Coast", 556, 41, 19, .semibold)
        shape([679,32, 684,37, 689,32], muted, stroke: 2)
        box(850, 14, 123, 40, 0xEDF0FF, 10)
        shape([868,26, 868,42, 881,34], accent)
        label("Preview", 890, 40, 16, .semibold, accent)
        box(1148, 14, 111, 40, accent, 10)
        label("Export", 1176, 40, 16, .semibold, white)
        box(0, 67, 1280, 1, 0xDDE1E7)
        box(993, 68, 287, 652, white)
        box(992, 68, 1, 652, 0xDDE1E7)
        label("Design", 1018, 112, 21, .bold)
        label("Layers", 1116, 112, 21, .medium, muted)
        box(1018, 131, 69, 3, accent)
        box(1017, 134, 239, 1, 0xE1E4EA)
        label("Color palette", 1018, 173, 17, .semibold)
        let palettes = [[0x52C4D2,0xB8E5D6,0x207B8D], [0xF66072,0xFFBB70,0x683662], [0x826CE4,0xF8ABBE,0x303761]]
        for i in 0..<3 {
            let x = CGFloat(1018 + i * 86)
            let selected = i == (sunset ? 1 : 0)
            if selected {
                box(x-4, 191, 73, 64, accent, 13)
                box(x-1, 194, 67, 58, white, 10)
            }
            box(x+2, 197, 61, 52, palettes[i][0], 7)
            box(x+2, 216, 61, 33, palettes[i][2], 7)
            box(x+2, 214, 61, 18, palettes[i][1])
            label(["Lagoon", "Sunset", "Dusk"][i], x+7, 278, 14, .medium, selected ? accent : muted)
        }
        box(1018, 305, 238, 1, 0xE1E4EA)
        label("Details", 1018, 345, 17, .semibold)
        for (i, title) in ["Birds", "Sailboat", "Reflections"].enumerated() {
            let y = CGFloat(388 + 50*i)
            let enabled = i != 1 || sail
            label(title, 1018, y+5, 16, .regular)
            box(1208, y-13, 46, 26, enabled ? accent : 0xDFE2E9, 13)
            disk(enabled ? 1241 : 1221, y, 10, white)
        }
        box(1018, 530, 238, 1, 0xE1E4EA)
        label("Canvas", 1018, 570, 17, .semibold)
        box(1018, 593, 236, 41, 0xF4F6F9, 9)
        label("Landscape   16 ∶ 9", 1032, 619, 15)
        shape([1227,611, 1232,616, 1237,611], muted, stroke: 2)

        saveGState()
        setShadow(offset: .init(width: 0, height: -4), blur: 18, color: paint(ink, 0.13))
        box(18, 256, 58, 266, white, 16)
        box(106, 153, 848, 477, white)
        restoreGState()
        box(26, 265, 42, 42, 0xE6EBFF, 11)
        shape([37,274, 58,286, 49,289, 44,298], accent)
        box(37, 328, 20, 20, muted, 4)
        box(39, 330, 16, 16, white, 2)
        disk(47, 388, 11, muted)
        disk(47, 388, 9, white)
        label("T", 39, 449, 25, .semibold, muted)
        shape([38,496, 41,488, 54,475, 59,480, 46,493, 38,496], muted, stroke: 2)
        label("Artboard 1", 106, 139, 15, .semibold, muted)
        label("1920 × 1080", 858, 139, 15, .medium, muted)
        translateBy(x: 106, y: 153)
        scaleBy(x: 1.06, y: 1.06)
        clip(to: CGRect(x: 0, y: 0, width: 800, height: 450))
        coast(sunset: sunset, sail: sail)
    }

    func pointer(_ position: Point, pulse: CGFloat) {
        translateBy(x: 0, y: CGFloat(height))
        scaleBy(x: 1, y: -1)
        translateBy(x: position.x, y: position.y)
        if pulse >= 0, pulse < 1 {
            let r = 13 + 22 * pulse
            disk(0, 0, r, white, 0.24 * (1-pulse))
            setStrokeColor(paint(accent, 1 - pulse))
            setLineWidth(3)
            strokeEllipse(in: CGRect(x: -r, y: -r, width: r*2, height: r*2))
        }
        let arrow: [CGFloat] = [0,0, 1,27, 8,20, 13,31, 19,28, 14,17, 24,17, 0,0]
        setShadow(offset: .init(width: 0, height: -1), blur: 3, color: paint(ink, 0.55))
        shape(arrow, white, stroke: 4)
        shape(arrow, 0x141928)
    }
}

struct Event: Encodable {
    let time, x, y: Double
    let clicked: Bool
}

let clicks = [45, 141, 237]
let positions: [Point] = [.init(x: 549, y: 398), .init(x: 1137, y: 223),
                          .init(x: 1232, y: 438), .init(x: 916, y: 34)]
func position(at frame: Int) -> Point {
    for (i, click) in clicks.enumerated() {
        let from = positions[i], to = positions[i+1]
        guard frame <= click else { continue }
        let p = min(1, max(0, CGFloat(frame - (click - 36)) / 29))
        let t = p * p * (3 - 2*p)
        return Point(x: from.x + (to.x - from.x) * t - 17 * sin(.pi*t),
                     y: from.y + (to.y - from.y) * t + 30 * sin(.pi*t))
    }
    // Point out the sail after opening the full-screen preview.
    let p = min(1, max(0, CGFloat(frame - 240) / 20))
    let t = p * p * (3 - 2*p)
    return Point(x: 916 - 238*t + 45*sin(.pi*t), y: 34 + 460*t)
}

let bitMap = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
let scenes: [CGImage] = (0...3).map { step in
    let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                           space: sRGB, bitmapInfo: bitMap)!
    canvas.editor(sunset: step >= 1, sail: step >= 2, preview: step == 3)
    return canvas.makeImage()!
}

func encode() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let movie = folder.appendingPathComponent("Example.mov")
    let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_700_000, AVVideoMaxKeyFrameIntervalKey: 60]
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
    var events = [Event]()
    let deadline = Date().addingTimeInterval(90)
    for frame in 0..<(fps * 11) {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date() < deadline else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        var storage: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &storage)
        guard let buffer = storage else { throw CocoaError(.fileWriteUnknown) }
        let point = position(at: frame)
        let step = clicks.filter { $0 <= frame }.count
        events.append(Event(time: Double(frame)/Double(fps), x: point.x / CGFloat(width),
                            y: point.y / CGFloat(height), clicked: clicks.contains(frame)))
        CVPixelBufferLockBaseAddress(buffer, [])
        let canvas = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                               bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                               space: sRGB, bitmapInfo: bitMap)!
        canvas.draw(scenes[step], in: bounds)
        canvas.pointer(point, pulse: step > 0 ? CGFloat(frame - clicks[step-1])/14 : -1)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let stamp = CMTime(value: Int64(frame), timescale: Int32(fps))
        guard adaptor.append(buffer, withPresentationTime: stamp) else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: 11, timescale: 1))
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    guard done.wait(timeout: .now() + 30) == .success, writer.status == .completed else {
        throw writer.error ?? CocoaError(.fileWriteUnknown)
    }
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    try Data(contentsOf: movie).write(to: assets.appendingPathComponent("Example.mov"), options: .atomic)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(events).write(to: assets.appendingPathComponent("Example.cursor.json"), options: .atomic)
}

func artwork() throws {
    let canvas = CGContext(data: nil, width: 1600, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
                           space: sRGB, bitmapInfo: bitMap)!
    canvas.translateBy(x: 0, y: 900)
    canvas.scaleBy(x: 2, y: -2)
    canvas.coast(sunset: true, sail: true)
    let poster = assets.appendingPathComponent("Coast.png")
    guard let output = CGImageDestinationCreateWithURL(poster as CFURL, UTType.png.identifier as CFString, 1, nil),
          let image = canvas.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(output, image, nil)
    guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
}

try encode()
try artwork()
