"""Compare decoded system and mic cues with the rendered screen and camera."""
from array import array
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "script"))
import check_sync as sync

SCREEN_ROI = (0.44, 0.44, 0.12, 0.12)
# Inside the bottom-left camera circle, away from its bright border.
OVERLAY_ROI = (0.06, 0.80, 0.06, 0.07)


def require(condition, reason):
    if not condition:
        sys.exit("FAIL. " + reason)


def transient(path, track):
    # Put decoded PCM on the movie presentation clock, including edit lists.
    rate = 48_000
    raw = sync.decode(path, "-map", f"0:{track['index']}", "-vn", "-ac", "1", "-af",
                      f"aresample={rate}:async=1:first_pts=0", "-f", "f32le")
    pcm = array("f", raw)
    if sys.byteorder != "little":
        pcm.byteswap()
    # There is no beep near the midpoint. Use the first sample at 20% of
    # the local peak to ignore low-amplitude pre-echo from AAC compression.
    candidate = track["clap_candidates"][0]["time_s"]
    lo = max(0, round((candidate - 0.25) * rate))
    hi = min(len(pcm), round((candidate + 0.25) * rate))
    threshold = max(map(abs, pcm[lo:hi]), default=0) * 0.2
    require(threshold > 0.005, f"No audible transient in {path}")
    onset = next(i for i in range(lo, hi) if abs(pcm[i]) >= threshold)
    return onset / rate


def check_format():
    info = json.loads(sync.run("ffprobe", "-v", "error", "-protocol_whitelist", "file,pipe",
                               "-show_entries", "stream=codec_name,codec_type,duration,channels,width,height",
                               "-of", "json", "export.mp4"))
    video = [s for s in info["streams"] if s["codec_type"] == "video"]
    audio = [s for s in info["streams"] if s["codec_type"] == "audio"]
    require(len(video) == len(audio) == 1, "Expected one video and one mixed audio stream.")
    require(video[0]["codec_name"] == "h264" and (video[0]["width"], video[0]["height"]) == (900, 520),
            "Expected a 900 × 520 H.264 export.")
    require(audio[0]["codec_name"] == "aac" and audio[0]["channels"] == 2, "Expected stereo AAC output.")
    require(all(abs(float(s["duration"]) - 17) <= 0.04 for s in video + audio),
            "Exported audio and video should each last 17 seconds.")
    return info["streams"]


def main():
    streams = check_format()
    source = sync.analyze("screen.mov", SCREEN_ROI, 0.4)
    output = sync.analyze("export.mp4", SCREEN_ROI, None)
    require(len(source["audio"]) == 2 and len(output["audio"]) == 1, "Unexpected audio track count.")
    system, mic = source["audio"]
    mixed = output["audio"][0]
    require(len(system["pairs"]) == 8 and not system["clap_candidates"], "Unexpected system cues.")
    require(not mic["tones_s"] and len(mic["clap_candidates"]) == 1, "Expected one isolated mic impulse.")
    require(len(mixed["pairs"]) == 8 and len(mixed["clap_candidates"]) == 1,
            "Expected eight beeps and one impulse in the mixed track.")
    require(all(abs(p["flash_s"] - (p["cue"] - 0.5)) < 0.001 for p in mixed["pairs"]),
            "Screen flashes do not line up with the half-second trim.")
    camera_flashes = sync.flashes("screen.camera.mov", SCREEN_ROI)
    overlay_flashes = sync.flashes("export.mp4", OVERLAY_ROI)
    require(len(camera_flashes) == len(overlay_flashes) == 1,
            f"Expected one flash in each camera region. Got {camera_flashes} and {overlay_flashes}.")
    camera, overlay = camera_flashes[0], overlay_flashes[0]
    mic_time = transient("screen.mov", mic)
    clap = transient("export.mp4", mixed)
    delta = 1000 * (clap - overlay)

    result = {
        "source": source, "output": output, "export_streams": streams,
        "synthetic_transient": {
            "mic_input_s": mic_time, "camera_input_s": camera, "overlay_output_s": overlay,
            "mic_output_s": clap, "mic_minus_overlay_ms": delta
        }
    }
    Path("measurements.json").write_text(json.dumps(result, indent=2) + "\n")
    print("Independent synthetic camera and microphone measurement")
    print("Raw system track has eight paired cues. Raw mic track has one impulse and no beeps.")
    print(f"Raw mic onset {mic_time:.6f} s. Raw camera flash {camera:.6f} s. Camera offset +0.400 s.")
    print(f"Expected onset 8.500000 s. Observed mixed mic {clap:.6f} s and overlay {overlay:.6f} s.")
    print(f"Mic minus camera {delta:+.3f} ms. Video sampled at 30 fps. PCM threshold at 20% peak, 48 kHz.")
    require(abs(mic_time - 9) < 0.002 and abs(camera - 9.4) < 0.001, "Invalid input cue alignment.")
    require(abs(overlay - 8.5) < 0.034 and abs(clap - 8.5) <= 0.04 and abs(delta) <= 40,
            "Camera or mic cue exceeds the timing tolerance.")
    print("PASS. All eight beep/flash pairs and the camera/mic pair agree within 40 ms.")


if __name__ == "__main__":
    main()
