# Contributing to Glidecut

Glidecut is a Swift package for macOS 15 and later. Use Xcode 16.2 or later with a macOS 15.2 or newer SDK. The app and Swift tests use Apple frameworks.

## Send feedback

In the official project repository, choose **New issue** and select the bug or feature form. If you are using a source ZIP before the repository opens, [contact Bearified](https://www.bearified.co/#colophon) and mention Glidecut. Describe what you tried, what happened and what you expected. For zoom feedback, include the approximate click time and whether you saw it in preview, export or both. You can refer to the sample timeline instead of sending a recording.

Keep private content, raw logs and device identifiers out of issues. For sensitive reports, see [Security](SECURITY.md).

## First change

1. Read the [README](README.md) and run the tests from the project root.
2. Reproduce the issue with **Try example** or a synthetic test fixture. You can test the editor without granting screen, microphone or camera access.
3. Make a focused change. Add a regression test for the case you reproduced. Run the full suite before submitting.

```sh
swift test -Xswiftc -warnings-as-errors
./script/build_and_run.sh --verify
```

Finish any recording or export before rebuilding. Quit the running copy first. The script stops if Glidecut is open. Use the app bundle for manual testing so macOS sees its usage descriptions and the editor can load the bundled assets.

For changes to the optional sync analyzer, use `python3 Tests/SyncAnalysis/test_check_sync.py` on a machine with Python 3, FFmpeg and ffprobe. These tests generate local synthetic recordings.

## What to check

| Area | Useful evidence |
| --- | --- |
| Capture and device selection | Simulate denial, disconnection, cancellation and stale callbacks. Keep automated tests free of hardware access. |
| Editing | Check trim boundaries and replay. Compare the same frame in preview and export, including camera placement and zoom near an edge. |
| File handling | Verify that originals survive cancellation, failed exports and name collisions. |
| Interface | Check keyboard controls, the minimum window size and accessibility labels. Use fictional content for screenshots. |

Use `Tests/GlidecutTests/SyntheticMovie.swift` for small media fixtures. Keep sensitive recordings and logs outside the project. For new source or test files, update the reviewed path list in `script/package_source.sh`. Original art and demo generators live in `script/`. Review regenerated assets and their metadata before changing any pinned checksums.

## Share a change

Describe the user-visible problem, your fix and the tests you ran. Include macOS and Xcode versions, and distinguish synthetic checks from a live recording. State any checks you skipped. Follow the [security guide](SECURITY.md) for sensitive reports and the [release checklist](docs/Release.md) for local packaging.
