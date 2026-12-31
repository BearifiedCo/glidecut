import AVFoundation
import ScreenCaptureKit

/// ScreenCaptureKit can start its file writer even if the stream subsequently
/// fails to start. Both acknowledgements must arrive before we publish a take.
struct CaptureStartGate {
    enum Signal { case streamReady, writerReady(Double), abort }
    private var streamReady = false
    private var writerTime: Double?
    private var resolved = false

    mutating func receive(_ signal: Signal) -> Double? {
        guard !resolved else { return nil }
        switch signal {
        case .streamReady: streamReady = true
        case .writerReady(let time):
            if writerTime == nil { writerTime = time }
        case .abort:
            resolved = true
            return nil
        }
        guard streamReady, let writerTime else { return nil }
        resolved = true
        return writerTime
    }
}

/// The file and transport stop independently. A successful writer callback
/// alone does not mean the stream has released its capture resources.
struct CaptureStopGate {
    enum Signal { case streamStopped(Error?), writerFinished, writerFailed(Error) }
    private(set) var streamReported = false
    private(set) var writerFinished = false
    private var streamError: Error?
    private var resolved = false

    mutating func receive(_ signal: Signal) -> Result<Void, Error>? {
        guard !resolved else { return nil }
        switch signal {
        case .streamStopped(let error):
            guard !streamReported else { return nil }
            streamReported = true
            streamError = error
        case .writerFinished:
            writerFinished = true
        case .writerFailed(let error):
            resolved = true
            return .failure(error)
        }
        guard streamReported && writerFinished else { return nil }
        resolved = true
        if let streamError { return .failure(streamError) }
        return .success(())
    }
}

@MainActor
final class ScreenRecorder {
    var onInterruption: ((Error) -> Void)?
    private(set) var startedHostTime: Double?

    @MainActor private final class Session {
        let stream: SCStream
        let recording: SCRecordingOutput
        let tap: AudioSampleTap?
        let callbacks: Callbacks
        let kind: CaptureKind
        var gate = CaptureStartGate()
        var stopGate = CaptureStopGate()
        var starting: CheckedContinuation<Double, Error>?
        var stopping: CheckedContinuation<Void, Error>?
        var interruption: Error?
        var timeout: Task<Void, Never>?
        var windowCheck: Task<Void, Never>?
        var started = false
        var notified = false
        var stopRequested = false
        var released = false

        init(stream: SCStream, recording: SCRecordingOutput, callbacks: Callbacks, tap: AudioSampleTap?, kind: CaptureKind) {
            self.stream = stream
            self.recording = recording
            self.callbacks = callbacks
            self.tap = tap
            self.kind = kind
        }

        deinit {
            // The recorder may be discarded without an explicit Stop.
            guard !released else { return }
            timeout?.cancel()
            windowCheck?.cancel()
            tap?.invalidate()
            if !stopRequested, !stopGate.streamReported { stream.stopCapture(completionHandler: nil) }
        }
    }

    private var current: Session?

    func start(
        source: CaptureSource, size: CGSize, systemAudio: Bool, microphone: Bool, microphoneID: String? = nil,
        output: URL, levels: @escaping LevelHandler = { _, _ in }
    ) async throws {
        try Task.checkCancellation()
        guard current == nil else { throw RecorderError.busy }
        startedHostTime = nil
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let filter = source.filter
        guard size.width >= 16, size.height >= 16 else { throw RecorderError.invalidSource }
        if microphone { _ = try MicrophoneInput.device(id: microphoneID) }
        let config = CaptureSettings.configuration(
            size: size, systemAudio: systemAudio, microphone: microphone, microphoneID: microphoneID
        )
        let callbacks = Callbacks(owner: self)
        let stream = SCStream(filter: filter, configuration: config, delegate: callbacks)
        callbacks.stream = stream
        // Observe the exact inputs of the recording stream. No second microphone
        // session or system capture runs alongside the writer.
        let tap = Self.makeTap(systemAudio: systemAudio, microphone: microphone, levels: levels)
        try tap?.attach(to: stream, systemAudio: systemAudio, microphone: microphone)

        let file = SCRecordingOutputConfiguration()
        guard file.availableOutputFileTypes.contains(.mov), file.availableVideoCodecTypes.contains(.h264)
        else { throw RecorderError.unsupportedEncoder }
        file.outputURL = output
        file.outputFileType = .mov
        file.videoCodecType = .h264
        let recording = SCRecordingOutput(configuration: file, delegate: callbacks)
        // Attaching before startCapture includes the first video and audio samples.
        try stream.addRecordingOutput(recording)
        let session = Session(stream: stream, recording: recording, callbacks: callbacks, tap: tap, kind: source.kind)
        current = session

        let writerTime: Double = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.starting = continuation
                guard !Task.isCancelled else {
                    complete(session, result: .failure(CancellationError()))
                    return
                }
                armTimeout(for: session, error: RecorderError.startTimeout)
                stream.startCapture { error in callbacks.send(.streamStarted(error)) }
            }
        } onCancel: {
            Task { @MainActor [weak self, weak session] in
                guard let session, !session.started else { return }
                self?.complete(session, result: .failure(CancellationError()))
            }
        }
        // A system stop can arrive between the final callback and this resumption.
        guard current === session else { throw session.interruption ?? RecorderError.interrupted }
        if Task.isCancelled {
            complete(session, result: .failure(CancellationError()))
            throw CancellationError()
        }
        startedHostTime = writerTime
        session.started = true
        if #unavailable(macOS 15.2), let id = source.window?.windowID {
            // Earlier releases lack streamDidBecomeInactive. Don't leave audio
            // running indefinitely when the selected window disappears.
            session.windowCheck = Task { [weak self, weak session] in
                var misses = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let session, self?.current === session, session.stopping == nil else { return }
                    let entries = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
                    misses = entries?.isEmpty == false ? 0 : misses + 1
                    if misses >= 2 {
                        self?.windowClosed(session)
                        return
                    }
                }
            }
        }
    }

    static func makeTap(systemAudio: Bool, microphone: Bool, levels: @escaping LevelHandler) -> AudioSampleTap? {
        guard systemAudio || microphone else { return nil }
        return AudioSampleTap(levels: levels)
    }

    private func confirmStart(_ session: Session, _ signal: CaptureStartGate.Signal) {
        guard let starting = session.starting, let time = session.gate.receive(signal) else { return }
        session.starting = nil
        session.timeout?.cancel()
        starting.resume(returning: time)
    }

    func stop() async throws {
        guard let session = current, session.started, session.stopping == nil else {
            throw RecorderError.notRecording
        }
        try await withCheckedThrowingContinuation { continuation in
            session.stopping = continuation
            // A stream may already have stopped externally while its file is still closing.
            guard session.interruption == nil else { return }
            armTimeout(for: session, error: RecorderError.finishTimeout)
            requestStop(session)
        }
    }

    private func requestStop(_ session: Session) {
        guard !session.stopRequested, !session.stopGate.streamReported else { return }
        session.stopRequested = true
        let callbacks = session.callbacks
        session.stream.stopCapture { error in callbacks.send(.stopCompleted(error)) }
    }

    private func finish(_ session: Session, _ signal: CaptureStopGate.Signal) {
        if let result = session.stopGate.receive(signal) { complete(session, result: result) }
    }

    /// When macOS ends sharing, tell the other inputs to stop immediately.
    /// The screen writer can take longer to finish its last samples.
    private func interrupt(_ session: Session, with error: Error) {
        guard session.started else {
            complete(session, result: .failure(error))
            return
        }
        guard session.interruption == nil else { return }
        session.interruption = error
        armTimeout(for: session, error: error)
        if session.stopping == nil && !session.notified {
            session.notified = true
            onInterruption?(error)
        }
    }

    func waitForInterruptedWriter() async {
        // A fast writer can finalize between the notification and this call.
        guard let session = current, session.interruption != nil, session.stopping == nil else { return }
        try? await stop()
    }

    private func armTimeout(for session: Session, error: Error, seconds: Int = 20) {
        session.timeout?.cancel()
        session.timeout = Task { [weak self, weak session] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled, let self, let session else { return }
            self.complete(session, result: .failure(session.interruption ?? error))
        }
    }

    private func complete(_ session: Session, result: Result<Void, Error>) {
        guard current === session else { return }
        current = nil
        session.released = true
        session.tap?.invalidate()
        session.timeout?.cancel()
        session.windowCheck?.cancel()

        // A writer error or timeout can leave the stream running, even after
        // an earlier stop request. Make one last best-effort stop on teardown.
        if case .failure(let error) = result { session.interruption = error }
        if !session.stopGate.streamReported {
            session.stream.stopCapture(completionHandler: nil)
        }

        if let starting = session.starting {
            _ = session.gate.receive(.abort)
            session.starting = nil
            starting.resume(throwing: session.interruption ?? RecorderError.interrupted)
        } else if let stopping = session.stopping {
            session.stopping = nil
            stopping.resume(with: result)
        } else if session.started && !session.notified {
            onInterruption?(session.interruption ?? RecorderError.interrupted)
        }
    }
}

private extension ScreenRecorder {
    enum Event: Sendable {
        case streamStarted(Error?), stopCompleted(Error?), streamEnded(Error)
        case writerStarted(Double), writerFinished, writerFailed(Error), windowClosed
    }

    /// One delegate per take. Framework callbacks can outlive a cancelled
    /// request, so they hold neither the session nor the recorder alive.
    @MainActor
    final class Callbacks: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
        weak var owner: ScreenRecorder?
        weak var stream: SCStream?

        init(owner: ScreenRecorder) { self.owner = owner }

        nonisolated func send(_ event: Event) {
            Task { @MainActor in deliver(event) }
        }

        private func deliver(_ event: Event) {
            guard let owner, let session = owner.current, session.callbacks === self else {
                // Startup may have completed after cancellation or timeout.
                if case .streamStarted(nil) = event { stream?.stopCapture(completionHandler: nil) }
                return
            }
            owner.handle(event, for: session)
        }

        nonisolated func recordingOutputDidStartRecording(_ output: SCRecordingOutput) {
            let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            let elapsed = output.recordedDuration.seconds
            send(.writerStarted(now - (elapsed.isFinite ? max(0, elapsed) : 0)))
        }

        nonisolated func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) {
            send(.writerFinished)
        }

        nonisolated func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) {
            send(.writerFailed(error))
        }

        nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
            send(.streamEnded(error))
        }

        @available(macOS 15.2, *)
        nonisolated func streamDidBecomeInactive(_ stream: SCStream) {
            send(.windowClosed)
        }
    }

    private func handle(_ event: Event, for session: Session) {
        switch event {
        case .streamStarted(let error):
            if let error { complete(session, result: .failure(error)) }
            else { confirmStart(session, .streamReady) }
        case .writerStarted(let time):
            confirmStart(session, .writerReady(time))
        case .writerFailed(let error):
            finish(session, .writerFailed(error))
        case .writerFinished:
            if !session.stopRequested && session.interruption == nil {
                // The writer ended without a Stop request. Also end the stream.
                complete(session, result: .failure(RecorderError.interrupted))
            } else {
                finish(session, .writerFinished)
            }
        case .stopCompleted(let error):
            guard !session.stopGate.streamReported else { return }
            if let error {
                // Try to finalize any remaining writer before the editor opens.
                // A failed stop cannot be relied upon to trigger either callback.
                session.interruption = error
                if !session.stopGate.writerFinished {
                    try? session.stream.removeRecordingOutput(session.recording)
                    armTimeout(for: session, error: error, seconds: 3)
                }
                session.stream.stopCapture(completionHandler: nil)
            }
            finish(session, .streamStopped(error))
        case .streamEnded(let error):
            guard !session.stopGate.streamReported else { return }
            // The system stopped sharing. Stop other inputs immediately and
            // wait for the writer, even if the user clicked Stop concurrently.
            finish(session, .streamStopped(error))
            if current === session { interrupt(session, with: error) }
        case .windowClosed:
            windowClosed(session)
        }
    }

    private func windowClosed(_ session: Session) {
        guard session.kind == .window, session.interruption == nil, session.stopping == nil else { return }
        interrupt(session, with: RecorderError.windowClosed)
        if current === session { requestStop(session) }
    }
}

private enum RecorderError: LocalizedError {
    case busy, notRecording, invalidSource, unsupportedEncoder, startTimeout, finishTimeout, interrupted, windowClosed

    var errorDescription: String? {
        switch self {
        case .busy: return "A recording is already in progress."
        case .notRecording: return "No recording is available to stop."
        case .invalidSource: return "This source is unavailable or too small. Select another display or window."
        case .unsupportedEncoder: return "This Mac cannot record H.264 in a QuickTime movie."
        case .startTimeout: return "The recorder did not start. Check screen recording access and try again."
        case .finishTimeout: return "The recorder could not confirm that the movie finished saving."
        case .interrupted: return "Screen recording ended unexpectedly."
        case .windowClosed: return "Recording stopped because the captured window is no longer available."
        }
    }
}
