# Glidecut

Made by [Bearified.co](https://www.bearified.co/).
Glidecut is a native macOS recorder and single-clip editor. Capture a display or window with optional microphone, system audio and camera. Check live levels before and during recording, then trim and export an MP4 with smooth cursor-focused zooms and an adjustable camera overlay. The app uses SwiftUI, AppKit, ScreenCaptureKit, AVFoundation and Core Image. It has no third-party dependencies, account requirement or upload service.

## Source and support

The complete recorder and editor build from this source tree. Source builds keep every feature available under the [MIT license](LICENSE). Official Mac App Store and direct builds keep free recording and 1080p export, and gate the Pro features listed in the v0.3 plan. An account is optional.

For a bug report or feature request, see [Contributing](CONTRIBUTING.md). You can also [contact Bearified](https://www.bearified.co/#colophon) about Glidecut. Please leave out private recordings and logs. See [Security](SECURITY.md) for handling private test material and the [release checklist](docs/Release.md) for distribution steps.

## Build and run

Use macOS 15 or later and Xcode 16.2 or later with a macOS 15.2+ SDK and Swift toolchain. The package targets macOS 15 in Swift 5 language mode. The local build was tested on Apple silicon with Xcode 26.6.

For a first build or a code change, run the following from the project root in Terminal.

```sh
./script/build_and_run.sh --verify
```

The script builds the SwiftPM executable, stages the assets in `dist/Glidecut.app`, signs locally with an ad hoc signature and verifies the running copy by path, process and bundle ID. It stops if Glidecut or an older Glidecut Screen build is open. Save any work and quit before rebuilding. Use **one** app at `dist/Glidecut.app`. For everyday use, run `./script/build_and_run.sh --open` or double-click that app. This reuses the build without signing again. The script never changes privacy permissions or installs software.

| Command | Purpose |
| --- | --- |
| `./script/build_and_run.sh` | Build and open the app |
| `./script/build_and_run.sh --open` | Open the existing app without rebuilding |
| `./script/build_and_run.sh --build` | Build the app bundle without launching |
| `open dist/Glidecut.app` | Reopen the existing build |
| `swift test` | Run the automated suite without live capture |
| `./script/build_and_run.sh --debug` | Launch the bundled executable in LLDB |

Open `Package.swift` in Xcode for source navigation and tests. Use the bundled app for recording. Running the raw SwiftPM executable skips the bundle metadata and media resources.

## Try the editor without permissions

Choose **Try example**. The bundled 11-second silent movie shows a fictional design app and a separate animated presenter. Play it with **Space**, scrub to a palette change and try different zoom amounts. Choose Circle, Square or Rectangle. Drag the presenter in the preview, resize it or hide it. This example uses only bundled files and needs no device access. Drag the two mint handles to select a range. Choose **Export MP4** and then **Show export in Finder**.

Use **Open movie** or drop a single local MOV or MP4 file onto the recorder. Open the main MOV to load its matching cursor data and camera take when available. Ordinary movies still support playback, trimming and export. MP4 files open with their existing framing, so reopening a finished export does not apply zoom a second time.

## Record

For a **silent screen recording**, leave Microphone, System audio and Camera off. These switches start off. Enable **Auto zoom** to mark mouse clicks. Device names can appear in the menus without opening those devices. Silent takes skip camera setup, audio monitoring and the recording meter.

1. On macOS 15.2 or later, choose **Entire screen** to record the desktop and switch between apps, or **Choose window** to isolate one window. These buttons appear when full preview access is unavailable. For the whole screen, choose the display sharing button in the macOS picker. **Show All Windows** only reveals windows. Check that Glidecut shows the display name, resolution and notice about everything visible before starting. Close or hide private material first. **Clear selection** releases the choice. After a take, select it again.
2. To browse all previews or use macOS 15.0–15.1, choose **Allow screen access**. If needed, open **System Settings** and review **Privacy & Security → Screen & System Audio Recording**. After you approve, use **Check again** or **Restart Glidecut**. The restart opens this exact app without rebuilding. It turns off live previews and is available only from the idle recorder.
3. When browsing previews, choose **Entire screen** or **Windows** and click a preview. The main display is the initial selection. Select a window explicitly. If it disappears, Glidecut leaves the selection empty so you can choose another source. The refresh button updates the available sources and their still images. In this preview browser Glidecut excludes its windows from display capture and the window list.
4. In **Inputs**, choose a microphone and camera by name or use **System default**. The menus can include built-in, USB, Continuity and virtual devices available to AVFoundation. Choosing a name leaves that device selected if it disconnects. Reconnect it or choose another device. The refresh icon beside **Inputs** reloads devices and restarts audio monitoring.
5. Turn on only the inputs you need. **Microphone** and **Camera** each request macOS access on first use. If denied, use the corresponding link to review access yourself, then turn the switch on again. The microphone meter and camera preview go live immediately. Choose **Circle**, **Square** or **Rectangle** and a size. **System audio** needs screen access and a selected display or window. These previews do not write recordings to disk.
6. Leave **Auto zoom** on to save cursor positions and click timing for editing. Turn it off before recording to skip this tracking. The system pointer remains visible in the original movie. Turn on **Limit to 1080p** to reduce recording and export work on large screens. Check the planned pixel size below the switch. The default preserves more detail for close zooms.
7. Set an optional **Auto-stop** interval and click **Start recording**. The recorder minimizes or hides. Wait for **REC** and the elapsed time in the menu bar. Click **Stop** there to save immediately, or right-click the Dock icon and choose **Stop and Save**. Auto-stop requests a normal save, so the duration is approximate. It resets to **Off** after each take. Quitting during startup cancels setup. If recording has already started, Quit stops the take and waits for the movie and its companion files to save. Glidecut stays open if a save fails or an interrupted start leaves a partial file to review.
8. Stopping or opening a movie turns all three optional inputs off. Device choices are remembered for this launch. Turn the inputs back on for the next take.

### Recording status and camera placement

The menu bar shows **Idle** or **Preview** while the recorder is set up. **Preview** means optional inputs are armed. Check the live meters and preview for incoming data. Click the status to show Glidecut, start a configured take or **Reveal This Copy in Finder**. **Starting…** changes to a red **REC** timer with a one-click **Stop** once the writer starts. Wait for **Saving…** to finish before closing the app. The window header also shows the state. The menu bar can be hidden in full screen or crowded on small displays. The Dock menu remains available.

- **Window or display from the preview browser** — Drag the floating camera by its picture. A separate camera movie keeps the final position editable for the whole take. Moving during a take sets the final position. It does not animate the camera path. Optional audio meters and Stop appear in a separate panel.
- **Entire screen through the macOS picker** — The display includes floating windows. **Live on screen** captures the draggable camera directly, including its movements. It zooms with the screen and can’t be moved or hidden afterward. **Edit later** keeps the live camera off the display and saves a separate editable camera movie. The audio panel stays hidden for this display mode. Other windows you bring up can appear in the take.

### If Quit & Reopen leaves you on the setup screen

Use **Check again** to recheck existing access without a new request. After an in-app restart this option appears alongside **Show this build in Finder**. Opening the editor, starting a take, switching to the system picker or restarting retires pending setup requests. A delayed approval cannot start listing windows in the editor. Return to **Recorder** to refresh the current permission state.

When macOS quits Glidecut without bringing it back, open `dist/Glidecut.app` again without rebuilding. When it is already running, use **Restart Glidecut** from the recorder or app menu. If the switch is on and the app still reports no access, use **Show this build in Finder** after a restart to identify the exact copy. An ad hoc signature can change with each build, so the visible switch may refer to an earlier copy. Only you can review or update your grants. The macOS picker is also available for a single source on macOS 15.2 or later.

For another recording with the same build, reopen `dist/Glidecut.app` directly. Rebuilding an ad hoc app can invalidate prior approvals. The input switches turn off after recording even when access is already granted.

Camera and microphone requests have separate **Cancel** controls. Cancel immediately disarms the input. A late grant cannot activate a canceled input. If macOS still has the dialog open, turning the same switch back on resumes that request. An existing approval needs no new request. **Try example** remains available while those requests are pending.

### Check the sound

Speak into the microphone and play a sound in the selected source. Each bar measures the peak of its own audio samples in dBFS. A bright segment holds recent peaks. Amber and red warn that the signal is approaching full scale. **Waiting** means no samples have arrived yet. **Silent** means samples are arriving at or below the −60 dBFS floor. **No data** means samples stopped arriving for about 0.75 seconds. **Off** means the input is disabled.

During recording both meters use the same ScreenCaptureKit stream as the movie writer. System audio follows the display or window filter and excludes Glidecut's own audio. There is no speaker or hardware loopback selector. Silence unrelated apps before recording because window capture may include other sounds from the same app.

### Original files

Glidecut saves to `~/Movies/Glidecut/`. Click the folder in the recorder to open it. Keep the matching files together when moving or renaming a recording.

New recording folders and cursor files are private to your account. Existing folder permissions stay unchanged. Glidecut checks free space on the recording volume before starting and about every five seconds during a take. If reported free space drops below 256 MiB it requests a normal stop and save. This is a best effort. A sudden disk failure, another app filling the disk or an unavailable free-space reading can still interrupt a save.

| Example filename | Contents |
| --- | --- |
| `Example.mov` | Screen or window with the selected audio |
| `Example.cursor.json` | Optional elapsed times, normalized cursor positions and click flags. No keystrokes |
| `Example.camera.mov` | Optional full-frame camera video without audio |
| `Example.camera.json` | Timing, shape, size and drag position of an editable camera |

Treat these files as private. In editable mode the camera starts just before the screen and the original camera movie includes the full frame, even areas outside the selected shape. Hiding the overlay leaves this file intact. Share the exported MP4 to share only the rendered selection and visible overlay.

## Edit and export

- Click the filmstrip to seek. Drag either trim handle, or click to focus a handle or playhead and use the arrow keys. The minimum selection is 0.1 seconds, or the full clip when shorter.
- **Auto zoom** eases toward clicks and deliberate pauses after movement. It groups nearby interactions, smooths panning and keeps the crop within the frame. Choose 1.4×, 1.8×, 2.2× or 2.6×. The filmstrip shows the original framing. The viewer and export use the same camera path on the original timeline.
- **Click marks** are mint dots above the filmstrip. Nearby clicks can share a dot. The count covers only the selected trim. Use the arrows beside it to inspect the previous or next click, even with zoom turned off. Pauses can trigger zoom without adding a click.
- **Camera** lets you show or hide a separate camera take. Choose Circle, Square or a 16:9 Rectangle and pick a size. Drag the picture directly in the preview or focus it and use the arrow keys. Hold Shift for larger steps. The overlay stays fixed while the screen zooms behind it. The preview and export share a single placement for the clip.
- **Audio sync** appears for movies with sound. If you hear a beep before a flash, choose **Later** to delay sound by 33 ms. If sound trails the picture, choose **Earlier**. The stepper adjusts by 1 ms up to ±500 ms. **Reset** returns to zero. The same shift applies to all audio tracks in preview and export. Audio moved outside the selected picture is clipped. The app never applies a calibration automatically.
- **Export MP4** writes a new H.264 movie with audio when present. Rendering uses a temporary file beside the destination. The app publishes the completed file only on success and protects the original. Canceling an export leaves an existing destination intact.
- **Recorder** leaves the editor. Export before going back or quitting. Trim, zoom, audio sync and camera edits are session-only. Original recordings and their companion files are preserved.

| Shortcut | Action |
| --- | --- |
| ⇧⌘R | Start or stop recording while Glidecut is frontmost |
| ⌘O | Open a movie from the recorder |
| Space | Play or pause the selection |
| ← / → | Move the focused timeline control by 1/30 second |
| ⇧← / ⇧→ | Move it by one second |
| ⌘E | Export |
| ⌘N | Return to the recorder |

## Validation

Run `swift test -Xswiftc -warnings-as-errors` for a strict build and test run. The suite covers simulated permission changes, device selection and disconnection, PCM peak measurement, rendered meter bars, decay and stale callbacks, capture settings, source filtering, cursor coordinates, occlusion, zoom timing and bounds, playback, thumbnail extraction, trim constraints, file handling and cancellation. Media tests generate small movies, decode frames to compare preview and export crops, and check the mixed audio for two distinct test tones. Camera tests check rendered pixels, timing offsets and trim alignment. Editor tests also exercise the bundled example.

On an Apple silicon Mac, a live recording of the Sync Target window captured stereo system audio and exported to an 1800 × 1104 MP4. The original and export both showed sound leading by about 32 ms at the median. With **Later** applied once, four different trims matched all eight pairs within 25 ms on each export. This measurement applies only to that take. Separate MacBook Pro microphone and FaceTime HD Camera takes were saved and exported. The microphone captured a quiet signal. The camera source was too dark to verify motion or a clap. Check the preview in good light before attempting the combined physical camera, microphone and system audio test.

### Check silent recording and zoom

Run `./Tests/ScreenAnalysis/check_clicks.sh` for a device-free regression. It draws a synthetic 18-second test movie, replays pointer observations through the sampler, saves and reloads cursor data, trims and exports at all five zoom settings including off. It checks every output frame timestamp, silence and the location and timing of five visual click responses. It prints the location of the MP4s under `.build/screen-qa/`. This test uses no live screen or input device.

For a live test, run `./script/open_sync_target.sh --click-test`. Use only the **Glidecut Sync Target** window showing **Follow the clicks**. The regular calibration window plays sounds, so check that the test says **SILENT TEST**. Keep the three optional input switches off and Auto zoom on. Start recording, click the five numbered targets in order with a short pause between each and stop from the menu bar. Compare the target counter with the editor's click count. Inspect each mark, trim both ends, export and confirm the click pulses remain visible. Reopen the original MOV and compare again.

### Measure sync locally

Use a quiet, non-sensitive setup and get permission from anyone in camera or microphone range. Run `./script/open_sync_target.sh` to open a test window. It plays eight short beeps accompanied by bright flashes. It leaves system volume unchanged.

1. Select **Windows → Glidecut Sync Target** or use **Choose window** and share only **Glidecut Sync Target**. Turn off **Auto zoom** for this measurement so the center stays fixed. Enable system audio, microphone and camera. Check that both devices are the ones you want.
2. Start recording and click the test window. Watch the system meter with each beep. Speak and clap once with your hands in camera view at the nine-second cue. Check the mic meter and live camera. Stop after the completion card.
3. Export with the camera visible. Check one raw MOV and its exported MP4 with `python3 script/check_sync.py "/path/to/file.mp4" --limit-ms 40`. These optional analysis tools require Python 3, FFmpeg and ffprobe. The app itself needs none of them.
4. Compare the eight tone and flash pairs, the camera image at hand contact and the clap transient. Positive differences mean the sound is late. The analyzer reports raw tracks separately and returns a nonzero exit code if any track lacks a pair. A microphone that cannot hear system beeps may still have captured the clap. The mixed MP4 alone cannot identify which input supplied a sound. Inspect the camera manually and report uncertainty if the hands are obscured.

Run `./Tests/SyncAnalysis/run.sh` for a repeatable [synthetic camera, zoom and audio regression](Tests/SyncAnalysis/README.md). It exercises the production export pipeline without opening real inputs. The 17-second test export matched all eight flash and tone pairs at the detector's resolution. The camera flash and simulated microphone impulse appeared within one frame of each other.

### Live verification checklist

Use a non-sensitive desktop and a short test recording with permission from everyone involved.

- Record a display with both audio switches off. Move and click near different corners. Stop from the menu bar and confirm the MOV, cursor file, playhead and focus position.
- Record one window, move it, and check that other windows stay outside the video. Repeat with tracking off. Verify that closing the captured window ends sharing or stop it manually.
- Select a named microphone and speak, then switch to another input if available. Test microphone alone, system audio alone, then both. Check both bars before and during recording. Check that each intended source is audible and synchronized in the exported MP4.
- Select a camera, confirm a live preview, then clap on camera and record a short take. Stop from the menu bar. Check that hardware turns off, an editable overlay appears only once and the clap matches the sound. Compare the camera timing before and after trimming. Check the export with the overlay both shown and hidden.
- Reopen the original, trim both ends, export and compare the preview with playback in QuickTime Player.

## MVP limits

- One display or visible application window, one microphone, one camera and one continuous trim range per recording. Choose devices before recording. No system-wide hotkey, multitrack editor or saved edit projects.
- The camera requests 720p when supported. Editable camera takes use separate screen and camera writers aligned by a host-clock offset. Timing is approximate, especially on macOS 15.0–15.1 and with high-latency devices. Long takes can drift. Audio sync can compensate for a shared constant delay. It cannot correct drift or adjust one input independently.
- SDR capture targets up to 30 fps. The default fits within 3840 × 2160. The optional limit fits within 1920 × 1080. Both support portrait orientation, preserve aspect ratio and leave small sources at native size apart from even-pixel rounding. Source size and hardware encoding support affect the result. Protected media may be unavailable. Multiple audio tracks are mixed at equal gain for preview and export.
- Glidecut samples cursor movement at about 30 Hz. While tracking, a passive mouse-down monitor uses event timestamps and positions from other apps. Until the first event arrives, aggregate counters provide a fallback. macOS can delay or merge those counts, so a fallback click may use a later pointer position. Glidecut ignores clicks outside the selected window and suppresses samples when it cannot verify window visibility. It never listens for keystrokes. Cursor data stops at two million saved positions, over 18 hours at 30 Hz. Video continues if this limit is reached. Cursor metadata above 256 MiB and linked metadata files are rejected. Resizes, changing display geometry or overlapping and translucent windows can affect focus. Movies without meaningful click or pause events keep their original framing.
- This is a local development build. macOS may request access again after a rebuild. Distribution signing and notarization are outside this MVP.

## Project layout

- `Sources/Glidecut/Capture/` contains permission checks, source and input discovery, live meters, screen and camera recorders and cursor tracking.
- `Sources/Glidecut/Editing/` contains the zoom plan, camera compositor, AVPlayer transport and shared rendering pipeline.
- `Sources/Glidecut/UI/` contains the recorder, access guide, editor and timeline. `Studio.swift` handles the recording lifecycle and `RecordingFiles.swift` manages originals, sidecars and exports.
- `Tests/GlidecutTests/` contains XCTest cases and synthetic fixtures.
- `Assets/` contains original artwork and two synthetic movies. The checked-in assets are ready to use. To regenerate them locally, run `swift script/make_icon.swift`, `swift script/make_sample.swift` and `swift script/make_camera_sample.swift` from the project root.
