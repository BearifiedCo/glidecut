import AppKit
import ScreenCaptureKit
import SwiftUI

/// A nonactivating utility panel stays visible when the main window minimizes.
/// Display captures exclude Glidecut, so the monitor is not baked into the movie.
@MainActor
final class RecordingPanel {
    private let panel: NSPanel

    init(studio: Studio) {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel = window
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let content = LiveMonitor(
            inputs: studio.inputs,
            microphone: studio.browser.microphone, system: studio.browser.systemAudio,
            started: studio.startedAt, stop: { [weak studio] in studio?.finish() }
        )
        .preferredColorScheme(.dark)
        let view = NSHostingView(rootView: content)
        window.contentView = view
        let size = view.fittingSize
        window.setContentSize(size)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: frame.maxX - size.width - 20, y: frame.minY + 20))
        }
        window.orderFrontRegardless()
    }

    var containsPointer: Bool {
        panel.isVisible && panel.frame.contains(NSEvent.mouseLocation)
    }

    func dismiss() {
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }
}

private struct LiveMonitor: View {
    let inputs: LiveInputs
    let microphone: Bool
    let system: Bool
    let started: Date
    let stop: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                Circle().fill(Color.glideRed).frame(width: 8, height: 8)
                TimelineView(.periodic(from: started, by: 1)) { current in
                    Text(Timecode.string(max(0, current.date.timeIntervalSince(started))))
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                }
                Spacer()
                Button(action: stop) { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(ActionStyle(fill: .glideRed, height: 28))
            }
            if microphone { row(.microphone, icon: "mic.fill") }
            if system { row(.system, icon: "speaker.wave.2.fill") }
        }
        .frame(width: microphone || system ? 228 : 160)
        .padding(14)
        .background(Color.glidePanel, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.2)) }
        .fixedSize()
    }

    private func row(_ channel: AudioChannel, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 18).foregroundStyle(Color.glideMuted)
            InputMeter(inputs: inputs, channel: channel, enabled: true)
        }
    }
}

/// AppKit windows and mouse locations use global points with y increasing up.
/// Convert to the shared top-left layout only relative to the selected canvas.
enum LiveCameraGeometry {
    static func appKitFrame(for quartz: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: quartz.minX, y: primaryHeight - quartz.maxY, width: quartz.width, height: quartz.height)
    }

    static func frame(in canvas: CGRect, shape: CameraShape, diameter: Double, position: CameraPosition) -> CGRect {
        let local = CameraOverlay.layout(in: canvas.size, shape: shape, diameter: diameter, position: position)
        return CGRect(x: canvas.minX + local.minX, y: canvas.maxY - local.maxY,
                      width: local.width, height: local.height)
    }

    static func position(for center: CGPoint, in canvas: CGRect, shape: CameraShape, diameter: Double) -> CameraPosition {
        let local = CGPoint(x: center.x - canvas.minX, y: canvas.maxY - center.y)
        return CameraPosition.from(center: local, in: canvas.size, shape: shape, diameter: diameter)
    }

    static func contains(_ point: CGPoint, in frame: CGRect, shape: CameraShape) -> Bool {
        guard frame.contains(point) else { return false }
        let radius = shape.cornerRadius(forHeight: frame.height)
        return CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil).contains(point)
    }
}

@MainActor
final class LiveCameraPanel {
    private let panel: CameraWindow
    private let host: CameraHost
    private let inputs: LiveInputs
    private let source: CaptureSource
    private var canvas: CGRect
    private var windowTimer: Timer?

    init?(inputs: LiveInputs, source: CaptureSource) {
        guard let canvas = Self.bounds(of: source) else { return nil }
        self.canvas = canvas
        self.inputs = inputs
        self.source = source
        let frame = LiveCameraGeometry.frame(in: canvas, shape: inputs.shape, diameter: inputs.diameter,
                                             position: inputs.position)
        panel = CameraWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        host = CameraHost(rootView: CameraSurface(inputs: inputs))
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        host.sizingOptions = []
        host.moveCenter = { [weak self] in self?.move(to: $0) }
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        panel.orderFrontRegardless()

        NotificationCenter.default.addObserver(self, selector: #selector(refreshBounds(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if source.kind == .window {
            // Check just this window. A display needs no polling.
            let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                MainActor.assumeIsolated { self.refreshBounds() }
            }
            windowTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    var containsPointer: Bool {
        panel.isVisible && (host.dragging ||
            LiveCameraGeometry.contains(NSEvent.mouseLocation, in: panel.frame, shape: inputs.shape))
    }

    func dismiss() {
        windowTimer?.invalidate()
        windowTimer = nil
        NotificationCenter.default.removeObserver(self)
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    private func move(to center: CGPoint) {
        let position = LiveCameraGeometry.position(for: center, in: canvas, shape: inputs.shape, diameter: inputs.diameter)
        guard inputs.position != position else { return }
        inputs.position = position
        place()
    }

    private func place() {
        let frame = LiveCameraGeometry.frame(in: canvas, shape: inputs.shape, diameter: inputs.diameter,
                                             position: inputs.position)
        panel.setFrame(frame, display: true, animate: false)
    }

    @objc private func refreshBounds(_ notification: Notification? = nil) {
        guard let bounds = Self.bounds(of: source) else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        guard canvas != bounds || !panel.isVisible else { return }
        canvas = bounds
        place()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private static func bounds(of source: CaptureSource) -> CGRect? {
        switch source.kind {
        case .display:
            guard let id = source.display?.displayID else { return nil }
            return NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }?.frame
        case .window:
            guard let selected = source.window,
                  let entries = CGWindowListCopyWindowInfo(.optionIncludingWindow, selected.windowID) as? [[String: Any]],
                  let window = entries.first,
                  (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value == selected.windowID,
                  window[kCGWindowIsOnscreen as String] as? Bool == true,
                  let value = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: value), !frame.isEmpty else { return nil }
            if let pid = selected.owningApplication?.processID,
               (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != pid { return nil }
            return LiveCameraGeometry.appKitFrame(for: frame, primaryHeight: CGDisplayBounds(CGMainDisplayID()).maxY)
        }
    }
}

private final class CameraWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct CameraSurface: View {
    let inputs: LiveInputs

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let rim = RoundedRectangle(cornerRadius: inputs.shape.cornerRadius(forHeight: height), style: .circular)
            CameraPreview(preview: inputs.camera.previewLayer, shape: inputs.shape)
                .frame(width: geometry.size.width, height: height)
                .clipShape(rim)
                .overlay { rim.strokeBorder(.white.opacity(0.92), lineWidth: max(1, height * 0.012)) }
        }
    }
}

private final class CameraHost: NSHostingView<CameraSurface> {
    var moveCenter: ((CGPoint) -> Void)?
    private var offset: CGPoint?
    var dragging: Bool { offset != nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }

    // Handle the drag here so the native preview layer never takes the click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return LiveCameraGeometry.contains(local, in: bounds, shape: rootView.inputs.shape) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let p = window.convertPoint(toScreen: event.locationInWindow)
        offset = CGPoint(x: p.x - window.frame.midX, y: p.y - window.frame.midY)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let offset else { return }
        // Local coordinates change under the pointer as the panel follows it.
        let p = NSEvent.mouseLocation
        moveCenter?(CGPoint(x: p.x - offset.x, y: p.y - offset.y))
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        offset = nil
    }
}
