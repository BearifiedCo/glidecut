# Synthetic sync regression

Run these optional checks from the Glidecut project root. They use generated media and never open a capture session, launch the sync target or play sound. They measure the editor and export pipeline. Live capture latency, permissions and device drift still require a recording with consent.

## Run

Use the app's macOS and Xcode toolchain plus Python 3, FFmpeg and ffprobe on your PATH. The Python code uses the standard library. The fixture uses FFmpeg's built-in MPEG-4 video encoder when the FFmpeg build lacks x264. The exported MP4 always goes through Glidecut.

```sh
./Tests/SyncAnalysis/run.sh
```

The script prints a private, unique directory under `.build/` for each run. It exits with a failure status if a tool is missing, compilation or rendering fails, or the measurements fall outside the limits. A passing run leaves these files for inspection.

| File | What it contains |
| --- | --- |
| `report.txt` | Individual cue times, differences and pass result |
| `measurements.json` | Input and output analysis, exported stream metadata and independent camera measurements |
| `screen.mov` | Synthetic screen with separate stereo system and mono microphone tracks |
| `screen.camera.mov` | Synthetic camera with one white flash |
| `screen.camera.json`, `screen.cursor.json` | Camera alignment and eight clicks saved by Glidecut |
| `export.mp4` | The trimmed, zoomed and mixed 17-second result |

Run the analyzer's own unit tests separately if needed. These check silence, deliberately delayed tracks and unrelated image regions.

```sh
python3 Tests/SyncAnalysis/test_check_sync.py
```

## What the test measures

1. The Swift driver uses the waveform generator from `script/sync_target.swift`. Eight 1 kHz beeps pair with center flashes in an 18-second screen movie. The system track is stereo at 48 kHz. The 44.1 kHz mono microphone track contains one broadband impulse at 9 seconds.
2. The camera starts 0.4 seconds earlier than the screen. Its flash at camera time 9.4 seconds lines up with the microphone impulse. The test saves and reloads both sidecars, applies 1.8× automatic zoom and exports the interval from 0.5 to 17.5 seconds using the production Swift files.
3. `script/check_sync.py` must find all eight system cues in the mixed MP4, each with an absolute audio/video difference of at most 40 ms. The detector measures tones in 10 ms blocks and samples video at 30 frames per second. A positive difference means audio arrived later.
4. `verify.py` separately checks the camera region, the two raw audio tracks, decoded impulse timing, output dimensions, codecs and duration. The camera flash must appear within one video frame of 8.5 seconds, and the mixed impulse must be within 40 ms of both 8.5 seconds and the flash. Sample-level timestamps do not imply subframe video accuracy.

The general analyzer leaves `camera_sync_verified` false for real-world captures. The independent `synthetic_transient` measurements rely on the known signals and camera position in this fixture.
