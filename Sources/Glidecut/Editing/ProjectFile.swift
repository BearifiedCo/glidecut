import Foundation

struct GlideProject: Codable, Equatable, Sendable {
    static let currentVersion = 1
    static let maxBytes = 256 * 1024

    var version: Int
    var movieBookmark: Data
    var movieName: String
    var trimStart: Double
    var trimEnd: Double
    var zoomEnabled: Bool
    var zoomAmount: Double
    var showCamera: Bool
    var cameraShape: String?
    var cameraDiameter: Double?
    var cameraX: Double?
    var cameraY: Double?
    var audioOffsetMS: Int

    func validated() throws -> GlideProject {
        guard version == Self.currentVersion else { throw ProjectFileError.unsupported }
        guard movieName.count <= 255, !movieName.contains("/"), !movieName.contains(":") else {
            throw ProjectFileError.invalid
        }
        guard trimStart.isFinite, trimEnd.isFinite, trimStart >= 0, trimEnd > trimStart else {
            throw ProjectFileError.invalid
        }
        guard FeatureGate.proZoomAmounts.contains(zoomAmount) || zoomAmount == FeatureGate.freeZoom else {
            throw ProjectFileError.invalid
        }
        guard (-500...500).contains(audioOffsetMS) else { throw ProjectFileError.invalid }
        if let cameraDiameter, !(0.12...0.40).contains(cameraDiameter) { throw ProjectFileError.invalid }
        if let cameraX, !(0...1).contains(cameraX) { throw ProjectFileError.invalid }
        if let cameraY, !(0...1).contains(cameraY) { throw ProjectFileError.invalid }
        if let cameraShape, CameraShape(rawValue: cameraShape) == nil { throw ProjectFileError.invalid }
        guard movieBookmark.count <= 64 * 1024 else { throw ProjectFileError.invalid }
        return self
    }
}

enum ProjectFileError: LocalizedError {
    case invalid, unsupported, missingMovie, tooLarge

    var errorDescription: String? {
        switch self {
        case .invalid: return "This project file is not a valid GlideCut project."
        case .unsupported: return "This project was saved by a newer GlideCut."
        case .missingMovie: return "The original movie for this project is missing. The project file was left unchanged."
        case .tooLarge: return "This project file is too large."
        }
    }
}

enum ProjectFile {
    static func save(_ project: GlideProject, to url: URL) throws {
        let valid = try project.validated()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(valid)
        guard data.count <= GlideProject.maxBytes else { throw ProjectFileError.tooLarge }
        try data.write(to: url, options: .atomic)
    }

    static func load(from url: URL) throws -> GlideProject {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ProjectFileError.invalid }
        guard (values.fileSize ?? 0) <= GlideProject.maxBytes else { throw ProjectFileError.tooLarge }
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(GlideProject.self, from: data)
        return try decoded.validated()
    }

    static func bookmark(for movie: URL) throws -> Data {
        try movie.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolveMovie(_ bookmark: Data) throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ProjectFileError.missingMovie }
        return url
    }
}

struct StyleTemplate: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var name: String
    var zoomEnabled: Bool
    var zoomAmount: Double
    var cameraShape: String
    var cameraDiameter: Double
    var showCamera: Bool

    func validated() throws -> StyleTemplate {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40 else { throw ProjectFileError.invalid }
        guard FeatureGate.proZoomAmounts.contains(zoomAmount) else { throw ProjectFileError.invalid }
        guard CameraShape(rawValue: cameraShape) != nil else { throw ProjectFileError.invalid }
        guard (0.12...0.40).contains(cameraDiameter) else { throw ProjectFileError.invalid }
        var copy = self
        copy.name = trimmed
        return copy
    }
}

enum StyleTemplateStore {
    static var folder: URL {
        RecordingFiles.folder.appendingPathComponent("Templates", isDirectory: true)
    }

    static func save(_ template: StyleTemplate) throws {
        let valid = try template.validated()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(valid.id.uuidString + ".json")
        try JSONEncoder().encode(valid).write(to: url, options: .atomic)
    }

    static func loadAll() -> [StyleTemplate] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let template = try? JSONDecoder().decode(StyleTemplate.self, from: data),
                  let valid = try? template.validated() else { return nil }
            return valid
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
