import AppKit
import CoreGraphics
import CoreMedia
import ScreenCaptureKit

/// Quartz cursor locations, window bounds and display bounds are all in
/// global screen points with the main display's upper-left corner at (0, 0).
struct CursorSampler {
    let canvas: CGSize
    private(set) var clickCount: UInt32

    init(canvas: CGSize, clickCount: UInt32) {
        self.canvas = canvas
        self.clickCount = clickCount
    }

    static func quartzPoint(_ location: CGPoint, primaryHeight: CGFloat) -> CGPoint? {
        guard primaryHeight > 0, primaryHeight.isFinite else { return nil }
        // AppKit's origin is the lower-left of the primary display. Use that
        // same height for every display, even one above or left of primary.
        return CGPoint(x: location.x, y: primaryHeight - location.y)
    }

    mutating func sample(time: Double, point: CGPoint?, bounds: CGRect?, clicks: UInt32) -> CursorSample? {
        let clicked = clicks != clickCount
        // Consume pulses even when excluded, unavailable or off screen.
        clickCount = clicks
        guard time.isFinite, time >= 0, let point, point.x.isFinite, point.y.isFinite,
              let bounds, !bounds.isInfinite, bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              bounds.size.width > 0, bounds.size.height > 0,
              bounds.maxX.isFinite, bounds.maxY.isFinite, bounds.contains(point),
              canvas.width > 0, canvas.height > 0,
              canvas.width.isFinite, canvas.height.isFinite else { return nil }

        // The recorder fits a resized window into a fixed canvas with centered padding.
        let scale = min(canvas.width / bounds.width, canvas.height / bounds.height)
        let x = 0.5 + (point.x - bounds.midX) * scale / canvas.width
        let y = 0.5 + (point.y - bounds.midY) * scale / canvas.height
        guard scale.isFinite, scale > 0, x.isFinite, y.isFinite else { return nil }
        return CursorSample(time: time, x: min(1, max(0, x)), y: min(1, max(0, y)), clicked: clicked)
    }
}

/// Retain the arrival, latest position and clicks. Keep a heartbeat within
/// ZoomPlan's 0.5 s gap limit so a visible pause still triggers a dwell.
struct CursorHistory {
    private(set) var samples: [CursorSample] = []
    private(set) var truncated = false
    private let limit: Int
    private var runStart = 0
    private var lastMouseDown: (time: Double, number: Int)?
    var needsClickCounter: Bool { lastMouseDown == nil }

    init(limit: Int = RecordingFiles.maximumSamples) {
        self.limit = min(limit, RecordingFiles.maximumSamples)
    }

    mutating func finish() -> [CursorSample] {
        defer { self = CursorHistory(limit: limit) }
        return samples
    }

    /// AppKit can deliver a mouse-down after a poll has already seen its
    /// counter increment. Switch only on actual delivery, even if the click
    /// is outside our source. Never let a delayed counter echo follow it.
    mutating func acceptMouseDown(time: Double, number: Int) -> Bool {
        guard !truncated, time.isFinite, time >= 0 else { return false }
        if let lastMouseDown {
            if lastMouseDown.time == time, lastMouseDown.number == number { return false }
        } else {
            for i in samples.indices.reversed() {
                let sample = samples[i]
                if sample.time < time { break }
                if sample.clicked {
                    samples[i] = CursorSample(time: sample.time, x: sample.x, y: sample.y, clicked: false)
                }
            }
        }
        lastMouseDown = (time, number)
        return true
    }

    mutating func record(_ sample: CursorSample?) {
        guard !truncated else { return }
        guard let sample else {
            // Do not merge identical positions across a gap in observations.
            runStart = samples.count
            return
        }
        if sample.clicked, let last = samples.last, sample.time < last.time {
            // Keep delayed events at their physical position and time, before
            // any more recent motion. Normally this moves at most one poll.
            guard samples.count < limit else { truncated = true; return }
            let index = samples.lastIndex { $0.time <= sample.time }
            samples.insert(sample, at: (index ?? -1) + 1)
            runStart = samples.count
            return
        }
        if sample.clicked || sample.x != samples.last?.x || sample.y != samples.last?.y {
            runStart = samples.count
        }
        let end = samples.count
        if end - runStart >= 2, sample.time - samples[end - 2].time <= 0.4 {
            samples[end - 1] = sample
        } else if end < limit {
            samples.append(sample)
        } else {
            // Report overflow only when a valid observation would be lost.
            truncated = true
        }
    }
}

/// Inspect just the window the system would send a mouse-down to. Only ask
/// for the selected window's frame while it is actually under the pointer.
struct CursorWindow {
    let id: CGWindowID
    private var lastPoint: CGPoint?
    private var lastCheck = -Double.infinity
    private var lastFrame = -Double.infinity
    private var frame: CGRect?

    init(id: CGWindowID) { self.id = id }

    mutating func visibleFrame(time: Double, point: CGPoint?, clicked: Bool,
                               hitTest: () -> Int, readFrame: () -> CGRect?) -> CGRect? {
        guard id != kCGNullWindowID, let point, point.x.isFinite, point.y.isFinite else {
            lastPoint = nil
            frame = nil
            return nil
        }
        let moved = point != lastPoint
        if !clicked, !moved, time - lastCheck < 0.3 { return frame }
        lastPoint = point
        lastCheck = time
        guard hitTest() == Int(id) else {
            frame = nil
            return nil
        }
        if clicked || !moved || frame == nil || time - lastFrame >= 0.1 || frame?.contains(point) == false {
            frame = readFrame()
            lastFrame = time
        }
        return frame
    }
}

@MainActor
final class CursorTracker {
    var ignorePointer: (() -> Bool)?
    var truncated: Bool { history.truncated }
    private var timer: Timer?
    private var mouseMonitor: Any?
    private var history = CursorHistory()
    private var sampler: CursorSampler?
    private var window: CursorWindow?
    private var displayID: CGDirectDisplayID?
    private var displayBounds: CGRect?
    private var primaryHeight: CGFloat = 0
    private var startedAt = 0.0

    func start(source: CaptureSource, canvas: CGSize, hostStart: Double? = nil) {
        _ = stop()
        startedAt = hostStart.flatMap { $0.isFinite ? $0 : nil } ?? CMClockGetTime(CMClockGetHostTimeClock()).seconds
        // Honor the exact selected item, including a scoped macOS picker
        // choice. An absent window must never fall back to display tracking.
        switch source.kind {
        case .window: window = source.window.map { CursorWindow(id: $0.windowID) }
        case .display: displayID = source.display?.displayID
        }
        refreshScreens()
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshScreens(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        sampler = CursorSampler(canvas: canvas, clickCount: Self.mouseDownCount)
        // Passive copies of mouse-downs sent to other apps only. No key,
        // movement or local control events. The monitor can be unavailable
        // or silent, so keep the counter fallback until its first delivery.
        let start = startedAt
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.startedAt == start else { return }
                self.mouseDown(event)
            }
        }
        poll()

        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            // Registered exclusively on the main run loop, including while
            // tracking menus or controls.
            MainActor.assumeIsolated { self?.poll() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() -> [CursorSample] {
        stopPolling()
        return history.finish()
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        sampler = nil
        displayID = nil
        displayBounds = nil
        window = nil
    }

    deinit {
        timer?.invalidate()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    }

    @objc private func refreshScreens(_ notification: Notification? = nil) {
        primaryHeight = CGDisplayBounds(CGMainDisplayID()).maxY
        displayBounds = displayID.map(CGDisplayBounds)
        if let id = window?.id { window = CursorWindow(id: id) }
    }

    private func poll() {
        guard let sampler else { return }
        let clicks = history.needsClickCounter ? Self.mouseDownCount : sampler.clickCount
        let time = max(0, CMClockGetTime(CMClockGetHostTimeClock()).seconds - startedAt)
        let location = NSEvent.mouseLocation
        record(time: time, location: location, clicks: clicks)
    }

    private func mouseDown(_ event: NSEvent) {
        // NSEvent timestamps and the recording host clock are seconds since
        // boot. Use the event's own Quartz location, never the live pointer.
        guard let sampler, let mouse = event.cgEvent else { return }
        let time = event.timestamp - startedAt
        guard time <= CMClockGetTime(CMClockGetHostTimeClock()).seconds - startedAt,
              history.acceptMouseDown(time: time, number: event.eventNumber) else { return }
        let point = mouse.location
        let location = CGPoint(x: point.x, y: primaryHeight - point.y)
        let target = mouse.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
        record(time: time, location: location, clicks: sampler.clickCount &+ 1,
               eventWindow: target > 0 ? Int(target) : nil)
    }

    private func record(time: Double, location: CGPoint, clicks: UInt32, eventWindow: Int? = nil) {
        let point = ignorePointer?() == true ? nil : CursorSampler.quartzPoint(location, primaryHeight: primaryHeight)
        var bounds = displayBounds
        if let id = window?.id {
            bounds = window?.visibleFrame(
                time: time, point: point, clicked: clicks != sampler?.clickCount,
                hitTest: { eventWindow ?? NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0) },
                readFrame: { Self.geometry(id: id) }
            )
        }
        history.record(sampler?.sample(time: time, point: point, bounds: bounds, clicks: clicks))
        if history.truncated { stopPolling() }
    }

    // Counters detect short presses between polls without an event tap,
    // accessibility access or listening to keyboard input.
    private static var mouseDownCount: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
            &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
    }

    private static func geometry(id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let selected = list.first,
              (selected[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id,
              selected[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = selected[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }
}
