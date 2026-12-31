import XCTest
@testable import Glidecut

final class CursorTrackerTests: XCTestCase {
    func testOverlappingWindowConsumesClickWithoutZoomingWhenRevealed() {
        let frame = CGRect(x: -400, y: 50, width: 600, height: 400)
        let point = CGPoint(x: -100, y: 250)
        var sampler = CursorSampler(canvas: frame.size, clickCount: 1)
        var window = CursorWindow(id: 7)
        let obscured = window.visibleFrame(time: 0, point: point, clicked: true, hitTest: { 8 },
                                           readFrame: { XCTFail("Unrelated window"); return frame })
        XCTAssertNil(sampler.sample(time: 0, point: point, bounds: obscured, clicks: 2))
        let visible = window.visibleFrame(time: 1, point: point, clicked: false, hitTest: { 7 },
                                          readFrame: { frame })
        XCTAssertEqual(sampler.sample(time: 1, point: point, bounds: visible, clicks: 2),
                       CursorSample(time: 1, x: 0.5, y: 0.5, clicked: false))
    }

    func testScreenLeftOfAndAbovePrimaryUsesTopLeftOrigin() {
        let screen = CGRect(x: -1440, y: -540, width: 1440, height: 900)
        var sampler = CursorSampler(canvas: CGSize(width: 2880, height: 1800), clickCount: 10)

        let point = CursorSampler.quartzPoint(CGPoint(x: -360, y: 1395), primaryHeight: 1080)
        XCTAssertNil(CursorSampler.quartzPoint(.zero, primaryHeight: 0))
        let sample = sampler.sample(time: 1.25, point: point, bounds: screen, clicks: 10)
        XCTAssertEqual(sample, CursorSample(time: 1.25, x: 0.75, y: 0.25, clicked: false))
        XCTAssertNil(sampler.sample(time: 2, point: .zero, bounds: screen, clicks: 10))
    }

    func testWindowMovesAndResizesWithinFixedCanvas() {
        var sampler = CursorSampler(canvas: CGSize(width: 1600, height: 900), clickCount: 0)
        let wide = CGRect(x: 20, y: 40, width: 1600, height: 450)
        let tall = CGRect(x: 300, y: -80, width: 800, height: 900)

        let letterbox = sampler.sample(time: 0, point: wide.origin, bounds: wide, clicks: 0)
        XCTAssertEqual(letterbox, CursorSample(time: 0, x: 0, y: 0.25, clicked: false))
        let pillarbox = sampler.sample(time: 1, point: tall.origin, bounds: tall, clicks: 0)
        XCTAssertEqual(pillarbox, CursorSample(time: 1, x: 0.25, y: 0, clicked: false))
    }

    func testMouseDownIsOnePulseAndOutsideClicksDoNotFollowCursorBackIn() {
        let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        var sampler = CursorSampler(canvas: frame.size, clickCount: .max)
        XCTAssertEqual(sampler.sample(time: 0, point: .zero, bounds: frame, clicks: 0)?.clicked, true)
        XCTAssertEqual(sampler.sample(time: 1, point: .zero, bounds: frame, clicks: 0)?.clicked, false)
        XCTAssertNil(sampler.sample(time: 2, point: CGPoint(x: -1, y: 12), bounds: frame, clicks: 1))
        XCTAssertEqual(sampler.sample(time: 3, point: .zero, bounds: frame, clicks: 1)?.clicked, false)
        XCTAssertNil(sampler.sample(time: 4, point: .zero, bounds: nil, clicks: 2))
        XCTAssertEqual(sampler.sample(time: 5, point: .zero, bounds: frame, clicks: 2)?.clicked, false)
    }

    func testIgnoresInvalidGeometryAndUnavailablePointer() {
        let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        var sampler = CursorSampler(canvas: frame.size, clickCount: 0)
        XCTAssertNil(sampler.sample(time: 0, point: nil, bounds: frame, clicks: 0))
        XCTAssertNil(sampler.sample(time: 1, point: .zero, bounds: .zero, clicks: 0))
        sampler = CursorSampler(canvas: .zero, clickCount: 0)
        XCTAssertNil(sampler.sample(time: 2, point: .zero, bounds: frame, clicks: 0))
    }

    func testMissingWindowCannotMatchNoHitOrCaptureAnUnrelatedWindow() {
        var window = CursorWindow(id: 0)
        let result = window.visibleFrame(
            time: 0, point: .zero, clicked: true,
            hitTest: { 0 }, readFrame: { XCTFail("Missing source"); return nil }
        )
        XCTAssertNil(result)
    }

    func testRejectedPointsConsumeClicksAndNeverProduceNonfinitePositions() {
        let good = CGRect(x: 0, y: 0, width: 100, height: 100)
        var sampler = CursorSampler(canvas: good.size, clickCount: 0)
        let bad: [(Double, CGPoint?, CGRect?)] = [
            (.nan, .zero, good), (.infinity, .zero, good), (-1, .zero, good),
            (1, CGPoint(x: CGFloat.nan, y: 0), good), (1, CGPoint(x: 0, y: CGFloat.infinity), good),
            (1, .zero, CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100)),
            (1, .zero, CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100)),
            (1, .zero, CGRect(x: 0, y: 0, width: 100, height: -100)),
            (1, nil, good), (1, .zero, nil), (1, .zero, .infinite)
        ]
        for (index, item) in bad.enumerated() {
            let clicks = UInt32(index + 1)
            XCTAssertNil(sampler.sample(time: item.0, point: item.1, bounds: item.2, clicks: clicks))
            XCTAssertEqual(sampler.sample(time: 2, point: .zero, bounds: good, clicks: clicks)?.clicked, false)
        }
    }

    func testClicksBypassCachedBoundsAndOcclusionEvenWhenPointerIsStationary() {
        let point = CGPoint(x: 300, y: 300)
        let original = CGRect(x: 0, y: 0, width: 600, height: 600)
        let moved = CGRect(x: 150, y: 0, width: 600, height: 600)
        var sampler = CursorSampler(canvas: original.size, clickCount: 0)
        var window = CursorWindow(id: 4)

        func sample(_ frame: CGRect?, clicks: UInt32, time: Double, hit: Int = 4) -> CursorSample? {
            let visible = window.visibleFrame(time: time, point: point, clicked: clicks != sampler.clickCount,
                                              hitTest: { hit }, readFrame: { frame })
            return sampler.sample(time: time, point: point, bounds: visible, clicks: clicks)
        }
        XCTAssertEqual(sample(original, clicks: 0, time: 0)?.x, 0.5)
        XCTAssertEqual(sample(moved, clicks: 1, time: 0.03),
                       CursorSample(time: 0.03, x: 0.25, y: 0.5, clicked: true))
        XCTAssertNil(sample(moved, clicks: 2, time: 0.06, hit: 9))
        XCTAssertNil(sample(nil, clicks: 3, time: 0.09))
        XCTAssertEqual(sample(original, clicks: 3, time: 1)?.clicked, false)
        XCTAssertNil(sample(CGRect(x: 0, y: 0, width: 100, height: 100), clicks: 4, time: 1.03))
        XCTAssertEqual(sample(original, clicks: 4, time: 2)?.clicked, false)
    }

    func testIgnoredStopConsumesClickWithoutLookingUpAWindow() {
        var window = CursorWindow(id: 77)
        var sampler = CursorSampler(canvas: CGSize(width: 800, height: 800), clickCount: 0)
        let frame = window.visibleFrame(time: 0.1, point: nil, clicked: true,
                                        hitTest: { XCTFail("Stop hit test"); return 77 },
                                        readFrame: { XCTFail("Stop frame"); return nil })
        XCTAssertNil(sampler.sample(time: 0.1, point: nil, bounds: frame, clicks: 1))
        XCTAssertEqual(sampler.sample(time: 0.2, point: .zero,
                                      bounds: CGRect(origin: .zero, size: sampler.canvas), clicks: 1)?.clicked, false)
    }

    func testDelayedMouseDownReplacesFallbackPulseWithoutMovingItsTarget() {
        var history = CursorHistory()
        let earlier = CursorSample(time: 0.02, x: 0.1, y: 0.3, clicked: true)
        let precise = CursorSample(time: 0.1824, x: 0.4, y: 0.5, clicked: true)
        history.record(earlier)
        history.record(CursorSample(time: 0.20, x: 0.6, y: 0.7, clicked: true))
        history.record(CursorSample(time: 0.23, x: 0.8, y: 0.9, clicked: false))
        XCTAssertTrue(history.needsClickCounter)
        XCTAssertTrue(history.acceptMouseDown(time: precise.time, number: 17))
        history.record(precise)
        XCTAssertFalse(history.needsClickCounter)
        XCTAssertFalse(history.acceptMouseDown(time: precise.time, number: 17))
        XCTAssertEqual(history.samples.filter(\.clicked), [earlier, precise])
        XCTAssertEqual(history.samples.map(\.time), [0.02, 0.1824, 0.20, 0.23])
        XCTAssertEqual(history.samples.last?.x, 0.8)
        _ = history.finish()
        XCTAssertTrue(history.needsClickCounter)
    }

    func testFirstMouseDownOutsideSourceCancelsProvisionalClick() {
        var history = CursorHistory()
        XCTAssertFalse(history.acceptMouseDown(time: -0.02, number: 4))
        XCTAssertFalse(history.acceptMouseDown(time: .nan, number: 5))
        XCTAssertTrue(history.needsClickCounter)
        history.record(CursorSample(time: 0.21, x: 0.4, y: 0.6, clicked: true))
        XCTAssertTrue(history.acceptMouseDown(time: 0.184, number: 6))
        history.record(nil)
        XCTAssertFalse(history.needsClickCounter)
        XCTAssertTrue(history.samples.filter(\.clicked).isEmpty)
    }

    func testRapidMouseDownsStayDistinctWhenCounterArrivesHalfASecondLater() {
        var history = CursorHistory()
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        var sampler = CursorSampler(canvas: frame.size, clickCount: 12)
        for (number, time) in [0.237, 0.254, 0.319].enumerated() {
            XCTAssertTrue(history.acceptMouseDown(time: time, number: number))
            let count = sampler.clickCount &+ 1
            history.record(sampler.sample(time: time, point: .zero, bounds: frame, clicks: count))
        }
        let count = history.needsClickCounter ? 13 : sampler.clickCount
        history.record(sampler.sample(time: 0.717, point: .zero, bounds: frame, clicks: count))
        XCTAssertEqual(history.samples.filter(\.clicked).map(\.time), [0.237, 0.254, 0.319])
    }

    func testOverflowPreservesTheTrackAndResetsForTheNextTake() {
        var history = CursorHistory(limit: 2)
        let click = CursorSample(time: 0, x: 0.2, y: 0.3, clicked: true)
        let position = CursorSample(time: 0.1, x: 0.6, y: 0.8, clicked: false)
        history.record(click)
        history.record(position)
        history.record(nil)
        XCTAssertFalse(history.truncated)
        history.record(CursorSample(time: 0.2, x: 0.4, y: 0.7, clicked: true))
        XCTAssertTrue(history.truncated)
        history.record(CursorSample(time: 0.3, x: 0.6, y: 0.8, clicked: false))
        XCTAssertEqual(history.finish(), [click, position])
        XCTAssertFalse(history.truncated)
        XCTAssertTrue(history.samples.isEmpty)
        history.record(click)
        XCTAssertEqual(history.finish(), [click])
    }

    func testAtCapacityCompactionCanStillExtendTheLastPause() {
        var history = CursorHistory(limit: 2)
        func at(_ time: Double) -> CursorSample {
            CursorSample(time: time, x: 0.2, y: 0.5, clicked: false)
        }
        history.record(at(0))
        history.record(at(0.1))
        history.record(at(0.4))
        XCTAssertFalse(history.truncated)
        history.record(at(0.5))
        XCTAssertTrue(history.truncated)
        XCTAssertEqual(history.finish(), [at(0), at(0.4)])
    }

    func testIdleHourKeepsDwellHeartbeatAndExactLastSample() {
        let count = 30 * 3600
        var history = CursorHistory()
        for i in 0..<count {
            history.record(CursorSample(time: Double(i) / 30, x: 0.4, y: 0.7, clicked: false))
        }
        let samples = history.samples
        XCTAssertLessThan(samples.count, count / 10)
        XCTAssertEqual(samples.first?.time, 0)
        XCTAssertEqual(samples.last?.time, Double(count - 1) / 30)
        XCTAssertTrue(zip(samples, samples.dropFirst()).allSatisfy { $1.time - $0.time <= 0.4 })
        XCTAssertFalse(ZoomPlan(samples: samples, duration: 3600, amount: 2).isEnabled)
    }

    func testCompactionPreservesZoomAtMovementClickAndVisibilityEdges() {
        var history = CursorHistory()
        var original = [CursorSample]()
        for i in 0..<600 {
            if (120..<168).contains(i) {
                history.record(nil)
                continue
            }
            let x = i < 24 ? 0.2 : i < 210 ? 0.7 : i < 300 ? 0.45 : 0.25
            let sample = CursorSample(time: Double(i) / 30, x: x, y: 0.4,
                                      clicked: [215, 216, 297, 598].contains(i))
            original.append(sample)
            history.record(sample)
        }
        let kept = history.samples
        XCTAssertEqual(kept.filter(\.clicked), original.filter(\.clicked))
        for i in [0, 23, 24, 119, 168, 209, 210, 299, 300, 599] {
            XCTAssertTrue(kept.contains { $0.time == Double(i) / 30 }, "Missing edge at frame \(i)")
        }
        let full = ZoomPlan(samples: original, duration: 20, amount: 2)
        let compacted = ZoomPlan(samples: kept, duration: 20, amount: 2)
        XCTAssertGreaterThan(compacted.frame(at: 0.9).scale, 1)
        for i in 0..<600 {
            let t = Double(i) / 30
            XCTAssertEqual(compacted.frame(at: t), full.frame(at: t))
        }
    }

    func testIdleWindowQueriesAreBoundedAndLeaveMovingSamplesIntact() {
        var window = CursorWindow(id: 44)
        let frame = CGRect(x: 0, y: 0, width: 2000, height: 1000)
        var sampler = CursorSampler(canvas: frame.size, clickCount: 0)
        var history = CursorHistory()
        var queries = 0
        var hits = 0
        for i in 0..<1800 {
            let point = CGPoint(x: i < 900 ? 1 : i, y: 500)
            let time = Double(i) / 30
            let result = window.visibleFrame(time: time, point: point, clicked: false,
                                             hitTest: { hits += 1; return 44 },
                                             readFrame: { queries += 1; return frame })
            history.record(sampler.sample(time: time, point: point, bounds: result, clicks: 0))
            if i == 899 {
                XCTAssertLessThanOrEqual(queries, 101)
                XCTAssertEqual(hits, queries)
            }
        }
        XCTAssertLessThanOrEqual(queries, 402)
        XCTAssertEqual(history.samples.filter { $0.time >= 30 }.count, 900)
        XCTAssertEqual(history.samples.last?.x, 1799.0 / 2000)
    }
}
