import Darwin
import Foundation

enum RecordingFiles {
    enum FileError: LocalizedError {
        case invalidSamples
        case invalidCameraAlignment
        case invalidFolder
        case unsafeMetadata
        case oversizedMetadata
        case unsafeDestination
        case incompleteExport
        case alreadyExists
        case replacementFailed(backup: URL?)
        case crossVolumeReplacementUnavailable

        var errorDescription: String? {
            switch self {
            case .invalidSamples:
                return "Cursor data has invalid positions or timing."
            case .invalidCameraAlignment:
                return "Camera data has invalid timing, size, or position."
            case .invalidFolder:
                return "Glidecut needs a local recordings folder. Check for a file or link at that location."
            case .unsafeMetadata:
                return "Recording metadata must be a regular local file. Links and aliases are unsupported."
            case .oversizedMetadata:
                return "Recording metadata exceeds the supported size. The original movie is unchanged."
            case .unsafeDestination:
                return "Choose a different export location. Glidecut protects the original and won't replace links or aliases."
            case .incompleteExport:
                return "The exported movie is missing or empty. The destination was left unchanged."
            case .alreadyExists:
                return "Another file appeared at this location. Choose a new name or confirm replacement."
            case .replacementFailed(let backup):
                if let backup {
                    return "The export couldn't be saved. A copy of the previous file is at \(backup.path)."
                }
                return "The export couldn't be saved. The previous file was kept unchanged."
            case .crossVolumeReplacementUnavailable:
                return "Glidecut can't safely replace an existing file on another disk. The existing file was left unchanged. Choose a new filename, or save on the same disk."
            }
        }
    }

    static var folder: URL {
        let files = FileManager.default
        let movies = files.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? files.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
        return movies.appendingPathComponent("Glidecut", isDirectory: true)
    }

    static func newMovie() throws -> URL {
        try newMovie(in: folder)
    }

    static func prepareDirectory(at directory: URL) throws {
        guard directory.isFileURL else { throw FileError.invalidFolder }
        let files = FileManager.default
        if !files.fileExists(atPath: directory.path) {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        }
        // Keep the permissions of an existing folder chosen by the user.
        let details = try files.attributesOfItem(atPath: directory.path)
        guard details[.type] as? FileAttributeType == .typeDirectory else { throw FileError.invalidFolder }
    }

    static func newMovie(in directory: URL) throws -> URL {
        try prepareDirectory(at: directory)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stamp = formatter.string(from: Date())
        // ScreenCaptureKit needs a path that does not exist yet. Include a
        // random suffix so two sessions can start within the same second.
        while true {
            let name = "Glidecut \(stamp) \(UUID().uuidString.prefix(8)).mov"
            let movie = directory.appendingPathComponent(name)
            let related = [movie, sidecar(for: movie), cameraURL(for: movie), alignmentURL(for: movie)]
            if try !related.contains(where: { try attributes($0) != nil }) {
                return movie
            }
        }
    }

    static func sidecar(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("cursor.json")
    }

    static func cameraURL(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("camera.mov")
    }

    static func alignmentURL(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("camera.json")
    }

    private struct Alignment: Codable {
        let offset: Double
        let corner: CameraCorner
        // Older takes contain just the timing and a corner preset.
        let diameter: Double?
        let shape: CameraShape?
        let position: CameraPosition?

        func validate() throws {
            guard offset.isFinite else { throw FileError.invalidCameraAlignment }
            if let diameter, !CameraOverlay.diameterRange.contains(diameter) {
                throw FileError.invalidCameraAlignment
            }
            if let position, !(0...1).contains(position.x) || !(0...1).contains(position.y) {
                throw FileError.invalidCameraAlignment
            }
        }
    }

    static func saveCamera(_ camera: CameraOverlay, for url: URL) throws {
        guard camera.url == cameraURL(for: url) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let info = Alignment(offset: camera.offset, corner: camera.corner, diameter: camera.diameter,
                             shape: camera.shape, position: camera.position)
        try info.validate()
        try writeMetadata(to: alignmentURL(for: url)) { handle in
            try handle.write(contentsOf: JSONEncoder().encode(info))
        }
    }

    /// A filename alone is not enough to identify a paired camera take. Only
    /// load a local sibling with explicit sync metadata, never a path from JSON.
    static func loadCamera(for url: URL) throws -> CameraOverlay? {
        guard url.pathExtension.lowercased() == "mov" else { return nil }
        let metadata = alignmentURL(for: url)
        guard let handle = try openMetadata(metadata, maximumBytes: 4095) else { return nil }
        defer { try? handle.close() }
        let file = cameraURL(for: url)
        guard let video = try attributes(file),
              video.isRegularFile == true, video.isSymbolicLink != true, video.isAliasFile != true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = try handle.read(upToCount: 4096) ?? Data()
        guard data.count < 4096 else { throw FileError.oversizedMetadata }
        let alignment = try JSONDecoder().decode(Alignment.self, from: data)
        try alignment.validate()
        var camera = CameraOverlay(url: file, offset: alignment.offset, corner: alignment.corner)
        if let diameter = alignment.diameter { camera.diameter = diameter }
        if let shape = alignment.shape { camera.shape = shape }
        camera.position = alignment.position
        return camera
    }

    // More than 18 hours at a continuous 30 Hz. Use the same budgets on both
    // paths so every successfully saved recording can be reopened.
    static let maximumSamples = 2_000_000
    private static let maximumCursorBytes = 256 * 1024 * 1024

    static func save(_ samples: [CursorSample], for url: URL) async throws {
        try Task.checkCancellation()
        guard samples.count <= maximumSamples else { throw FileError.oversizedMetadata }
        try writeMetadata(to: sidecar(for: url)) { handle in
            let encoder = JSONEncoder()
            var previous = 0.0
            var written = 2
            try handle.write(contentsOf: Data("[".utf8))
            // Encode slices instead of building an encoder tree for the entire take.
            // Join their contents into the same JSON array that earlier versions read.
            for start in stride(from: 0, to: samples.count, by: 4096) {
                try Task.checkCancellation()
                let batch = samples[start..<min(start + 4096, samples.count)]
                try validate(batch, previous: &previous)
                let records = try encoder.encode(Array(batch)).dropFirst().dropLast()
                written += records.count + (start == 0 ? 0 : 1)
                guard written <= maximumCursorBytes else { throw FileError.oversizedMetadata }
                if start > 0 { try handle.write(contentsOf: Data(",".utf8)) }
                try handle.write(contentsOf: records)
            }
            try handle.write(contentsOf: Data("]".utf8))
            try Task.checkCancellation()
        }
    }

    static func load(for url: URL) async throws -> [CursorSample] {
        try Task.checkCancellation()
        guard let handle = try openMetadata(sidecar(for: url), maximumBytes: maximumCursorBytes) else { return [] }
        defer { try? handle.close() }
        let decoder = JSONDecoder()
        var previous = 0.0
        var samples = [CursorSample]()
        func append(_ block: Data) throws {
            let batch = try decoder.decode([CursorSample].self, from: block)
            guard samples.count + batch.count <= maximumSamples else { throw FileError.oversizedMetadata }
            try validate(batch, previous: &previous)
            samples.append(contentsOf: batch)
        }

        // A bounded buffer avoids mapping a mutable neighbor of an imported
        // movie. The original compact array and pretty-printed files both work.
        var buffer = Data()
        var total = 0
        let blockSize = 256 * 1024
        while let bytes = try handle.read(upToCount: blockSize), !bytes.isEmpty {
            try Task.checkCancellation()
            total += bytes.count
            guard total <= maximumCursorBytes else { throw FileError.oversizedMetadata }
            buffer.append(bytes)
            guard buffer.count >= blockSize else { continue }
            if let cut = lastArraySeparator(buffer) {
                var batch = Data(buffer.prefix(cut))
                batch.append(0x5D) // ]
                try append(batch)
                buffer = Data(buffer.dropFirst(cut))
                buffer[0] = 0x5B // [
            } else if buffer.count >= 4 * blockSize {
                // A single cursor record normally occupies less than 128 bytes.
                throw FileError.oversizedMetadata
            }
        }
        try append(buffer)
        try Task.checkCancellation()
        return samples
    }

    /// Locate a safe batch boundary in a UTF-8 array. Only delimiters matter here.
    /// JSONDecoder still verifies the complete syntax and all required fields.
    private static func lastArraySeparator(_ data: Data) -> Int? {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var depth = 0
            var quoted = false
            var escaped = false
            var completedRecord = false
            var cut: Int?
            for index in bytes.indices {
                let byte = bytes[index]
                if quoted {
                    if escaped { escaped = false }
                    else if byte == 0x5C { escaped = true } // backslash
                    else if byte == 0x22 { quoted = false }
                } else {
                    switch byte {
                    case 0x22: quoted = true
                    case 0x5B, 0x7B: depth += 1 // [ or {
                    case 0x5D, 0x7D: // ] or }
                        depth -= 1
                        if depth == 1 { completedRecord = byte == 0x7D }
                    case 0x2C where depth == 1:
                        // Never turn a leading or repeated comma into an empty batch.
                        if completedRecord { cut = index }
                        completedRecord = false
                    default: break
                    }
                }
            }
            return cut
        }
    }

    private static func validate(_ samples: some Collection<CursorSample>, previous: inout Double) throws {
        for sample in samples {
            guard sample.time.isFinite, sample.time >= previous,
                  (0...1).contains(sample.x), (0...1).contains(sample.y) else {
                throw FileError.invalidSamples
            }
            previous = sample.time
        }
    }

    /// Do not follow links or block on pipes. Check the open file itself in case
    /// the directory entry changed between choosing a movie and reading metadata.
    private static func openMetadata(_ url: URL, maximumBytes: Int) throws -> FileHandle? {
        guard url.isFileURL else { throw FileError.unsafeMetadata }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw FileError.unsafeMetadata
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              try attributes(url)?.isAliasFile != true else { throw FileError.unsafeMetadata }
        guard status.st_size <= maximumBytes else { throw FileError.oversizedMetadata }
        return handle
    }

    /// Keep metadata private even in an existing shared directory. A failure or
    /// cancellation before the rename leaves the prior complete sidecar intact.
    private static func writeMetadata(to url: URL, body: (FileHandle) throws -> Void) throws {
        guard url.isFileURL else { throw FileError.unsafeMetadata }
        let existing = try attributes(url)
        if let existing {
            guard existing.isRegularFile == true, existing.isSymbolicLink != true,
                  existing.isAliasFile != true else { throw FileError.unsafeMetadata }
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try body(handle)
            try handle.close()
            let flags = existing == nil ? UInt32(RENAME_EXCL) : 0
            guard renamex_np(temporary.path, url.path, flags) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? handle.close()
            _ = unlink(temporary.path)
            throw error
        }
    }

    private static func isMissing(_ error: CocoaError) -> Bool {
        error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
    }

    /// A new export staging file in this app's temporary directory, which is
    /// inside the sandbox container. The caller removes it after publishing.
    static func exportStagingURL(id: UUID) -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlidecutExports", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return directory.appendingPathComponent("\(id.uuidString).mp4")
    }

    private static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.volumeIdentifierKey]
        guard let left = try? a.resourceValues(forKeys: keys).volumeIdentifier,
              let right = try? b.resourceValues(forKeys: keys).volumeIdentifier else { return false }
        return left.isEqual(right)
    }

    /// Publish the completed sibling file atomically. Never remove the old
    /// destination first, including when the user authorized replacement.
    static func publish(_ temporary: URL, to destination: URL, protecting original: URL,
                        allowReplacement: Bool) throws {
        guard temporary.isFileURL, destination.isFileURL, original.isFileURL else {
            throw FileError.unsafeDestination
        }
        let output = try attributes(temporary)
        guard output?.isRegularFile == true, output?.isSymbolicLink != true,
              output?.isAliasFile != true, (output?.fileSize ?? 0) > 0 else {
            throw FileError.incompleteExport
        }
        let existing = try attributes(destination)
        if let existing {
            guard allowReplacement else { throw FileError.alreadyExists }
            guard existing.isRegularFile == true, existing.isAliasFile != true,
                  existing.isSymbolicLink != true else { throw FileError.unsafeDestination }
        }

        let resolved = original.resolvingSymlinksInPath()
        let source = try attributes(resolved)?.isAliasFile == true
            ? try URL(resolvingAliasFileAt: resolved, options: [.withoutUI, .withoutMounting])
            : resolved
        let sourceID = try attributes(source)?.fileResourceIdentifier
        // Resource identifiers also catch hard links and case-insensitive names.
        guard source.path != destination.resolvingSymlinksInPath().path,
              source.path != temporary.resolvingSymlinksInPath().path,
              sourceID?.isEqual(existing?.fileResourceIdentifier) != true,
              sourceID?.isEqual(output?.fileResourceIdentifier) != true,
              output?.fileResourceIdentifier?.isEqual(existing?.fileResourceIdentifier) != true else {
            throw FileError.unsafeDestination
        }

        let folder = destination.deletingLastPathComponent()
        if sameVolume(temporary, folder) {
            // RENAME_EXCL closes the race between checking a new name and saving.
            let flags = allowReplacement ? 0 : UInt32(RENAME_EXCL)
            if renamex_np(temporary.path, destination.path, flags) != 0 {
                let code = errno
                if code == EEXIST { throw FileError.alreadyExists }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                              userInfo: [NSFilePathErrorKey: destination.path])
            }
            return
        }

        // Another volume, such as an external disk chosen in the save panel.
        // Renaming across volumes fails. An existing destination is never
        // written in place. It is replaced only by an atomic swap of a staged,
        // verified copy, or the replacement is refused.
        if existing == nil {
            try createExclusive(temporary, at: destination)
        } else {
            try replaceAcrossVolumes(temporary, at: destination)
        }
        try? FileManager.default.removeItem(at: temporary)
    }

    /// Test hook: when set, a cross-volume copy throws after this many bytes.
    nonisolated(unsafe) static var testFailCopyAfterBytes: Int?
    /// Test hook: simulate the sandbox refusing the atomic replacement.
    nonisolated(unsafe) static var testSimulateUnavailableAtomicReplace = false

    private static func posixError(_ code: Int32, at url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }

    /// Creates a new destination exclusively and copies into it. A failure
    /// removes only the file this call created.
    private static func createExclusive(_ source: URL, at destination: URL) throws {
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o644))
        guard fd >= 0 else {
            let code = errno
            if code == EEXIST { throw FileError.alreadyExists }
            throw posixError(code, at: destination)
        }
        do {
            try copyContents(of: source, to: fd)
            try verifyCopy(of: source, at: destination)
        } catch {
            _ = unlink(destination.path)
            throw error
        }
    }

    /// Replaces an existing file on another volume without writing into it.
    /// The new data is staged in a replacement directory on the destination's
    /// volume and verified, then swapped in with replaceItemAt. If the sandbox
    /// does not allow that staging or swap, the replacement is refused and the
    /// existing file is left untouched.
    private static func replaceAcrossVolumes(_ source: URL, at destination: URL) throws {
        let fm = FileManager.default
        if testSimulateUnavailableAtomicReplace { throw FileError.crossVolumeReplacementUnavailable }
        guard let directory = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                          appropriateFor: destination, create: true) else {
            throw FileError.crossVolumeReplacementUnavailable
        }
        defer { try? fm.removeItem(at: directory) }
        let staged = directory.appendingPathComponent(destination.lastPathComponent)
        let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o644))
        guard fd >= 0 else { throw FileError.crossVolumeReplacementUnavailable }
        do {
            try copyContents(of: source, to: fd)
            try verifyCopy(of: source, at: staged)
        } catch {
            // The destination has not been touched. Report the copy failure.
            throw error
        }

        let backup = try durableBackup(of: destination)
        do {
            _ = try fm.replaceItemAt(destination, withItemAt: staged)
        } catch {
            let intact: Bool
            do {
                intact = try contentsEqual(destination, backup)
            } catch {
                throw FileError.replacementFailed(backup: backup)
            }
            if intact {
                try? fm.removeItem(at: backup)
                throw FileError.crossVolumeReplacementUnavailable
            }
            throw FileError.replacementFailed(backup: backup)
        }
        do {
            try verifyCopy(of: source, at: destination)
        } catch {
            // The swap already replaced the file. Do not write the original
            // back in place. Keep the durable backup and name it in the error.
            throw FileError.replacementFailed(backup: backup)
        }
        try? fm.removeItem(at: backup)
    }

    /// Copies the existing destination into Application Support in the app
    /// container and checks the copy matches. The destination is only read.
    private static func durableBackup(of destination: URL) throws -> URL {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true)
        let directory = support.appendingPathComponent("Glidecut/ExportBackups", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let backup = directory.appendingPathComponent("\(UUID().uuidString)-\(destination.lastPathComponent)")
        do {
            try fm.copyItem(at: destination, to: backup)
            guard try contentsEqual(backup, destination) else {
                try? fm.removeItem(at: backup)
                throw FileError.replacementFailed(backup: nil)
            }
        } catch let error as FileError {
            throw error
        } catch {
            try? fm.removeItem(at: backup)
            throw FileError.replacementFailed(backup: nil)
        }
        return backup
    }

    /// Compares two files in chunks. A read failure throws instead of comparing
    /// as equal.
    private static func contentsEqual(_ left: URL, _ right: URL) throws -> Bool {
        let a = try FileHandle(forReadingFrom: left)
        defer { try? a.close() }
        let b = try FileHandle(forReadingFrom: right)
        defer { try? b.close() }
        while true {
            let leftChunk = try a.read(upToCount: 1 << 20) ?? Data()
            let rightChunk = try b.read(upToCount: 1 << 20) ?? Data()
            if leftChunk != rightChunk { return false }
            if leftChunk.isEmpty { return true }
        }
    }

    /// Checks the written file is a regular file of the same size and the same
    /// bytes as the source.
    private static func verifyCopy(of source: URL, at written: URL) throws {
        guard let a = try attributes(written), a.isRegularFile == true,
              let expected = try attributes(source), a.fileSize == expected.fileSize,
              try contentsEqual(written, source) else {
            throw FileError.incompleteExport
        }
    }

    /// Copies into an open descriptor and closes it.
    private static func copyContents(of source: URL, to fd: Int32) throws {
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var written = 0
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            if let limit = testFailCopyAfterBytes, written + chunk.count > limit {
                let allowed = max(0, limit - written)
                if allowed > 0 { try output.write(contentsOf: chunk.prefix(allowed)) }
                throw POSIXError(.EIO)
            }
            try output.write(contentsOf: chunk)
            written += chunk.count
        }
        try output.synchronize()
    }

    private static func attributes(_ url: URL) throws -> URLResourceValues? {
        do {
            // Discard any values cached by a save panel before rendering.
            return try URL(fileURLWithPath: url.path).resourceValues(forKeys: [
                .fileResourceIdentifierKey, .isAliasFileKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey
            ])
        } catch let error as CocoaError where isMissing(error) {
            return nil
        }
    }
}
