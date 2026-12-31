import Foundation
import AVFoundation

// CLI only. No window, capture session, device API or playback.
@main
struct RunExport {
    static func main() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        if CommandLine.arguments.dropFirst().first == "--wave" {
            // Use the exact target waveform, excluding its UI and playback code at compile time.
            try Cues.wave().write(to: root.appendingPathComponent("system.wav"), options: .withoutOverwriting)
            print(Cues.times.map { String($0) }.joined(separator: ","))
            return
        }
        let source = root.appendingPathComponent("screen.mov")
        let destination = root.appendingPathComponent("export.mp4")
        let scratch = root.appendingPathComponent("exporting-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let info = try await MoviePipeline.inspect(url: source)
        let camera = CameraOverlay(url: RecordingFiles.cameraURL(for: source), offset: 0.4, corner: .bottomLeft)
        try RecordingFiles.saveCamera(camera, for: source)
        let clicks = Cues.times.enumerated().map { i, cue in
            CursorSample(time: Double(cue), x: i.isMultiple(of: 2) ? 0.46 : 0.54, y: 0.5, clicked: true)
        }
        try await RecordingFiles.save(clicks, for: source)
        let restored = try RecordingFiles.loadCamera(for: source)
        let samples = try await RecordingFiles.load(for: source)
        guard restored == camera, samples == clicks else { throw CocoaError(.fileReadCorruptFile) }
        let plan = ZoomPlan(samples: samples, duration: info.duration, amount: 1.8)
        let trim = TrimRange(start: 0.5, end: 17.5)
        guard plan.isEnabled, info.hasAudio else { throw CocoaError(.fileReadCorruptFile) }
        try await MoviePipeline.export(url: source, to: scratch, trim: trim, plan: plan, camera: restored) { _ in }
        try RecordingFiles.publish(scratch, to: destination, protecting: source, allowReplacement: false)
        let exported = try await MoviePipeline.inspect(url: destination)
        print("Glidecut MoviePipeline.export and RecordingFiles.publish succeeded")
        print("Source \(info.duration)s. Synthetic screen, 48 kHz stereo system, 44.1 kHz mono microphone.")
        print("Loaded persisted camera offset +\(camera.offset)s, \(samples.count) clicks, 1.8× cursor zoom.")
        print("Trim [\(trim.start), \(trim.end)) s. Output \(exported.duration)s, \(Int(exported.size.width))×\(Int(exported.size.height)).")
    }
}
