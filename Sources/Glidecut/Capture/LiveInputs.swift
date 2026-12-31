import AVFoundation
import Observation

/// Coordinates the disposable setup monitors and the inputs used by a take.
/// A new generation drops queued meter updates when switching devices or phases.
@Observable @MainActor
final class LiveInputs {
    let devices: InputDevices
    let levels = AudioLevels()
    @ObservationIgnored private(set) var activeCamera: CameraRecorder?
    @ObservationIgnored private(set) var monitor: AudioMonitor?

    var shape: CameraShape = .circle
    var position = CameraPosition(corner: .bottomLeft)
    var diameter = 0.24
    var scopedCameraMode: ScopedCameraMode = .live
    private(set) var previewID: String?
    private(set) var cameraProblem: String?
    private(set) var audioProblems: [AudioChannel: String] = [:]
    private var retry = 0
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var cameraRequest = UUID()

    convenience init() { self.init(devices: InputDevices()) }

    init(devices: InputDevices) {
        self.devices = devices
    }

    // Allocate a single preview layer on first use. Disarming or stopping
    // a silent take must never create a camera session just to tear it down.
    var camera: CameraRecorder {
        if let activeCamera { return activeCamera }
        let camera = CameraRecorder()
        camera.onError = { [weak self] error in
            self?.previewID = nil
            self?.cameraProblem = error.localizedDescription
        }
        activeCamera = camera
        return camera
    }

    struct AudioSelection: Equatable {
        let sourceID: String?
        let revision: Int
        let microphoneID: String?
        let retry: Int
    }

    func audioSelection(for browser: SourceBrowser) -> AudioSelection {
        AudioSelection(sourceID: browser.systemAudio ? browser.selection?.id : nil,
                       revision: browser.systemAudio ? browser.revision : 0,
                       microphoneID: browser.microphone && devices.microphoneAvailable ? devices.resolvedMicrophoneID : nil,
                       retry: retry)
    }

    func refreshDevices() {
        devices.refresh()
        retry += 1
    }

    func cameraSelection(for browser: SourceBrowser) -> String? {
        browser.camera && devices.cameraAvailable ? devices.resolvedCameraID : nil
    }

    func ready(for browser: SourceBrowser) -> Bool {
        guard !browser.requestingCamera, !browser.requestingMic else { return false }
        if browser.microphone && !devices.microphoneAvailable { return false }
        if browser.camera {
            guard let id = cameraSelection(for: browser), previewID == id, cameraProblem == nil else { return false }
        }
        return true
    }

    func previewCamera(id: String?) async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        cameraRequest = request
        previewID = nil
        cameraProblem = nil
        guard let id else {
            await activeCamera?.stopPreview()
            return
        }
        do {
            try await camera.preview(deviceID: id)
            guard request == cameraRequest, !Task.isCancelled, cameraProblem == nil else { return }
            previewID = id
        } catch {
            if request == cameraRequest && !Task.isCancelled { cameraProblem = error.localizedDescription }
        }
    }

    func previewAudio(for browser: SourceBrowser) async {
        guard !Task.isCancelled else { return }
        resetLevels()
        let selection = audioSelection(for: browser)
        guard selection.sourceID != nil || selection.microphoneID != nil else {
            await monitor?.stop()
            return
        }
        let id = generation
        let monitor = self.monitor ?? AudioMonitor()
        self.monitor = monitor
        await monitor.start(source: browser.selection, systemAudio: selection.sourceID != nil,
                            microphone: selection.microphoneID != nil, microphoneID: selection.microphoneID,
                            levels: handler()) { [weak self] channel, message in
            guard let self, generation == id else { return }
            audioProblems[channel] = message
        }
    }

    func handler() -> LevelHandler {
        let id = generation
        return { [weak self] channel, value in
            Task { @MainActor [weak self] in
                guard let self, self.generation == id else { return }
                self.levels.receive(channel, peak: value)
            }
        }
    }

    func resetLevels() {
        generation = UUID()
        levels.reset()
        audioProblems.removeAll()
    }

    /// Release both monitoring endpoints before ScreenCaptureKit opens the
    /// selected microphone. Keep the camera running for a seamless handoff.
    func prepareToRecord(for browser: SourceBrowser) async {
        resetLevels()
        await monitor?.stop()
        if browser.camera || browser.microphone { devices.refresh() }
    }

    func shutdown() async {
        resetLevels()
        cameraRequest = UUID()
        previewID = nil
        cameraProblem = nil
        guard let monitor else {
            await activeCamera?.stopPreview()
            return
        }
        async let audio: Void = monitor.stop()
        await activeCamera?.stopPreview()
        await audio
    }
}

/// A display filter supplied by macOS can include the recorder's own windows.
/// Choose one rendering path so the camera never appears twice in an export.
enum ScopedCameraMode: Equatable {
    case live, editable
}

enum CameraCapturePlan: Equatable {
    case off, liveAndEditable, liveInDisplay, editableOnly

    init(enabled: Bool, scopedDisplay: Bool, mode: ScopedCameraMode) {
        if !enabled { self = .off }
        else if !scopedDisplay { self = .liveAndEditable }
        else { self = mode == .live ? .liveInDisplay : .editableOnly }
    }

    var showsPanel: Bool { self == .liveAndEditable || self == .liveInDisplay }
    var recordsSidecar: Bool { self == .liveAndEditable || self == .editableOnly }
}
