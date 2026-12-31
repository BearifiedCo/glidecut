import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class Playback {
    let player: AVPlayer
    private(set) var time = 0.0
    private(set) var playing = false
    @ObservationIgnored var onError: ((Error) -> Void)?

    @ObservationIgnored private var trim = TrimRange(start: 0, end: 0)
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var pendingSeek: UUID?
    @ObservationIgnored private var pausedPosition: CMTime?
    @ObservationIgnored private var removeObservers: (() -> Void)?

    init(player: AVPlayer = AVPlayer()) {
        self.player = player
        player.actionAtItemEnd = .pause
    }

    deinit { removeObservers?() }

    func replace(item: AVPlayerItem, trim: TrimRange) {
        let previousTime = time
        close()
        self.trim = trim
        time = clamped(previousTime)
        item.forwardPlaybackEndTime = timestamp(trim.end)
        item.seekingWaitsForVideoCompositionRendering = true
        player.replaceCurrentItem(with: item)
        observe(item)
    }

    func setTrim(_ range: TrimRange) {
        guard let item = player.currentItem, range != trim else { return }
        let previousEnd = trim.end
        trim = range
        if range.end != previousEnd { item.forwardPlaybackEndTime = timestamp(range.end) }
        if time == previousEnd || time < range.start || time >= range.end {
            seek(time)
        }
    }

    func seek(_ seconds: Double) {
        guard player.currentItem != nil, seconds.isFinite else { return }
        if playing { pause() }
        let next = clamped(seconds)
        if time != next { time = next }
        if ready { positionPlayer() }
    }

    func toggle() {
        guard player.currentItem != nil else { return }
        if playing {
            pause()
            return
        }
        if time >= trim.end { seek(trim.start) }
        playing = true
        playWhenReady()
    }

    func pause() {
        playing = false
        player.pause()
    }

    func close() {
        pause()
        ready = false
        pendingSeek = nil
        pausedPosition = nil
        removeObservers?()
        removeObservers = nil
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
        time = 0
    }

    private func clamped(_ seconds: Double) -> Double {
        min(trim.end, max(trim.start, seconds))
    }

    private func timestamp(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 60_000)
    }

    private func playWhenReady() {
        guard playing, ready, pendingSeek == nil else { return }
        pausedPosition = nil
        player.play()
    }

    private var targetPosition: CMTime {
        // The out point is exclusive. Keep the handle at the exact end while
        // showing the last included image, even when this is the movie's end.
        let position = time == trim.end ? max(trim.start, time - 1.0 / 600) : time
        return timestamp(position)
    }

    private func positionPlayer() {
        // Keep the UI responsive to every drag event, but issue just one exact
        // seek at a time. The playhead is the latest requested destination.
        guard pendingSeek == nil else { return }
        let position = targetPosition
        guard position != pausedPosition else { return }
        pausedPosition = nil
        let id = UUID()
        pendingSeek = id
        player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.pendingSeek == id else { return }
                self.pendingSeek = nil
                if self.targetPosition != position {
                    self.positionPlayer()
                } else if finished {
                    self.pausedPosition = position
                    self.playWhenReady()
                } else {
                    self.pause()
                }
            }
        }
    }

    private func fail(_ error: Error?) {
        close()
        onError?(error ?? CocoaError(.fileReadCorruptFile))
    }

    private func observe(_ item: AVPlayerItem) {
        let status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak item] in
                guard let self, let item, self.player.currentItem === item else { return }
                if item.status == .failed {
                    self.fail(item.error)
                } else if item.status == .readyToPlay && !self.ready {
                    self.ready = true
                    self.positionPlayer()
                }
            }
        }
        let interval = CMTime(value: 1, timescale: 30)
        let clock = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] stamp in
            MainActor.assumeIsolated {
                guard let self, self.playing, self.ready, self.pendingSeek == nil, stamp.isNumeric else { return }
                self.time = self.clamped(stamp.seconds)
            }
        }
        let center = NotificationCenter.default
        let ended = center.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item,
                      self.playing, self.pendingSeek == nil else { return }
                self.seek(self.trim.end)
            }
        }
        let failed = center.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self, weak item] notification in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item else { return }
                self.fail(notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? item.error)
            }
        }
        removeObservers = { [player] in
            status.invalidate()
            player.removeTimeObserver(clock)
            center.removeObserver(ended)
            center.removeObserver(failed)
        }
    }
}
