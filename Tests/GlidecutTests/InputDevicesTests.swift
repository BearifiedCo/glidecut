import AVFoundation
import XCTest
@testable import Glidecut

final class InputDevicesTests: XCTestCase {
    private let internalMic = InputDevice(id: "a", name: "Mac microphone")
    private let externalMic = InputDevice(id: "b", name: "USB microphone")
    private let camera = InputDevice(id: "c", name: "Phone camera")

    func testDistinctDevicesWithTheSameNameKeepStableIdentities() {
        let twin = InputDevice(id: "z", name: externalMic.name)
        let list = InputOptions([twin, externalMic, twin], systemDefault: externalMic)
        XCTAssertEqual(list.devices.map(\.id), [externalMic.id, twin.id])
        XCTAssertEqual(Set(list.devices.map(\.name)).count, 2)
        XCTAssertEqual(list, InputOptions([externalMic, twin], systemDefault: externalMic))
        XCTAssertTrue(list.available(nil))
        XCTAssertTrue(list.available(twin.id))
        XCTAssertFalse(list.available(twin.name))
    }

    @MainActor
    func testDefaultRequiresAnAvailableSystemDevice() {
        var scans = 0
        let devices = InputDevices(center: NotificationCenter()) { [internalMic, camera] in
            scans += 1
            return (InputOptions([internalMic]), InputOptions(systemDefault: camera))
        }
        XCTAssertEqual(scans, 0)
        XCTAssertFalse(devices.microphoneAvailable)
        XCTAssertFalse(devices.cameraAvailable)
        devices.refresh()
        XCTAssertNil(devices.microphoneID)
        XCTAssertNil(devices.cameraID)
        XCTAssertNil(devices.resolvedMicrophoneID)
        XCTAssertEqual(devices.resolvedCameraID, camera.id)
        XCTAssertFalse(devices.microphoneAvailable)
        XCTAssertTrue(devices.cameraAvailable)
        XCTAssertEqual(devices.cameras, [camera])
        devices.microphoneID = internalMic.id
        XCTAssertTrue(devices.microphoneAvailable)
        XCTAssertEqual(devices.resolvedMicrophoneID, internalMic.id)
    }

    @MainActor
    func testSystemDefaultCanChangeWithoutReplacingAnExplicitSelection() {
        var preferred = internalMic
        let devices = InputDevices(center: NotificationCenter()) { [internalMic, externalMic] in
            (InputOptions([internalMic, externalMic], systemDefault: preferred), InputOptions())
        }
        devices.refresh()
        XCTAssertEqual(devices.resolvedMicrophoneID, internalMic.id)
        preferred = externalMic
        devices.refresh()
        XCTAssertEqual(devices.resolvedMicrophoneID, externalMic.id)
        devices.microphoneID = externalMic.id
        preferred = internalMic
        devices.refresh()
        XCTAssertEqual(devices.resolvedMicrophoneID, externalMic.id)
        devices.microphoneID = nil
        XCTAssertEqual(devices.resolvedMicrophoneID, internalMic.id)
    }

    @MainActor
    func testExplicitSelectionSurvivesDisconnectWithoutFallback() {
        var connected = true
        let devices = InputDevices(center: NotificationCenter()) { [internalMic, externalMic, camera] in
            (
                InputOptions(connected ? [externalMic] : [], systemDefault: internalMic),
                InputOptions(systemDefault: connected ? camera : nil)
            )
        }
        devices.microphoneID = externalMic.id
        devices.cameraID = camera.id
        devices.refresh()
        XCTAssertTrue(devices.microphoneAvailable)
        XCTAssertTrue(devices.cameraAvailable)
        connected = false
        devices.refresh()
        XCTAssertFalse(devices.microphoneAvailable)
        XCTAssertFalse(devices.cameraAvailable)
        XCTAssertEqual(devices.microphoneID, externalMic.id)
        XCTAssertEqual(devices.cameraID, camera.id)
        XCTAssertEqual(devices.resolvedMicrophoneID, externalMic.id)
        XCTAssertEqual(devices.resolvedCameraID, camera.id)
        XCTAssertEqual(devices.microphones, [internalMic])
        connected = true
        devices.refresh()
        XCTAssertTrue(devices.microphoneAvailable)
        XCTAssertTrue(devices.cameraAvailable)
    }

    @MainActor
    func testConnectionNotificationsRefreshDevicesAndDoNotRetainTheModel() async {
        let center = NotificationCenter()
        var onScan: (() -> Void)?
        weak var model: InputDevices?
        do {
            let devices = InputDevices(center: center) {
                onScan?()
                return (InputOptions(), InputOptions())
            }
            model = devices
            devices.refresh()
            for event in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
                let scanned = XCTestExpectation(description: event.rawValue)
                onScan = { scanned.fulfill() }
                center.post(name: event, object: nil)
                let result = await XCTWaiter.fulfillment(of: [scanned], timeout: 2)
                XCTAssertEqual(result, .completed)
            }
            XCTAssertTrue(model === devices)
        }
        XCTAssertNil(model)
    }
}
