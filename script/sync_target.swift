// Run from the project root with: ./script/open_sync_target.sh
// Record this window with system audio enabled. Keep it visible throughout.
// Use --click-test for a silent pointer scene with no audio player.
// This standalone target does not record, open inputs or change system volume.
import AppKit
import AVFoundation
import CoreText
import QuartzCore

enum Cues {
    static let duration = 18
    static let times = [1, 3, 5, 7, 11, 13, 15, 17]
    static let flashLength = 0.150

    // One in-memory stereo PCM track keeps spacing sample-accurate. Each
    // calibration burst is 80 ms at 1 kHz with 2 ms ramps and 0.25 peak.
    static func wave() -> Data {
        let rate = 48_000
        let frames = duration * rate
        let bytes = frames * 4
        var data = Data()
        func tag(_ text: String) { data.append(contentsOf: text.utf8) }
        func field<T: FixedWidthInteger>(_ number: T) {
            withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) }
        }
        tag("RIFF")
        field(UInt32(36 + bytes))
        tag("WAVEfmt ")
        field(UInt32(16))
        field(UInt16(1)) // signed linear PCM
        field(UInt16(2))
        field(UInt32(rate))
        field(UInt32(rate * 4))
        field(UInt16(4))
        field(UInt16(16))
        tag("data")
        field(UInt32(bytes))

        let count = rate * 80 / 1000
        let ramp = rate * 2 / 1000
        var burst = Data()
        for frame in 0..<count {
            let envelope = Double(min(ramp, frame, count - 1 - frame)) / Double(ramp)
            let phase = 2 * Double.pi * 1000 * Double(frame) / Double(rate)
            let sample = Int16((8192 * envelope * sin(phase)).rounded()).littleEndian
            withUnsafeBytes(of: sample) {
                burst.append(contentsOf: $0)
                burst.append(contentsOf: $0)
            }
        }
        let header = data.count
        data.append(Data(count: bytes))
        for second in times {
            let offset = header + second * rate * 4
            data.replaceSubrange(offset..<(offset + burst.count), with: burst)
        }
        return data
    }
}

@MainActor
class TargetCanvas: NSView {
    let mint = NSColor(srgbRed: 0.43, green: 0.95, blue: 0.78, alpha: 1)
    let ink = NSColor(srgbRed: 0.045, green: 0.065, blue: 0.094, alpha: 1)
    let muted = NSColor(srgbRed: 0.66, green: 0.73, blue: 0.81, alpha: 1)
    let blue = NSColor(srgbRed: 0.28, green: 0.74, blue: 1.0, alpha: 1)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func startCanvas() {}
    func pauseCanvas() {}

    func label(_ text: String, at x: CGFloat, _ y: CGFloat, size: CGFloat,
                       color: NSColor = .white, weight: NSFont.Weight = .medium, mono: Bool = false) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let bold = weight.rawValue >= NSFont.Weight.semibold.rawValue
        let family = mono ? (bold ? "Menlo-Bold" : "Menlo-Regular")
                          : (bold ? "HelveticaNeue-Bold" : "HelveticaNeue-Medium")
        let font = CTFontCreateWithName(family as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor
        ]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.saveGState()
        context.translateBy(x: x - width / 2, y: y + (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                     _ color: NSColor, radius: CGFloat = 0) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h),
                     xRadius: radius, yRadius: radius).fill()
    }

    func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        ink.setFill()
        bounds.fill()
        NSGradient(starting: blue.withAlphaComponent(0.13), ending: ink)?
            .draw(in: bounds, angle: 50)
    }
}

@MainActor
final class TargetView: TargetCanvas {
    override func pauseCanvas() { stop() }

    private var audio: AVAudioPlayer?
    private var link: CADisplayLink?
    private var start = 0.0
    private var time = 0.0
    private var failure = false

    override func mouseDown(with event: NSEvent) { runTest() }

    override func keyDown(with event: NSEvent) {
        if event.isARepeat { return }
        switch event.keyCode {
        case 49, 36: runTest() // Space or Return
        case 53: stop()
        default: super.keyDown(with: event)
        }
    }

    private func runTest() {
        guard link == nil else { return }
        failure = false
        time = 0
        do {
            let player = try AVAudioPlayer(data: Cues.wave(), fileTypeHint: AVFileType.wav.rawValue)
            guard player.prepareToPlay() else { return stop(failed: true) }
            // Map the output device's future start to Core Animation's host
            // clock. Use the next display presentation time on every refresh.
            let deviceStart = player.deviceCurrentTime + 0.35
            guard player.play(atTime: deviceStart) else { return stop(failed: true) }
            start = CACurrentMediaTime() + (deviceStart - player.deviceCurrentTime)
            audio = player
            let display = displayLink(target: self, selector: #selector(tick(_:)))
            link = display
            display.add(to: .main, forMode: .common)
            needsDisplay = true
        } catch {
            stop(failed: true)
        }
    }

    @objc private func tick(_ display: CADisplayLink) {
        time = max(0, display.targetTimestamp - start)
        if time >= Double(Cues.duration) {
            stop(completed: true)
        } else if time > 0.5 && time < 17.5 && audio?.isPlaying != true {
            stop(failed: true)
        } else {
            needsDisplay = true
        }
    }

    func stop(completed: Bool = false, failed: Bool = false) {
        link?.invalidate()
        link = nil
        audio?.stop()
        audio = nil
        time = completed ? Double(Cues.duration) : 0
        failure = failed
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for i in 0..<5 {
            let h: CGFloat = [9, 19, 30, 19, 9][i]
            bar(38 + 6 * CGFloat(i), 39 - h / 2, 4, h, i < 3 ? mint : blue, radius: 2)
        }
        label("Glidecut", at: 116, 39, size: 20, weight: .bold)
        label("A/V SYNC TEST", at: 450, 39, size: 13, color: muted, weight: .semibold, mono: true)
        label(String(format: "%05.2f / 18 s", time), at: 794, 39, size: 16, color: mint, mono: true)
        bar(36, 75, 828, 1, muted.withAlphaComponent(0.2))

        if link == nil { card() } else { running() }
        timeline()
    }

    private func card() {
        let done = time == Double(Cues.duration)
        let title = failure ? "Audio output unavailable" : done ? "Sync test complete" : "Ready for a sync test?"
        label(title, at: 450, 153, size: 43, weight: .bold)
        let instruction = failure ? "Check your audio output and try again."
            : done ? "Stop and save your recording in Glidecut."
            : "Start recording this window in Glidecut with system audio on."
        label(instruction, at: 450, 214, size: 19, color: muted)
        label(done ? "8 flash and beep pairs   ·   18 seconds" : "Keep your hands in view. Clap once at the 9-second cue.",
              at: 450, 288, size: 18, color: mint)
        bar(298, 331, 304, 48, mint, radius: 14)
        label(done ? "Click or press Space to replay" : "Click or press Space to start",
              at: 450, 355, size: 16, color: ink, weight: .semibold)
        label("8 bright flashes with short beeps    ·    Esc cancels the run",
              at: 450, 481, size: 14, color: muted)
    }

    private func running() {
        let flash = Cues.times.contains { time >= Double($0) && time < Double($0) + Cues.flashLength }
        let clap = time >= 9 && time < 10.15
        let cue = clap ? "Clap once now" : time >= 6 && time < 9 ? "Clap in \(Int(ceil(9 - time)))"
            : time < 6 ? "Clap once at the midpoint" : "Keep this window visible"
        label(cue, at: 450, 117, size: 29, color: clap ? mint : .white, weight: .bold)

        // The detector samples the center. Keep it dark, including at the
        // clap cue, except for the eight white 150 ms rectangles.
        bar(216, 158, 468, 204, flash ? .white : ink, radius: 20)
        if !flash {
            let guide = muted.withAlphaComponent(0.19)
            bar(430, 259, 40, 2, guide)
            bar(449, 240, 2, 40, guide)
        }

        // The moving markers converge at each odd second, including the clap.
        let distance = 254 + 118 * (1 + cos(.pi * time)) / 2
        for side in [-1.0, 1.0] {
            let color = side < 0 ? mint : blue
            for step in 0...4 {
                let x = 450 + side * (distance + Double(step) * 12)
                dot(x, 260, step == 0 ? 11 : 4, color.withAlphaComponent(1 - Double(step) * 0.18))
            }
        }
        label(clap ? "Keep your hands in the camera frame" : "Esc to cancel",
              at: 450, 481, size: 15, color: muted)
    }

    private func timeline() {
        let track = muted.withAlphaComponent(0.25)
        bar(72, 427, 756, 3, track)
        bar(72, 427, 42 * time, 3, mint)
        for second in Cues.times {
            dot(72 + 42 * CGFloat(second), 428.5, 5.5, Double(second) <= time ? mint : muted)
        }
        bar(447, 417, 6, 23, blue, radius: 3)
        if link != nil { dot(72 + 42 * time, 428.5, 7, .white) }
    }
}

/// The silent target has its own input and display loop. Only marker clicks
/// affect the scene. All coordinates are in points from the content's top left.
@MainActor
final class ClickTargetView: TargetCanvas {
    private let points = [
        CGPoint(x: 92, y: 90), CGPoint(x: 808, y: 90), CGPoint(x: 450, y: 260),
        CGPoint(x: 92, y: 430), CGPoint(x: 808, y: 430)
    ]
    private var display: CADisplayLink?
    private var started = CACurrentMediaTime()
    private var elapsed = 0.0
    private var hits = 0
    private var lastIndex: Int?
    private var lastTime = 0.0

    override func startCanvas() {
        guard display == nil else { return }
        started = CACurrentMediaTime() - elapsed
        let link = displayLink(target: self, selector: #selector(advance(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        display = link
    }

    override func pauseCanvas() {
        display?.invalidate()
        display = nil
    }

    @objc private func advance(_ link: CADisplayLink) {
        elapsed = max(0, link.targetTimestamp - started)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {}

    override func mouseDown(with event: NSEvent) {
        let hit = convert(event.locationInWindow, from: nil)
        guard let index = points.firstIndex(where: { hypot($0.x - hit.x, $0.y - hit.y) <= 42 }) else { return }
        hits += 1
        lastIndex = index
        lastTime = CACurrentMediaTime() - started
        needsDisplay = true
    }

    private func ring(_ p: CGPoint, radius: CGFloat, color: NSColor, width: CGFloat = 1) {
        let path = NSBezierPath(ovalIn: CGRect(x: p.x - radius, y: p.y - radius,
                                               width: 2 * radius, height: 2 * radius))
        color.setStroke()
        path.lineWidth = width
        path.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let guide = muted.withAlphaComponent(0.16)
        for x in stride(from: 18, to: 900, by: 24) {
            for y in stride(from: 20, to: 520, by: 24) {
                dot(CGFloat(x), CGFloat(y), 1, guide)
            }
        }

        label("GLIDECUT   /   SILENT TEST", at: 450, 46, size: 14, color: mint, weight: .bold, mono: true)
        label("Follow the clicks", at: 450, 88, size: 36, weight: .bold)
        label("Click any numbered target", at: 450, 128, size: 17, color: muted)

        // The moving point completes one lap every four seconds.
        ring(points[2], radius: 86, color: guide, width: 2)
        for step in 0..<20 {
            let t = CGFloat(step) / 19
            let angle = elapsed * .pi / 2 - .pi / 2 - (1 - t) * 0.8
            dot(450 + 86 * cos(angle), 260 + 86 * sin(angle),
                step == 19 ? 5 : 2, mint.withAlphaComponent(t))
        }

        let pulse = max(0, 1 - max(0, elapsed - lastTime) / 0.65)
        for (index, point) in points.enumerated() {
            let selected = lastIndex == index
            let color = selected || index == 2 ? mint : blue
            dot(point.x, point.y, 52, color.withAlphaComponent(0.07))
            ring(point, radius: 42, color: color.withAlphaComponent(0.7), width: 2)
            dot(point.x, point.y, 34, color)
            if selected && pulse > 0 {
                ring(point, radius: 44 + 26 * (1 - pulse), color: mint.withAlphaComponent(pulse), width: 3)
                dot(point.x, point.y, 34, NSColor.white.withAlphaComponent(0.85 * pulse))
            }
            label(String(index + 1), at: point.x, point.y, size: 30, color: ink, weight: .bold, mono: true)
        }

        let count = hits == 1 ? "1 click" : "\(hits) clicks"
        let status = lastIndex.map { "\(count)    ·    Target \($0 + 1)" } ?? count
        label(status, at: 450, 387, size: 22, color: .white, weight: .bold)
        let progress = elapsed.truncatingRemainder(dividingBy: 4) / 4
        bar(300, 427, 300, 3, guide, radius: 1.5)
        bar(300, 427, 300 * progress, 3, mint, radius: 1.5)
        dot(300 + 300 * progress, 428.5, 4, mint)
        label(String(format: "%06.2f s", elapsed), at: 450, 462, size: 16, color: mint, mono: true)
    }
}

@MainActor
final class TargetApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let screen: TargetCanvas = {
        let frame = NSRect(x: 0, y: 0, width: 900, height: 520)
        let silent = CommandLine.arguments.contains("--click-test")
            || Bundle.main.object(forInfoDictionaryKey: "GlidecutClickTest") as? Bool == true
        if silent { return ClickTargetView(frame: frame) }
        return TargetView(frame: frame)
    }()
    var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: screen.bounds, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        self.window = window
        window.isReleasedWhenClosed = false
        window.title = "Glidecut Sync Target"
        window.appearance = NSAppearance(named: .darkAqua)
        // Stay in Glidecut's Stage Manager set without becoming a floating
        // window, which would remove the target from the normal window list.
        window.collectionBehavior = [.canJoinAllApplications]
        window.level = .normal
        window.contentView = screen
        window.delegate = self
        if let display = NSScreen.main {
            let rect = display.visibleFrame
            let inset = min(12, max(0, rect.width - window.frame.width))
            window.setFrameOrigin(NSPoint(x: rect.minX + inset,
                                          y: max(rect.minY, rect.midY - window.frame.height / 2)))
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(screen)
        screen.startCanvas()
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidDeminiaturize(_ notification: Notification) { screen.startCanvas() }
    func windowWillMiniaturize(_ notification: Notification) { screen.pauseCanvas() }
    func windowWillClose(_ notification: Notification) { screen.pauseCanvas() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = TargetApp()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    let menu = NSMenu()
    let item = menu.addItem(withTitle: "Sync Target", action: nil, keyEquivalent: "")
    let actions = NSMenu()
    actions.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    actions.addItem(withTitle: "Quit Sync Target", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    item.submenu = actions
    app.mainMenu = menu
    withExtendedLifetime(delegate) { app.run() }
}
