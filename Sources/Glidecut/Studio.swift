import AppKit
import AVFoundation
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class Studio {
    enum Phase: Equatable {
        case ready, starting, recording, finishing, opening
    }

    let browser: SourceBrowser
    let inputs = LiveInputs()
    let entitlements = EntitlementController()
    let quitAfterSave = RecordingQuit()
    private(set) var phase = Phase.ready {
        didSet { statusControl?.refresh() }
    }
    private(set) var restarting = false
    private(set) var pickingKind: CaptureKind?
    var pickingSource: Bool { pickingKind != nil }
    private let picker = SystemSourcePicker()
    private(set) var editor: MovieEditor?
    private(set) var startedAt = Date()
    var recordingLimit: RecordingLimit = .off
    var message: String?

    private let recorder = ScreenRecorder()
    private let cursor = CursorTracker()
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var statusControl: RecordingStatusControl?
    @ObservationIgnored private var cameraPanel: LiveCameraPanel?
    @ObservationIgnored private var monitorPanel: RecordingPanel?
    @ObservationIgnored private var recordingActivity: NSObjectProtocol?
    @ObservationIgnored private var spaceMonitor: Task<Void, Never>?
    @ObservationIgnored private var stopTimer: Task<Void, Never>?
    private var recordingURL: URL?
    private var takeCamera: CameraOverlay?

    var busy: Bool { restarting || phase != .ready || editor?.exporting == true }
    var canRestart: Bool { !busy && editor == nil && !pickingSource }
    var canRecord: Bool {
        !busy && !pickingSource && editor == nil && browser.selection != nil && !browser.loading && inputs.ready(for: browser)
    }

    convenience init() { self.init(browser: SourceBrowser()) }

    init(browser: SourceBrowser) {
        self.browser = browser
        browser.limitToHD = FeatureGate.recordingLimitToHD(userWantsHDLimit: false, tier: entitlements.tier)
        recorder.onInterruption = { [weak self] error in self?.finish(interruption: error) }
        cursor.ignorePointer = { [weak self] in
            self?.statusControl?.containsPointer == true || self?.monitorPanel?.containsPointer == true
                || self?.cameraPanel?.containsPointer == true
        }
    }

    deinit {
        spaceMonitor?.cancel()
        stopTimer?.cancel()
    }

    func installStatusControl() {
        if statusControl == nil { statusControl = RecordingStatusControl(studio: self) }
    }

    var monitoringInputs: Bool {
        phase == .ready && editor == nil &&
            (browser.camera || browser.microphone || (browser.systemAudio && browser.selection != nil))
    }

    func refreshStatus() { statusControl?.refresh() }

    func dockMenu() -> NSMenu? { statusControl?.controlsMenu() }

    func restart() {
        guard canRestart, NSApp.mainWindow?.attachedSheet == nil else { return }
        restarting = true
        picker.cancel()
        browser.disarmInputs()
        Task {
            await inputs.shutdown()
            do {
                try await GlideRelaunch.launchCopy()
                restarting = false
                NSApp.terminate(nil)
            } catch {
                restarting = false
                message = "Glidecut couldn’t restart. Quit and open this copy in Finder. " + error.localizedDescription
            }
        }
    }

    // Recheck when the task actually runs. A button or activation callback
    // queued during setup can arrive after opening a movie or restarting.
    func refreshSources(request: Bool = false) async {
        guard !busy, editor == nil, !pickingSource else { return }
        await browser.refresh(request: request)
    }

    func recheckAccess() async {
        guard !busy, editor == nil, !pickingSource else { return }
        await browser.updateAccess()
    }

    func chooseSystemSource(_ kind: CaptureKind) {
        guard !busy, editor == nil, !pickingSource else { return }
        if browser.systemSource != nil { clearSystemSource() }
        browser.retireScreenRequests()
        pickingKind = kind
        picker.present(kind) { [weak self] result in
            guard let self, pickingSource else { return }
            pickingKind = nil
            guard !busy, editor == nil else { return }
            switch result {
            case .success(let source?): browser.useSystemSource(source)
            case .success(nil): break
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    func cancelPicker() {
        pickingKind = nil
        picker.cancel()
    }

    func clearSystemSource() {
        cancelPicker()
        browser.releaseSystemSource()
    }

    func start() {
        guard canRecord, let selection = browser.selection else { return }
        browser.retireScreenRequests()
        phase = .starting
        window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain })
        quitAfterSave.beginStartup { [self] in
            var cameraFile: URL?
            var attemptedMovie: URL?
            var hidForDisplay = false
            do {
                try Task.checkCancellation()
                await inputs.prepareToRecord(for: browser)
                try Task.checkCancellation()
                let url = try RecordingFiles.newMovie()
                let space = RecordingSpace(directory: url.deletingLastPathComponent())
                guard try await !space.isLow() else { throw StudioError.lowSpace }
                try Task.checkCancellation()
                let source = try await CaptureSources.refresh(selection)
                try Task.checkCancellation()
                if browser.microphone && CaptureSources.microphoneStatus != .authorized {
                    throw StudioError.microphoneUnavailable
                }
                guard inputs.ready(for: browser) else { throw StudioError.inputsChanged }
                let microphoneID = browser.microphone ? inputs.devices.resolvedMicrophoneID : nil
                let scopedDisplay = source.isSystemPick && source.kind == .display
                let cameraPlan = CameraCapturePlan(enabled: browser.camera, scopedDisplay: scopedDisplay,
                                                   mode: inputs.scopedCameraMode)
                var cameraStart: Double?
                if browser.camera {
                    guard InputDevices.cameraStatus == .authorized else { throw StudioError.inputsChanged }
                    if cameraPlan.recordsSidecar {
                        let sidecar = RecordingFiles.cameraURL(for: url)
                        cameraStart = try await inputs.camera.startRecording(to: sidecar)
                        cameraFile = sidecar
                    }
                } else {
                    await inputs.previewCamera(id: nil)
                }
                try Task.checkCancellation()
                if scopedDisplay {
                    // The scoped filter includes our own windows. Hiding the
                    // app is advisory and can leave its stage visible. Remove
                    // the recorder window itself before starting the stream.
                    guard let window else { throw StudioError.recorderVisible }
                    hidForDisplay = true
                    window.orderOut(nil)
                    NSApp.deactivate()
                    guard !window.isVisible else { throw StudioError.recorderVisible }
                }
                if cameraPlan.showsPanel {
                    guard let panel = LiveCameraPanel(inputs: inputs, source: source) else {
                        throw StudioError.cameraPanelUnavailable
                    }
                    cameraPanel = panel
                }
                // Both the stream and cursor normalization use the same rounded canvas.
                let limitToHD = FeatureGate.recordingLimitToHD(userWantsHDLimit: browser.limitToHD, tier: entitlements.tier)
                let canvas = CaptureSettings.pixelSize(for: source.filter, limitToHD: limitToHD)
                try Task.checkCancellation()
                attemptedMovie = url
                try await recorder.start(source: source, size: canvas, systemAudio: browser.systemAudio,
                                         microphone: browser.microphone, microphoneID: microphoneID,
                                         output: url, levels: inputs.handler())
                let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
                let screenStart = recorder.startedHostTime ?? now
                let elapsed = max(0, now - screenStart)
                if let cameraStart, let cameraFile {
                    takeCamera = CameraOverlay(url: cameraFile, offset: screenStart - cameraStart,
                                               diameter: inputs.diameter, shape: inputs.shape, position: inputs.position)
                }
                recordingURL = url
                startedAt = Date(timeIntervalSinceNow: -elapsed)
                phase = .recording
                // If the writer won the race, preserve the take using the same
                // stop and save path as an ordinary Quit. Never arm tracking.
                if quitAfterSave.stopIfPending({ finish() }) { return }
                // Keep cursor sampling responsive while the window is minimized.
                recordingActivity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Recording the selected screen or window"
                )
                stopTimer = RecordingLimit.schedule(after: recordingLimit.remaining(elapsed: elapsed)) { [weak self] in
                    guard self?.recordingURL == url else { return }
                    self?.finish()
                }
                spaceMonitor = Task { [weak self] in
                    do { try await space.waitForLowSpace() } catch { return }
                    guard !Task.isCancelled, self?.recordingURL == url else { return }
                    self?.finish(warning: "Recording stopped because the disk is nearly full. Free space before your next take.")
                }
                if browser.trackCursor { cursor.start(source: source, canvas: canvas, hostStart: recorder.startedHostTime) }
                if !hidForDisplay {
                    if let window, !window.styleMask.contains(.fullScreen) {
                        window.miniaturize(nil)
                    } else {
                        NSApp.deactivate()
                    }
                }
                // The system picker supplies its own filter. A whole-display
                // selection can include our floating panel in the recording.
                if !hidForDisplay, browser.microphone || browser.systemAudio {
                    monitorPanel = RecordingPanel(studio: self)
                }
            } catch {
                cameraPanel?.dismiss()
                cameraPanel = nil
                await inputs.shutdown()
                // Preserve any partial screen movie. Only the unpaired camera
                // pre-roll from this attempt is eligible for removal.
                var recovery: String?
                if let cameraFile {
                    do { try FileManager.default.removeItem(at: cameraFile) }
                    catch where (error as? CocoaError)?.code == .fileNoSuchFile {}
                    catch { recovery = "Check the incomplete camera file at " + cameraFile.path }
                }
                if let attemptedMovie, FileManager.default.fileExists(atPath: attemptedMovie.path) {
                    let note = "Check the partial recording at " + attemptedMovie.path
                    recovery = recovery.map { $0 + "\n" + note } ?? note
                }
                picker.cancel()
                browser.disarmInputs()
                phase = .ready
                if quitAfterSave.startFailed(cancelled: error is CancellationError, needsRecovery: recovery != nil) {
                    return
                }
                if hidForDisplay {
                    NSApp.unhide(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    window?.makeKeyAndOrderFront(nil)
                }
                message = "Couldn’t start recording. " + CaptureSources.captureFailure(error)
                    + (recovery.map { "\n\n" + $0 } ?? "")
            }
        }
    }

    func finish(interruption: Error? = nil, warning: String? = nil) {
        guard phase == .recording, let url = recordingURL else { return }
        phase = .finishing
        stopTimer?.cancel()
        stopTimer = nil
        recordingLimit = .off
        spaceMonitor?.cancel()
        spaceMonitor = nil
        let partialTrack = cursor.truncated
        let samples = cursor.stop()
        if let recordingActivity { ProcessInfo.processInfo.endActivity(recordingActivity) }
        recordingActivity = nil
        monitorPanel?.dismiss()
        monitorPanel = nil
        recordingURL = nil
        takeCamera?.position = inputs.position
        let camera = takeCamera
        takeCamera = nil
        inputs.resetLevels()
        browser.disarmInputs()
        Task {
            var warnings = warning.map { [$0] } ?? []
            if partialTrack {
                warnings.append("Cursor tracking reached its limit. The screen kept recording, with automatic zoom available only for the tracked portion.")
            }
            async let cameraResult = finishCamera(camera)
            if let interruption {
                warnings.append("Recording stopped. " + interruption.localizedDescription)
                await recorder.waitForInterruptedWriter()
            } else {
                do { try await recorder.stop() }
                catch { warnings.append(error.localizedDescription) }
            }
            // The visible camera is part of a picker display until the final
            // screen frame. Stop it only after the screen writer has finished.
            cameraPanel?.dismiss()
            cameraPanel = nil
            if camera == nil {
                if let problem = inputs.cameraProblem {
                    warnings.append("The live camera feed ended early. " + problem)
                }
                await inputs.shutdown()
            }
            let (overlay, cameraWarnings) = await cameraResult
            picker.cancel()
            warnings += cameraWarnings
            if let overlay {
                do { try RecordingFiles.saveCamera(overlay, for: url) }
                catch { warnings.append("Camera timing could not be saved for reopening. " + error.localizedDescription) }
            }
            if !samples.isEmpty {
                do { try await RecordingFiles.save(samples, for: url) }
                catch { warnings.append("Cursor data couldn’t be saved for reopening. " + error.localizedDescription) }
            }
            await loadMovie(url, samples: samples, camera: overlay, warnings: warnings)
            if quitAfterSave.complete(saved: editor?.url == url, warning: message) { return }
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            window?.deminiaturize(nil)
            window?.makeKeyAndOrderFront(nil)
        }
    }

    private func finishCamera(_ camera: CameraOverlay?) async -> (CameraOverlay?, [String]) {
        guard let camera else { return (nil, []) }
        var warnings: [String] = []
        var result: CameraOverlay? = camera
        do { try await inputs.camera.stopRecording() }
        catch {
            result = nil
            warnings.append("The camera take did not finish. " + error.localizedDescription)
        }
        if result != nil, let problem = inputs.cameraProblem {
            warnings.append("The camera feed ended early. " + problem)
        }
        await inputs.shutdown()
        return (result, warnings)
    }

    func chooseMovie() {
        guard !busy, editor == nil, let window = NSApp.mainWindow, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie]
        if FileManager.default.fileExists(atPath: RecordingFiles.folder.path) {
            panel.directoryURL = RecordingFiles.folder
        }
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.open(url) }
        }
    }

    func open(_ url: URL) {
        guard !busy, editor == nil else { return }
        cancelPicker()
        phase = .opening
        browser.disarmInputs()
        Task {
            await inputs.shutdown()
            await loadMovie(url)
        }
    }

    private func loadMovie(_ url: URL, samples: [CursorSample]? = nil,
                           camera: CameraOverlay? = nil, warnings: [String] = []) async {
        defer { phase = .ready }
        var notes = warnings
        do {
            let info = try await MoviePipeline.inspect(url: url)
            var points = samples ?? []
            var overlay = camera
            if samples == nil, url.pathExtension.lowercased() == "mov" {
                do { points = try await RecordingFiles.load(for: url) }
                catch { notes.append("Automatic zoom is unavailable for this movie. " + error.localizedDescription) }
                do { overlay = try RecordingFiles.loadCamera(for: url) }
                catch { notes.append("Couldn’t read the paired camera movie or its timing. Opening the screen alone.") }
            }
            var movie = MovieEditor(url: url, info: info, samples: points, camera: overlay)
            movie.accessTier = entitlements.tier
            movie.applyAccessFallbacks()
            do { try await movie.prepare() }
            catch where overlay != nil {
                notes.append("Camera preview is unavailable. " + error.localizedDescription)
                movie = MovieEditor(url: url, info: info, samples: points)
                movie.accessTier = entitlements.tier
                movie.applyAccessFallbacks()
                try await movie.prepare()
            }
            movie.onError = { [weak self] error in self?.message = error.localizedDescription }
            movie.onProFeature = { [weak self] feature in _ = self?.entitlements.request(feature) }
            editor = movie
        } catch {
            notes.append("Couldn’t open \(url.lastPathComponent). " + error.localizedDescription)
            if samples != nil { notes.append("Check for a partial recording in \(RecordingFiles.folder.path).") }
        }
        if !notes.isEmpty { message = notes.joined(separator: "\n\n") }
    }

    func back() {
        guard !busy, let editor else { return }
        editor.close()
        self.editor = nil
    }
}

/// Keep the AppKit reply until setup has released its inputs or the movie
/// and sidecars have finished saving. A failed save stays open for recovery.
@MainActor
final class RecordingQuit {
    private var reply: ((Bool) -> Void)?
    private var startup: Task<Void, Never>?

    @discardableResult
    func beginStartup(_ start: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let task = Task { @MainActor in
            defer { startup = nil }
            await start()
        }
        startup = task
        return task
    }

    func handle(phase: Studio.Phase, stop: () -> Void, reply: @escaping (Bool) -> Void) -> Bool {
        guard phase == .starting || phase == .recording || phase == .finishing else { return false }
        guard self.reply == nil else { return true }
        request(reply)
        switch phase {
        case .starting: startup?.cancel()
        case .recording: stop()
        default: break
        }
        return true
    }

    func request(_ reply: @escaping (Bool) -> Void) {
        if self.reply == nil { self.reply = reply }
    }

    func stopIfPending(_ stop: () -> Void) -> Bool {
        guard reply != nil else { return false }
        stop()
        return true
    }

    func startFailed(cancelled: Bool, needsRecovery: Bool) -> Bool {
        resolve(allow: cancelled && !needsRecovery)
    }

    func complete(saved: Bool, warning: String?) -> Bool {
        resolve(allow: saved && warning == nil)
    }

    private func resolve(allow: Bool) -> Bool {
        guard let reply else { return false }
        self.reply = nil
        reply(allow)
        return allow
    }
}

enum RecordingLimit: Int, CaseIterable {
    case off = 0, halfMinute = 30, minute = 60, fiveMinutes = 300, quarterHour = 900, hour = 3600

    // The stream can already be writing while startup callbacks are pending.
    // Count those frames toward the limit even if the main actor was busy.
    func remaining(elapsed: Double) -> Duration? {
        guard self != .off else { return nil }
        return .seconds(max(0, Double(rawValue) - max(0, elapsed)))
    }
    var label: String {
        switch self {
        case .off: return "Off"
        case .halfMinute: return "30 seconds"
        case .minute: return "1 minute"
        case .hour: return "1 hour"
        default: return "\(rawValue / 60) minutes"
        }
    }

    @MainActor
    static func schedule(after duration: Duration?, stop: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        guard let duration else { return nil }
        let deadline = ContinuousClock.now + duration
        return Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            stop()
        }
    }
}

// Check the recording volume off the main actor. A failed query must never
// stop an otherwise healthy take. Leave headroom for the MOV and sidecars.
struct RecordingSpace: Sendable {
    static let reserve: UInt64 = 256 * 1024 * 1024
    let directory: URL
    var available: @Sendable (URL) -> UInt64? = { directory in
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: directory.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.uint64Value
    }

    func isLow() async throws -> Bool {
        try Task.checkCancellation()
        let free = available(directory)
        try Task.checkCancellation()
        return free.map { $0 < Self.reserve } ?? false
    }

    func waitForLowSpace(interval: Duration = .seconds(5)) async throws {
        repeat {
            try await Task.sleep(for: interval, tolerance: interval / 10)
        } while try await !isLow()
    }
}

private enum StudioError: LocalizedError {
    case microphoneUnavailable, inputsChanged, lowSpace, recorderVisible, cameraPanelUnavailable
    var errorDescription: String? {
        switch self {
        case .cameraPanelUnavailable: return "Couldn’t position the camera. Select a visible source or turn off the camera."
        case .recorderVisible: return "Glidecut couldn’t hide the recorder. Exit full screen and try again."
        case .lowSpace: return "Less than 256 MiB of storage is available. Free up space and try again."
        case .microphoneUnavailable: return "Microphone access is unavailable. Turn off the microphone or allow access in System Settings."
        case .inputsChanged: return "A selected input changed. Check the microphone and camera before recording again."
        }
    }
}

/// The status item is present even before the first take. It changes to a
/// one-click stop target only when the screen writer has actually started.
struct RecordingIndicator: Equatable {
    let title: String
    let label: String
    let symbol: String
    let canStop: Bool

    init(phase: Studio.Phase, elapsed: TimeInterval, monitoring: Bool = false) {
        canStop = phase == .recording
        switch phase {
        case .ready:
            title = monitoring ? "Preview" : "Idle"
            label = monitoring ? "Inputs live · Not recording" : "Not recording"
            symbol = monitoring ? "eye" : "record.circle"
        case .starting:
            title = "Starting…"
            label = "Starting recording"
            symbol = "hourglass"
        case .recording:
            let time = Timecode.string(max(0, elapsed))
            title = "REC \(time)  Stop"
            label = "Recording \(time) · Stop and save"
            symbol = "stop.circle.fill"
        case .finishing:
            title = "Saving…"
            label = "Saving recording"
            symbol = "square.and.arrow.down"
        case .opening:
            title = "Opening…"
            label = "Opening movie"
            symbol = "film"
        }
    }
}

@MainActor
private final class RecordingStatusControl: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private weak var studio: Studio?
    private var ticker: Timer?

    init(studio: Studio) {
        self.studio = studio
        super.init()
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            button.target = self
            button.action = #selector(pressed)
        }
        refresh()
    }

    private var indicator: RecordingIndicator {
        RecordingIndicator(phase: studio?.phase ?? .ready,
                           elapsed: studio.map { Date().timeIntervalSince($0.startedAt) } ?? 0,
                           monitoring: studio?.monitoringInputs == true)
    }

    func refresh() {
        ticker?.invalidate()
        ticker = nil
        let state = indicator
        if let button = item.button {
            button.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)
            button.contentTintColor = state.canStop ? .systemRed : nil
            updateTitle()
        }
        guard state.canStop else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTitle() }
        }
        timer.tolerance = 0.08
        ticker = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateTitle() {
        let state = indicator
        item.button?.title = " " + state.title
        item.button?.toolTip = "Glidecut · " + state.label
        item.button?.setAccessibilityLabel("Glidecut · " + state.label)
    }

    @objc private func pressed() {
        guard let studio else { return }
        if studio.phase == .recording {
            studio.finish()
        } else if let button = item.button {
            controlsMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        }
    }

    func controlsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector?, enabled: Bool = true) {
            let row = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            row.target = self
            row.isEnabled = enabled
        }
        add("Glidecut · " + indicator.label, nil, enabled: false)
        menu.addItem(.separator())
        if studio?.phase == .recording {
            add("Stop and Save", #selector(stop))
        } else {
            add("Show Glidecut", #selector(show), enabled: studio?.phase == .ready)
            add("Start Recording", #selector(start), enabled: studio?.canRecord == true)
            menu.addItem(.separator())
            add("Reveal This Copy in Finder", #selector(reveal), enabled: studio?.phase == .ready)
        }
        return menu
    }

    @objc private func stop() { studio?.finish() }
    @objc private func start() { studio?.start() }
    @objc private func reveal() {
        guard studio?.phase == .ready else { return }
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
    @objc private func show() {
        guard studio?.phase == .ready else { return }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        let window = NSApp.windows.first { $0.canBecomeMain }
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    var containsPointer: Bool {
        guard let button = item.button, let window = button.window else { return false }
        let point = button.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return button.bounds.contains(point)
    }

    deinit {
        MainActor.assumeIsolated {
            ticker?.invalidate()
            NSStatusBar.system.removeStatusItem(item)
        }
    }
}
