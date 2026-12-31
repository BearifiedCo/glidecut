import AppKit
import AVFoundation
import Observation

/// Tests substitute a permission provider so they can exercise denial, revocation
/// and retry without prompting for or enumerating real screens.
@MainActor
protocol CaptureAccess {
    static var screenAuthorized: Bool { get }
    static var microphoneStatus: AVAuthorizationStatus { get }
    static var cameraStatus: AVAuthorizationStatus { get }
    static func requestScreen() async -> Bool
    static func requestMicrophone() async -> Bool
    static func requestCamera() async -> Bool
    static func discover() async throws -> [CaptureSource]
}

extension CaptureSources: CaptureAccess {
    static var cameraStatus: AVAuthorizationStatus { InputDevices.cameraStatus }
    static func requestCamera() async -> Bool { await InputDevices.requestCamera() }
}

/// Cancelling the UI cannot dismiss a macOS permission dialog. Keep its
/// identity separate from the user's intent so a retry can join that dialog.
@Observable @MainActor
private final class InputPermission {
    enum State { case off, waiting, on, denied }
    private(set) var state = State.off
    @ObservationIgnored private var prompt: UUID?
    private let status: @MainActor () -> AVAuthorizationStatus
    private let request: @MainActor () async -> Bool

    init(status: @escaping @MainActor () -> AVAuthorizationStatus,
         request: @escaping @MainActor () async -> Bool) {
        self.status = status
        self.request = request
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled else {
            if state != .denied { state = .off }
            return
        }
        guard state != .on, state != .waiting else { return }
        state = .waiting
        refresh()
        guard state == .waiting, prompt == nil else { return }
        let id = UUID()
        prompt = id
        Task { [weak self, request] in
            guard self?.prompt == id else { return }
            guard self?.state == .waiting else {
                self?.prompt = nil
                return
            }
            let granted = await request()
            guard let self, prompt == id else { return }
            prompt = nil
            guard state == .waiting else { return }
            // A change in Settings takes precedence over an older reply.
            refresh()
            if state == .waiting { state = granted ? .on : .denied }
        }
    }

    func refresh() {
        let current = status()
        if current != .notDetermined { prompt = nil }
        switch state {
        case .waiting where current != .notDetermined:
            state = current == .authorized ? .on : .denied
        case .on where current != .authorized:
            state = .denied
        case .denied where current == .authorized:
            state = .off
        default:
            break
        }
    }
}

@Observable @MainActor
final class SourceBrowser {
    private let access: CaptureAccess.Type
    private(set) var authorized: Bool
    private(set) var requested = false
    private var screenRequest: UUID?
    private var discovery: UUID?
    var requestingScreen: Bool { screenRequest != nil }
    var loading: Bool { discovery != nil }
    private(set) var problem: String?
    private(set) var sources: [CaptureSource] = []
    private(set) var systemSource: CaptureSource?
    private(set) var revision = 0
    private let micAccess: InputPermission
    private let cameraAccess: InputPermission
    var micDenied: Bool { micAccess.state == .denied }
    var microphone: Bool { micAccess.state == .on }
    var requestingMic: Bool { micAccess.state == .waiting }
    var cameraDenied: Bool { cameraAccess.state == .denied }
    var camera: Bool { cameraAccess.state == .on }
    var requestingCamera: Bool { cameraAccess.state == .waiting }
    var systemAudio = false
    var trackCursor = true
    var limitToHD = false
    var kind: CaptureKind = .display {
        didSet {
            if kind != oldValue { selectedID = kind == .display ? visible.first?.id : nil }
        }
    }
    var selectedID: String?

    init(access: CaptureAccess.Type = CaptureSources.self) {
        self.access = access
        self.authorized = access.screenAuthorized
        micAccess = InputPermission(status: { access.microphoneStatus }, request: access.requestMicrophone)
        cameraAccess = InputPermission(status: { access.cameraStatus }, request: access.requestCamera)
    }

    var visible: [CaptureSource] { sources.filter { $0.kind == kind } }
    var selection: CaptureSource? {
        if let systemSource { return systemSource }
        guard let selectedID else { return nil }
        return sources.first { $0.kind == kind && $0.id == selectedID }
    }

    /// The OS dialog and an in-flight content listing can outlive setup.
    /// Retire their replies without changing the actual macOS grant.
    func retireScreenRequests() {
        screenRequest = nil
        discovery = nil
    }

    /// A picker result grants access to this filter only. Do not upgrade it
    /// to a directory of windows, even if a pending listing completes later.
    func useSystemSource(_ source: CaptureSource) {
        guard source.isSystemPick else { return }
        retireScreenRequests()
        problem = nil
        sources = []
        selectedID = nil
        kind = source.kind
        systemSource = source
        revision += 1
    }

    func releaseSystemSource() {
        systemSource = nil
        systemAudio = false
    }

    func updateAccess() async {
        updateDeviceAccess()
        guard systemSource == nil else { return }
        let granted = access.screenAuthorized
        if granted != authorized || (granted && (sources.isEmpty || loading)) {
            await refresh()
        }
    }

    private func updateDeviceAccess() {
        micAccess.refresh()
        cameraAccess.refresh()
    }

    func refresh(request: Bool = false) async {
        guard !Task.isCancelled, systemSource == nil else { return }
        problem = nil
        updateDeviceAccess()
        if request { requested = true }
        guard access.screenAuthorized else {
            clearScreenAccess()
            if request && !requestingScreen { await requestScreenAccess() }
            return
        }

        // Activation can report a grant before macOS returns from its dialog.
        // Retire that request and let a fresh listing supersede a stale one.
        screenRequest = nil
        authorized = true
        let id = UUID()
        discovery = id
        defer { if discovery == id { discovery = nil } }
        let result: Result<[CaptureSource], Error> = await withTaskCancellationHandler {
            do { return .success(try await access.discover()) }
            catch { return .failure(error) }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.discovery == id { self?.discovery = nil }
            }
        }
        guard discovery == id, !Task.isCancelled else { return }
        guard access.screenAuthorized else { clearScreenAccess(); return }
        switch result {
        case .success(let current):
            sources = current
            selectedID = SourcePickerRules.selection(afterRefresh: visible.map(\.id), previous: selectedID,
                                                      defaultToMain: kind == .display && revision == 0)
            revision += 1
        case .failure(is CancellationError):
            break
        case .failure(let error):
            sources = []
            selectedID = nil
            problem = error.localizedDescription
        }
    }

    private func clearScreenAccess() {
        discovery = nil
        authorized = false
        sources = []
        selectedID = nil
    }

    // Keep the setup controls available while macOS owns the dialog. This
    // request may still be suspended when the user returns from Settings.
    private func requestScreenAccess() async {
        let id = UUID()
        screenRequest = id
        await withTaskCancellationHandler {
            guard !Task.isCancelled else { return }
            _ = await access.requestScreen()
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.screenRequest == id { self?.screenRequest = nil }
            }
        }
        guard screenRequest == id else { return }
        screenRequest = nil
        if !Task.isCancelled && access.screenAuthorized { await refresh() }
    }

    func setMicrophone(_ enabled: Bool) { micAccess.setEnabled(enabled) }

    func setCamera(_ enabled: Bool) { cameraAccess.setEnabled(enabled) }

    /// Do not restart live hardware unexpectedly when returning from the editor.
    func disarmInputs() {
        retireScreenRequests()
        releaseSystemSource()
        setMicrophone(false)
        setCamera(false)
    }
}
