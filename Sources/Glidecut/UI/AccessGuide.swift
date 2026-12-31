import SwiftUI

struct AccessGuide: View {
    let studio: Studio
    private var browser: SourceBrowser { studio.browser }
    private var reopened: Bool { ProcessInfo.processInfo.arguments.contains("--glidecut-reopened") }
    private var setup: Bool { browser.requested || reopened }

    private var explanation: String {
        if reopened {
            return "Glidecut reopened. Check this copy in System Settings, then use Check again to refresh without another permission request."
        }
        if browser.requested {
            return "Turn on Glidecut in Screen & System Audio Recording, then check again. If macOS asks you to restart, you can do it here."
        }
        if #available(macOS 15.2, *) {
            return "Choose your entire screen to switch between apps, or select one window for this take."
        }
        return "Allow screen access to preview and record the display or window you choose."
    }

    var body: some View {
        VStack(spacing: 0) {
            illustration
                .frame(maxWidth: 320, maxHeight: 178)
                .padding(.bottom, 23)
                .accessibilityHidden(true)

            Text(setup ? "Check screen access" : "Choose what to record")
                .font(.system(size: 21, weight: .semibold))
                .tracking(-0.35)
            Text(explanation)
                .foregroundStyle(Color.glideMuted)
                .font(.system(size: 14)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
                .padding(.top, 9)
                .padding(.bottom, 19)
            HStack(spacing: 11) {
                if #available(macOS 15.2, *) {
                    Button { studio.chooseSystemSource(.display) } label: {
                        Label("Entire screen", systemImage: "display")
                    }.buttonStyle(ActionStyle(fill: .glideMint, height: 38))
                    Button { studio.chooseSystemSource(.window) } label: {
                        Label("Choose window", systemImage: "macwindow")
                    }.buttonStyle(ActionStyle(height: 38))
                }
            }
            HStack(spacing: 16) {
                if !browser.requested {
                    Button { Task { await studio.refreshSources(request: true) } } label: {
                        Label("Allow screen access", systemImage: "lock.open")
                    }
                    .disabled(browser.requestingScreen)
                }
                Button("System Settings", action: CaptureSources.openScreenSettings)
                Button(studio.restarting ? "Restarting…" : "Restart Glidecut", action: studio.restart)
                    .disabled(!studio.canRestart)
                    .help("Quit and reopen this exact copy. Turns off preview devices.")
            }
            .buttonStyle(.link)
            .font(.system(size: 12))
            .padding(.top, 16)
            if setup {
                HStack(spacing: 16) {
                    Button("Check again") { Task { await studio.refreshSources() } }
                    Button("Show this build in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }
                .font(.system(size: 12))
                .buttonStyle(.link)
                .padding(.top, 9)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 22)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Canvas { context, size in
                var dots = Path()
                for row in stride(from: 8.0, to: size.height, by: 17) {
                    for col in stride(from: 8.0, to: size.width, by: 17) {
                        dots.addEllipse(in: CGRect(x: col, y: row, width: 1.6, height: 1.6))
                    }
                }
                context.fill(dots, with: .color(.white.opacity(0.12)))
            }.mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
        }
        .background(Color.glidePanel.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Color.hairline) }
    }

    private var illustration: some View {
        Color.clear.aspectRatio(16/9, contentMode: .fit)
            .overlay {
                if let image = NSImage(named: "Coast") {
                    Image(nsImage: image).resizable().scaledToFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.22))
                GeometryReader { proxy in
                    let w = proxy.size.width, h = proxy.size.height
                    let focus = CGRect(x: w * 0.47, y: h * 0.17, width: w * 0.32, height: h * 0.52)
                    Path { path in
                        for x in [focus.minX, focus.maxX] {
                            for y in [focus.minY, focus.maxY] {
                                path.move(to: CGPoint(x: x + (x == focus.minX ? 15 : -15), y: y))
                                path.addLine(to: CGPoint(x: x, y: y))
                                path.addLine(to: CGPoint(x: x, y: y + (y == focus.minY ? 15 : -15)))
                            }
                        }
                    }.stroke(.white, style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 36, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 3, y: 2)
                        .position(x: focus.maxX - 13, y: focus.maxY - 2)
                }
            }
            .padding(6)
            .background(Color(red: 0.17, green: 0.18, blue: 0.22), in: RoundedRectangle(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Color.white.opacity(0.17)) }
            .shadow(color: .black.opacity(0.38), radius: 15, y: 9)
    }
}
