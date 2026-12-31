import AVFoundation
import Foundation

/// The UI hosts one preconnected preview layer. All blocking operations, including
/// session configuration, device changes, and file operations, run off main.
@MainActor
final class CameraRecorder {
    private let camera = CameraIO()
    private var request: UUID?
    private var recording = false
    var previewLayer: AVCaptureVideoPreviewLayer { camera.previewLayer }
    var onError: ((Error) -> Void)?

    func preview(deviceID: String?) async throws {
        try Task.checkCancellation()
        guard !recording else { throw CameraFailure.busy }
        let id = UUID()
        request = id
        let notify: @MainActor @Sendable (Error) -> Void = { [weak self] error in
            guard self?.request == id else { return }
            self?.onError?(error)
        }
        let result: Result<Void, Error> = await withCheckedContinuation { completion in
            camera.queue.async { [camera] in
                completion.resume(returning: Result { try camera.prepare(deviceID, notify: notify) })
            }
        }
        guard request == id else { throw CancellationError() }
        if Task.isCancelled {
            await stopPreview()
            throw CancellationError()
        }
        try result.get()
    }

    /// Returns host-clock seconds for the first frame, not the start request.
    func startRecording(to url: URL) async throws -> Double {
        try Task.checkCancellation()
        guard !recording else { throw CameraFailure.busy }
        recording = true
        do {
            return try await withCheckedThrowingContinuation { completion in
                camera.queue.async { [camera] in camera.start(url, completion) }
            }
        } catch {
            recording = false
            throw error
        }
    }

    func stopRecording() async throws {
        defer { recording = false }
        try await withCheckedThrowingContinuation { completion in
            camera.queue.async { [camera] in camera.stop { completion.resume(with: $0) } }
        }
    }

    func stopPreview() async {
        defer { recording = false }
        request = nil
        await withCheckedContinuation { completion in
            camera.queue.async { [camera] in camera.shutdown { completion.resume() } }
        }
    }

    deinit {
        camera.queue.async { [camera] in camera.shutdown {} }
    }
}

enum CameraTiming {
    /// A device may report an invalid timestamp or use an unrelated epoch.
    /// On macOS 15.0–15.1 only the callback and elapsed duration are available.
    static func firstFrame(request: Double, callback: Double, elapsed: Double, hostPTS: Double?) -> Double {
        if let hostPTS, hostPTS.isFinite, hostPTS >= request - 0.5, hostPTS <= callback {
            return hostPTS
        }
        return elapsed.isFinite && elapsed >= 0 ? max(request, callback - elapsed) : callback
    }
}

enum CameraMovie {
    /// AVFoundation can finalize a partial, usable movie on a device error.
    /// A normal-looking finish alone isn't sufficient if no samples arrived.
    static func saved(at url: URL, started: Bool, error: Error?) -> Bool {
        guard started else { return false }
        if let error, (error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool != true {
            return false
        }
        return ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
    }
}

private enum CameraFailure: LocalizedError {
    case unauthorized, unavailable, configuration, busy, interrupted, startTimeout, finishTimeout

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "Allow camera access before using the camera."
        case .unavailable: return "The selected camera is unavailable. Reconnect it or choose another camera."
        case .configuration: return "Couldn’t set up video from this camera."
        case .busy: return "A camera recording is already in progress."
        case .interrupted: return "The camera feed was interrupted."
        case .startTimeout: return "The camera didn’t start writing video in time."
        case .finishTimeout: return "The camera movie could not be finalized in time."
        }
    }
}

/// All mutable state is confined to queue. Delegate and notification callbacks
/// can arrive on arbitrary threads and always enqueue their work here.
private final class CameraIO: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    // Connecting/disconnecting a preview reconfigures the session. Doing that
    // in SwiftUI teardown can deadlock stopRunning(), which may synchronously
    // call the main thread. Attach once while idle and retain through shutdown.
    private let session: AVCaptureSession
    let previewLayer: AVCaptureVideoPreviewLayer

    @MainActor
    override init() {
        let session = AVCaptureSession()
        self.session = session
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init()
        previewLayer.videoGravity = .resizeAspectFill
    }

    let queue = DispatchQueue(label: "Glidecut.Camera", qos: .userInitiated)
    private var device: AVCaptureDevice?
    private var movie: AVCaptureMovieFileOutput?
    private var observers: [NSObjectProtocol] = []
    private var notify: (@MainActor @Sendable (Error) -> Void)?
    private var take: Take?
    private var completed: Result<Void, Error>?

    private final class Take {
        let url: URL
        let requested = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        var starting: CheckedContinuation<Double, Error>?
        var stops: [(Result<Void, Error>) -> Void] = []
        var interruption: Error?
        var stopping = false

        init(_ url: URL, _ completion: CheckedContinuation<Double, Error>) {
            self.url = url
            starting = completion
        }
    }

    func prepare(_ id: String?, notify: @escaping @MainActor @Sendable (Error) -> Void) throws {
        guard take == nil else { throw CameraFailure.busy }
        do {
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                throw CameraFailure.unauthorized
            }
            let preferred = AVCaptureDevice.systemPreferredCamera ?? AVCaptureDevice.default(for: .video)
            let selected: AVCaptureDevice?
            if let id, id != preferred?.uniqueID {
                let cameras = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
                    mediaType: .video, position: .unspecified
                )
                selected = cameras.devices.first { $0.uniqueID == id }
            } else {
                selected = preferred
            }
            guard let selected, selected.isConnected, !selected.isSuspended else {
                throw CameraFailure.unavailable
            }
            if session.isRunning, selected.uniqueID == device?.uniqueID {
                self.notify = notify
                return
            }
            releasePreview()
            let input = try AVCaptureDeviceInput(device: selected)
            let output = AVCaptureMovieFileOutput()
            try configure(input: input, output: output)
            device = selected
            movie = output
            self.notify = notify
            observe(AVCaptureSession.runtimeErrorNotification, session, output)
            observe(AVCaptureSession.wasInterruptedNotification, session, output)
            observe(AVCaptureSession.didStopRunningNotification, session, output)
            observe(AVCaptureDevice.wasDisconnectedNotification, selected, output)
            session.startRunning()
            guard session.isRunning else { throw CameraFailure.unavailable }
        } catch {
            releasePreview()
            throw error
        }
    }

    private func configure(input: AVCaptureDeviceInput, output: AVCaptureMovieFileOutput) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // Clear the previous camera's fixed preset before attaching a new one.
        if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        guard session.canAddInput(input) else { throw CameraFailure.configuration }
        session.addInput(input)
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard session.canAddOutput(output), let video = input.ports.first(where: { $0.mediaType == .video })
        else { throw CameraFailure.configuration }
        // Explicitly connect only the video port. ScreenCaptureKit owns audio.
        session.addOutputWithNoConnections(output)
        let recording = AVCaptureConnection(inputPorts: [video], output: output)
        guard session.canAddConnection(recording) else { throw CameraFailure.configuration }
        session.addConnection(recording)
        for connection in session.connections where connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }

    private func observe(_ name: Notification.Name, _ sender: AnyObject, _ output: AVCaptureMovieFileOutput) {
        let token = NotificationCenter.default.addObserver(forName: name, object: sender, queue: nil) {
            [weak self, weak output] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error ?? CameraFailure.interrupted
            self?.queue.async { [weak self, weak output] in
                guard let self, let output, self.movie === output else { return }
                if let take = self.take {
                    guard take.interruption == nil else { return }
                    take.interruption = error
                    if take.starting == nil { self.report(error) }
                    self.requestStop(take)
                } else {
                    self.report(error)
                    self.releasePreview()
                }
            }
        }
        observers.append(token)
    }

    private func report(_ error: Error) {
        if let notify { Task { @MainActor in notify(error) } }
    }

    private func releasePreview() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        notify = nil
        // Even a currently interrupted session can auto-resume without this.
        if movie != nil || session.isRunning { session.stopRunning() }
        movie = nil
        device = nil
        guard !session.inputs.isEmpty || !session.outputs.isEmpty else { return }
        session.beginConfiguration()
        session.outputs.forEach { session.removeOutput($0) }
        session.inputs.forEach { session.removeInput($0) }
        session.commitConfiguration()
    }

    func shutdown(_ completion: @escaping () -> Void) {
        stop { [self] _ in
            releasePreview()
            completion()
        }
    }

    func start(_ url: URL, _ completion: CheckedContinuation<Double, Error>) {
        guard take == nil else { return completion.resume(throwing: CameraFailure.busy) }
        completed = nil
        guard let movie, session.isRunning, device?.isConnected == true, device?.isSuspended == false,
              movie.connection(with: .video)?.isEnabled == true else {
            return completion.resume(throwing: CameraFailure.unavailable)
        }
        guard url.isFileURL, url.pathExtension.lowercased() == "mov" else {
            return completion.resume(throwing: CocoaError(.fileWriteInvalidFileName))
        }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            return completion.resume(throwing: CocoaError(.fileWriteFileExists))
        }
        let current = Take(url, completion)
        take = current
        movie.startRecording(to: url, recordingDelegate: self)
        queue.asyncAfter(deadline: .now() + 15) { [weak self, weak current] in
            guard let self, let current, self.take === current, current.starting != nil, !current.stopping else { return }
            current.interruption = CameraFailure.startTimeout
            self.requestStop(current)
        }
    }

    func stop(_ completion: @escaping (Result<Void, Error>) -> Void) {
        // An unplug can finish the writer before the screen recording ends.
        guard let take else { return completion(completed ?? .failure(CameraFailure.unavailable)) }
        take.stops.append(completion)
        requestStop(take)
    }

    private func requestStop(_ current: Take) {
        guard !current.stopping else { return }
        current.stopping = true
        movie?.stopRecording()
        queue.asyncAfter(deadline: .now() + 15) { [weak self, weak current] in
            guard let self, let current, self.take === current else { return }
            self.finish(current, error: CameraFailure.finishTimeout)
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo url: URL,
                    from connections: [AVCaptureConnection]) {
        started(output, url: url, pts: nil)
    }

    @available(macOS 15.2, *)
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo url: URL, startPTS: CMTime,
                    from connections: [AVCaptureConnection]) {
        started(output, url: url, pts: startPTS)
    }

    private func started(_ output: AVCaptureFileOutput, url: URL, pts: CMTime?) {
        let clock = CMClockGetHostTimeClock()
        let callback = CMClockGetTime(clock).seconds
        let elapsed = output.recordedDuration.seconds
        queue.async { [self] in
            guard output === movie, let take, take.url == url, let start = take.starting else { return }
            if take.stopping {
                output.stopRecording()
                return
            }
            var hostPTS: Double?
            if let pts, pts.isNumeric, let sessionClock = session.synchronizationClock {
                hostPTS = CMSyncConvertTime(pts, from: sessionClock, to: clock).seconds
            }
            take.starting = nil
            start.resume(returning: CameraTiming.firstFrame(request: take.requested, callback: callback,
                                                           elapsed: elapsed, hostPTS: hostPTS))
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        queue.async { [self] in
            guard output === movie, let take, take.url == url else { return }
            finish(take, error: error)
        }
    }

    private func finish(_ current: Take, error: Error?) {
        take = nil
        let failure = current.interruption ?? error ?? CameraFailure.interrupted
        let saved = CameraMovie.saved(at: current.url, started: current.starting == nil, error: error)
        let result: Result<Void, Error> = saved ? .success(()) : .failure(failure)
        completed = result
        if current.starting == nil && current.interruption == nil && !current.stopping { report(failure) }
        if current.interruption != nil || error != nil || !current.stopping { releasePreview() }
        current.starting?.resume(throwing: failure)
        current.stops.forEach { $0(result) }
    }
}
