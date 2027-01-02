import AppKit
import AVFoundation
import Observation
import UniformTypeIdentifiers

/// A recording's marked clicks stay on its original time axis across trims.
/// Identity equality keeps redraws independent of the size of a long take.
final class ClickTrack: Sendable, Equatable {
    let times: [Double]
    static func == (lhs: ClickTrack, rhs: ClickTrack) -> Bool { lhs === rhs }

    init(samples: [CursorSample], duration: Double) {
        var times = [Double]()
        var ordered = true
        for point in samples where point.clicked && point.time >= 0 && point.time < duration {
            if let last = times.last, point.time < last { ordered = false }
            times.append(point.time)
        }
        if !ordered { times.sort() }
        self.times = times
    }

    func lowerBound(_ time: Double) -> Int {
        var low = 0, high = times.count
        while low < high {
            let mid = (low + high) / 2
            if times[mid] < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func count(in trim: TrimRange) -> Int {
        max(0, lowerBound(trim.end) - lowerBound(trim.start))
    }

    func previous(before time: Double, in trim: TrimRange) -> Double? {
        let index = lowerBound(min(time - 1 / 60_000, trim.end)) - 1
        guard index >= 0, times[index] >= trim.start else { return nil }
        return times[index]
    }

    func next(after time: Double, in trim: TrimRange) -> Double? {
        let index = lowerBound(max(time + 1 / 60_000, trim.start))
        guard index < times.count, times[index] < trim.end else { return nil }
        return times[index]
    }
}

/// One planner per movie keeps long cursor scans off the main actor. The
/// synchronous build runs serially, so superseded requests waiting behind
/// it can exit before touching the track.
private actor ZoomPlanner {
    let samples: [CursorSample]
    private let duration: Double
    private var cached: (amount: Double, plan: ZoomPlan)?

    init(samples: [CursorSample], duration: Double) {
        self.samples = samples
        self.duration = duration
    }

    func clicks() throws -> ClickTrack {
        try Task.checkCancellation()
        return ClickTrack(samples: samples, duration: duration)
    }

    func plan(amount: Double) throws -> ZoomPlan {
        try Task.checkCancellation()
        if let cached, cached.amount == amount { return cached.plan }
        let result = ZoomPlan(samples: samples, duration: duration, amount: amount)
        try Task.checkCancellation()
        // Keep only the latest active path for toggling zoom off and back on.
        if result.isEnabled { cached = (amount, result) }
        return result
    }
}

@MainActor @Observable
final class MovieEditor {
    let url: URL
    let info: MovieInfo
    let playback = Playback()
    var samples: [CursorSample] { planner.samples }
    private(set) var hasFocus = false
    private(set) var clicks = ClickTrack(samples: [], duration: 0)
    var onError: ((Error) -> Void)?
    var onProFeature: ((ProFeature) -> Void)?
    var trim: TrimRange {
        didSet {
            guard trim != oldValue else { return }
            playback.setTrim(trim)
            exported = nil
        }
    }
    private(set) var zoom = 1.8
    var accessTier: AccessTier = BuildChannel.current.isOfficial ? .free : .source
    var enabled: Bool { plan?.isEnabled == true }
    private(set) var camera: CameraOverlay?
    private(set) var showCamera: Bool
    private(set) var audioOffsetMS = 0
    private(set) var updating = false
    private(set) var exporting = false
    private(set) var progress = 0.0
    private(set) var exported: URL?

    private let planner: ZoomPlanner
    private var plan: ZoomPlan?
    private var refreshTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var exportID: UUID?

    init(url: URL, info: MovieInfo, samples: [CursorSample], camera: CameraOverlay? = nil) {
        self.url = url
        self.info = info
        self.planner = ZoomPlanner(samples: samples, duration: info.duration)
        self.camera = camera
        self.showCamera = camera != nil
        self.trim = TrimRange(start: 0, end: info.duration)
        playback.onError = { [weak self] error in self?.onError?(error) }
        applyAccessFallbacks()
    }

    /// Keep originals untouched. Unearned Pro effects are omitted from preview and export.
    func applyAccessFallbacks() {
        guard BuildChannel.current.isOfficial else { return }
        if !accessTier.allows(.camera) { showCamera = false }
        if !accessTier.allows(.adjustableZoom) { zoom = FeatureGate.freeZoom }
        if !accessTier.allows(.manualAudioSync) { audioOffsetMS = 0 }
    }

    func prepare() async throws {
        let initial: ZoomPlan
        if let plan { initial = plan }
        else { initial = try await planner.plan(amount: zoom) }
        try Task.checkCancellation()
        let item = try await MoviePipeline.preview(url: url, plan: initial, camera: showCamera ? camera : nil,
                                                   audioOffsetMS: audioOffsetMS)
        try Task.checkCancellation()
        if plan == nil {
            let track = try await planner.clicks()
            try Task.checkCancellation()
            clicks = track
            hasFocus = initial.isEnabled
        }
        plan = initial
        playback.replace(item: item, trim: trim)
    }

    func setZoom(enabled: Bool, amount: Double) {
        guard !exporting, hasFocus else { return }
        let clamped = FeatureGate.clampedZoom(amount, enabled: enabled, tier: accessTier)
        guard updating || enabled != self.enabled || clamped != zoom else { return }
        refresh(enabled: enabled, amount: clamped, camera: camera, visible: showCamera)
    }

    func zoomFrame(at seconds: Double) -> ZoomFrame {
        plan?.frame(at: seconds) ?? .full
    }

    func setCamera(visible: Bool, corner: CameraCorner? = nil, diameter: Double? = nil,
                   shape: CameraShape? = nil, position: CameraPosition? = nil) {
        guard accessTier.allows(.camera) || !BuildChannel.current.isOfficial else { return }
        guard !exporting, var camera else { return }
        if let corner {
            camera.corner = corner
            camera.position = nil
        }
        if let diameter { camera.diameter = min(0.40, max(0.12, diameter)) }
        if let shape { camera.shape = shape }
        if let position { camera.position = position }
        guard updating || visible != showCamera || camera != self.camera else { return }
        refresh(enabled: enabled, amount: zoom, camera: camera, visible: visible)
    }

    func setAudioOffset(_ milliseconds: Int) {
        guard accessTier.allows(.manualAudioSync) || !BuildChannel.current.isOfficial else { return }
        guard info.hasAudio, !exporting, !updating else { return }
        let offset = min(500, max(-500, milliseconds))
        guard offset != audioOffsetMS else { return }
        refresh(enabled: enabled, amount: zoom, camera: camera, visible: showCamera, offset: offset)
    }

    private func refresh(enabled: Bool, amount: Double, camera: CameraOverlay?, visible: Bool, offset: Int? = nil) {
        guard let current = plan else { return }
        let timing = offset ?? audioOffsetMS
        refreshTask?.cancel()
        playback.pause()
        updating = true
        exported = nil
        refreshTask = Task {
            do {
                try Task.checkCancellation()
                let next = self.enabled == enabled && zoom == amount
                    ? current : try await planner.plan(amount: enabled ? amount : 1)
                try Task.checkCancellation()
                let item = try await MoviePipeline.preview(url: url, plan: next, camera: visible ? camera : nil,
                                                           audioOffsetMS: timing)
                try Task.checkCancellation()
                self.plan = next
                self.zoom = amount
                self.camera = camera
                self.showCamera = visible
                self.audioOffsetMS = timing
                playback.replace(item: item, trim: trim)
            } catch {
                guard !Task.isCancelled else { return }
                onError?(error)
            }
            updating = false
        }
    }

    func resetTrim() {
        trim = TrimRange(start: 0, end: info.duration)
        playback.seek(0)
    }

    func saveAs() {
        guard !exporting, !updating else { return }
        playback.pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + " – Edited.mp4"
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        export(to: destination, allowReplacement: FileManager.default.fileExists(atPath: destination.path))
    }

    func export(to destination: URL, allowReplacement: Bool) {
        guard !exporting, !updating, let plan else { return }
        let id = UUID()
        // Stage inside the app container. A save-panel grant covers the chosen
        // file, not its folder, so a sibling of a destination outside Movies
        // can be denied under the sandbox.
        let staging = RecordingFiles.exportStagingURL(id: id)
        progress = 0
        exported = nil
        exportID = id
        exporting = true
        let overlay = showCamera ? camera : nil
        exportTask = Task { [self, plan, trim, audioOffsetMS] in
            defer {
                exporting = false
                exportID = nil
                exportTask = nil
                try? FileManager.default.removeItem(at: staging)
            }
            do {
                try await MoviePipeline.export(url: url, to: staging, trim: trim, plan: plan, camera: overlay,
                                               audioOffsetMS: audioOffsetMS,
                                               presetName: ExportPolicy.presetName(for: info.size, tier: accessTier)) { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.exportID == id else { return }
                        self.progress = max(self.progress, min(1, value))
                    }
                }
                try Task.checkCancellation()
                try RecordingFiles.publish(staging, to: destination, protecting: url, allowReplacement: allowReplacement)
                progress = 1
                exported = destination
            } catch {
                if !Task.isCancelled { onError?(error) }
            }
        }
    }

    func cancelExport() { exportTask?.cancel() }

    func close() {
        refreshTask?.cancel()
        refreshTask = nil
        updating = false
        playback.close()
    }
}

enum Timecode {
    static func string(_ seconds: Double, precise: Bool = false) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max / 100) else { return "–:––" }
        let ticks = Int((seconds * 100).rounded(.down))
        let total = ticks / 100
        let whole = total < 3600
            ? String(format: "%02d:%02d", total / 60, total % 60)
            : String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        return precise ? whole + String(format: ".%02d", ticks % 100) : whole
    }
}
