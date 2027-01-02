import SwiftUI

struct Workspace: View {
    let studio: Studio
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            Group {
                if let editor = studio.editor {
                    EditorView(movie: editor)
                } else if studio.phase == .recording {
                    recording
                } else if studio.phase == .ready {
                    RecorderView(studio: studio)
                        .disabled(studio.restarting)
                        .task { await studio.refreshSources() }
                } else {
                    VStack(spacing: 18) {
                        ProgressView()
                        Text(status).font(.headline)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.glideCanvas)
        .ignoresSafeArea(.container, edges: .top)
        .alert("Glidecut", isPresented: Binding(
            get: { studio.message != nil }, set: { if !$0 { studio.message = nil } }
        )) { Button("OK") { studio.message = nil } } message: { Text(studio.message ?? "") }
        .sheet(isPresented: Binding(
            get: { studio.entitlements.paywallFeature != nil && studio.phase != .recording },
            set: { if !$0 { studio.entitlements.paywallFeature = nil } }
        )) {
            if let feature = studio.entitlements.paywallFeature {
                PaywallView(entitlements: studio.entitlements, feature: feature)
            }
        }
        .sheet(isPresented: Binding(
            get: { studio.entitlements.showAccount },
            set: { studio.entitlements.showAccount = $0 }
        )) {
            AccountSheet(entitlements: studio.entitlements)
        }
        .sheet(isPresented: Binding(
            get: { studio.entitlements.showChinaConsent },
            set: { studio.entitlements.showChinaConsent = $0 }
        )) {
            ChinaConsentView(entitlements: studio.entitlements)
                .padding(24)
                .frame(width: 460)
        }
        .onChange(of: studio.monitoringInputs) { studio.refreshStatus() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && studio.phase == .ready && studio.editor == nil {
                studio.inputs.devices.refresh()
                Task { await studio.recheckAccess() }
            }
        }
    }

    private var status: String {
        if studio.restarting { return "Restarting…" }
        switch studio.phase {
        case .ready:
            if studio.monitoringInputs { return "Preview · Not recording" }
            return studio.editor?.exporting == true ? "Exporting MP4…" : "Not recording"
        case .starting: return "Starting recording…"
        case .recording: return "Recording"
        case .finishing: return "Saving recording…"
        case .opening: return "Opening movie…"
        }
    }

    private var elapsedTime: some View {
        TimelineView(.periodic(from: studio.startedAt, by: 1)) { time in
            Text(Timecode.string(max(0, time.date.timeIntervalSince(studio.startedAt))))
                .monospacedDigit()
        }
    }

    private var recordingStatus: some View {
        let live = studio.phase == .recording
        let idle = !studio.busy
        let color: Color = live ? .glideRed : (idle ? .glideMuted : .glideMint)
        return HStack(spacing: 7) {
            if live {
                Circle().fill(color).frame(width: 9, height: 9).accessibilityHidden(true)
            } else if idle {
                Circle().strokeBorder(color, lineWidth: 1.5).frame(width: 9, height: 9).accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.mini).tint(color).accessibilityHidden(true)
            }
            Text(status)
            if live {
                elapsedTime.foregroundStyle(.white)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(color.opacity(0.10), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.24)))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Brand()
            Rectangle().fill(Color.hairline).frame(width: 1, height: 18)
            if let editor = studio.editor {
                Button { studio.back() } label: {
                    Label("Recorder", systemImage: "chevron.left")
                }
                .buttonStyle(.plain).foregroundStyle(Color.glideMuted)
                .disabled(studio.busy)
                .help("Return to the recorder. Edits are kept only for this session.")
                Spacer()
                Text(editor.url.deletingPathExtension().lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                recordingStatus
                Button(action: editor.saveAs) { Label("Export MP4", systemImage: "square.and.arrow.up") }
                    .buttonStyle(ActionStyle(fill: .glideMint))
                    .disabled(studio.busy || editor.updating)
            } else {
                Text("Recorder").foregroundStyle(Color.glideMuted)
                recordingStatus
                Spacer()
                if let example = Bundle.main.url(forResource: "Example", withExtension: "mov") {
                    Button { studio.open(example) } label: { Label("Try example", systemImage: "play.circle") }
                        .buttonStyle(.plain)
                        .disabled(studio.busy)
                        .help("Try editing a sample recording without screen or microphone access")
                }
                Button(action: studio.chooseMovie) { Label("Open movie", systemImage: "folder") }
                    .buttonStyle(ActionStyle())
                    .disabled(studio.busy)
            }
        }
        .frame(height: 62)
        .padding(.leading, 88)
        .padding(.trailing, 22)
    }

    private var recording: some View {
        VStack(spacing: 22) {
            HStack(spacing: 9) {
                Circle().fill(Color.glideRed).frame(width: 10, height: 10)
                Text("Recording").font(.headline)
            }
            elapsedTime.font(.system(size: 64, weight: .medium, design: .monospaced))
            Text(studio.browser.selection?.title ?? "").lineLimit(1).foregroundStyle(Color.glideMuted)
            if studio.browser.microphone {
                recordingLevel(.microphone, name: "Mic")
            }
            if studio.browser.systemAudio {
                recordingLevel(.system, name: "System")
            }
            if studio.browser.camera, let problem = studio.inputs.cameraProblem {
                Text("Camera interrupted. " + problem).foregroundStyle(.orange)
            }
            Button { studio.finish() } label: {
                Label("Stop and save", systemImage: "stop.fill")
            }
            .buttonStyle(ActionStyle(fill: .glideRed, height: 44))
        }.padding(32)
    }

    private func recordingLevel(_ channel: AudioChannel, name: String) -> some View {
        HStack(spacing: 12) {
            Text(name).frame(width: 60, alignment: .trailing)
            InputMeter(inputs: studio.inputs, channel: channel, enabled: true)
        }
        .frame(width: 380)
    }
}
