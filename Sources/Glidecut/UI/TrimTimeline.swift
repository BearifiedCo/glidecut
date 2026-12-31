import AVFoundation
import SwiftUI

/// Maps absolute movie time onto the strip between the two handle gutters.
struct TimelineScale: Equatable {
    enum Control: String {
        case start = "Trim start"
        case end = "Trim end"
        case playhead = "Playhead"
    }

    let duration: Double
    let width: CGFloat

    init(duration: Double, width: CGFloat) {
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.width = width.isFinite ? max(0, width) : 0
    }

    func offset(for time: Double) -> CGFloat {
        guard duration > 0, time.isFinite else { return 0 }
        return min(1, max(0, time / duration)) * width
    }

    func time(at offset: CGFloat) -> Double {
        guard width > 0, offset.isFinite else { return 0 }
        return min(1, max(0, offset / width)) * duration
    }

    func constrain(_ time: Double, for control: Control, range: TrimRange) -> Double {
        let shortest = min(duration, 0.1)
        switch control {
        case .start: return max(0, min(range.end - shortest, time))
        case .end: return min(duration, max(range.start + shortest, time))
        case .playhead: return min(range.end, max(range.start, time))
        }
    }

    /// Group adjacent dots at this ruler scale. Skip directly to the next
    /// visible group, even if thousands of clicks share one time.
    func clickOffsets(_ clicks: ClickTrack) -> [CGFloat] {
        guard duration > 0, width > 0 else { return [] }
        var offsets: [CGFloat] = []
        var index = 0
        while index < clicks.times.count {
            let x = offset(for: clicks.times[index])
            offsets.append(x)
            if x + 7 >= width { break }
            index = max(index + 1, clicks.lowerBound(time(at: x + 7)))
        }
        return offsets
    }

    /// Tick marks should fall on actual clock boundaries, even as the editor resizes.
    var rulerInterval: Double {
        let minimum = duration * 77 / max(width, 1)
        let intervals = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 20, 30,
                         60, 120, 300, 600, 900, 1_200, 1_800, 3_600]
        return intervals.first { $0 >= minimum } ?? ceil(minimum / 3_600) * 3_600
    }
}

struct TrimTimeline: View {
    let url: URL
    let duration: Double
    let clicks: ClickTrack
    @Binding var trim: TrimRange
    let playhead: Double
    let onSeek: (Double) -> Void

    private typealias Control = TimelineScale.Control
    @Namespace private var coordinates
    @FocusState private var focus: Control?
    @GestureState private var drag: (control: Control, original: Double)?
    private let gutter: CGFloat = 18
    private let stripHeight: CGFloat = 62
    private let rulerHeight: CGFloat = 32

    var body: some View {
        GeometryReader { geometry in
            let scale = TimelineScale(duration: duration, width: geometry.size.width - 2 * gutter)
            let left = scale.offset(for: trim.start)
            let right = scale.offset(for: trim.end)
            ZStack(alignment: .topLeading) {
                TimelineRuler(scale: scale, clicks: clicks)
                    .equatable()
                    .frame(width: scale.width, height: rulerHeight - 4)
                    .offset(x: gutter)
                Filmstrip(url: url, duration: duration, width: scale.width)
                    .frame(width: scale.width, height: stripHeight)
                    .overlay(alignment: .leading) {
                        Color.black.opacity(0.72).frame(width: left)
                    }
                    .overlay(alignment: .trailing) {
                        Color.black.opacity(0.72).frame(width: scale.width - right)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(alignment: .leading) {
                        Rectangle().strokeBorder(Color.glideMint, lineWidth: 2)
                            .frame(width: max(0, right - left))
                            .offset(x: left)
                    }
                    .offset(x: gutter, y: rulerHeight)
                    .allowsHitTesting(false)
                interactive(.playhead, scale: scale) {
                    Color.clear.frame(width: geometry.size.width, height: rulerHeight + stripHeight)
                }
                handle(.start, scale: scale).offset(x: left, y: rulerHeight)
                handle(.end, scale: scale).offset(x: gutter + right, y: rulerHeight)
                playheadMark
                    .offset(x: gutter + scale.offset(for: playhead) - 6, y: rulerHeight - 10)
                    .allowsHitTesting(false)
                if let drag {
                    let value = position(drag.control)
                    Text(Timecode.string(value, precise: true))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.glideCanvas)
                        .frame(width: 94, height: 20)
                        .background(Color.glideMint, in: RoundedRectangle(cornerRadius: 5))
                        .position(x: min(max(gutter + scale.offset(for: value), 47), geometry.size.width - 47), y: 10)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geometry.size.width, height: 98, alignment: .topLeading)
            .coordinateSpace(name: coordinates)
        }
        .frame(height: 98)
    }

    private var playheadMark: some View {
        VStack(spacing: -1) {
            RoundedRectangle(cornerRadius: 3).frame(width: 12, height: 10)
            Rectangle().frame(width: 2, height: stripHeight + 4)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
    }

    private func handle(_ control: Control, scale: TimelineScale) -> some View {
        let left = control == .start
        return interactive(control, scale: scale) {
            UnevenRoundedRectangle(
                topLeadingRadius: left ? 7 : 0, bottomLeadingRadius: left ? 7 : 0,
                bottomTrailingRadius: left ? 0 : 7, topTrailingRadius: left ? 0 : 7
            )
            .fill(focus == control ? .white : Color.glideMint)
            .frame(width: gutter, height: stripHeight)
            .overlay { Capsule().fill(Color.glideCanvas).frame(width: 3, height: 22) }
        }
    }

    private func interactive<Content: View>(
        _ control: Control, scale: TimelineScale, @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .contentShape(Rectangle())
            .focusable()
            .focused($focus, equals: control)
            .focusEffectDisabled(control != .playhead)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinates))
                .updating($drag) { _, state, _ in
                    if state == nil { state = (control, position(control)) }
                }
                .onChanged { event in
                    focus = control
                    // Preserve the grab offset so clicking a handle never moves the cut.
                    let target: Double
                    if control == .playhead {
                        target = scale.time(at: event.location.x - gutter)
                    } else {
                        let initial = drag?.original ?? position(control)
                        target = initial + event.translation.width / max(1, scale.width) * scale.duration
                    }
                    adjust(control, to: target, scale: scale)
                }
            )
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { event in
                let direction = event.key == .leftArrow ? -1.0 : 1.0
                let step = event.modifiers.contains(.shift) ? 1.0 : 1.0 / 30
                adjust(control, to: position(control) + step * direction, scale: scale)
                return .handled
            }
            .help("\(control.rawValue) · Drag or use ← and →. Hold Shift for one-second steps.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(control.rawValue)
            .accessibilityValue(Timecode.string(position(control), precise: true))
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? 1.0 / 30 : -1.0 / 30
                adjust(control, to: position(control) + delta, scale: scale)
            }
    }

    private func position(_ control: Control) -> Double {
        switch control {
        case .start: return trim.start
        case .end: return trim.end
        case .playhead: return playhead
        }
    }

    private func adjust(_ control: Control, to time: Double, scale: TimelineScale) {
        let value = scale.constrain(time, for: control, range: trim)
        switch control {
        case .start: if trim.start != value { trim.start = value }
        case .end: if trim.end != value { trim.end = value }
        case .playhead: break
        }
        onSeek(value)
    }
}

/// The time labels depend on movie length and layout, never the moving playhead.
private struct TimelineRuler: View, Equatable {
    let scale: TimelineScale
    let clicks: ClickTrack

    var body: some View {
        Canvas { context, size in
            guard scale.duration > 0, size.width > 0 else { return }
            let step = scale.rulerInterval
            let tickCount = Int(ceil(scale.duration * 5 / step))
            var ticks = Path()
            for index in 0...tickCount {
                let isLast = index == tickCount
                let time = isLast ? scale.duration : Double(index) * step / 5
                let x = scale.offset(for: time)
                let major = index.isMultiple(of: 5) || isLast
                ticks.move(to: CGPoint(x: x, y: size.height))
                ticks.addLine(to: CGPoint(x: x, y: size.height - (major ? 7 : 3)))
                guard major, isLast || x < size.width - 80 else { continue }
                let label = Text(Timecode.string(time, precise: step < 1 || isLast))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.glideMuted)
                let anchor: UnitPoint = index == 0 ? .leading : isLast ? .trailing : .center
                context.draw(label, at: CGPoint(x: x, y: 9), anchor: anchor)
            }
            context.stroke(ticks, with: .color(Color.glideMuted.opacity(0.5)), lineWidth: 1)
            var markers = Path()
            for x in scale.clickOffsets(clicks) {
                markers.addEllipse(in: CGRect(x: x - 2.5, y: size.height - 5, width: 5, height: 5))
            }
            context.fill(markers, with: .color(Color.glideMint))
        }
        .accessibilityHidden(true)
    }
}

private struct Filmstrip: View {
    let url: URL
    let duration: Double
    let width: CGFloat
    @State private var frames: [Int: CGImage] = [:]
    @State private var displayed: TimelineFrames?

    var body: some View {
        let count = TimelineFrames.cellCount(for: width)
        let request = TimelineFrames(url: url, duration: duration, count: count)
        HStack(spacing: 0) {
            ForEach(0..<(displayed?.count ?? count), id: \.self) { index in
                Color.glidePanel.overlay {
                    if let frame = frames[index] {
                        Image(decorative: frame, scale: 2).resizable().scaledToFill()
                    }
                }
                .clipped()
                .overlay(alignment: .trailing) { Color.black.opacity(0.2).frame(width: 1) }
            }
        }
        .task(id: request) {
            guard !Task.isCancelled, count > 0 else { return }
            if let previous = displayed, previous.url == url, previous.duration == duration {
                // During a live resize, stretch the last strip until the new one is ready.
                if previous == request && frames.count == count { return }
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                var replacement: [Int: CGImage] = [:]
                await request.generate { index, frame in replacement[index] = frame }
                guard !Task.isCancelled else { return }
                frames = replacement
                displayed = request
            } else {
                // First open is progressive, including for slow, long recordings.
                displayed = request
                frames = [:]
                await request.generate { index, frame in frames[index] = frame }
            }
        }
    }
}

struct TimelineFrames: Equatable {
    let url: URL
    let duration: Double
    let count: Int

    static func cellCount(for width: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return 0 }
        return max(1, Int(min(30, (width / 94).rounded())))
    }

    @MainActor func generate(receive: (Int, CGImage) -> Void) async {
        guard !Task.isCancelled, duration.isFinite, duration > 0, count > 0 else { return }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 300, height: 180)
        // Restrict nearest-frame lookup to each cell's own time interval.
        let interval = duration / Double(count)
        let tolerance = CMTime(seconds: interval / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let cancel: @MainActor @Sendable () -> Void = { generator.cancelAllCGImageGeneration() }
        await withTaskCancellationHandler {
            for index in 0..<count {
                guard !Task.isCancelled else { return }
                let time = CMTime(seconds: (Double(index) + 0.5) * interval, preferredTimescale: 600)
                if let image = try? await generator.image(at: time).image, !Task.isCancelled {
                    receive(index, image)
                }
            }
        } onCancel: {
            // Stop the outstanding decoder request even during a long seek.
            Task { @MainActor in cancel() }
        }
    }
}
