import AppKit
import AVFoundation
import CoreGraphics
import ScreenCaptureKit

/// Pure rules keep the picker testable without invoking macOS privacy prompts.
enum SourcePickerRules {
    /// A disappearing source must never silently select a different window
    /// or display. Only the initial display listing has a default.
    static func selection(afterRefresh ids: [String], previous: String?, defaultToMain: Bool) -> String? {
        if let previous { return ids.contains(previous) ? previous : nil }
        return defaultToMain ? ids.first : nil
    }

    static func isSelectableWindow(
        ownerPID: pid_t?, currentPID: pid_t, isOnScreen: Bool, layer: Int, frame: CGRect
    ) -> Bool {
        guard let ownerPID, ownerPID != currentPID else { return false }
        return isOnScreen && layer == 0 && frame.width >= 60 && frame.height >= 40
    }

    /// Preserve the source aspect ratio and cap both dimensions, including for
    /// portrait screens. Keep the requests small even on Retina displays.
    static func previewSize(for size: CGSize) -> (width: Int, height: Int)? {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        let longest = max(size.width, size.height)
        func pixels(_ edge: CGFloat) -> Int {
            max(2, Int((edge / longest * 640).rounded()))
        }
        return (pixels(size.width), pixels(size.height))
    }
}

enum CaptureKind: String, CaseIterable {
    case display, window
}

struct CaptureSource: Identifiable {
    let id: String
    let kind: CaptureKind
    let title: String
    let subtitle: String
    let icon: NSImage?
    let display: SCDisplay?
    let window: SCWindow?
    let frame: CGRect
    /// Share the same exclusion policy between the preview and recording.
    let filter: SCContentFilter
    var isSystemPick = false
}

@MainActor
enum CaptureSources {
    enum DiscoveryError: LocalizedError {
        case accessRequired
        case noLongerAvailable
        case invalidSelection

        var errorDescription: String? {
            switch self {
            case .accessRequired:
                return "Allow screen recording in System Settings, then quit and reopen Glidecut."
            case .noLongerAvailable:
                return "The selected source is no longer available. Refresh and select a display or window."
            case .invalidSelection:
                return "Choose a single display or another app’s window."
            }
        }
    }

    static var screenAuthorized: Bool {
        CGPreflightScreenCaptureAccess()
    }

    static func captureFailure(_ error: Error) -> String {
        let failure = error as NSError
        if failure.domain == "CoreGraphicsErrorDomain", failure.code == 1003 {
            return "macOS couldn’t open the selected source. Choose the window or display again. If this build was replaced, review Glidecut’s screen access in System Settings."
        }
        return error.localizedDescription
    }

    static var microphoneStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestScreen() async -> Bool {
        if screenAuthorized { return true }
        // The request can block while macOS presents its consent dialog.
        return await Task.detached(priority: .userInitiated) {
            CGRequestScreenCaptureAccess()
        }.value
    }

    static func requestMicrophone() async -> Bool {
        switch microphoneStatus {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    static func openScreenSettings() {
        openPrivacyPane("Privacy_ScreenCapture")
    }

    static func openMicrophoneSettings() {
        openPrivacyPane("Privacy_Microphone")
    }

    static func openPrivacyPane(_ pane: String) {
        let workspace = NSWorkspace.shared
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"),
           workspace.open(url) {
            return
        }
        if let settings = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            workspace.open(settings)
        }
    }

    static func discover() async throws -> [CaptureSource] {
        try await discover(matching: nil)
    }

    // Refresh just the chosen filter on Start. Building thumbnails, filters
    // and app icons for every other open window is setup-only work.
    private static func discover(matching selection: CaptureSource?) async throws -> [CaptureSource] {
        // SCShareableContent can itself ask for access. Only enumerate once
        // consent has been granted through an explicit user action.
        guard screenAuthorized else { throw DiscoveryError.accessRequired }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()

        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == pid }
        let mainID = CGMainDisplayID()
        let displays = content.displays.sorted { lhs, rhs in
            if lhs.displayID == mainID || rhs.displayID == mainID {
                return lhs.displayID == mainID && rhs.displayID != mainID
            }
            return lhs.displayID < rhs.displayID
        }.enumerated().compactMap { index, display -> CaptureSource? in
            if let selection, selection.display?.displayID != display.displayID { return nil }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let label = display.displayID == mainID ? "Main display" : "Display \(index + 1)"
            return displaySource(display, filter: filter, label: label)
        }

        let windows = content.windows.compactMap { window -> CaptureSource? in
            if let selection, selection.window?.windowID != window.windowID ||
                selection.window?.owningApplication?.processID != window.owningApplication?.processID { return nil }
            guard let app = window.owningApplication, SourcePickerRules.isSelectableWindow(
                ownerPID: app.processID, currentPID: pid, isOnScreen: window.isOnScreen,
                layer: window.windowLayer, frame: window.frame
            ) else { return nil }
            return windowSource(window, filter: SCContentFilter(desktopIndependentWindow: window))
        }
        return displays + windows
    }

    /// A picker filter carries the user's scoped permission. Only inspect the
    /// selected item and pass that exact filter to both capture streams.
    @available(macOS 15.2, *)
    static func systemSelection(_ filter: SCContentFilter) throws -> CaptureSource {
        switch filter.style {
        case .window:
            let windows = filter.includedWindows
            guard windows.count == 1, let window = windows.first,
                  window.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier,
                  !NSApplication.shared.windows.contains(where: { $0.windowNumber == Int(window.windowID) })
            else { throw DiscoveryError.invalidSelection }
            return windowSource(window, filter: filter, systemPick: true)
        case .display:
            let displays = filter.includedDisplays
            guard displays.count == 1, let display = displays.first else { throw DiscoveryError.invalidSelection }
            let label = display.displayID == CGMainDisplayID() ? "Main display" : "Display"
            return displaySource(display, filter: filter, label: label, systemPick: true)
        default:
            throw DiscoveryError.invalidSelection
        }
    }

    private static func displaySource(_ display: SCDisplay, filter: SCContentFilter,
                                      label: String, systemPick: Bool = false) -> CaptureSource {
        let name = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                == display.displayID
        }?.localizedName
        return CaptureSource(
            id: "display-\(display.displayID)", kind: .display, title: name ?? label,
            subtitle: "\(label) · \(resolution(filter))", icon: nil,
            display: display, window: nil, frame: display.frame, filter: filter, isSystemPick: systemPick
        )
    }

    private static func windowSource(_ window: SCWindow, filter: SCContentFilter,
                                     systemPick: Bool = false) -> CaptureSource {
        let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appName = window.owningApplication?.applicationName ?? ""
        let name = appName.isEmpty ? "Window" : appName
        let subtitle = title.isEmpty || name == title ? resolution(filter) : "\(name) · \(resolution(filter))"
        let pid = window.owningApplication?.processID
        let icon = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.icon }
        return CaptureSource(
            id: "window-\(pid ?? 0)-\(window.windowID)", kind: .window,
            title: title.isEmpty ? name : title, subtitle: subtitle, icon: icon,
            display: nil, window: window, frame: window.frame, filter: filter, isSystemPick: systemPick
        )
    }

    /// Rebuild the filter just before recording. A window may have moved,
    /// resized, or closed while the picker was visible.
    static func refresh(_ source: CaptureSource) async throws -> CaptureSource {
        if source.isSystemPick {
            if source.kind == .display {
                guard let id = source.display?.displayID, CGDisplayIsActive(id) != 0,
                      !CGDisplayBounds(id).isEmpty else { throw DiscoveryError.noLongerAvailable }
            }
            return source
        }
        guard let current = try await discover(matching: source).first(where: { $0.id == source.id }) else {
            throw DiscoveryError.noLongerAvailable
        }
        return current
    }

    static func thumbnail(for source: CaptureSource) async -> NSImage? {
        guard !source.isSystemPick, !Task.isCancelled, screenAuthorized,
              let size = SourcePickerRules.previewSize(for: source.frame.size) else { return nil }
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(
            contentFilter: source.filter, configuration: config
        ), !Task.isCancelled else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

    private static func resolution(_ filter: SCContentFilter) -> String {
        let size = CaptureSettings.pixelSize(for: filter)
        return "\(Int(size.width)) × \(Int(size.height))"
    }
}
