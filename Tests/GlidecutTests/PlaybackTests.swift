import AVFoundation
import XCTest
@testable import Glidecut

private final class CountingPlayer: AVPlayer {
    private(set) var seeks = 0

    override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
                       completionHandler: @escaping @Sendable (Bool) -> Void) {
        seeks += 1
        super.seek(to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter,
                   completionHandler: completionHandler)
    }
}

final class PlaybackTests: XCTestCase {
    private func silentMovie() async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return try await SyntheticMovie.make(in: folder)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Timed out waiting for AVPlayer", file: file, line: line)
    }

    @MainActor
    func testScrubBurstOnlySeeksFirstAndLatestPositions() async throws {
        let url = try await silentMovie()
        let player = CountingPlayer()
        let playback = Playback(player: player)
        defer { playback.close() }
        playback.replace(item: AVPlayerItem(url: url), trim: TrimRange(start: 1, end: 3))
        try await waitUntil { player.seeks > 0 && abs(player.currentTime().seconds - 1) < 0.01 }
        let before = player.seeks
        for step in 1...240 { playback.seek(1 + Double(step) / 120) }
        XCTAssertEqual(playback.time, 3)
        XCTAssertFalse(playback.playing)
        try await waitUntil { (2.95..<3).contains(player.currentTime().seconds) }
        XCTAssertLessThanOrEqual(player.seeks - before, 2)

        // Dragging beyond an already pinned out point must not re-decode its last frame.
        let settled = player.seeks
        for _ in 0..<24 { playback.seek(3.5) }
        XCTAssertEqual(player.seeks, settled)
    }

    @MainActor
    func testReplacementCancelsQueuedScrubsAndPlayIntent() async throws {
        let url = try await silentMovie()
        let player = CountingPlayer()
        let playback = Playback(player: player)
        defer { playback.close() }
        playback.onError = { XCTFail("Unexpected media error \($0)") }
        let trim = TrimRange(start: 1, end: 3)
        playback.replace(item: AVPlayerItem(url: url), trim: trim)
        try await waitUntil { player.seeks > 0 }
        playback.seek(2.8)
        playback.seek(1.5)
        playback.toggle()
        let replacement = AVPlayerItem(url: url)
        playback.replace(item: replacement, trim: trim)
        playback.seek(2.2)
        try await waitUntil { abs(player.currentTime().seconds - 2.2) < 0.01 }
        XCTAssertTrue(player.currentItem === replacement)
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(player.rate, 0)
    }

    @MainActor
    func testClampingReplacementAndClosing() async throws {
        let url = try await silentMovie()
        let playback = Playback()
        defer { playback.close() }
        playback.onError = { XCTFail("Unexpected media error \($0)") }
        let first = AVPlayerItem(url: url)
        let second = AVPlayerItem(url: url)
        let trim = TrimRange(start: 1, end: 3)

        playback.replace(item: first, trim: trim)
        XCTAssertEqual(playback.time, 1)
        playback.seek(-2)
        XCTAssertEqual(playback.time, 1)
        playback.seek(2.5)
        playback.replace(item: second, trim: trim)
        XCTAssertEqual(playback.time, 2.5)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: first)
        try await waitUntil { abs(playback.player.currentTime().seconds - 2.5) < 0.05 }

        playback.setTrim(TrimRange(start: 1, end: 2))
        XCTAssertEqual(second.forwardPlaybackEndTime.seconds, 2)
        XCTAssertEqual(playback.time, 2)
        try await waitUntil { (1.94..<2).contains(playback.player.currentTime().seconds) }
        playback.close()
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: second)
        playback.toggle()
        XCTAssertNil(playback.player.currentItem)
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(playback.time, 0)
    }

    @MainActor
    func testPlaybackStopsAtTrimEndAndReplaysFromStart() async throws {
        let url = try await silentMovie()
        let playback = Playback()
        defer { playback.close() }
        playback.onError = { XCTFail("Unexpected media error \($0)") }
        let trim = TrimRange(start: 1, end: 1.4)
        playback.replace(item: AVPlayerItem(url: url), trim: trim)
        playback.toggle()
        XCTAssertTrue(playback.playing)
        try await waitUntil { !playback.playing }
        XCTAssertEqual(playback.time, trim.end)
        playback.toggle()
        XCTAssertEqual(playback.time, trim.start)
        XCTAssertTrue(playback.playing)
        playback.seek(9)
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(playback.time, trim.end)
        try await waitUntil { (1.34..<1.4).contains(playback.player.currentTime().seconds) }
    }

    @MainActor
    func testUnavailableMovieReportsFailureAndStops() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        let playback = Playback()
        defer { playback.close() }
        var failures = 0
        playback.onError = { _ in failures += 1 }
        let item = AVPlayerItem(url: missing)
        playback.replace(item: item, trim: TrimRange(start: 0, end: 1))
        playback.toggle()
        try await waitUntil { failures > 0 }
        XCTAssertNil(playback.player.currentItem)
        XCTAssertFalse(playback.playing)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
        XCTAssertEqual(failures, 1)
    }
}
