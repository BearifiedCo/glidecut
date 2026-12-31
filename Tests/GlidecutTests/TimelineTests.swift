import XCTest
@testable import Glidecut

final class TimelineTests: XCTestCase {
    func testClickNavigationHonorsExclusiveTrimAndRounding() {
        var input = [0, 2, 0.5, 1.5, 1.5, 3, .nan, -1].map {
            CursorSample(time: $0, x: 0.8, y: 0.2, clicked: true)
        }
        input.append(CursorSample(time: 0.6, x: 0.9, y: 0.1, clicked: false))
        let track = ClickTrack(samples: input, duration: 3)
        XCTAssertEqual(track.times, [0, 0.5, 1.5, 1.5, 2])
        let trim = TrimRange(start: 0.5, end: 2)
        XCTAssertEqual(track.count(in: trim), 3)
        XCTAssertEqual(track.next(after: 0.5, in: trim), 1.5)
        XCTAssertEqual(track.previous(before: 2, in: trim), 1.5)
        XCTAssertEqual(track.previous(before: 1.500001, in: trim), 0.5)
        XCTAssertNil(track.next(after: 1.499999, in: trim))
        XCTAssertNil(track.previous(before: 0.5, in: trim))
        XCTAssertEqual(track.count(in: TrimRange(start: 2.1, end: 2.8)), 0)
    }

    func testRulerGroupsDenseClicksWithoutChangingNavigation() {
        let points = (0..<100_000).map { CursorSample(time: Double($0)/1000, x: 0.4, y: 0.5, clicked: true) }
        let track = ClickTrack(samples: points, duration: 100)
        let scale = TimelineScale(duration: 100, width: 700)
        let offsets = scale.clickOffsets(track)
        XCTAssertLessThanOrEqual(offsets.count, 101)
        XCTAssertGreaterThan(offsets.count, 95)
        XCTAssertEqual(offsets.first, 0)
        XCTAssertEqual(track.count(in: TrimRange(start: 0, end: 100)), 100_000)
        XCTAssertTrue(TimelineScale(duration: 0, width: 0).clickOffsets(track).isEmpty)
    }

    func testFilmstripAndRulerWorkIsBoundedForLongMovies() {
        XCTAssertEqual(TimelineFrames.cellCount(for: 0), 0)
        XCTAssertEqual(TimelineFrames.cellCount(for: 940), 10)
        XCTAssertEqual(TimelineFrames.cellCount(for: 12_000), 30)
        XCTAssertEqual(TimelineFrames.cellCount(for: .greatestFiniteMagnitude), 30)
        let day = TimelineScale(duration: 24 * 60 * 60, width: 940)
        XCTAssertLessThanOrEqual(day.duration * 5 / day.rulerInterval, 65)
        XCTAssertEqual(day.time(at: 470), 43_200)
    }

    @MainActor
    func testCancelingFilmstripStopsFurtherFrames() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = try await SyntheticMovie.make(in: folder)
        let strip = TimelineFrames(url: movie, duration: 4, count: 30)
        let generation = Task { @MainActor in
            var indices: [Int] = []
            await strip.generate { index, _ in
                indices.append(index)
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return indices
        }
        let received = await generation.value
        XCTAssertEqual(received, [0])
    }

    @MainActor
    func testFilmstripDecodesSmallThumbnailsAcrossMovie() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = try await SyntheticMovie.make(in: folder)
        let strip = TimelineFrames(url: movie, duration: 4, count: 8)
        var indices: [Int] = []
        await strip.generate { index, image in
            indices.append(index)
            XCTAssertGreaterThan(image.width, 0)
            XCTAssertLessThanOrEqual(image.width, 300)
            XCTAssertLessThanOrEqual(image.height, 180)
        }
        XCTAssertEqual(indices, Array(0..<8))
    }

    func testScaleUsesOriginalMovieSecondsIncludingAfterResize() {
        for width in [576.0, 819.25, 1450.0] {
            let scale = TimelineScale(duration: 76.2, width: width)
            XCTAssertEqual(scale.time(at: 0), 0)
            XCTAssertEqual(scale.time(at: width / 2), 38.1, accuracy: 0.0001)
            XCTAssertEqual(scale.time(at: width), 76.2)
            XCTAssertEqual(scale.time(at: scale.offset(for: 12.04)), 12.04, accuracy: 0.0001)
        }
    }

    func testDraggingPastMovieEdgesStopsAtBoundaries() {
        let scale = TimelineScale(duration: 60, width: 640)
        XCTAssertEqual(scale.time(at: -12), 0)
        XCTAssertEqual(scale.time(at: 642), 60)
        XCTAssertEqual(scale.offset(for: -1), 0)
        XCTAssertEqual(scale.offset(for: 300), 640)
    }

    func testHandlesCannotCrossOrMoveOutsideMovie() {
        let scale = TimelineScale(duration: 30, width: 640)
        let range = TrimRange(start: 8, end: 22)
        XCTAssertEqual(scale.constrain(-2, for: .start, range: range), 0)
        XCTAssertEqual(scale.constrain(28, for: .start, range: range), 21.9, accuracy: 0.0001)
        XCTAssertEqual(scale.constrain(3, for: .end, range: range), 8.1, accuracy: 0.0001)
        XCTAssertEqual(scale.constrain(31, for: .end, range: range), 30)
    }

    func testScrubbingClampsToSelection() {
        let scale = TimelineScale(duration: 30, width: 640)
        let range = TrimRange(start: 8, end: 22)
        XCTAssertEqual(scale.constrain(2, for: .playhead, range: range), 8)
        XCTAssertEqual(scale.constrain(14.5, for: .playhead, range: range), 14.5)
        XCTAssertEqual(scale.constrain(29, for: .playhead, range: range), 22)
    }

    func testMovieShorterThanMinimumTrimRemainsWhole() {
        let scale = TimelineScale(duration: 0.05, width: 640)
        let range = TrimRange(start: 0, end: 0.05)
        XCTAssertEqual(scale.constrain(0.03, for: .start, range: range), 0)
        XCTAssertEqual(scale.constrain(0.03, for: .end, range: range), 0.05)
    }

    func testLayoutBeforeDurationIsKnown() {
        let scale = TimelineScale(duration: .nan, width: 0)
        XCTAssertEqual(scale.offset(for: 1), 0)
        XCTAssertEqual(scale.time(at: 1), 0)
    }

    func testRulerKeepsLabelsReadableAndAlignedToClockUnits() {
        let small = TimelineScale(duration: 37.19, width: 704)
        XCTAssertEqual(small.rulerInterval, 5)
        let short = TimelineScale(duration: 0.91, width: 740)
        XCTAssertEqual(short.rulerInterval, 0.1)
        let long = TimelineScale(duration: 3_710, width: 910)
        XCTAssertEqual(long.rulerInterval, 600)
        XCTAssertGreaterThanOrEqual(long.offset(for: long.rulerInterval), 77)
    }
}
