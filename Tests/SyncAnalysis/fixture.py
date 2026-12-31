"""Produce separate screen, system, mic and camera signals for the export test."""
from array import array
from math import exp
import random
import subprocess
import sys
import wave


def microphone():
    # A deterministic broadband transient. Its peak follows 9 s of digital silence.
    rate = 44_100
    samples = array("h", [0]) * (18 * rate)
    rng = random.Random(78341)
    samples[9 * rate] = 30_000
    for i in range(1, round(0.015 * rate)):
        samples[9 * rate + i] = int(26_000 * exp(-i / (rate * 0.0035)) * rng.uniform(-1, 1))
    if sys.byteorder != "little":
        samples.byteswap()
    with wave.open("mic.wav", "wb") as handle:
        handle.setparams((1, 2, rate, len(samples), "NONE", "uncompressed"))
        handle.writeframes(samples.tobytes())


def encode(*args):
    subprocess.run(["ffmpeg", "-nostdin", "-n", "-v", "error", *args], check=True)


def main():
    cues = subprocess.check_output(["./SyncExport", "--wave"], text=True).strip()
    if cues != "1,3,5,7,11,13,15,17":
        sys.exit("Unexpected sync target cue sequence")
    microphone()

    # Prefer the capture codec when available. Stock FFmpeg's MPEG-4 encoder
    # also produces a readable input on Macs without the optional x264 codec.
    encoders = subprocess.check_output(["ffmpeg", "-hide_banner", "-encoders"], text=True)
    video = ["-c:v", "libx264", "-preset", "veryfast"] if " libx264 " in encoders else ["-c:v", "mpeg4"]
    print(f"Encoding synthetic inputs with {video[1]}")

    # Sample the target's 150 ms white rectangle on a 30 Hz screen timeline.
    on = "+".join(f"between(n,{t},{t + 4})" for t in (int(cue) * 30 for cue in cues.split(",")))
    screen = ("color=c=black:s=900x520:r=30:d=18,"
              f"drawbox=x=216:y=158:w=468:h=204:color=white:t=fill:enable='{on}'")
    encode("-f", "lavfi", "-i", screen, "-i", "system.wav", "-i", "mic.wav",
           "-map", "0:v", "-map", "1:a", "-map", "2:a", *video,
           "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a:0", "192k", "-b:a:1", "96k",
           "-metadata:s:a:0", "handler_name=System", "-metadata:s:a:1", "handler_name=Microphone",
           "screen.mov")

    # Camera starts 12 frames before the screen and flashes at its own t = 9.4 s.
    camera = ("color=c=black:s=640x360:r=30:d=18.4,"
              "drawbox=color=white:t=fill:enable='between(n,282,286)'")
    encode("-f", "lavfi", "-i", camera, *video, "-pix_fmt", "yuv420p", "-an", "screen.camera.mov")


if __name__ == "__main__":
    main()
