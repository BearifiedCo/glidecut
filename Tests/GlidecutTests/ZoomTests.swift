import XCTest
@testable import Glidecut

final class ZoomTests: XCTestCase {
    private func sample(_ time: Double, _ x: Double, _ y: Double, click: Bool = false) -> CursorSample {
        CursorSample(time: time, x: x, y: y, clicked: click)
    }

    private func assertFocus(_ frame: ZoomFrame, on point: CursorSample, at scale: Double,
                             file: StaticString = #filePath, line: UInt = #line) {
        let half = 0.5 / scale
        XCTAssertEqual(frame.scale, scale, accuracy: 1e-10, file: file, line: line)
        for (center, value) in [(frame.centerX, point.x), (frame.centerY, point.y)] {
            XCTAssertLessThanOrEqual(abs(value - center), half + 1e-10, file: file, line: line)
            XCTAssertEqual(center, min(1 - half, max(half, value)), accuracy: 1e-10, file: file, line: line)
        }
    }

    func testDisabledOrUnusableDataKeepsFullFrame() {
        let click = sample(1, 0.4, 0.3, click: true)
        let invalid = [
            sample(-1, 0.2, 0.3, click: true), sample(3, 0.2, 0.3, click: true),
            sample(.nan, 0.4, 0.5, click: true), sample(1, .nan, 0.5, click: true),
            sample(1, 0.2, .infinity, click: true), sample(1, -0.5, 0.3, click: true)
        ]
        for plan in [
            ZoomPlan(samples: [], duration: 2, amount: 2),
            ZoomPlan(samples: [click], duration: 2, amount: 1),
            ZoomPlan(samples: [click], duration: .nan, amount: 2),
            ZoomPlan(samples: [click], duration: 2, amount: .infinity),
            ZoomPlan(samples: invalid, duration: 2, amount: 2)
        ] {
            XCTAssertFalse(plan.isEnabled)
            XCTAssertEqual(plan.frame(at: 1), .full)
        }
    }

    func testClickHasSmoothLeadInHoldAndRelease() {
        let plan = ZoomPlan(samples: [sample(2, 0.65, 0.4, click: true)], duration: 6, amount: 2)
        XCTAssertTrue(plan.isEnabled)
        XCTAssertEqual(plan.frame(at: 1.4), .full)
        XCTAssertEqual(plan.frame(at: 1.76).scale, 1.5, accuracy: 1e-9)
        let peak = ZoomFrame(scale: 2, centerX: 0.65, centerY: 0.4)
        XCTAssertEqual(plan.frame(at: 2), peak)
        XCTAssertEqual(plan.frame(at: 3.5), peak)
        XCTAssertEqual(plan.frame(at: 3.86).scale, 1.5, accuracy: 1e-9)
        XCTAssertEqual(plan.frame(at: 4.3), .full)
        XCTAssertLessThan(peak.scale - plan.frame(at: 1.99).scale, 0.002)
        XCTAssertLessThan(peak.scale - plan.frame(at: 3.51).scale, 0.002)
    }

    func testNearbyEventsDoNotPulseAndSeparateShotsReset() {
        let samples = [1.0, 3.4, 7.0].map { sample($0, 0.6, 0.4, click: true) }
        let plan = ZoomPlan(samples: samples, duration: 10, amount: 1.75)
        for time in stride(from: 1, through: 4.5, by: 0.05) {
            XCTAssertEqual(plan.frame(at: time).scale, 1.75)
        }
        XCTAssertEqual(plan.frame(at: 6), .full)
        XCTAssertEqual(plan.frame(at: 7).scale, 1.75)
    }

    func testHoverRequiresBothMeaningfulMotionAndDwell() {
        let stationary = [sample(0, 0.2, 0.3), sample(1, 0.21, 0.3), sample(2, 0.2, 0.3)]
        let moving = stationary + [sample(2.1, 0.3, 0.4), sample(2.2, 0.5, 0.6)]
        let settled = moving + [sample(2.4, 0.5, 0.61), sample(2.6, 0.5, 0.6)]
        XCTAssertFalse(ZoomPlan(samples: stationary, duration: 6, amount: 2).isEnabled)
        XCTAssertFalse(ZoomPlan(samples: moving, duration: 6, amount: 2).isEnabled)
        let plan = ZoomPlan(samples: settled, duration: 6, amount: 2)
        XCTAssertEqual(plan.frame(at: 2.6).scale, 2)
        XCTAssertEqual(plan.frame(at: 5), .full)
    }

    func testSmallCursorJitterCannotShakeTheCamera() {
        let plan = ZoomPlan(samples: [
            sample(1, 0.4, 0.6, click: true), sample(1.2, 0.401, 0.6),
            sample(1.4, 0.394, 0.61), sample(1.8, 0.398, 0.59)
        ], duration: 3, amount: 2)
        XCTAssertEqual(plan.frame(at: 1), plan.frame(at: 1.4))
        XCTAssertEqual(plan.frame(at: 1), plan.frame(at: 1.9))
    }

    func testPointerLeavingSourceCannotCreateAnUnobservedDwell() {
        let samples = [sample(0, 0.3, 0.4), sample(0.1, 0, 0.3), sample(4, 0, 0.3)]
        XCTAssertFalse(ZoomPlan(samples: samples, duration: 5, amount: 2).isEnabled)
    }

    func testPanBetweenOppositeCornersIsContinuousAndSeekable() {
        let samples = [sample(1, 0, 1, click: true), sample(2, 1, 0, click: true)]
        let plan = ZoomPlan(samples: samples.reversed(), duration: 3, amount: 2)
        // The pan finishes before the second press, not after it.
        let middle = plan.frame(at: 1.74)
        XCTAssertEqual(plan.frame(at: 2.3), ZoomFrame(scale: 2, centerX: 0.75, centerY: 0.25))
        XCTAssertEqual(plan.frame(at: 1.5), ZoomFrame(scale: 2, centerX: 0.25, centerY: 0.75))
        XCTAssertEqual(middle.centerX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(middle.centerY, 0.5, accuracy: 1e-9)
        XCTAssertEqual(plan.frame(at: 1.74), middle)
        assertFocus(plan.frame(at: 2), on: samples[1], at: 2)
        var last = plan.frame(at: 1.5)
        for tick in 1...500 {
            let next = plan.frame(at: 1.5 + Double(tick) / 1000)
            XCTAssertTrue((0...0.002).contains(next.centerX - last.centerX))
            XCTAssertTrue((0...0.002).contains(last.centerY - next.centerY))
            last = next
        }
        XCTAssertEqual(plan.frame(at: .nan), .full)
        XCTAssertEqual(plan.frame(at: 3.1), .full)
    }

    func testLastMomentJumpsAndImmediateMotionDoNotPullClicksOutOfFrame() {
        let clicks = [
            sample(0, 0, 0, click: true), sample(0.5, 1, 1, click: true),
            sample(0.7, 0, 1, click: true), sample(1.4, 0.43, 0.58, click: true),
            sample(8, 1, 0, click: true)
        ]
        var samples = clicks
        for click in clicks {
            samples.append(sample(click.time - 0.004, 1 - click.x, 1 - click.y))
            samples.append(sample(click.time + 0.004, 1 - click.x, 1 - click.y))
        }
        for amount in [1.4, 1.8, 2.2, 2.6] {
            let plan = ZoomPlan(samples: samples.reversed(), duration: 8, amount: amount)
            for click in clicks {
                assertFocus(plan.frame(at: click.time), on: click, at: amount)
                for time in [click.time + 1/30, click.time - 1/30] where (0...8).contains(time) {
                    // The first frame before a new shot can still be easing
                    // in. Check visibility against its actual crop.
                    let frame = plan.frame(at: time)
                    XCTAssertGreaterThanOrEqual(frame.scale, 0.98 * amount)
                    let half = 0.5 / frame.scale
                    XCTAssertLessThanOrEqual(abs(frame.centerX - click.x), half + 1e-10)
                    XCTAssertLessThanOrEqual(abs(frame.centerY - click.y), half + 1e-10)
                }
            }
            XCTAssertEqual(plan.frame(at: 5), .full)
            XCTAssertEqual(plan.frame(at: -0.01), .full)
            XCTAssertEqual(plan.frame(at: 8.01), .full)
        }
    }

    func testShortClipPreservesBoundaryClicksWithAnEasedPan() {
        let start = sample(0, 0.05, 0.95, click: true)
        let end = sample(0.12, 0.95, 0.05, click: true)
        let plan = ZoomPlan(samples: [start, end], duration: end.time, amount: 2)
        assertFocus(plan.frame(at: 0), on: start, at: 2)
        assertFocus(plan.frame(at: 0.12), on: end, at: 2)
        let middle = plan.frame(at: 0.06)
        XCTAssertEqual(middle.centerX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(middle.centerY, 0.5, accuracy: 1e-9)
        XCTAssertLessThan(plan.frame(at: 0.025).centerX - 0.25, 0.001)
        XCTAssertLessThan(0.75 - plan.frame(at: 0.095).centerX, 0.001)
    }

    func testOppositeCornerClicksEvery100MillisecondsLandOnNearestVideoFrame() {
        let clicks = (0..<30).map { index in
            let edge = Double(index % 2)
            return sample(0.017 + Double(index) / 10, edge, 1 - edge, click: true)
        }
        let ordered = ZoomPlan(samples: clicks, duration: 3, amount: 2.6)
        let reversed = ZoomPlan(samples: clicks.reversed(), duration: 3, amount: 2.6)
        for click in clicks {
            let frameTime = (click.time * 30).rounded() / 30
            let frame = ordered.frame(at: frameTime)
            assertFocus(frame, on: click, at: 2.6)
            XCTAssertEqual(frame, reversed.frame(at: frameTime))
        }
    }

    func testDuplicateTimestampsKeepTheLastClickWithoutMovingAPriorClick() {
        let first = sample(1, 0, 0, click: true)
        let last = sample(2, 1, 1, click: true)
        let plan = ZoomPlan(samples: [first, sample(2, 0, 0, click: true), last, sample(2, 0.5, 0.5)],
                            duration: 3, amount: 2.6)
        assertFocus(plan.frame(at: first.time), on: first, at: 2.6)
        assertFocus(plan.frame(at: last.time), on: last, at: 2.6)
    }

    func testDwellOnTheEdgeStillShowsThePointer() {
        let point = sample(1.2, 1, 0)
        let plan = ZoomPlan(samples: [sample(1, 0.1, 0.5), point, sample(1.4, 1, 0), sample(1.6, 1, 0)],
                            duration: 4, amount: 2.6)
        assertFocus(plan.frame(at: 1.6), on: point, at: 2.6)
    }

    func testDenseSidecarStaysSmoothAndRepeatableOnOutOfOrderSeeks() {
        let start = sample(0, 0, 1, click: true)
        let end = sample(2, 1, 0, click: true)
        var samples = [start]
        for i in 1...120_000 {
            let x = Double((i * 97) % 1000) / 999
            samples.append(sample(Double(i) / 60_000, x, 1 - x))
        }
        samples.append(end)
        let plan = ZoomPlan(samples: samples, duration: end.time, amount: 2.6)
        let frames = (0...2000).map { plan.frame(at: Double($0) / 1000) }
        assertFocus(frames[0], on: start, at: 2.6)
        assertFocus(frames[2000], on: end, at: 2.6)
        for i in frames.indices.dropFirst().reversed() {
            XCTAssertLessThan(abs(frames[i].centerX - frames[i - 1].centerX), 0.003)
            XCTAssertLessThan(abs(frames[i].centerY - frames[i - 1].centerY), 0.003)
            XCTAssertEqual(plan.frame(at: Double(i) / 1000), frames[i])
        }
    }

    func testRapidMovementAndEdgeClicksKeepAllCropCornersInSource() {
        let samples = (0...300).map { (frame: Int) -> CursorSample in
            let x = (1 + sin(Double(frame) / 7)) / 2
            let y = (1 + cos(Double(frame) / 10)) / 2
            return sample(Double(frame) / 30, x, y, click: frame % 110 == 35)
        }
        for amount in [1.01, 1.8, 3.0] {
            let plan = ZoomPlan(samples: samples, duration: 10, amount: amount)
            for index in 0...600 {
                let crop = plan.frame(at: Double(index) / 60)
                XCTAssertTrue((1...amount).contains(crop.scale))
                let half = 0.5 / crop.scale
                let valid = half...(1 - half)
                XCTAssertTrue(valid.contains(crop.centerX))
                XCTAssertTrue(valid.contains(crop.centerY))
            }
        }
    }
}
