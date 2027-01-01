import Darwin
import Foundation
import XCTest
@testable import Glidecut

final class RecordingFilesTests: XCTestCase {
    private var directory: URL!
    private let files = FileManager.default
    private var original: URL { directory.appendingPathComponent("Session.mov") }
    private var temporary: URL { directory.appendingPathComponent(".render.mp4") }
    private var destination: URL { directory.appendingPathComponent("Final.mp4") }

    override func setUpWithError() throws {
        directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("source".utf8).write(to: original)
        try Data("render".utf8).write(to: temporary)
    }

    override func tearDownWithError() throws {
        try files.removeItem(at: directory)
    }

    func testNewMovieCreatesFolderWithoutCreatingTheMovie() throws {
        let folder = directory.appendingPathComponent("Movies/Glidecut", isDirectory: true)
        let movie = try RecordingFiles.newMovie(in: folder)
        let second = try RecordingFiles.newMovie(in: folder)
        XCTAssertTrue(files.fileExists(atPath: folder.path))
        XCTAssertFalse(files.fileExists(atPath: movie.path))
        XCTAssertEqual(movie.pathExtension, "mov")
        XCTAssertNotEqual(movie, second)
        XCTAssertEqual(RecordingFiles.sidecar(for: original).lastPathComponent, "Session.cursor.json")
    }

    func testAbsentAndRoundTripCursorData() async throws {
        let missing = try await RecordingFiles.load(for: original)
        XCTAssertTrue(missing.isEmpty)
        let samples = [
            CursorSample(time: 0, x: 0, y: 0, clicked: false),
            CursorSample(time: 0.33, x: 1, y: 0.5, clicked: true)
        ]
        try await RecordingFiles.save(samples, for: original)
        let decoded = try await RecordingFiles.load(for: original)
        XCTAssertEqual(decoded, samples)
        XCTAssertEqual(try Data(contentsOf: original), Data("source".utf8))
    }

    func testCameraAlignmentRequiresMatchingFilesAndOnlyAppliesToMOV() throws {
        let cameraURL = RecordingFiles.cameraURL(for: original)
        XCTAssertEqual(cameraURL.lastPathComponent, "Session.camera.mov")
        try Data("camera".utf8).write(to: cameraURL)
        XCTAssertNil(try RecordingFiles.loadCamera(for: original))
        let camera = CameraOverlay(url: cameraURL, offset: 0.284, corner: .topRight)
        try RecordingFiles.saveCamera(camera, for: original)
        XCTAssertEqual(try RecordingFiles.loadCamera(for: original), camera)
        XCTAssertNil(try RecordingFiles.loadCamera(for: directory.appendingPathComponent("Session.mp4")))
        try files.removeItem(at: cameraURL)
        XCTAssertThrowsError(try RecordingFiles.loadCamera(for: original))
    }

    func testLegacyCameraAlignmentUsesOriginalCornerAndDefaultLayout() throws {
        let cameraURL = RecordingFiles.cameraURL(for: original)
        try Data("camera".utf8).write(to: cameraURL)
        let legacy = #"{"offset":-0.125,"corner":"bottomRight"}"#
        try Data(legacy.utf8).write(to: RecordingFiles.alignmentURL(for: original))
        let loaded = try XCTUnwrap(RecordingFiles.loadCamera(for: original))
        XCTAssertEqual(loaded, CameraOverlay(url: cameraURL, offset: -0.125, corner: .bottomRight))
        XCTAssertEqual(loaded.shape, .circle)
        XCTAssertNil(loaded.position)
    }

    func testCameraLayoutsRoundTripWithoutLosingTheCornerPreset() throws {
        let cameraURL = RecordingFiles.cameraURL(for: original)
        try Data("camera".utf8).write(to: cameraURL)
        for shape in CameraShape.allCases {
            for position in [CameraPosition(x: 0.33, y: 0.72), CameraPosition(x: 1, y: 0)] {
                let camera = CameraOverlay(url: cameraURL, offset: 0.125, corner: .topLeft,
                                           diameter: 0.32, shape: shape, position: position)
                try RecordingFiles.saveCamera(camera, for: original)
                XCTAssertEqual(try RecordingFiles.loadCamera(for: original), camera)
            }
        }
    }

    func testInvalidCameraLayoutCannotReplaceExistingAlignment() throws {
        let cameraURL = RecordingFiles.cameraURL(for: original)
        try Data("camera".utf8).write(to: cameraURL)
        let valid = CameraOverlay(url: cameraURL, offset: 0.2, shape: .square)
        try RecordingFiles.saveCamera(valid, for: original)
        for invalid in [
            CameraOverlay(url: cameraURL, offset: .infinity),
            CameraOverlay(url: cameraURL, offset: 0, diameter: 0),
            CameraOverlay(url: cameraURL, offset: 0, diameter: .nan),
            CameraOverlay(url: cameraURL, offset: 0, position: CameraPosition(x: -0.01, y: 0)),
            CameraOverlay(url: cameraURL, offset: 0, position: CameraPosition(x: 0, y: 1.01))
        ] {
            XCTAssertThrowsError(try RecordingFiles.saveCamera(invalid, for: original))
            XCTAssertEqual(try RecordingFiles.loadCamera(for: original), valid)
        }
    }

    func testInvalidCameraLayoutIsRejectedWhenReopening() throws {
        try Data("camera".utf8).write(to: RecordingFiles.cameraURL(for: original))
        for field in [
            #""position":{"x":-0.1,"y":1}"#,
            #""position":{"x":0.2,"y":1.1}"#,
            #""position":{"x":0.2}"#,
            #""diameter":0.01"#,
            #""diameter":1.2"#,
            #""shape":"triangle""#
        ] {
            let text = #"{"offset":0,"corner":"bottomLeft",\#(field)}"#
            try Data(text.utf8).write(to: RecordingFiles.alignmentURL(for: original))
            XCTAssertThrowsError(try RecordingFiles.loadCamera(for: original), field)
        }
    }

    func testCameraRejectsCorruptTimingAndLinkedVideo() throws {
        let cameraURL = RecordingFiles.cameraURL(for: original)
        try files.createSymbolicLink(at: cameraURL, withDestinationURL: temporary)
        try RecordingFiles.saveCamera(CameraOverlay(url: cameraURL, offset: -0.02), for: original)
        XCTAssertThrowsError(try RecordingFiles.loadCamera(for: original))
        try files.removeItem(at: cameraURL)
        try Data("camera".utf8).write(to: cameraURL)
        try Data("{}".utf8).write(to: RecordingFiles.alignmentURL(for: original))
        XCTAssertThrowsError(try RecordingFiles.loadCamera(for: original))
        XCTAssertThrowsError(try RecordingFiles.saveCamera(CameraOverlay(url: temporary, offset: 0), for: original))
    }

    func testCorruptAndOutOfBoundsDataThrow() async throws {
        for bad in ["broken", #"[{"time":1,"x":2,"y":0.5,"clicked":true}]"#,
                    #"[{"time":-2,"x":0,"y":1,"clicked":false}]"#] {
            try Data(bad.utf8).write(to: RecordingFiles.sidecar(for: original))
            do {
                _ = try await RecordingFiles.load(for: original)
                XCTFail("Invalid cursor data was accepted.")
            } catch is DecodingError {
                // Malformed JSON
            } catch RecordingFiles.FileError.invalidSamples {
                // Valid JSON with invalid sample values
            }
        }
    }

    func testNewFolderAndMetadataArePrivateWhileExistingFolderPermissionsStayIntact() async throws {
        let folder = directory.appendingPathComponent("Recordings", isDirectory: true)
        let movie = try RecordingFiles.newMovie(in: folder)
        func mode(_ url: URL) throws -> Int {
            let attributes = try files.attributesOfItem(atPath: url.path)
            return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
        }
        XCTAssertEqual(try mode(folder), 0o700)
        try files.setAttributes([.posixPermissions: 0o750], ofItemAtPath: folder.path)
        try RecordingFiles.prepareDirectory(at: folder)
        XCTAssertEqual(try mode(folder), 0o750)
        try await RecordingFiles.save([], for: movie)
        try RecordingFiles.saveCamera(CameraOverlay(url: RecordingFiles.cameraURL(for: movie), offset: 0), for: movie)
        XCTAssertEqual(try mode(RecordingFiles.sidecar(for: movie)), 0o600)
        XCTAssertEqual(try mode(RecordingFiles.alignmentURL(for: movie)), 0o600)
        let empty = try await RecordingFiles.load(for: movie)
        XCTAssertEqual(empty, [])
    }

    func testRecordingDirectoryRejectsFilesAndLinks() throws {
        let linked = directory.appendingPathComponent("Linked", isDirectory: true)
        try files.createSymbolicLink(at: linked, withDestinationURL: directory)
        XCTAssertThrowsError(try RecordingFiles.newMovie(in: original))
        XCTAssertThrowsError(try RecordingFiles.newMovie(in: linked))
    }

    func testLargeTrackRoundTripsAsOneStandardArray() async throws {
        var samples = [CursorSample]()
        for index in 0..<12_300 {
            let time = Double(index) / 30.0
            let x = Double(index % 997) / 998.0
            samples.append(CursorSample(time: time, x: x, y: 0.5, clicked: index % 13 == 0))
        }
        try await RecordingFiles.save(samples, for: original)
        let data = try Data(contentsOf: RecordingFiles.sidecar(for: original))
        XCTAssertGreaterThan(data.count, 512 * 1024)
        XCTAssertEqual(try JSONDecoder().decode([CursorSample].self, from: data), samples)
        let loaded = try await RecordingFiles.load(for: original)
        XCTAssertEqual(loaded, samples)
    }

    func testPrettyPrintedLegacyTrackWithUnknownKeysAcrossBoundaries() async throws {
        let row = #"{"clicked":false, "time":1, "x":0.5, "y":1, "extra":["},\",{", [1,2,3]]}"#
        let text = "[\n" + Array(repeating: row, count: 6_000).joined(separator: ",\n  ") + "\n]"
        try Data(text.utf8).write(to: RecordingFiles.sidecar(for: original))
        let loaded = try await RecordingFiles.load(for: original)
        XCTAssertEqual(loaded.count, 6_000)
        XCTAssertEqual(loaded.last, CursorSample(time: 1, x: 0.5, y: 1, clicked: false))
    }

    func testChunkBoundariesNeverHideMissingRecordsOrBackwardsTime() async throws {
        let record = #"{"time":1,"clicked":false,"x":0,"y":1}"#
        let later = #"{"time":2,"clicked":true,"x":0,"y":1}"#
        let padding = String(repeating: " ", count: 256 * 1024)
        for prefix in ["[,", "[\(record),,", "[\(later),"] {
            let text = prefix + padding + record + "]"
            try Data(text.utf8).write(to: RecordingFiles.sidecar(for: original))
            do {
                _ = try await RecordingFiles.load(for: original)
                XCTFail("Invalid data was accepted at a read boundary.")
            } catch is DecodingError {
                XCTAssertNotEqual(prefix, "[\(later),")
            } catch RecordingFiles.FileError.invalidSamples {
                XCTAssertEqual(prefix, "[\(later),")
            }
        }
    }

    func testFailedOrCancelledSaveKeepsOriginalAndLeavesNoTemporaryFile() async throws {
        let first = CursorSample(time: 1, x: 0, y: 0, clicked: false)
        try await RecordingFiles.save([first], for: original)
        let priorFiles = Set(try files.contentsOfDirectory(atPath: directory.path))
        var samples = Array(repeating: first, count: 4096)
        samples.append(CursorSample(time: 0, x: 0, y: 0, clicked: true))
        do {
            try await RecordingFiles.save(samples, for: original)
            XCTFail("Backwards time at a batch boundary was accepted.")
        } catch RecordingFiles.FileError.invalidSamples {}
        let url = original
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await RecordingFiles.save([], for: url)
        }
        do {
            try await cancelled.value
            XCTFail("Cancelled save was published.")
        } catch is CancellationError {}
        let loaded = try await RecordingFiles.load(for: original)
        XCTAssertEqual(loaded, [first])
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: directory.path)), priorFiles)
    }

    func testCursorFilesRejectSymlinksAndNamedPipesWithoutFollowingOrBlocking() async throws {
        let sidecar = RecordingFiles.sidecar(for: original)
        try Data("[]".utf8).write(to: destination)
        try files.createSymbolicLink(at: sidecar, withDestinationURL: destination)
        do {
            _ = try await RecordingFiles.load(for: original)
            XCTFail("Followed a linked cursor file.")
        } catch RecordingFiles.FileError.unsafeMetadata {}
        do {
            try await RecordingFiles.save([], for: original)
            XCTFail("Overwrote a linked cursor file.")
        } catch RecordingFiles.FileError.unsafeMetadata {}
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: sidecar.path), destination.path)
        try files.removeItem(at: sidecar)
        XCTAssertEqual(mkfifo(sidecar.path, 0o600), 0)
        do {
            _ = try await RecordingFiles.load(for: original)
            XCTFail("Opened a named pipe as cursor data.")
        } catch RecordingFiles.FileError.unsafeMetadata {}
    }

    func testOversizedAndNonlocalCursorFilesAreRejectedBeforeDecoding() async throws {
        let sidecar = RecordingFiles.sidecar(for: original)
        try Data("[]".utf8).write(to: sidecar)
        let file = try FileHandle(forWritingTo: sidecar)
        try file.truncate(atOffset: 256 * 1024 * 1024 + 1)
        try file.close()
        do {
            _ = try await RecordingFiles.load(for: original)
            XCTFail("Oversized cursor metadata was accepted.")
        } catch RecordingFiles.FileError.oversizedMetadata {}
        let remote = try XCTUnwrap(URL(string: "https://example.invalid/movie.mov"))
        do {
            _ = try await RecordingFiles.load(for: remote)
            XCTFail("Nonlocal cursor files are unsupported.")
        } catch RecordingFiles.FileError.unsafeMetadata {}
    }

    func testCameraMetadataMustBeARegularFileBelowFourKiB() throws {
        let alignment = RecordingFiles.alignmentURL(for: original)
        try Data("camera".utf8).write(to: RecordingFiles.cameraURL(for: original))
        try Data(#"{"offset":0,"corner":"bottomLeft"}"#.utf8).write(to: destination)
        try files.createSymbolicLink(at: alignment, withDestinationURL: destination)
        XCTAssertThrowsError(try RecordingFiles.loadCamera(for: original))
        try files.removeItem(at: alignment)
        try Data(repeating: 32, count: 4096).write(to: alignment)
        XCTAssertThrowsError(try RecordingFiles.loadCamera(for: original)) { error in
            guard case RecordingFiles.FileError.oversizedMetadata = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testPublishesNewExportWithoutTouchingOriginal() throws {
        try RecordingFiles.publish(temporary, to: destination, protecting: original, allowReplacement: false)
        XCTAssertEqual(try Data(contentsOf: destination), Data("render".utf8))
        XCTAssertEqual(try Data(contentsOf: original), Data("source".utf8))
        XCTAssertFalse(files.fileExists(atPath: temporary.path))
    }

    func testReplacementRequiresConfirmationAndValidExport() throws {
        try Data("old".utf8).write(to: destination)
        XCTAssertThrowsError(try RecordingFiles.publish(
            temporary, to: destination, protecting: original, allowReplacement: false
        ))
        XCTAssertEqual(try Data(contentsOf: destination), Data("old".utf8))
        let empty = directory.appendingPathComponent("empty.mp4")
        try Data().write(to: empty)
        XCTAssertThrowsError(try RecordingFiles.publish(
            empty, to: destination, protecting: original, allowReplacement: true
        ))
        XCTAssertEqual(try Data(contentsOf: destination), Data("old".utf8))
        try RecordingFiles.publish(temporary, to: destination, protecting: original, allowReplacement: true)
        XCTAssertEqual(try Data(contentsOf: destination), Data("render".utf8))
    }

    func testRejectsDirectSymbolicAndHardLinksToOriginalEvenWhenConfirmed() throws {
        let hardLink = directory.appendingPathComponent("Hard.mp4")
        try files.linkItem(at: original, to: hardLink)
        try files.createSymbolicLink(at: destination, withDestinationURL: original)
        for target in [original, hardLink, destination] {
            XCTAssertThrowsError(try RecordingFiles.publish(
                temporary, to: target, protecting: original, allowReplacement: true
            ))
            XCTAssertEqual(try Data(contentsOf: target), Data("source".utf8))
            XCTAssertTrue(files.fileExists(atPath: temporary.path))
        }
        XCTAssertThrowsError(try RecordingFiles.publish(
            temporary, to: original, protecting: destination, allowReplacement: true
        ))
        XCTAssertEqual(try Data(contentsOf: original), Data("source".utf8))
    }

    func testProtectsOriginalOpenedViaFinderAlias() throws {
        let alias = directory.appendingPathComponent("Session alias")
        let bookmark = try original.bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(bookmark, to: alias)
        XCTAssertThrowsError(try RecordingFiles.publish(
            temporary, to: original, protecting: alias, allowReplacement: true
        ))
        XCTAssertThrowsError(try RecordingFiles.publish(
            temporary, to: alias, protecting: original, allowReplacement: true
        ))
        XCTAssertEqual(try Data(contentsOf: original), Data("source".utf8))
        XCTAssertTrue(files.fileExists(atPath: temporary.path))
    }

    func testExportStagingIsInTheAppTemporaryDirectory() throws {
        let id = UUID()
        let staging = RecordingFiles.exportStagingURL(id: id)
        let temporary = files.temporaryDirectory.resolvingSymlinksInPath().path
        XCTAssertTrue(staging.resolvingSymlinksInPath().path.hasPrefix(temporary), staging.path)
        XCTAssertEqual(staging.lastPathComponent, "\(id.uuidString).mp4")
        XCTAssertFalse(files.fileExists(atPath: staging.path))
    }

    func testPublishesFromAnotherDirectoryWithoutWritingBesideTheDestination() throws {
        let stagingDirectory = directory.appendingPathComponent("staging", isDirectory: true)
        let destinationDirectory = directory.appendingPathComponent("destination", isDirectory: true)
        try files.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        try files.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let staged = stagingDirectory.appendingPathComponent("render.mp4")
        try Data("render".utf8).write(to: staged)
        let target = destinationDirectory.appendingPathComponent("Final.mp4")
        try RecordingFiles.publish(staged, to: target, protecting: original, allowReplacement: false)
        XCTAssertEqual(try Data(contentsOf: target), Data("render".utf8))
        XCTAssertFalse(files.fileExists(atPath: staged.path))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: destinationDirectory.path), ["Final.mp4"])

        let again = stagingDirectory.appendingPathComponent("again.mp4")
        try Data("second".utf8).write(to: again)
        XCTAssertThrowsError(try RecordingFiles.publish(again, to: target, protecting: original, allowReplacement: false))
        XCTAssertEqual(try Data(contentsOf: target), Data("render".utf8))
        try RecordingFiles.publish(again, to: target, protecting: original, allowReplacement: true)
        XCTAssertEqual(try Data(contentsOf: target), Data("second".utf8))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: destinationDirectory.path), ["Final.mp4"])
    }

    private func secondVolume() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["GLIDECUT_SECOND_VOLUME"], !path.isEmpty else {
            throw XCTSkip("Set GLIDECUT_SECOND_VOLUME to a folder on another mounted volume.")
        }
        let volume = URL(fileURLWithPath: path, isDirectory: true)
        let here = try directory.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        let there = try volume.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        try XCTSkipIf(here?.isEqual(there) == true, "GLIDECUT_SECOND_VOLUME is on the same volume as the staging folder.")
        let folder = volume.appendingPathComponent("GlidecutTest-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func stagedExport(_ text: String) throws -> URL {
        let staged = RecordingFiles.exportStagingURL(id: UUID())
        try Data(text.utf8).write(to: staged)
        return staged
    }

    func testSecondVolumeNewFileIsPublished() throws {
        let folder = try secondVolume()
        defer { try? files.removeItem(at: folder) }
        let target = folder.appendingPathComponent("New.mp4")
        let staged = try stagedExport("new export on another volume")
        try RecordingFiles.publish(staged, to: target, protecting: original, allowReplacement: false)
        XCTAssertEqual(try Data(contentsOf: target), Data("new export on another volume".utf8))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), ["New.mp4"])
    }

    func testSecondVolumeOverwriteSucceedsAtomically() throws {
        let folder = try secondVolume()
        defer { try? files.removeItem(at: folder) }
        let target = folder.appendingPathComponent("Existing.mp4")
        try Data("previous export".utf8).write(to: target)
        let staged = try stagedExport("replacement export")
        try RecordingFiles.publish(staged, to: target, protecting: original, allowReplacement: true)
        XCTAssertEqual(try Data(contentsOf: target), Data("replacement export".utf8))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), ["Existing.mp4"])
    }

    func testSecondVolumeRefusesReplaceWhenAtomicSwapIsUnavailable() throws {
        let folder = try secondVolume()
        defer { try? files.removeItem(at: folder) }
        RecordingFiles.testSimulateUnavailableAtomicReplace = true
        defer { RecordingFiles.testSimulateUnavailableAtomicReplace = false }
        let target = folder.appendingPathComponent("Existing.mp4")
        let before = Data("a much longer previous export that must stay untouched".utf8)
        try before.write(to: target)
        let staged = try stagedExport("short")
        XCTAssertThrowsError(try RecordingFiles.publish(staged, to: target, protecting: original, allowReplacement: true)) { error in
            guard case RecordingFiles.FileError.crossVolumeReplacementUnavailable = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(error.localizedDescription.contains("Choose a new filename"))
        }
        XCTAssertEqual(try Data(contentsOf: target), before)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), ["Existing.mp4"])
    }

    func testSecondVolumeFailureMidCopyKeepsOriginalByteIdentical() throws {
        let folder = try secondVolume()
        defer { try? files.removeItem(at: folder) }
        RecordingFiles.testFailCopyAfterBytes = 5
        defer { RecordingFiles.testFailCopyAfterBytes = nil }
        let target = folder.appendingPathComponent("Existing.mp4")
        let before = Data("original export that must survive a failed replacement".utf8)
        try before.write(to: target)
        let staged = try stagedExport("replacement data that fails partway through the copy")
        XCTAssertThrowsError(try RecordingFiles.publish(staged, to: target, protecting: original, allowReplacement: true))
        XCTAssertEqual(try Data(contentsOf: target), before)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), ["Existing.mp4"])
    }

    func testSecondVolumeRefusesOverwriteWithoutConfirmation() throws {
        let folder = try secondVolume()
        defer { try? files.removeItem(at: folder) }
        let target = folder.appendingPathComponent("Existing.mp4")
        try Data("keep me".utf8).write(to: target)
        let staged = try stagedExport("other")
        XCTAssertThrowsError(try RecordingFiles.publish(staged, to: target, protecting: original, allowReplacement: false))
        XCTAssertEqual(try Data(contentsOf: target), Data("keep me".utf8))
    }
}
