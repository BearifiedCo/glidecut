import AppKit
import ScreenCaptureKit

/// A one-shot request for a macOS-authorized filter. This path never enumerates
/// shareable content or asks for app-wide screen recording permission.
@MainActor
final class SystemSourcePicker {
    private static weak var active: PickerObserver?
    private var observer: PickerObserver?
    private var completion: ((Result<CaptureSource?, Error>) -> Void)?

    static func configuration(for kind: CaptureKind, bundleID: String?, windowIDs: [Int]) -> SCContentSharingPickerConfiguration {
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = kind == .window ? .singleWindow : .singleDisplay
        configuration.allowsChangingSelectedContent = false
        if kind == .window {
            configuration.excludedBundleIDs = [bundleID].compactMap { $0 }
            configuration.excludedWindowIDs = windowIDs.filter { $0 > 0 }
        }
        return configuration
    }

    func present(_ kind: CaptureKind, completion: @escaping (Result<CaptureSource?, Error>) -> Void) {
        guard #available(macOS 15.2, *) else {
            completion(.failure(CocoaError(.featureUnsupported)))
            return
        }
        cancel()

        let picker = SCContentSharingPicker.shared

        // A fresh observer for each request lets us discard queued replies
        // after cancellation, including replies arriving during a later pick.
        let observer = PickerObserver { [weak self] sender, response in
            guard let self, self.observer === sender, Self.active === sender,
                  let finish = self.completion else { return }
            // Keep the picker active for the filter's lifetime. A successful
            // selection still needs to start the level meter and recording.
            self.completion = nil
            do {
                let filter = try response.get()
                let selection = try filter.map(CaptureSources.systemSelection)
                if let selection, selection.kind != kind {
                    throw CaptureSources.DiscoveryError.invalidSelection
                }
                if selection == nil { self.cancel() }
                finish(.success(selection))
            } catch {
                self.cancel()
                finish(.failure(error))
            }
        }
        Self.active = observer
        self.observer = observer
        self.completion = completion
        picker.add(observer)
        picker.isActive = true
        picker.defaultConfiguration = Self.configuration(
            for: kind, bundleID: Bundle.main.bundleIdentifier,
            windowIDs: kind == .window ? NSApp.windows.map(\.windowNumber) : []
        )
        if kind == .display {
            picker.present()
        } else {
            picker.present(using: .window)
        }
    }

    /// Abandon a pending request or release an accepted selection after use.
    func cancel() {
        guard let observer else { return }
        self.observer = nil
        completion = nil
        Self.remove(observer)
    }

    deinit {
        if let observer {
            Task { @MainActor in Self.remove(observer) }
        }
    }

    private static func remove(_ observer: PickerObserver) {
        let picker = SCContentSharingPicker.shared
        picker.remove(observer)
        guard active === observer else { return }
        active = nil
        picker.isActive = false
    }
}

private final class PickerObserver: NSObject, SCContentSharingPickerObserver, Sendable {
    typealias Response = Result<SCContentFilter?, Error>
    private let deliver: @MainActor @Sendable (PickerObserver, Response) -> Void

    init(deliver: @escaping @MainActor @Sendable (PickerObserver, Response) -> Void) {
        self.deliver = deliver
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor in deliver(self, .success(nil)) }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                              for stream: SCStream?) {
        guard stream == nil else { return }
        // The delegate never reads or mutates this system object. Hand it
        // straight to the main actor where the selection is inspected.
        let selection = SelectedFilter(value: filter)
        Task { @MainActor in deliver(self, .success(selection.value)) }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in deliver(self, .failure(error)) }
    }

    private struct SelectedFilter: @unchecked Sendable {
        let value: SCContentFilter
    }
}
