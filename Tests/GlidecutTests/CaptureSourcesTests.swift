import CoreGraphics
import ScreenCaptureKit
import XCTest
@testable import Glidecut

final class CaptureSourcesTests: XCTestCase {
    @MainActor
    func testEntireScreenDoesNotInheritWindowPickerOptions() {
        let window = SystemSourcePicker.configuration(for: .window, bundleID: "studio.glidecut.test", windowIDs: [-1, 0, 41])
        XCTAssertEqual(window.allowedPickerModes, .singleWindow)
        XCTAssertEqual(window.excludedBundleIDs, ["studio.glidecut.test"])
        XCTAssertEqual(window.excludedWindowIDs, [41])
        XCTAssertFalse(window.allowsChangingSelectedContent)

        let display = SystemSourcePicker.configuration(for: .display, bundleID: "studio.glidecut.test", windowIDs: [41])
        XCTAssertEqual(display.allowedPickerModes, .singleDisplay)
        XCTAssertTrue(display.excludedBundleIDs.isEmpty)
        XCTAssertTrue(display.excludedWindowIDs.isEmpty)
        XCTAssertFalse(display.allowsChangingSelectedContent)
    }

    func testRefreshCannotSwitchToAnUnrelatedSource() {
        let list = ["main", "other"]
        XCTAssertEqual(SourcePickerRules.selection(afterRefresh: list, previous: nil, defaultToMain: true), "main")
        XCTAssertEqual(SourcePickerRules.selection(afterRefresh: list, previous: "other", defaultToMain: false), "other")
        XCTAssertNil(SourcePickerRules.selection(afterRefresh: list, previous: "closed", defaultToMain: true))
        XCTAssertNil(SourcePickerRules.selection(afterRefresh: list, previous: nil, defaultToMain: false))
        XCTAssertNil(SourcePickerRules.selection(afterRefresh: [], previous: nil, defaultToMain: true))
    }

    func testSingleRecorderDoesNotRedirectToSyncTargetOrItself() {
        for id in ["studio.glidecut.mac", "studio.glidecut.screen"] {
            XCTAssertTrue(GlideRelaunch.isOtherRecorder(id: id, pid: 22, current: 10))
            XCTAssertFalse(GlideRelaunch.isOtherRecorder(id: id, pid: 10, current: 10))
        }
        XCTAssertFalse(GlideRelaunch.isOtherRecorder(id: nil, pid: 22, current: 10))
        XCTAssertFalse(GlideRelaunch.isOtherRecorder(id: "studio.glidecut.synctarget", pid: 22, current: 10))
    }

    func testRestartRequiresAnotherProcessForTheSameBundle() {
        let bundle = URL(fileURLWithPath: "/Applications/Glidecut.app")
        let other = URL(fileURLWithPath: "/Applications/Another/Glidecut.app")
        func matches(_ pid: pid_t, _ url: URL?) -> Bool {
            GlideRelaunch.matches(bundle: bundle, oldPID: 100, opened: url, newPID: pid)
        }
        XCTAssertTrue(matches(101, bundle))
        XCTAssertFalse(matches(100, bundle))
        XCTAssertFalse(matches(101, other))
        XCTAssertFalse(matches(0, bundle))
        XCTAssertFalse(matches(101, nil))
    }

    func testWindowListHidesOwnWindowsSystemLayersAndOffscreenWindows() {
        func visible(owner: pid_t? = 10, onScreen: Bool = true, layer: Int = 0) -> Bool {
            SourcePickerRules.isSelectableWindow(
                ownerPID: owner, currentPID: 20, isOnScreen: onScreen, layer: layer,
                frame: CGRect(x: -900, y: 100, width: 800, height: 500)
            )
        }
        XCTAssertTrue(visible())
        XCTAssertFalse(visible(owner: nil))
        XCTAssertFalse(visible(owner: 20))
        XCTAssertFalse(visible(onScreen: false))
        XCTAssertFalse(visible(layer: 20))
    }

    func testLandscapeAndPortraitPreviewsKeepAspectRatio() {
        let landscape = SourcePickerRules.previewSize(for: CGSize(width: 3840, height: 2160))
        XCTAssertEqual(landscape?.width, 640)
        XCTAssertEqual(landscape?.height, 360)
        let portrait = SourcePickerRules.previewSize(for: CGSize(width: 1080, height: 1920))
        XCTAssertEqual(portrait?.width, 360)
        XCTAssertEqual(portrait?.height, 640)
        XCTAssertNil(SourcePickerRules.previewSize(for: .zero))
        XCTAssertNil(SourcePickerRules.previewSize(for: CGSize(width: CGFloat.nan, height: 20)))
    }
}
