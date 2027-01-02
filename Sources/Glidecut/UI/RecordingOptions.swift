import SwiftUI

struct RecordingOptions: View {
    let studio: Studio
    private var inputs: LiveInputs { studio.inputs }
    private var browser: SourceBrowser { studio.browser }
    private var devices: InputDevices { inputs.devices }

    var body: some View {
        @Bindable var browser = browser
        @Bindable var devices = devices
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    HStack {
                        Eyebrow("Inputs")
                        Spacer()
                        Button { inputs.refreshDevices() } label: {
                            Image(systemName: "arrow.clockwise").frame(width: 22, height: 20)
                        }.buttonStyle(.plain).foregroundStyle(Color.glideMuted)
                            .accessibilityLabel("Refresh input devices").help("Refresh devices and restart audio meters")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        if browser.requestingMic {
                            pendingAccess("Microphone") { browser.setMicrophone(false) }
                        } else {
                            option("Microphone", "mic", isOn: Binding(
                                get: { browser.microphone }, set: browser.setMicrophone
                            ))
                        }
                        deviceMenu("Microphone", devices.microphones, selection: $devices.microphoneID,
                                   resolvedID: devices.resolvedMicrophoneID)
                        if !browser.requestingMic {
                            InputMeter(inputs: inputs, channel: .microphone, enabled: browser.microphone)
                        }
                        if browser.micDenied {
                            settings("Microphone", CaptureSources.openMicrophoneSettings)
                        } else if browser.microphone {
                            if !devices.microphoneAvailable {
                                warning("Microphone unavailable. Reconnect it or pick another input.")
                            } else if let issue = inputs.audioProblems[.microphone] { warning(issue) }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        option("System audio", "speaker.wave.2", isOn: Binding(
                            get: { browser.systemAudio },
                            set: { enabled in
                                if enabled && !studio.entitlements.request(.systemAudio) { return }
                                browser.systemAudio = enabled
                            }
                        ))
                            .help("Capture app sound through the selected screen source")
                        InputMeter(inputs: inputs, channel: .system, enabled: browser.systemAudio)
                        if browser.systemAudio {
                            if browser.selection == nil { warning("Select a display or window to monitor its audio.") }
                            else if let issue = inputs.audioProblems[.system] { warning(issue) }
                        }
                    }
                    Hairline()
                    VStack(alignment: .leading, spacing: 9) {
                        if browser.requestingCamera {
                            pendingAccess("Camera") { browser.setCamera(false) }
                        } else {
                            option("Camera", "video", isOn: Binding(
                                get: { browser.camera },
                                set: { enabled in
                                    if enabled && !studio.entitlements.request(.camera) { return }
                                    browser.setCamera(enabled)
                                }
                            ))
                        }
                        deviceMenu("Camera", devices.cameras, selection: $devices.cameraID,
                                   resolvedID: devices.resolvedCameraID)
                        if browser.cameraDenied {
                            settings("Camera", InputDevices.openCameraSettings)
                        } else if browser.camera {
                            cameraControls
                        }
                    }
                    Hairline()
                    VStack(alignment: .leading, spacing: 5) {
                        option("Limit to 1080p", "leaf", isOn: Binding(
                            get: { FeatureGate.recordingLimitToHD(userWantsHDLimit: browser.limitToHD, tier: studio.entitlements.tier) },
                            set: { enabled in
                                if !enabled && !studio.entitlements.request(.fourK) { return }
                                browser.limitToHD = enabled
                            }
                        ))
                            .help("Reduce the number of pixels captured on large displays. Keep the source aspect ratio and 30 fps limit.")
                        Text(resolutionHint)
                            .font(.system(size: 11.5)).foregroundStyle(Color.glideMuted)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        option("Auto zoom", "cursorarrow.motionlines", isOn: $browser.trackCursor)
                        Text("Save cursor positions and clicks for editing")
                            .font(.system(size: 11.5)).foregroundStyle(Color.glideMuted)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 18)
            }
            .scrollBounceBehavior(.basedOnSize)
            footer
        }
    }

    private var resolutionHint: String {
        guard let source = browser.selection else {
            return browser.limitToHD ? "Reduce recording load on large screens" : "Record at source resolution up to 4K"
        }
        let size = CaptureSettings.pixelSize(for: source.filter, limitToHD: browser.limitToHD)
        return "Record at \(Int(size.width)) × \(Int(size.height)) · up to 30 fps"
    }

    @ViewBuilder private var cameraControls: some View {
        @Bindable var inputs = inputs
        if !devices.cameraAvailable {
            warning("Camera unavailable. Reconnect it or pick another camera.")
        } else if let problem = inputs.cameraProblem {
            warning(problem)
            Button("Retry camera") {
                Task { await inputs.previewCamera(id: inputs.cameraSelection(for: browser)) }
            }.buttonStyle(.plain).foregroundStyle(Color.glideMint)
        } else if inputs.previewID == devices.resolvedCameraID {
            let scoped = browser.selection?.isSystemPick == true && browser.selection?.kind == .display
            let mask = RoundedRectangle(cornerRadius: inputs.shape.cornerRadius(forHeight: 84))
            CameraPreview(preview: inputs.camera.previewLayer, shape: inputs.shape)
                .frame(width: 84 * inputs.shape.aspectRatio, height: 84)
                .background(.black).clipShape(mask)
                .overlay { mask.strokeBorder(.white.opacity(0.85), lineWidth: 2) }
                .frame(maxWidth: .infinity)
            CameraShapePicker(selection: $inputs.shape)
            Picker("Camera size", selection: $inputs.diameter) {
                Text("Small").tag(0.18)
                Text("Medium").tag(0.24)
                Text("Large").tag(0.32)
            }.pickerStyle(.segmented).labelsHidden()
            if scoped {
                Picker("Camera placement", selection: $inputs.scopedCameraMode) {
                    Text("Live on screen").tag(ScopedCameraMode.live)
                    Text("Edit later").tag(ScopedCameraMode.editable)
                }.pickerStyle(.segmented).labelsHidden()
            }
            Text(!scoped ? "Drag the camera during recording or in the editor. Your final position applies to the whole clip."
                 : inputs.scopedCameraMode == .live
                    ? "Drag during recording. The camera becomes part of the screen, zooms with it and can’t be moved later."
                    : "The camera stays hidden while recording. Drag, resize or hide it in the editor.")
                .font(.caption).foregroundStyle(Color.glideMuted).fixedSize(horizontal: false, vertical: true)
        } else {
            HStack {
                ProgressView().controlSize(.small)
                Text("Starting preview…").foregroundStyle(Color.glideMuted)
            }
        }
    }

    private var footer: some View {
        @Bindable var studio = studio
        return VStack(spacing: 12) {
            Hairline()
            HStack {
                Label("Auto-stop", systemImage: "timer")
                Spacer()
                Picker("Auto-stop", selection: $studio.recordingLimit) {
                    ForEach(RecordingLimit.allCases, id: \.self) { limit in
                        Text(limit.label).tag(limit)
                    }
                }
                .labelsHidden().fixedSize()
                .help("Stop and save this take automatically. Resets after recording.")
            }
            Button {
                do {
                    try RecordingFiles.prepareDirectory(at: RecordingFiles.folder)
                    NSWorkspace.shared.open(RecordingFiles.folder)
                } catch { studio.message = error.localizedDescription }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                    Text("Save to").foregroundStyle(Color.glideMuted)
                    Text("Movies / Glidecut")
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(RecordingFiles.folder.path)
            VStack(spacing: 9) {
                Button(action: studio.start) {
                    HStack(spacing: 9) {
                        Circle().fill(Color.glideRed).frame(width: 12, height: 12)
                        Text("Start recording")
                    }
                }
                .buttonStyle(ActionStyle(fill: .glideMint, height: 44, expand: true))
                .disabled(!studio.canRecord)
                Text(studio.recordingLimit == .off
                     ? "Use Stop in the menu bar to finish."
                     : "Saves after \(studio.recordingLimit.label) or when you click Stop.")
                    .font(.system(size: 11.5)).foregroundStyle(Color.glideMuted)
            }
        }.padding(.horizontal, 22).padding(.bottom, 18)
    }

    private func option(_ title: String, _ icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 16)).frame(width: 21)
                    .foregroundStyle(isOn.wrappedValue ? Color.glideMint : Color.glideMuted)
                Text(title).font(.system(size: 14, weight: .medium))
                Spacer()
            }
        }.toggleStyle(.switch).controlSize(.small).accessibilityLabel(title)
    }

    private func pendingAccess(_ input: String, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).frame(width: 21).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(input).font(.system(size: 14, weight: .medium))
                Text("Waiting for macOS permission…")
                    .font(.caption).foregroundStyle(Color.glideMuted)
            }
            Spacer(minLength: 0)
            Button("Cancel", action: cancel)
                .buttonStyle(.borderless)
                .accessibilityLabel("Cancel \(input.lowercased()) request")
                .help("Stop waiting in Glidecut. The macOS permission dialog may stay open.")
        }
    }

    private func deviceMenu(_ name: String, _ devices: [InputDevice],
                            selection: Binding<String?>, resolvedID: String?) -> some View {
        let device = devices.first { $0.id == resolvedID }
        let title = selection.wrappedValue == nil ? device.map { "Default · " + $0.name } ?? "System default"
            : device?.name ?? "Unavailable device"
        return Menu {
            Picker(name, selection: selection) {
                Text("System default").tag(String?.none)
                if let selected = selection.wrappedValue, device == nil {
                    Text("Unavailable device").tag(Optional(selected)).disabled(true)
                }
                if !devices.isEmpty { Divider() }
                ForEach(devices) { device in
                    Text(device.name).tag(Optional(device.id))
                }
            }.labelsHidden().pickerStyle(.inline)
        } label: {
            HStack(spacing: 10) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
                    .foregroundStyle(Color.glideMuted)
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 10).frame(height: 30)
            .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.hairline) }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .accessibilityLabel("\(name) input").accessibilityValue(title).help(title)
    }

    private func settings(_ name: String, _ open: @escaping () -> Void) -> some View {
        Button("Review \(name) access in Settings ↗", action: open)
            .buttonStyle(.plain).foregroundStyle(Color.glideMint).font(.callout)
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }
}

struct InputMeter: View {
    let inputs: LiveInputs
    let channel: AudioChannel
    let enabled: Bool

    var body: some View {
        SoundLevelBar(reading: inputs.levels.reading(channel), enabled: enabled)
            .accessibilityLabel(channel == .microphone ? "Microphone level" : "System audio level")
    }
}

struct CameraShapePicker: View {
    @Binding var selection: CameraShape

    var body: some View {
        Picker("Camera shape", selection: $selection) {
            ForEach(CameraShape.allCases, id: \.self) { shape in
                Text(shape.title).tag(shape)
            }
        }
        .pickerStyle(.segmented).labelsHidden()
        .help("Choose the shape of the camera overlay")
    }
}
