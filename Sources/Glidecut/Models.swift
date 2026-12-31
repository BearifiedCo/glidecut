import Foundation

/// A position in the captured content, measured from its upper-left corner.
struct CursorSample: Codable, Equatable, Sendable {
    let time: Double
    let x: Double
    let y: Double
    let clicked: Bool
}

/// Absolute seconds in the original movie. Trims never modify the original.
struct TrimRange: Equatable, Sendable {
    var start: Double
    var end: Double

    var duration: Double { end - start }
}

enum CameraCorner: String, Codable, CaseIterable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight
}

enum CameraShape: String, Codable, CaseIterable, Sendable {
    case circle, square, rectangle

    var title: String {
        switch self {
        case .circle: return "Circle"
        case .square: return "Square"
        case .rectangle: return "Rectangle"
        }
    }

    var aspectRatio: Double { self == .rectangle ? 16.0 / 9.0 : 1 }

    func cornerRadius(forHeight height: CGFloat) -> CGFloat {
        height * (self == .circle ? 0.5 : 0.12)
    }
}

/// Fractions of the distance the frame can travel between the padded edges.
/// The origin is the top left, even when the compositor uses Core Image.
struct CameraPosition: Codable, Equatable, Sendable {
    let x: Double
    let y: Double

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(corner: CameraCorner) {
        x = corner == .topLeft || corner == .bottomLeft ? 0 : 1
        y = corner == .topLeft || corner == .topRight ? 0 : 1
    }

    static func from(center: CGPoint, in size: CGSize, shape: CameraShape, diameter: Double) -> CameraPosition {
        let layout = CameraLayout(in: size, shape: shape, diameter: diameter)
        return CameraPosition(
            x: CameraLayout.fraction(center.x - layout.first.midX, travel: layout.travel.width),
            y: CameraLayout.fraction(center.y - layout.first.midY, travel: layout.travel.height)
        )
    }
}

struct CameraOverlay: Equatable, Sendable {
    static let diameterRange = 0.05...0.90

    let url: URL
    /// Seconds to add to the screen timestamp to find the corresponding camera frame.
    let offset: Double
    var corner: CameraCorner = .bottomLeft
    /// Frame height relative to the shorter dimension of the screen.
    var diameter: Double = 0.24
    var shape: CameraShape = .circle
    var position: CameraPosition? = nil

    func layout(in size: CGSize) -> CGRect {
        Self.layout(in: size, shape: shape, diameter: diameter, position: position ?? CameraPosition(corner: corner))
    }

    static func layout(in size: CGSize, shape: CameraShape, diameter: Double, position: CameraPosition) -> CGRect {
        let layout = CameraLayout(in: size, shape: shape, diameter: diameter)
        return layout.first.offsetBy(
            dx: CameraLayout.fraction(position.x) * layout.travel.width,
            dy: CameraLayout.fraction(position.y) * layout.travel.height
        )
    }
}

/// The same padded bounds drive dragging, preview and export.
private struct CameraLayout {
    let first: CGRect
    let travel: CGSize

    init(in size: CGSize, shape: CameraShape, diameter: Double) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            first = .zero
            travel = .zero
            return
        }
        let edge = min(size.width, size.height)
        let inset = edge * 0.04
        let range = CameraOverlay.diameterRange
        let fraction = diameter.isFinite ? min(range.upperBound, max(range.lowerBound, diameter)) : 0.24
        let available = CGSize(width: size.width - 2 * inset, height: size.height - 2 * inset)
        // On narrow canvases a large 16:9 frame can run out of horizontal room.
        let height = min(edge * fraction, available.width / shape.aspectRatio, available.height)
        let width = height * shape.aspectRatio
        first = CGRect(x: inset, y: inset, width: width, height: height)
        travel = CGSize(width: max(0, available.width - width), height: max(0, available.height - height))
    }

    static func fraction(_ delta: Double, travel: Double = 1) -> Double {
        guard delta.isFinite, travel > 0 else { return 0.5 }
        return min(1, max(0, delta / travel))
    }
}

enum AudioChannel: String, CaseIterable, Sendable {
    case microphone, system
}

/// Linear peak amplitude, including a zero heartbeat when the signal is silent.
typealias LevelHandler = @Sendable (AudioChannel, Double) -> Void
