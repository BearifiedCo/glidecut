import AVFoundation
import ScreenCaptureKit

/// Retain short peaks between updates, including when a quiet buffer is
/// the one that crosses the next 30 Hz publication boundary.
struct AudioPeakWindow {
    private var peak = 0.0
    private var lastUpdate = -Double.infinity

    mutating func add(_ value: Double, at time: Double) -> Double? {
        guard time.isFinite, value.isFinite else { return nil }
        peak = max(peak, min(1, value))
        guard time - lastUpdate >= 1.0 / 30 else { return nil }
        lastUpdate = time
        defer { peak = 0 }
        return peak
    }
}

/// Both capture APIs deliver samples on this same serial queue. Only the two
/// peak accumulators and the callback are mutable. No PCM data leaves the queue.
final class AudioSampleTap: NSObject, SCStreamOutput, AVCaptureAudioDataOutputSampleBufferDelegate,
                            @unchecked Sendable {
    let queue = DispatchQueue(label: "Glidecut.AudioMeter", qos: .userInitiated)
    private var windows: [AudioChannel: AudioPeakWindow] = [:]
    private var levels: LevelHandler?

    init(levels: @escaping LevelHandler) {
        self.levels = levels
    }

    func attach(to stream: SCStream, systemAudio: Bool, microphone: Bool) throws {
        if systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if microphone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
    }

    func invalidate() {
        // Drain outstanding callbacks before switching to a different input.
        queue.sync { levels = nil }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        consume(buffer, type: type)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        consume(buffer, type: .microphone)
    }

    func consume(_ buffer: CMSampleBuffer, type: SCStreamOutputType) {
        dispatchPrecondition(condition: .onQueue(queue))
        let channel: AudioChannel
        switch type {
        case .audio: channel = .system
        case .microphone: channel = .microphone
        default: return
        }
        guard let levels, let peak = AudioPeak.measure(buffer) else { return }
        if let result = windows[channel, default: AudioPeakWindow()].add(peak, at: ProcessInfo.processInfo.systemUptime) {
            levels(channel, result)
        }
    }
}

enum MicrophoneInput: LocalizedError {
    case accessRequired, unavailable, connectionFailed

    static func device(id: String?) throws -> AVCaptureDevice {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw accessRequired }
        let device: AVCaptureDevice?
        if let id {
            // A disconnected selection must never silently redirect to another mic.
            device = AVCaptureDevice(uniqueID: id)
        } else {
            device = AVCaptureDevice.default(for: .audio)
        }
        guard let device, device.isConnected, !device.isSuspended, device.hasMediaType(.audio) else { throw unavailable }
        return device
    }

    var errorDescription: String? {
        switch self {
        case .accessRequired: return "Allow microphone access to use this input."
        case .unavailable: return "The microphone is unavailable. Reconnect it or select another input."
        case .connectionFailed: return "Couldn’t start the microphone meter."
        }
    }
}

/// Keep blocking AVCaptureSession operations off the main actor. This is
/// independent of ScreenCaptureKit so the mic works without screen access.
private actor MicrophoneMeter {
    private var session: AVCaptureSession?
    private var observers = [NSObjectProtocol]()

    func start(id: String?, tap: AudioSampleTap, onError: @escaping @Sendable (String) -> Void) throws {
        let input = try AVCaptureDeviceInput(device: MicrophoneInput.device(id: id))
        let capture = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        // Preserve native hardware channels and rate for the sample analyzer.
        output.setSampleBufferDelegate(tap, queue: tap.queue)
        guard capture.canAddInput(input) else { throw MicrophoneInput.connectionFailed }
        capture.addInput(input)
        guard capture.canAddOutput(output) else { throw MicrophoneInput.connectionFailed }
        capture.addOutput(output)
        session = capture

        for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.didStopRunningNotification,
                     AVCaptureSession.wasInterruptedNotification] {
            let token = NotificationCenter.default.addObserver(forName: name, object: capture, queue: nil) {
                [weak self] notification in
                let failure = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
                let message = failure?.localizedDescription ?? "The microphone meter stopped."
                Task { await self?.interrupted(message: message, onError: onError) }
            }
            observers.append(token)
        }
        capture.startRunning()
        guard capture.isRunning else {
            stop()
            throw MicrophoneInput.connectionFailed
        }
    }

    private func interrupted(message: String, onError: @Sendable (String) -> Void) {
        guard session != nil else { return }
        stop()
        onError(message)
    }

    func stop() {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        session?.stopRunning()
        session = nil
    }
}

@MainActor
protocol MeterSession: AnyObject, Sendable {
    func invalidate()
    func start() async
    func stop() async
}

/// An input change can arrive during a blocking hardware start. Invalidate
/// old callbacks immediately and serialize hardware transitions, including
/// draining a pending start when the recorder requests exclusive use.
@MainActor
final class AudioMonitor {
    private var current: MeterSession?
    private var pending: Task<Void, Never>?

    deinit {
        guard let current else { return }
        Task { @MainActor in
            current.invalidate()
            await current.stop()
        }
    }

    func start(
        source: CaptureSource?, systemAudio: Bool, microphone: Bool, microphoneID: String?,
        levels: @escaping LevelHandler, onError: @escaping @MainActor (AudioChannel, String) -> Void
    ) async {
        guard !Task.isCancelled else { return }
        let run = LiveMeters(
            source: systemAudio ? source : nil, microphone: microphone, microphoneID: microphoneID,
            levels: levels, onError: onError
        )
        await replace(with: run)
    }

    func stop() async { await replace(with: nil) }

    func replace(with next: MeterSession?) async {
        let old = current
        old?.invalidate()
        current = next
        let task = Task { [pending] in
            await pending?.value
            await old?.stop()
            if self.current === next, !Task.isCancelled { await next?.start() }
        }
        pending = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if Task.isCancelled, let next, current === next { await stop() }
    }
}

@MainActor
private final class LiveMeters: NSObject, MeterSession, SCStreamDelegate {
    private let source: CaptureSource?
    private let microphone: Bool
    private let microphoneID: String?
    private let tap: AudioSampleTap
    private let mic = MicrophoneMeter()
    private var system: SCStream?
    private var onError: (@MainActor (AudioChannel, String) -> Void)?

    init(
        source: CaptureSource?, microphone: Bool, microphoneID: String?,
        levels: @escaping LevelHandler, onError: @escaping @MainActor (AudioChannel, String) -> Void
    ) {
        self.source = source
        self.microphone = microphone
        self.microphoneID = microphoneID
        self.tap = AudioSampleTap(levels: levels)
        self.onError = onError
    }

    func invalidate() {
        onError = nil
        tap.invalidate()
    }

    func start() async {
        async let monitorSystem: Void = startSystem()
        if microphone, onError != nil {
            do {
                try await mic.start(id: microphoneID, tap: tap) { [weak self] message in
                    Task { @MainActor in self?.onError?(.microphone, message) }
                }
            } catch {
                onError?(.microphone, error.localizedDescription)
            }
        }
        await monitorSystem
    }

    private func startSystem() async {
        guard let source, onError != nil else { return }
        guard source.isSystemPick || CaptureSources.screenAuthorized else {
            onError?(.system, CaptureSources.DiscoveryError.accessRequired.localizedDescription)
            return
        }
        let stream = SCStream(filter: source.filter, configuration: CaptureSettings.monitorConfiguration(), delegate: self)
        do {
            try tap.attach(to: stream, systemAudio: true, microphone: false)
            system = stream
            try await stream.startCapture()
        } catch {
            system = nil
            onError?(.system, CaptureSources.captureFailure(error))
        }
    }

    func stop() async {
        async let stopMic: Void = mic.stop()
        if let system {
            self.system = nil
            try? await system.stopCapture()
        }
        await stopMic
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let id = ObjectIdentifier(stream)
        Task { @MainActor in
            guard system.map(ObjectIdentifier.init) == id else { return }
            system = nil
            onError?(.system, error.localizedDescription)
        }
    }

    @available(macOS 15.2, *)
    nonisolated func streamDidBecomeInactive(_ stream: SCStream) {
        let id = ObjectIdentifier(stream)
        Task { @MainActor in
            guard source?.kind == .window, let stream = system, ObjectIdentifier(stream) == id else { return }
            onError?(.system, "The selected window closed. Refresh sources to choose another window.")
            try? await stream.stopCapture()
            if system === stream { system = nil }
        }
    }
}
