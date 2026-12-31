import AVFoundation
import SwiftUI

/// Draw only measured levels. A quiet buffer is distinct from a missing stream.
struct SoundLevelBar: View {
    let reading: MeterReading
    let enabled: Bool
    @State private var hasReceived = false

    private var active: Bool { enabled && reading.receiving }
    private var level: Double { active ? min(1, max(0, reading.level)) : 0 }
    private var peak: Double { active ? min(1, max(level, reading.peak)) : 0 }

    private var status: String {
        guard enabled else { return "Off" }
        guard active else { return hasReceived ? "No data" : "Waiting" }
        guard level > 0, reading.decibels.isFinite else { return "Silent" }
        return "\(Int(reading.decibels.rounded())) dB"
    }

    var body: some View {
        HStack(spacing: 7) {
            Canvas { context, size in
                let count = max(1, min(40, Int(size.width / 6)))
                let stride = size.width / CGFloat(count)
                let lit = Int(ceil(level * Double(count)))
                let peakIndex = Int(ceil(peak * Double(count))) - 1
                for index in 0..<count {
                    let rect = CGRect(x: CGFloat(index) * stride, y: 0,
                                      width: max(0, stride - 2), height: size.height)
                    let fill: Color
                    if index == peakIndex {
                        fill = color(at: peak)
                    } else if index < lit {
                        fill = color(at: Double(index) / Double(count)).opacity(0.9)
                    } else {
                        fill = .white.opacity(enabled ? 0.14 : 0.07)
                    }
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(fill))
                }
            }
            .frame(height: 8)
            Text(status)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(level > 0 ? color(at: level) : Color.glideMuted)
                .frame(width: 50, alignment: .trailing)
        }
        .frame(height: 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Audio level")
        .accessibilityValue(status)
        .accessibilityAddTraits(.updatesFrequently)
        .help("Level in dBFS. The bright segment marks the recent peak.")
        .onChange(of: active, initial: true) { _, value in
            if value { hasReceived = true }
        }
        .onChange(of: enabled) { _, value in
            if !value { hasReceived = false }
        }
    }

    private func color(at fraction: Double) -> Color {
        if fraction >= 0.95 { return .glideRed } // Above −3 dBFS
        if fraction >= 0.80 { return Color(red: 1, green: 0.75, blue: 0.32) } // Above −12 dBFS
        return .glideMint
    }
}

/// Mask the native layer too, since AppKit can composite it separately from SwiftUI.
/// The floating panel can take over before SwiftUI dismantles the setup
/// view. Removing the old host must leave the new one and its session alone.
final class PreviewSurface: NSView {
    private weak var preview: AVCaptureVideoPreviewLayer?
    var shape: CameraShape = .circle {
        didSet { if shape != oldValue { needsLayout = true } }
    }

    func show(_ layer: AVCaptureVideoPreviewLayer) {
        detach()
        wantsLayer = true
        self.layer?.masksToBounds = true
        preview = layer
        layer.removeFromSuperlayer()
        self.layer?.addSublayer(layer)
        needsLayout = true
    }

    func detach() {
        if let preview, let layer, preview.superlayer === layer {
            preview.removeFromSuperlayer()
        }
        preview = nil
    }

    override func layout() {
        super.layout()
        guard let preview, let layer, preview.superlayer === layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.cornerRadius = shape.cornerRadius(forHeight: min(bounds.width, bounds.height))
        preview.frame = bounds
        CATransaction.commit()
    }
}

struct CameraPreview: NSViewRepresentable {
    let preview: AVCaptureVideoPreviewLayer
    var shape: CameraShape = .circle

    func makeNSView(context: Context) -> PreviewSurface {
        let view = PreviewSurface()
        view.shape = shape
        view.show(preview)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel("Camera preview")
        return view
    }

    func updateNSView(_ view: PreviewSurface, context: Context) { view.shape = shape }

    static func dismantleNSView(_ view: PreviewSurface, coordinator: ()) {
        view.detach()
    }
}
