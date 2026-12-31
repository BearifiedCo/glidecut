// Run with swift script/make_camera_sample.swift to regenerate the silent camera track.
// Every frame is drawn from curves. No images, camera access, or microphone are needed.
import AVFoundation
import CoreGraphics
import Foundation

let width = 640, height = 360, fps = 30, seconds = 11
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let hair = 0x22203C, dark = 0x191830, skin = 0xFFA481, cream = 0xFFFCED
func color(_ hex: Int, _ opacity: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: sRGB, components: channels + [opacity])!
}

func curveFrom(_ x: CGFloat, _ y: CGFloat) -> CGMutablePath {
    let result = CGMutablePath()
    result.move(to: CGPoint(x: x, y: y))
    return result
}

extension CGMutablePath {
    func line(_ x: CGFloat, _ y: CGFloat) -> CGMutablePath {
        addLine(to: .init(x: x, y: y))
        return self
    }

    func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGMutablePath {
        addCurve(to: .init(x: x, y: y), control1: .init(x: a, y: b), control2: .init(x: c, y: d))
        return self
    }
}

func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGPath {
    CGPath(ellipseIn: .init(x: x-rx, y: y-ry, width: rx*2, height: ry*2), transform: nil)
}

extension CGContext {
    func paint(_ path: CGPath, _ tint: Int, _ opacity: CGFloat = 1) {
        setFillColor(color(tint, opacity))
        addPath(path)
        fillPath()
    }

    func stroke(_ path: CGPath, _ tint: Int, _ weight: CGFloat, _ opacity: CGFloat = 1) {
        addPath(path)
        setLineCap(.round)
        setStrokeColor(color(tint, opacity))
        setLineWidth(weight)
        strokePath()
    }

    func gradient(_ path: CGPath, _ colors: [Int], _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
        saveGState()
        addPath(path)
        clip()
        let gradient = CGGradient(colorsSpace: sRGB, colors: colors.map { color($0) } as CFArray, locations: nil)!
        drawLinearGradient(gradient, start: .init(x: x1, y: y1), end: .init(x: x2, y: y2),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }

    func studio() {
        let wall = CGPath(rect: .init(x: -320, y: 0, width: 640, height: 360), transform: nil)
        gradient(wall, [0xFFBC8D, 0xFFD295, 0xF39276], -140, 40, 310, 345)
        paint(curveFrom(-320, 142).line(65, 0).line(255, 0).line(-320, 232), cream, 0.23)
        paint(curveFrom(-320, 257).line(320, 18).line(320, 54).line(-320, 293), cream, 0.13)
        let frame = CGPath(roundedRect: .init(x: -289, y: 54, width: 144, height: 173),
                           cornerWidth: 5, cornerHeight: 5, transform: nil)
        paint(frame, 0xFFDBC3)
        stroke(frame, 0xFDF7E8, 12)
        paint(oval(-214, 121, 35, 35), 0xED7E68)
        paint(curveFrom(-271, 185).line(-229, 131).line(-171, 204).line(-271, 204), 0x477283)
        paint(curveFrom(-226, 204).line(-193, 157).line(-163, 184).line(-163, 204), 0x609C94)
        paint(CGPath(rect: .init(x: -320, y: 302, width: 640, height: 58), transform: nil), 0xD27966)
        for (x, y, angle): (CGFloat, CGFloat, CGFloat) in [(214,177,-0.67), (246,140,0.14), (264,191,0.89),
                                                          (203,215,-1.01), (241,231,0.47)] {
            stroke(curveFrom(236, 260).line(x, y), 0x428787, 5)
            saveGState()
            translateBy(x: x, y: y)
            rotate(by: angle)
            gradient(oval(0, 0, 23, 59), [0x65B194, 0x2D7782], -12, -35, 16, 48)
            restoreGState()
        }
        paint(curveFrom(186, 243).line(284, 243).line(271, 302).line(199, 302), 0xFFEDD8)
    }

    func body(_ breath: CGFloat) {
        saveGState()
        translateBy(x: 0, y: breath)
        let sweater = curveFrom(-164, 378).curve(-151, 291, -108, 310, -46, 272)
            .line(46, 272).curve(108, 310, 151, 291, 164, 378)
        gradient(sweater, [0x65E6C3, 0x2CB6AF, 0x067688], -95, 279, 130, 354)
        paint(curveFrom(-87, 380).line(-74, 328).line(-76, 380), 0x157B85)
        paint(curveFrom(98, 380).line(81, 328).line(83, 380), 0x166B80)
        paint(oval(0, 283, 61, 39), 0x147F88)
        paint(oval(0, 278, 57, 35), 0x184F63)
        let neck = curveFrom(-32, 211).line(-32, 263).curve(-32, 276, -47, 275, -48, 283)
            .curve(-46, 315, 46, 315, 48, 283).curve(47, 275, 32, 276, 32, 263).line(32, 211)
        gradient(neck, [0xBE504E, 0xF48465, 0xFFAA7D], 0, 248, -3, 303)
        stroke(curveFrom(-56, 286).curve(-44, 327, 44, 327, 56, 286), 0x60D9BC, 6)
        restoreGState()
    }

    func eye(_ side: CGFloat, openness: CGFloat, gaze: CGFloat, lift: CGFloat) {
        saveGState()
        translateBy(x: side * 39, y: 157)
        let brow = curveFrom(-19, -24-lift).curve(-9, -31-lift, 6, -32-lift, 17, -26-lift)
        stroke(brow, 0x472637, 6)
        let upper = curveFrom(-16, 3).curve(-11, 6-24*openness, 11, 6-24*openness, 16, 3)
        let contour = upper.mutableCopy()!.curve(12, 6+12*openness, -12, 6+12*openness, -16, 3)
        saveGState()
        addPath(contour)
        clip()
        paint(contour, cream)
        paint(oval(gaze, 0, 10, 13), 0x392037)
        paint(oval(gaze-0.5, -2, 7.6, 9), dark)
        paint(oval(gaze-3, -4, 3.4, 3.4), cream)
        paint(oval(gaze+3, 4, 1.7, 1.7), 0xEDCDA4)
        restoreGState()
        stroke(upper, hair, 3.5)
        paint(oval(6*side, 27, 17, 7), 0xED5258, 0.43)
        for x in [-7, 1, 9] { paint(oval(CGFloat(x)+6*side, 26, 1.3, 1.3), 0xCC6350) }
        let lens = oval(0, 6, 32, 30)
        paint(lens, cream, 0.06)
        stroke(lens, 0x252342, 5)
        stroke(curveFrom(-24, -4).curve(-22, -10, -17, -14, -12, -15), cream, 2.5, 0.55)
        restoreGState()
    }

    func presenter(at t: CGFloat) {
        // Anticipate the palette, sailboat and preview actions in the screen track.
        func pulse(_ center: CGFloat, _ width: CGFloat) -> CGFloat {
            let phase = min(1, abs(t-center) / width)
            return 0.5 + 0.5*cos(.pi*phase)
        }
        let blink = [0.87, 3.21, 5.88, 7.42, 10.35].map { pulse(CGFloat($0), 0.114) }.max() ?? 0
        let gesture = [1.5, 4.7, 7.9].map { CGFloat($0) }
        let nod = gesture.map { pulse($0+0.17, 0.34) }.max() ?? 0
        let attention = gesture.map { pulse($0-0.05, 0.97) }.max() ?? 0
        let smile = max(pulse(2.08, 0.92), pulse(5.31, 0.86), pulse(9.28, 1.65))
        let breath = sin(t * .pi * 6 / 11)
        let sway = sin(t * .pi * 4 / 11)
        let turn = 5*attention - 3*smile
        let tilt = 0.035*sway + 0.063*smile - 0.04*attention
        // Construct the hair behind the neck and let it follow the head.
        func pose() {
            translateBy(x: 4*sway+turn, y: 185+2*breath+7*nod)
            rotate(by: tilt)
            translateBy(x: 0, y: -185)
        }
        saveGState()
        pose()
        let bob = curveFrom(-102, 110).curve(-90, 10, 75, 2, 99, 114)
            .curve(115, 171, 95, 222, 127, 250).curve(92, 289, -84, 289, -122, 255)
            .curve(-101, 208, -109, 158, -102, 110)
        gradient(bob, [0x49304B, dark], -79, 170, 66, 250)
        restoreGState()
        body(2 * breath)
        saveGState()
        pose()
        for side in [CGFloat(-1), 1] {
            paint(oval(87*side, 178, 18, 25), skin)
            paint(oval(89*side, 179, 10, 15), 0xDE6D5D)
            stroke(oval(94*side, 210, 10, 17), 0xFFCD5F, 5)
            paint(oval(94*side, 194, 4, 4), 0xFFF1AF)
        }
        let face = curveFrom(-86, 135).curve(-85, 79, -46, 49, 0, 49)
            .curve(60, 49, 87, 84, 87, 142).curve(87, 196, 69, 247, 0, 257)
            .curve(-59, 251, -87, 210, -86, 135)
        gradient(face, [0xFFD2A0, 0xFFAC80, 0xF48269], -61, 111, 93, 228)
        let fringe = curveFrom(-90, 163).curve(-120, 89, -81, 20, -23, 25)
            .curve(11, 7, 52, 27, 61, 45).curve(102, 45, 123, 122, 87, 165)
            .curve(89, 114, 57, 111, 47, 76).curve(22, 121, -66, 92, -90, 163)
        gradient(fringe, [0x5A415F, 0x322742, 0x201D37], -69, 20, 71, 119)
        stroke(curveFrom(-78, 84).curve(-56, 44, 6, 68, 27, 43), 0x8B6380, 7, 0.46)
        stroke(curveFrom(-62, 91).curve(-34, 71, -12, 84, 8, 68), 0xB98AA3, 3, 0.27)
        translateBy(x: turn, y: nod)
        for side in [CGFloat(-1), 1] {
            eye(side, openness: 1-blink, gaze: turn, lift: attention * (side < 0 ? 5 : 2))
            stroke(curveFrom(side*71, 156).line(side*87, 153), hair, 5)
        }
        stroke(curveFrom(-7, 160).curve(-5, 155, 5, 155, 7, 160), hair, 5)
        stroke(curveFrom(0, 176).curve(-1, 188, -13, 191, 1, 194), 0xC25A50, 4)
        let mouth = curveFrom(-22, 209).curve(-12, 214, 12, 214, 22, 209)
            .curve(12, 224+smile*10, -12, 224+smile*10, -22, 209)
        paint(mouth, 0x7A3242)
        paint(curveFrom(-17, 211).curve(-10, 214, 10, 214, 17, 211)
            .curve(12, 216+smile*4, -12, 216+smile*4, -17, 211), cream)
        restoreGState()
    }
}

let bitMap = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
let assets = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Assets")

func encode() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let movie = folder.appendingPathComponent("Example.camera.mov")
    let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 420_000, AVVideoMaxKeyFrameIntervalKey: 60]
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
    let deadline = Date().addingTimeInterval(90)
    for frame in 0..<(fps * seconds) {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date() < deadline else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        var storage: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &storage)
        guard let buffer = storage else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        let canvas = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                               bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                               space: sRGB, bitmapInfo: bitMap)!
        canvas.translateBy(x: CGFloat(width)/2, y: CGFloat(height))
        canvas.scaleBy(x: 1, y: -1)
        canvas.studio()
        canvas.presenter(at: CGFloat(frame) / CGFloat(fps))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let stamp = CMTime(value: Int64(frame), timescale: Int32(fps))
        guard adaptor.append(buffer, withPresentationTime: stamp) else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: Int64(seconds), timescale: 1))
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    guard done.wait(timeout: .now() + 30) == .success, writer.status == .completed else {
        throw writer.error ?? CocoaError(.fileWriteUnknown)
    }
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    try Data(contentsOf: movie).write(to: assets.appendingPathComponent("Example.camera.mov"), options: .atomic)
}

try encode()
