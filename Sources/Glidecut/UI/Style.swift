import SwiftUI

extension Color {
    static let glideMint = Color(red: 0.431, green: 0.949, blue: 0.780)
    static let glideCanvas = Color(red: 0.071, green: 0.078, blue: 0.094)
    static let glidePanel = Color(red: 0.110, green: 0.122, blue: 0.145)
    static let glideMuted = Color(red: 0.635, green: 0.659, blue: 0.706)
    static let glideRed = Color(red: 1, green: 0.365, blue: 0.395)
    static let hairline = Color.white.opacity(0.095)
}

struct ActionStyle: ButtonStyle {
    var fill: Color? = nil
    var height: CGFloat = 34
    var expand = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Action(configuration: configuration, fill: fill, height: height, expand: expand)
            .opacity(enabled ? 1 : 0.43)
    }

    private struct Action: View {
        let configuration: ButtonStyle.Configuration
        let fill: Color?
        let height: CGFloat
        let expand: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: height > 38 ? 14 : 13, weight: .semibold))
                .foregroundStyle(fill == nil ? Color.primary : Color.glideCanvas)
                .lineLimit(1)
                .padding(.horizontal, height > 38 ? 18 : 13)
                .frame(maxWidth: expand ? .infinity : nil)
                .frame(height: height)
                .background(fill ?? Color.white.opacity(hovering ? 0.13 : 0.07),
                            in: RoundedRectangle(cornerRadius: height * 0.24))
                .overlay {
                    RoundedRectangle(cornerRadius: height * 0.24)
                        .strokeBorder(Color.white.opacity(hovering ? 0.19 : 0.075))
                }
                .brightness(configuration.isPressed ? -0.10 : hovering && fill != nil ? 0.06 : 0)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

struct Eyebrow: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .bold))
            .tracking(1.3).foregroundStyle(Color.glideMuted)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Color.hairline).frame(height: 1)
    }
}

struct Brand: View {
    var body: some View {
        HStack(spacing: 8) {
            if let mark = NSImage(named: "GlidecutMark") {
                Image(nsImage: mark).resizable().frame(width: 25, height: 25)
            }
            Text("Glidecut").font(.system(size: 18, weight: .bold, design: .rounded))
                .tracking(-0.45)
        }
    }
}
