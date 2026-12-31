// Run from the project root using swift script/make_icon.swift.
// Vector artwork for the Glidecut app icon and transparent title-bar mark.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let fileManager = FileManager.default
let assets = URL(fileURLWithPath: fileManager.currentDirectoryPath).appendingPathComponent("Assets")
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat((rgb >> $0) & 0xff) / 255 }
    return CGColor(colorSpace: sRGB, components: channels + [alpha])!
}

extension CGContext {
    func gradient(_ colors: [CGColor], from: CGPoint, to: CGPoint, clippedTo path: CGPath) {
        saveGState()
        addPath(path)
        clip()
        drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: nil)!,
                           start: from, end: to,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }

    func halo(_ tint: CGColor, center: CGPoint, radius: CGFloat) {
        let ramp = [tint, tint.copy(alpha: 0)!] as CFArray
        drawRadialGradient(CGGradient(colorsSpace: sRGB, colors: ramp, locations: nil)!,
                           startCenter: center, startRadius: 0, endCenter: center, endRadius: radius,
                           options: [])
    }
}

func tile() -> CGPath {
    // The 824 pt tile leaves room for depth and the macOS icon shadow.
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 392, y: 100))
    for i in 0..<4 {
        let transform = CGAffineTransform(translationX: 512, y: 512)
            .rotated(by: .pi / 2 * CGFloat(i)).translatedBy(x: -512, y: -512)
        path.addLine(to: CGPoint(x: 632, y: 100), transform: transform)
        path.addCurve(to: CGPoint(x: 924, y: 392), control1: CGPoint(x: 856, y: 100),
                      control2: CGPoint(x: 924, y: 168), transform: transform)
    }
    path.closeSubpath()
    return path
}

func drawTile(_ context: CGContext, unit: CGFloat) {
    let face = tile()
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -18 * unit), blur: 36 * unit, color: color(0x000A11, 0.34))
    context.setFillColor(color(0x09101D))
    context.addPath(face)
    context.fillPath()
    context.restoreGState()
    context.gradient([color(0x243346), color(0x101C2A), color(0x090E1A)],
                     from: .init(x: 430, y: 100), to: .init(x: 565, y: 924), clippedTo: face)
    context.saveGState()
    context.addPath(face)
    context.clip()
    context.halo(color(0x6EF2C7, 0.17), center: .init(x: 285, y: 290), radius: 430)
    context.halo(color(0x1462DB, 0.24), center: .init(x: 645, y: 780), radius: 490)
    context.gradient([color(0xFFFFFF, 0.38), color(0xFFFFFF, 0.04), color(0x000000, 0.40)],
                     from: .init(x: 512, y: 100), to: .init(x: 512, y: 924),
                     clippedTo: face.copy(strokingWithWidth: 12, lineCap: .round, lineJoin: .round, miterLimit: 1))
    context.restoreGState()
}

func drawMark(_ context: CGContext) {
    let orbit = CGMutablePath()
    orbit.move(to: .init(x: 703, y: 304))
    orbit.addCurve(to: .init(x: 211, y: 510), control1: .init(x: 521, y: 121), control2: .init(x: 211, y: 246))
    orbit.addCurve(to: .init(x: 660, y: 756), control1: .init(x: 211, y: 749), control2: .init(x: 468, y: 869))
    orbit.addLine(to: .init(x: 610, y: 620))
    orbit.addCurve(to: .init(x: 347, y: 510), control1: .init(x: 500, y: 722), control2: .init(x: 347, y: 658))
    orbit.addCurve(to: .init(x: 607, y: 398), control1: .init(x: 347, y: 365), control2: .init(x: 515, y: 302))
    orbit.addQuadCurve(to: .init(x: 629, y: 400), control: .init(x: 618, y: 409))
    orbit.addLine(to: .init(x: 701, y: 326))
    orbit.addQuadCurve(to: .init(x: 703, y: 304), control: .init(x: 712, y: 315))
    orbit.closeSubpath()
    context.gradient([color(0x8EFFCE), color(0x52ECCA), color(0x31C4FF), color(0x246BD0)],
                     from: .init(x: 365, y: 207), to: .init(x: 618, y: 795), clippedTo: orbit)

    let wing = CGMutablePath()
    wing.move(to: .init(x: 787, y: 387))
    wing.addLine(to: .init(x: 448, y: 527))
    wing.addQuadCurve(to: .init(x: 450, y: 557), control: .init(x: 418, y: 542))
    wing.addLine(to: .init(x: 593, y: 616))
    wing.addLine(to: .init(x: 652, y: 759))
    wing.addQuadCurve(to: .init(x: 682, y: 761), control: .init(x: 667, y: 791))
    wing.addLine(to: .init(x: 822, y: 422))
    wing.addQuadCurve(to: .init(x: 787, y: 387), control: .init(x: 844, y: 365))
    wing.closeSubpath()
    context.gradient([color(0x9BFFDC), color(0x5BF0D6), color(0x43C6FF)],
                     from: .init(x: 812, y: 396), to: .init(x: 537, y: 672), clippedTo: wing)
    context.saveGState()
    context.addPath(wing)
    context.clip()
    let fold = CGMutablePath()
    fold.move(to: .init(x: 593, y: 616))
    fold.addLine(to: .init(x: 830, y: 379))
    fold.addLine(to: .init(x: 852, y: 800))
    fold.addLine(to: .init(x: 600, y: 800))
    fold.closeSubpath()
    context.gradient([color(0x5BF7DD), color(0x49CFFF), color(0x298AFF)],
                     from: .init(x: 815, y: 409), to: .init(x: 656, y: 769), clippedTo: fold)
    context.restoreGState()
}

func render(_ size: Int, glyphOnly: Bool = false, to url: URL) throws {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let unit = CGFloat(size) / (glyphOnly ? 660 : 1024)
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: unit, y: -unit)
    if glyphOnly {
        context.translateBy(x: -182, y: -182)
    } else {
        drawTile(context, unit: unit)
        context.setShadow(offset: CGSize(width: 0, height: -unit * 14), blur: unit * 28, color: color(0x000819, 0.6))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
    }
    drawMark(context)
    if !glyphOnly { context.endTransparencyLayer() }
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

let temporary = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iconset")
try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
defer { try? fileManager.removeItem(at: temporary) }
try fileManager.createDirectory(at: assets, withIntermediateDirectories: true)
for pointSize in [16, 32, 128, 256, 512] {
    let stem = "icon_\(pointSize)x\(pointSize)"
    try render(pointSize, to: temporary.appendingPathComponent(stem + ".png"))
    try render(pointSize * 2, to: temporary.appendingPathComponent(stem + "@2x.png"))
}
try render(256, glyphOnly: true, to: assets.appendingPathComponent("GlidecutMark.png"))
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", "-o", assets.appendingPathComponent("Glidecut.icns").path, temporary.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
