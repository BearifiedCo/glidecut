import AppKit
import SwiftUI

@main
@MainActor
struct GlidecutApp: App {
    @NSApplicationDelegateAdaptor(GlideDelegate.self) private var delegate
    @State private var studio = Studio()

    var body: some Scene {
        Window("Glidecut", id: "studio") {
            Workspace(studio: studio)
                .onAppear {
                    delegate.studio = studio
                    studio.installStatusControl()
                    Task { await studio.entitlements.start() }
                }
                .windowDismissBehavior(studio.busy ? .disabled : .automatic)
                .preferredColorScheme(.dark)
                .tint(.glideMint)
                .frame(minWidth: 905, minHeight: 626)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1080, height: 724)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(before: .appTermination) {
                Button("Restart Glidecut") { studio.restart() }
                    .disabled(!studio.canRestart)
                Divider()
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Recording…", action: studio.chooseMovie)
                    .keyboardShortcut("o")
                    .disabled(studio.busy || studio.editor != nil)
                Button("Back to Recorder", action: studio.back)
                    .keyboardShortcut("n")
                    .disabled(studio.busy || studio.editor == nil)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Export Movie…") { studio.editor?.saveAs() }
                    .keyboardShortcut("e")
                    .disabled(studio.busy || studio.editor == nil || studio.editor?.updating == true)
            }
            CommandMenu("Pro") {
                Button("GlideCut Pro") { studio.entitlements.paywallFeature = .fourK }
                Button("Account…") { studio.entitlements.showAccount = true }
                if BuildChannel.current.isMacAppStore {
                    Button("Restore Purchases") { Task { await studio.entitlements.restore() } }
                }
            }
            CommandMenu("Recording") {
                Button(studio.phase == .recording ? "Stop and Save" : "Start Recording") {
                    if studio.phase == .recording { studio.finish() } else { studio.start() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!studio.canRecord && studio.phase != .recording)
            }
        }
    }
}

@MainActor
final class GlideDelegate: NSObject, NSApplicationDelegate {
    weak var studio: Studio?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Finder, a second unpacked app and a rebuild can all point to
        // different bundle paths. Only an explicit in-app restart needs overlap.
        if !ProcessInfo.processInfo.arguments.contains("--glidecut-reopened"),
           let previous = NSWorkspace.shared.runningApplications.first(where: {
               !$0.isTerminated && $0.isFinishedLaunching &&
               GlideRelaunch.isOtherRecorder(id: $0.bundleIdentifier, pid: $0.processIdentifier,
                                              current: ProcessInfo.processInfo.processIdentifier)
           }), previous.activate() {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        studio?.dockMenu()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let window = sender.windows.first(where: { $0.canBecomeMain }) else { return true }
        sender.unhide(nil)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The recorder can already be hidden when the stream is starting.
        // Never reject Quit while a new take is about to begin in the background.
        if let studio, studio.quitAfterSave.handle(phase: studio.phase, stop: { studio.finish() },
                                                  reply: { sender.reply(toApplicationShouldTerminate: $0) }) {
            return .terminateLater
        }
        if let studio, studio.busy {
            sender.unhide(nil)
            sender.activate(ignoringOtherApps: true)
            sender.windows.first(where: { $0.canBecomeMain })?.deminiaturize(nil)
            studio.message = "Wait for the current operation to finish or cancel the export before quitting."
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Ordering the recorder out for a scoped display can remove the last
        // visible window. An automatic quit here would interrupt recording.
        studio?.busy != true
    }
}

/// Restart the installed copy in place. Never depend on Launch Services picking
/// the right build by bundle ID, or terminate if it handed us the same process.
enum GlideRelaunch {
    static func isOtherRecorder(id: String?, pid: pid_t, current: pid_t) -> Bool {
        pid > 0 && pid != current && (id == "studio.glidecut.mac" || id == "studio.glidecut.screen")
    }

    static func matches(bundle: URL, oldPID: pid_t, opened: URL?, newPID: pid_t) -> Bool {
        guard newPID > 0, newPID != oldPID, let opened, bundle.pathExtension == "app" else { return false }
        return opened.resolvingSymlinksInPath().standardizedFileURL.path
            == bundle.resolvingSymlinksInPath().standardizedFileURL.path
    }

    @MainActor
    static func launchCopy() async throws {
        let bundle = Bundle.main.bundleURL
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        options.allowsRunningApplicationSubstitution = false
        options.activates = true
        options.arguments = ["--glidecut-reopened"]
        let app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: options)
        guard !app.isTerminated, matches(bundle: bundle, oldPID: ProcessInfo.processInfo.processIdentifier,
                                        opened: app.bundleURL, newPID: app.processIdentifier) else {
            throw CocoaError(.executableLoad)
        }
    }
}
