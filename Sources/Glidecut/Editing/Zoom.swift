import Foundation

/// The center of the visible crop in normalized, top-left source coordinates.
struct ZoomFrame: Sendable, Equatable {
    let scale: Double
    let centerX: Double
    let centerY: Double

    static let full = ZoomFrame(scale: 1, centerX: 0.5, centerY: 0.5)
}

/// An immutable camera path. Preview seeks and out-of-order export requests
/// must produce the same crop as playing the source straight through.
struct ZoomPlan: Sendable {
    private struct Span: Sendable {
        let start: Double
        var end: Double
    }

    private struct Pan: Sendable {
        let start: Double
        let end: Double
        var center: SIMD2<Double>
    }

    private let amount: Double
    private let duration: Double
    private var spans: [Span] = []
    private var pans: [Pan] = []
    var isEnabled: Bool { !spans.isEmpty }

    private static let easeIn = 0.48
    private static let hold = 1.5
    private static let easeOut = 0.72
    private static let panDuration = 0.44
    private static let panSpacing = 1.0 / 60
    private static let maxOverlap = Int((panDuration / panSpacing).rounded(.up)) + 1

    init(samples: [CursorSample], duration: Double, amount: Double) {
        self.amount = amount
        self.duration = duration
        guard amount.isFinite, amount > 1, duration.isFinite, duration > 0 else { return }
        let valid = Self.prepare(samples, duration: duration)
        guard let first = valid.first else { return }

        var resting = first
        var arrival = first
        var previousTime = first.time
        for sample in valid {
            // The tracker omits positions outside the captured window.
            // A gap in observations does not count as a pause inside it.
            if sample.clicked || sample.time - previousTime > 0.5 {
                if sample.clicked { engage(at: sample.time) }
                resting = sample
                arrival = sample
            } else if sample.distance(to: arrival) > 0.018 {
                arrival = sample
            } else if sample.time - arrival.time >= 0.38, arrival.distance(to: resting) >= 0.09 {
                // A deliberate move followed by a pause also works when a
                // click was missed. A motionless pointer alone does nothing.
                engage(at: arrival.time + 0.1)
                resting = sample
            }
            previousTime = sample.time
        }
        guard isEnabled else { return }

        // The opening position also covers seeks before the first observation.
        let opening = focus(on: first, previous: SIMD2(first.x, first.y))
        pans.append(Pan(start: -.infinity, end: -.infinity, center: opening))
        var previousClick = first.clicked ? first.time : nil
        var cursor = 1
        for index in valid.indices.dropFirst() where valid[index].clicked {
            let click = valid[index].time
            planPans(valid[cursor...index], after: previousClick, before: click)
            previousClick = click
            cursor = index + 1
        }
        planPans(valid[cursor...], after: previousClick, before: nil)
    }

    private static func prepare(_ samples: [CursorSample], duration: Double) -> [CursorSample] {
        func valid(_ sample: CursorSample) -> Bool {
            (0...duration).contains(sample.time) && (0...1).contains(sample.x) && (0...1).contains(sample.y)
        }
        // Most takes are already ordered. Reuse their storage without
        // allocating a second copy every time the zoom amount changes.
        var previous = -1.0
        let ordered = samples.allSatisfy { sample in
            guard sample.time > previous, valid(sample) else { return false }
            previous = sample.time
            return true
        }
        if ordered { return samples }

        var sorted = samples.filter(valid)
        sorted.sort { $0.time < $1.time }
        // Stable ordering keeps the last click in a timestamp tie, even if
        // a motion sample follows it. Compact in place for dense sidecars.
        var count = 0
        for i in sorted.indices {
            let sample = sorted[i]
            if count > 0, sample.time == sorted[count - 1].time {
                if sample.clicked || !sorted[count - 1].clicked { sorted[count - 1] = sample }
            } else {
                if count != i { sorted[count] = sample }
                count += 1
            }
        }
        sorted.removeLast(sorted.count - count)
        return sorted
    }

    private func focus(on sample: CursorSample, previous: SIMD2<Double>) -> SIMD2<Double> {
        let half = 0.5 / amount
        func axis(_ value: Double, _ last: Double) -> Double {
            // Apply the dead zone before the crop constraint. A pointer
            // resting at the screen edge must remain visible on that axis.
            let point = sample.clicked ? value : max(value - 0.015, min(value + 0.015, last))
            return max(half, min(1 - half, point))
        }
        return SIMD2(axis(sample.x, previous.x), axis(sample.y, previous.y))
    }

    /// Restrict all movement between two clicks to the same time window.
    /// Even a last-moment jump reaches its destination a frame before the
    /// click, and the pointer's next move cannot pull the shot away early.
    private mutating func planPans(_ samples: ArraySlice<CursorSample>, after: Double?, before: Double?) {
        guard !samples.isEmpty else { return }
        let gap = (before ?? .infinity) - (after ?? -.infinity)
        let earliest = (after ?? -.infinity) + min(0.10, gap * 0.2)
        let latest = (before ?? .infinity) - min(0.04, gap * 0.2)
        let length = min(Self.panDuration, latest - earliest)
        for sample in samples {
            let index = pans.count - 1
            let previous = pans[index]
            let point = focus(on: sample, previous: previous.center)
            guard point != previous.center else { continue }
            let start = max(earliest, min(latest - length, sample.time - 0.26))
            if start < previous.end && start - previous.start < Self.panSpacing {
                // Combine sub-frame changes in one easing curve. Separate
                // click intervals never overlap, even in very dense data.
                pans[index].center = point
            } else {
                pans.append(Pan(start: start, end: min(latest, start + length), center: point))
            }
        }
    }

    private mutating func engage(at time: Double) {
        let start = time - Self.easeIn
        let end = time + Self.hold + Self.easeOut
        // A burst of clicks gets one continuous shot, including the short
        // gaps between interactions, rather than repeated zoom pulses.
        if let last = spans.last, start <= last.end + 0.2 {
            spans[spans.count - 1].end = max(last.end, end)
        } else {
            spans.append(Span(start: start, end: end))
        }
    }

    func frame(at time: Double) -> ZoomFrame {
        guard isEnabled, (0...duration).contains(time) else { return .full }
        let span = spans[spans.floorIndex { $0.start <= time }]
        guard time > span.start, time < span.end else { return .full }
        let intensity = min(
            smoothStep((time - span.start) / Self.easeIn),
            smoothStep((span.end - time) / Self.easeOut)
        )
        let scale = 1 + (amount - 1) * intensity
        let focus = center(at: time)
        // Scale translation with magnification to keep edge-aligned crops
        // flush and avoid revealing empty pixels during the transition.
        let travel = (amount / scale) * intensity
        let half = 0.5 / scale
        func coordinate(_ value: Double) -> Double {
            max(half, min(1 - half, 0.5 + (value - 0.5) * travel))
        }
        return ZoomFrame(scale: scale, centerX: coordinate(focus.x), centerY: coordinate(focus.y))
    }

    private func center(at time: Double) -> SIMD2<Double> {
        // Completed eases telescope to the last settled point. Only pending
        // movements in a single click interval can overlap there. Limit the
        // work per seek regardless of the density of the original sidecar.
        let settled = pans.floorIndex { $0.end <= time }
        var position = pans[settled].center
        let limit = min(pans.count, settled + 1 + Self.maxOverlap)
        for index in (settled + 1)..<limit {
            let pan = pans[index]
            if time <= pan.start { break }
            let progress = smoothStep((time - pan.start) / (pan.end - pan.start))
            position += (pan.center - pans[index - 1].center) * progress
        }
        return position
    }

    private func smoothStep(_ value: Double) -> Double {
        let t = max(0, min(1, value))
        return t * t * (3 - 2 * t)
    }
}

private extension CursorSample {
    func distance(to other: Self) -> Double { hypot(x - other.x, y - other.y) }
}

private extension Array {
    /// Last entry matching a monotone predicate, or the first if none match.
    /// Callers have already ruled out empty arrays.
    func floorIndex(_ matches: (Element) -> Bool) -> Int {
        var lower = 0
        var upper = count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if matches(self[middle]) {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return Swift.max(0, lower - 1)
    }
}
