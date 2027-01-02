import AppKit
import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    @Bindable var movie: MovieEditor

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 15) {
                    preview
                    transport
                }
                .padding(20)
                Rectangle().fill(Color.hairline).frame(width: 1)
                ScrollView {
                    inspector.padding(19)
                }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(width: 264)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Color.glidePanel)
            }
            Hairline()
            timeline
        }
        .disabled(movie.exporting)
        .overlay { if movie.exporting { exportProgress } }
    }

    private var preview: some View {
        Color.black.overlay {
            PlayerSurface(player: movie.playback.player).allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture { if !movie.updating { movie.playback.toggle() } }
        .overlay {
            if let camera = movie.camera, movie.showCamera, !movie.exporting {
                GeometryReader { proxy in
                    // Match AVPlayerView's resizeAspect, excluding any black bars.
                    let video = AVMakeRect(aspectRatio: movie.info.size,
                                           insideRect: CGRect(origin: .zero, size: proxy.size))
                    if video.width > 0, video.height > 0 {
                        CameraPlacement(movie: movie, camera: camera, size: video.size)
                            .position(x: video.midX, y: video.midY)
                            .allowsHitTesting(!movie.updating)
                    }
                }
            }
            if movie.updating { ProgressView() }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var transport: some View {
        ZStack {
            HStack(spacing: 20) {
                Button { movie.playback.seek(movie.trim.start) } label: {
                    Label("Go to start", systemImage: "backward.end.fill")
                }
                Button(action: movie.playback.toggle) {
                    Label(movie.playback.playing ? "Pause" : "Play",
                          systemImage: movie.playback.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 18)).frame(width: 30, height: 30)
                }.keyboardShortcut(.space, modifiers: [])
                Button { movie.playback.seek(movie.trim.end) } label: {
                    Label("Go to end", systemImage: "forward.end.fill")
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 14))
            .disabled(movie.updating)
            HStack {
                Text(Timecode.string(movie.playback.time, precise: true))
                Text("/ " + Timecode.string(movie.info.duration)).foregroundStyle(Color.glideMuted)
                Spacer()
                Label(movie.info.hasAudio ? "Audio" : "Silent", systemImage: movie.info.hasAudio ? "speaker.wave.2" : "speaker.slash")
                    .font(.system(size: 12)).foregroundStyle(Color.glideMuted)
            }.font(.system(size: 12, weight: .medium, design: .monospaced))
            .allowsHitTesting(false)
        }
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 13) {
            Eyebrow("Motion")
            Toggle(isOn: Binding(
                get: { movie.enabled },
                set: { movie.setZoom(enabled: $0, amount: movie.zoom) }
            )) {
                HStack {
                    Label("Auto zoom", systemImage: "cursorarrow.motionlines").font(.headline)
                    Spacer()
                }
            }
            .toggleStyle(.switch).controlSize(.small).disabled(!movie.hasFocus || movie.updating)
            if movie.hasFocus {
                Picker("Zoom amount", selection: Binding(
                    get: { movie.zoom },
                    set: { amount in
                        if amount != FeatureGate.freeZoom && FeatureGate.requiresPaywall(.adjustableZoom, tier: movie.accessTier) {
                            movie.onProFeature?(.adjustableZoom)
                            return
                        }
                        movie.setZoom(enabled: true, amount: amount)
                    }
                )) {
                    ForEach(FeatureGate.allowedZoomAmounts(for: movie.accessTier), id: \.self) { value in
                        Text(String(format: "%.1f×", value)).tag(value)
                    }
                }.pickerStyle(.segmented).labelsHidden().disabled(!movie.enabled || movie.updating)
                if FeatureGate.requiresPaywall(.adjustableZoom, tier: movie.accessTier) {
                    Text("Free zoom is 1.8×. Other amounts are part of Pro.")
                        .font(.caption).foregroundStyle(Color.glideMuted)
                }
            }
            if movie.camera == nil || !movie.hasFocus {
                Text(zoomDescription)
                    .font(.callout).foregroundStyle(Color.glideMuted)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            if let camera = movie.camera {
                Hairline()
                if movie.accessTier.allows(.camera) || !BuildChannel.current.isOfficial {
                    cameraControls(camera)
                        .disabled(movie.updating)
                } else {
                    Text("This recording includes a camera take. Showing and editing the presenter overlay is part of Pro. The original files stay unchanged.")
                        .font(.caption).foregroundStyle(Color.glideMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if movie.info.hasAudio {
                Hairline()
                if movie.accessTier.allows(.manualAudioSync) || !BuildChannel.current.isOfficial {
                    audioTiming.disabled(movie.updating)
                } else {
                    Text("Audio stays at the default sync. Manual adjustment is part of Pro.")
                        .font(.caption).foregroundStyle(Color.glideMuted)
                }
            }
            Hairline()
            Eyebrow("Output")
            VStack(spacing: 10) {
                field("Format", "MP4  ·  H.264")
                field("Frame size", "\(Int(movie.info.size.width)) × \(Int(movie.info.size.height))")
                field("Duration", Timecode.string(movie.trim.duration, precise: true))
            }
            Hairline()
            projectActions
            Hairline()
            if let saved = movie.exported {
                Button { NSWorkspace.shared.activateFileViewerSelecting([saved]) } label: {
                    Label("Show export in Finder", systemImage: "checkmark.circle.fill")
                }.buttonStyle(ActionStyle(expand: true)).foregroundStyle(Color.glideMint)
            } else {
                Button { NSWorkspace.shared.activateFileViewerSelecting([movie.url]) } label: {
                    Label("Show original in Finder", systemImage: "folder")
                }.buttonStyle(.plain).foregroundStyle(Color.glideMuted)
            }
        }
    }

    private var audioTiming: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Eyebrow("Audio sync")
                Spacer()
                Button("Reset") { movie.setAudioOffset(0) }
                    .buttonStyle(.borderless).font(.caption)
                    .disabled(movie.audioOffsetMS == 0)
                    .accessibilityLabel("Reset audio sync")
            }
            HStack(spacing: 8) {
                Button("Earlier") { movie.setAudioOffset(movie.audioOffsetMS - 33) }
                    .disabled(movie.audioOffsetMS <= -500)
                    .help("Play all audio 33 milliseconds earlier")
                Spacer(minLength: 0)
                Text(movie.audioOffsetMS == 0 ? "0 ms" : String(format: "%+d ms", movie.audioOffsetMS))
                    .monospacedDigit().font(.system(size: 12, weight: .medium))
                Stepper("Audio offset in milliseconds", value: Binding(
                    get: { movie.audioOffsetMS }, set: { movie.setAudioOffset($0) }
                ), in: -500...500).labelsHidden().controlSize(.small)
                Spacer(minLength: 0)
                Button("Later") { movie.setAudioOffset(movie.audioOffsetMS + 33) }
                    .disabled(movie.audioOffsetMS >= 500)
                    .help("Play all audio 33 milliseconds later")
            }
            .controlSize(.small)
            Text("Shift all sound by 33 ms, or fine-tune by 1 ms with the arrows.")
                .font(.caption).foregroundStyle(Color.glideMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func cameraControls(_ camera: CameraOverlay) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { movie.showCamera }, set: { movie.setCamera(visible: $0) })) {
                HStack {
                    Label("Camera overlay", systemImage: "video")
                        .font(.headline)
                    Spacer()
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            .accessibilityLabel("Camera overlay")
            .help("Show the camera in preview and export")
            if movie.showCamera {
                CameraShapePicker(selection: Binding(
                    get: { camera.shape }, set: { movie.setCamera(visible: true, shape: $0) }
                ))
                Picker("Overlay size", selection: Binding(
                    get: { camera.diameter }, set: { movie.setCamera(visible: true, diameter: $0) }
                )) {
                    Text("Small").tag(0.18)
                    Text("Medium").tag(0.24)
                    Text("Large").tag(0.32)
                }.pickerStyle(.segmented).labelsHidden()
                Text("Drag the camera in the preview to move it.")
                    .font(.caption).foregroundStyle(Color.glideMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var projectActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Project")
            Button("Save project") {
                if FeatureGate.requiresPaywall(.savedProjects, tier: movie.accessTier) {
                    movie.onProFeature?(.savedProjects)
                    return
                }
                saveProject()
            }
            Button("Save style template") {
                if FeatureGate.requiresPaywall(.styleTemplates, tier: movie.accessTier) {
                    movie.onProFeature?(.styleTemplates)
                    return
                }
                saveTemplate()
            }
            Button("Batch export") {
                if FeatureGate.requiresPaywall(.batchExport, tier: movie.accessTier) {
                    movie.onProFeature?(.batchExport)
                    return
                }
                movie.saveAs()
            }
        }
    }

    private func saveProject() {
        do {
            let bookmark = try ProjectFile.bookmark(for: movie.url)
            let project = GlideProject(
                version: GlideProject.currentVersion,
                movieBookmark: bookmark,
                movieName: movie.url.lastPathComponent,
                trimStart: movie.trim.start,
                trimEnd: movie.trim.end,
                zoomEnabled: movie.enabled,
                zoomAmount: movie.zoom,
                showCamera: movie.showCamera,
                cameraShape: movie.camera?.shape.rawValue,
                cameraDiameter: movie.camera?.diameter,
                cameraX: movie.camera?.position?.x,
                cameraY: movie.camera?.position?.y,
                audioOffsetMS: movie.audioOffsetMS
            )
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = movie.url.deletingPathExtension().lastPathComponent + ".glidecut.json"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try ProjectFile.save(project, to: url)
        } catch {
            movie.onError?(error)
        }
    }

    private func saveTemplate() {
        do {
            try StyleTemplateStore.save(StyleTemplate(
                id: UUID(),
                name: "Template \(StyleTemplateStore.loadAll().count + 1)",
                zoomEnabled: movie.enabled,
                zoomAmount: movie.zoom,
                cameraShape: movie.camera?.shape.rawValue ?? CameraShape.circle.rawValue,
                cameraDiameter: movie.camera?.diameter ?? 0.24,
                showCamera: movie.showCamera
            ))
        } catch {
            movie.onError?(error)
        }
    }

    private var zoomDescription: String {
        if !movie.hasFocus {
            return movie.samples.isEmpty
                ? "No cursor data for this movie. Record with Auto zoom on to enable this effect."
                : "No clicks or focused pauses were detected in this recording."
        }
        return movie.enabled
            ? "The view follows your cursor and zooms in on clicks and pauses."
            : "The full frame stays visible throughout the video."
    }

    private func field(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).foregroundStyle(Color.glideMuted)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.system(size: 12))
    }

    private var clickNavigation: some View {
        let track = movie.clicks
        let count = track.count(in: movie.trim)
        let time = movie.playback.time
        let back = track.previous(before: time, in: movie.trim)
        let forward = track.next(after: time, in: movie.trim)
        return HStack(spacing: 8) {
            Button {
                if let back { movie.playback.seek(back) }
            } label: {
                Label("Previous click", systemImage: "chevron.left").frame(width: 22, height: 22)
            }.disabled(back == nil).help("Jump to the previous click in this trim")
            Circle().fill(Color.glideMint).frame(width: 6, height: 6)
            Text(count == 1 ? "1 click" : "\(count) clicks")
                .monospacedDigit().help("Recorded clicks in this trim. Nearby marks share a dot.")
            Button {
                if let forward { movie.playback.seek(forward) }
            } label: {
                Label("Next click", systemImage: "chevron.right").frame(width: 22, height: 22)
            }.disabled(forward == nil).help("Jump to the next click in this trim")
        }
        .disabled(movie.updating)
        .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 12, weight: .medium))
    }

    private var timeline: some View {
        VStack(spacing: 13) {
            HStack(spacing: 10) {
                Label("Trim", systemImage: "scissors").font(.headline)
                Text("\(Timecode.string(movie.trim.start, precise: true)) – \(Timecode.string(movie.trim.end, precise: true))")
                    .foregroundStyle(Color.glideMuted)
                    .font(.system(size: 12, design: .monospaced))
                Spacer()
                if !movie.samples.isEmpty {
                    clickNavigation
                    Rectangle().fill(Color.hairline).frame(width: 1, height: 14)
                }
                Button("Reset trim", action: movie.resetTrim)
                    .buttonStyle(.plain).foregroundStyle(Color.glideMint)
                    .disabled(movie.trim == TrimRange(start: 0, end: movie.info.duration))
            }
            TrimTimeline(url: movie.url, duration: movie.info.duration, clicks: movie.clicks,
                         trim: $movie.trim, playhead: movie.playback.time, onSeek: movie.playback.seek)
        }
        .padding(.horizontal, 24).padding(.vertical, 19)
    }

    private var exportProgress: some View {
        ZStack {
            Color.black.opacity(0.5)
            VStack(spacing: 16) {
                HStack {
                    Text("Exporting MP4").font(.headline)
                    Spacer()
                    Text(movie.progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                }
                ProgressView(value: movie.progress)
                Button("Cancel export", action: movie.cancelExport).buttonStyle(ActionStyle())
            }.frame(width: 280).padding(24)
                .background(Color.glidePanel, in: RoundedRectangle(cornerRadius: 15))
                .shadow(radius: 24)
        }
    }
}

/// The player already contains the composited camera. While dragging, place
/// two still frames over it so only the camera moves and no second copy remains.
private struct CameraPlacement: View {
    let movie: MovieEditor
    let camera: CameraOverlay
    let size: CGSize
    @GestureState private var translation: CGSize? = nil
    @State private var hovering = false
    @FocusState private var focused: Bool
    @State private var still: Still?

    private var current: CameraPosition { camera.position ?? CameraPosition(corner: camera.corner) }
    private var dragging: Bool { translation != nil }

    var body: some View {
        let target = translation.map(destination) ?? current
        let rect = CameraOverlay.layout(in: size, shape: camera.shape, diameter: camera.diameter, position: target)
        ZStack(alignment: .topLeading) {
            if dragging, let still {
                let zoom = still.zoom
                Image(decorative: still.screen, scale: 1).resizable()
                    .frame(width: size.width * zoom.scale, height: size.height * zoom.scale)
                    .position(x: size.width * (0.5 + (0.5 - zoom.centerX) * zoom.scale),
                              y: size.height * (0.5 + (0.5 - zoom.centerY) * zoom.scale))
                    .allowsHitTesting(false)
            }
            handle(in: rect)
                .position(x: rect.midX, y: rect.midY)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .task(id: dragging) {
            still = nil
            guard dragging else { return }
            let time = movie.playback.time
            let seconds = time == movie.trim.end ? max(movie.trim.start, time - 1 / 600) : time
            guard seconds + camera.offset >= 0 else { return }
            let zoom = movie.zoomFrame(at: seconds)
            // Decode once per drag. If a track has no frame here, the outlined
            // handle remains usable over the original paused player.
            do {
                async let screen = Self.frame(movie.url, at: seconds, limit: 1440)
                async let portrait = Self.frame(camera.url, at: seconds + camera.offset, limit: 512)
                let result = try await Still(screen: screen, camera: portrait, zoom: zoom)
                if !Task.isCancelled { still = result }
            } catch { return }
        }
    }

    private func handle(in rect: CGRect) -> some View {
        let shape = RoundedRectangle(cornerRadius: camera.shape.cornerRadius(forHeight: rect.height))
        return Color.clear
            .frame(width: rect.width, height: rect.height)
            .overlay {
                if dragging, let still {
                    Image(decorative: still.camera, scale: 1).resizable().scaledToFill()
                } else if dragging {
                    Color.glideMint.opacity(0.2)
                }
            }
            .clipShape(shape)
            .overlay {
                if dragging || hovering || focused {
                    shape.strokeBorder(Color.glideMint, lineWidth: 2)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                    if dragging ? still == nil : hovering {
                        Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(7).background(.black.opacity(0.6), in: Circle())
                    }
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
            .focusable().focused($focused).focusEffectDisabled()
            .onTapGesture { focused = true }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .updating($translation) { event, value, _ in value = event.translation }
                .onChanged { _ in
                    if movie.playback.playing { movie.playback.pause() }
                }
                .onEnded { commit(destination($0.translation)) })
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
                let step = key.modifiers.contains(.shift) ? 0.05 : 0.01
                switch key.key {
                case .leftArrow: nudge(-step, 0)
                case .rightArrow: nudge(step, 0)
                case .upArrow: nudge(0, -step)
                case .downArrow: nudge(0, step)
                default: return .ignored
                }
                return .handled
            }
            .help("Drag to move the camera, or click and use the arrow keys. Hold Shift for larger steps.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Camera position")
            .accessibilityValue("Horizontal \(current.x.formatted(.percent)), vertical \(current.y.formatted(.percent))")
            .accessibilityAction(named: "Move left") { nudge(-0.05, 0) }
            .accessibilityAction(named: "Move right") { nudge(0.05, 0) }
            .accessibilityAction(named: "Move up") { nudge(0, -0.05) }
            .accessibilityAction(named: "Move down") { nudge(0, 0.05) }
    }

    private func destination(_ delta: CGSize) -> CameraPosition {
        let start = camera.layout(in: size)
        let center = CGPoint(x: start.midX + delta.width, y: start.midY + delta.height)
        return CameraPosition.from(center: center, in: size, shape: camera.shape, diameter: camera.diameter)
    }

    private func nudge(_ dx: Double, _ dy: Double) {
        commit(CameraPosition(x: min(1, max(0, current.x + dx)), y: min(1, max(0, current.y + dy))))
    }

    private func commit(_ target: CameraPosition) {
        guard !movie.updating, target != current else { return }
        movie.setCamera(visible: true, position: target)
    }

    private struct Still {
        let screen: CGImage
        let camera: CGImage
        let zoom: ZoomFrame
    }

    private static func frame(_ url: URL, at seconds: Double, limit: CGFloat) async throws -> CGImage {
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: limit, height: limit)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let cancel: @MainActor @Sendable () -> Void = { generator.cancelAllCGImageGeneration() }
        return try await withTaskCancellationHandler {
            try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60_000)).image
        } onCancel: {
            Task { @MainActor in cancel() }
        }
    }
}

/// Own the transport in SwiftUI so native player controls cannot seek outside the trim.
private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}
