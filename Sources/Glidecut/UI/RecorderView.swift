import SwiftUI

struct RecorderView: View {
    let studio: Studio
    @State private var acceptingMovie = false

    var body: some View {
        HStack(spacing: 0) {
            SourcePicker(studio: studio, browser: studio.browser)
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Rectangle().fill(Color.hairline).frame(width: 1)
            RecordingOptions(studio: studio)
                .frame(width: 328)
                .background(Color.glidePanel)
        }
        .onAppear { studio.inputs.devices.refresh() }
        .task(id: studio.inputs.audioSelection(for: studio.browser)) {
            guard studio.phase == .ready, studio.editor == nil else { return }
            await studio.inputs.previewAudio(for: studio.browser)
        }
        .task(id: studio.inputs.cameraSelection(for: studio.browser)) {
            guard studio.phase == .ready, studio.editor == nil else { return }
            await studio.inputs.previewCamera(id: studio.inputs.cameraSelection(for: studio.browser))
        }
        .overlay {
            if acceptingMovie {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.glideMint, lineWidth: 2).padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.isFileURL,
                  ["mov", "mp4"].contains(url.pathExtension.lowercased()) else { return false }
            studio.open(url)
            return true
        } isTargeted: { acceptingMovie = $0 }
    }
}

private struct SourcePicker: View {
    let studio: Studio
    @Bindable var browser: SourceBrowser

    var body: some View {
        VStack(alignment: .leading, spacing: 23) {
            HStack(spacing: 12) {
                Text("Capture source").font(.system(size: 22, weight: .semibold)).tracking(-0.45)
                Spacer()
                if browser.systemSource != nil {
                    Button("Clear selection") {
                        studio.clearSystemSource()
                        Task { await studio.refreshSources() }
                    }.buttonStyle(.borderless)
                } else if browser.authorized {
                    Picker("Source", selection: $browser.kind) {
                        Text("Entire screen").tag(CaptureKind.display)
                        Text("Windows").tag(CaptureKind.window)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 204)
                    Button { Task { await studio.refreshSources() } } label: {
                        Label("Refresh sources", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                            .frame(width: 26, height: 26).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Refresh sources and previews")
                }
            }.disabled(browser.loading)

            Group {
                if let kind = studio.pickingKind {
                    VStack(spacing: 16) {
                        ProgressView()
                        Text(kind == .display
                             ? "Select your entire screen in the macOS picker."
                             : "Select one window in the macOS picker.")
                        Button("Cancel", action: studio.cancelPicker)
                    }
                } else if let source = browser.systemSource {
                    VStack(spacing: 16) {
                        Image(systemName: source.kind == .display ? "display" : "macwindow")
                            .font(.system(size: 44)).foregroundStyle(Color.glideMint)
                        Text(source.title).font(.title2.weight(.semibold)).lineLimit(2)
                        Text(source.subtitle).foregroundStyle(Color.glideMuted)
                        Text(source.kind == .display
                             ? "This take includes everything visible on the display. Use Stop in the menu bar."
                             : "Only this window is selected for the next take.")
                            .foregroundStyle(Color.glideMuted).frame(maxWidth: 335)
                        if browser.systemAudio {
                            Text("Changing the source turns off system audio.")
                                .font(.callout).foregroundStyle(Color.glideMuted)
                        }
                        HStack {
                            Button("Entire screen") { studio.chooseSystemSource(.display) }
                            Button("Choose window") { studio.chooseSystemSource(.window) }
                        }
                        .buttonStyle(ActionStyle(height: 38))
                    }
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.glidePanel, in: RoundedRectangle(cornerRadius: 17))
                } else if browser.loading {
                    ProgressView()
                } else if !browser.authorized {
                    AccessGuide(studio: studio)
                } else if browser.visible.isEmpty {
                    ContentUnavailableView {
                        Label("No sources available", systemImage: "display")
                    } description: {
                        Text(browser.problem ?? "Make a window visible on this desktop or choose another source.")
                    } actions: {
                        Button("Refresh") { Task { await studio.refreshSources() } }
                        if #available(macOS 15.2, *) {
                            Button("Entire screen") { studio.chooseSystemSource(.display) }
                            Button("Choose window") { studio.chooseSystemSource(.window) }
                        }
                    }
                } else {
                    sourceGrid
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var sourceGrid: some View {
        let sources = browser.visible
        if sources.count == 1, let source = sources.first {
            card(source)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 226), spacing: 16)], spacing: 16) {
                    ForEach(sources) { source in card(source) }
                }.padding(2)
            }
        }
    }

    private func card(_ source: CaptureSource) -> some View {
        Button { browser.selectedID = source.id } label: {
            SourceCard(source: source, revision: browser.revision, selected: browser.selectedID == source.id)
        }.buttonStyle(.plain)
        .accessibilityLabel("\(source.title), \(source.subtitle)")
        .accessibilityAddTraits(browser.selectedID == source.id ? .isSelected : [])
    }
}

private struct SourceCard: View {
    let source: CaptureSource
    let revision: Int
    let selected: Bool
    @State private var preview: NSImage?
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            Color.black.opacity(0.32).aspectRatio(16/10, contentMode: .fit)
                .overlay {
                    if let preview {
                        Image(nsImage: preview).resizable().scaledToFit().padding(8)
                    } else if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Preview unavailable", systemImage: "display")
                            .foregroundStyle(Color.glideMuted)
                    }
                }
            HStack(spacing: 10) {
                if let icon = source.icon {
                    Image(nsImage: icon).resizable().frame(width: 25, height: 25)
                } else { Image(systemName: "display").font(.title3) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.title).fontWeight(.medium)
                    Text(source.subtitle).font(.caption).foregroundStyle(Color.glideMuted)
                }.lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? Color.glideMint : Color.glideMuted)
            }.padding(14)
        }
        .background(Color.glidePanel)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(selected ? Color.glideMint : Color.hairline, lineWidth: selected ? 2 : 1)
        }
        .task(id: "\(source.id)-\(revision)") {
            preview = nil
            loading = true
            let image = await CaptureSources.thumbnail(for: source)
            if !Task.isCancelled { preview = image; loading = false }
        }
    }
}
