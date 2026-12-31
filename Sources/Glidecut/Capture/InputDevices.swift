import AVFoundation
import Foundation
import Observation

struct InputDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// Store AVFoundation IDs, never array positions or display names. An unplugged
/// selection stays selected so another device can't silently take its place.
struct InputOptions: Equatable, Sendable {
    let devices: [InputDevice]
    let defaultID: String?

    init(_ discovered: [InputDevice] = [], systemDefault: InputDevice? = nil) {
        var candidates = discovered
        if let systemDefault { candidates.append(systemDefault) }
        var seen = Set<String>()
        let unique = candidates
            .filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        // Two identical USB devices may advertise exactly the same name.
        let groups = Dictionary(grouping: unique, by: \.name)
        var counters = [String: Int]()
        devices = unique.map { device in
            guard let group = groups[device.name], group.count > 1 else { return device }
            let number = counters[device.name, default: 0] + 1
            counters[device.name] = number
            return InputDevice(id: device.id, name: "\(device.name) (\(number))")
        }
        defaultID = systemDefault?.id
    }

    func available(_ selected: String?) -> Bool {
        guard let id = selected ?? defaultID else { return false }
        return devices.contains { $0.id == id }
    }
}

@MainActor @Observable
final class InputDevices {
    private var audio = InputOptions()
    private var video = InputOptions()
    private let center: NotificationCenter
    private let discover: () -> (InputOptions, InputOptions)
    @ObservationIgnored private var observer: DeviceNotifications?

    var microphoneID: String?
    var cameraID: String?
    var microphones: [InputDevice] { audio.devices }
    var cameras: [InputDevice] { video.devices }
    var resolvedMicrophoneID: String? { microphoneID ?? audio.defaultID }
    var resolvedCameraID: String? { cameraID ?? video.defaultID }
    var microphoneAvailable: Bool { audio.available(microphoneID) }
    var cameraAvailable: Bool { video.available(cameraID) }

    convenience init() {
        let discovery = DeviceDiscovery()
        self.init(center: .default, discover: discovery.snapshot)
    }

    init(center: NotificationCenter, discover: @escaping () -> (InputOptions, InputOptions)) {
        self.center = center
        self.discover = discover
    }

    /// Enumerate inputs without opening a capture session or asking for access.
    func refresh() {
        if observer == nil {
            observer = DeviceNotifications(center: center) { [weak self] in self?.refresh() }
        }
        let (microphones, cameras) = discover()
        if microphones != audio { audio = microphones }
        if cameras != video { video = cameras }
    }

    static var cameraStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    static func requestCamera() async -> Bool {
        switch cameraStatus {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    static func openCameraSettings() {
        CaptureSources.openPrivacyPane("Privacy_Camera")
    }
}

private final class DeviceDiscovery {
    private lazy var microphones = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
    )
    private lazy var cameras = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
        mediaType: .video, position: .unspecified
    )

    func snapshot() -> (InputOptions, InputOptions) {
        let microphone = AVCaptureDevice.default(for: .audio)
        let camera = AVCaptureDevice.systemPreferredCamera ?? AVCaptureDevice.default(for: .video)
        return (
            InputOptions(microphones.devices.compactMap(input), systemDefault: microphone.flatMap(input)),
            InputOptions(cameras.devices.compactMap(input), systemDefault: camera.flatMap(input))
        )
    }

    private func input(_ device: AVCaptureDevice) -> InputDevice? {
        guard device.isConnected, !device.isSuspended else { return nil }
        return InputDevice(id: device.uniqueID, name: device.localizedName)
    }
}

private final class DeviceNotifications {
    private let center: NotificationCenter
    private let tokens: [NSObjectProtocol]

    init(center: NotificationCenter, changed: @escaping @MainActor @Sendable () -> Void) {
        self.center = center
        let events = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification]
        tokens = events.map { event in
            center.addObserver(forName: event, object: nil, queue: nil) { _ in
                // Leave AVFoundation's notification queue before discovering devices.
                Task { @MainActor in changed() }
            }
        }
    }

    deinit {
        for token in tokens { center.removeObserver(token) }
    }
}
