#!/usr/bin/env python3
"""Measure a local capture of Glidecut's 18-second sync target.

    python3 script/check_sync.py recording.mov --camera-offset 0.25
    python3 script/check_sync.py export.mp4 --json

Requires Python 3, ffmpeg and ffprobe. No playback. Times are relative to the
movie presentation timeline. Positive A−V means the sound arrives late. Exit
1 indicates missing pairs or an explicitly requested tolerance was exceeded.
A detected tone does not establish which input produced it in a mixed file.
"""
import argparse
from array import array
import json
import math
from pathlib import Path
import re
from statistics import median
import subprocess
import sys

CUES = (1, 3, 5, 7, 11, 13, 15, 17)
RATE = 16000
BLOCK = RATE // 100  # 10 ms, exactly ten cycles of the 1 kHz tone


def run(*args):
    proc = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True)
    if proc.returncode:
        raise ValueError(proc.stderr.decode(errors="replace").strip() or f"{args[0]} failed")
    return proc.stdout


def decode(path, *options):
    # Keep stream offsets and irregular screen frame timestamps on one clock.
    return run("ffmpeg", "-nostdin", "-v", "error", "-copyts", "-start_at_zero",
               "-protocol_whitelist", "file,pipe", "-i", str(path), *options, "-")


def flashes(path, roi):
    x, y, width, height = roi
    filters = (f"crop=iw*{width}:ih*{height}:iw*{x}:ih*{y},scale=48:48:flags=area,"
               "format=yuv420p,signalstats,metadata=mode=print:key=lavfi.signalstats.YAVG:file=-")
    metadata = decode(path, "-map", "0:v:0", "-an", "-vf", filters, "-f", "null")
    frames = re.findall(rb"pts_time:(\S+)\s+lavfi.signalstats.YAVG=(\S+)", metadata)
    if not frames:
        raise ValueError("No timed video frames. Check the video stream and ROI.")
    # Use changes from the preceding dark frame instead of a fixed white
    # threshold so a partly covered target still works on a large display.
    times = []
    previous = float(frames[0][1])
    onset = None
    for timestamp, value in frames:
        time, luma = float(timestamp), float(value)
        if luma - previous > 42 and onset is None:
            onset = time
        if onset is not None:
            if previous - luma > 42 and 0.04 <= time - onset <= 0.32:
                times.append(onset)
                onset = None
            elif time - onset > 0.32:
                onset = None
        previous = luma
    return times


def align(times):
    """Find the phase with the most hits in the target's 2 s / 4 s pattern."""
    def pairs(origin):
        matches = {}
        for cue in CUES:
            closest = min(times, key=lambda t: abs(t - origin - cue))
            if abs(closest - origin - cue) < 0.18:
                matches[cue] = closest
        return matches

    def score(matches):
        offsets = [time - cue for cue, time in matches.items()]
        origin = median(offsets)
        return len(offsets), -sum(abs(offset - origin) for offset in offsets)

    choices = (pairs(time - cue) for time in times for cue in CUES)
    return max(choices, key=score, default={})


def audio_blocks(path, index):
    # Apply each track's edit list and pad leading silence before comparing
    # timestamps. Never align individual tracks by the first audio packet.
    raw = decode(path, "-map", f"0:{index}", "-vn", "-ac", "1", "-af",
                 f"aresample={RATE}:async=1:first_pts=0", "-f", "f32le")
    samples = array("f", raw)
    if sys.byteorder != "little":
        samples.byteswap()
    coefficient = 2 * math.cos(2 * math.pi * 1000 / RATE)
    blocks = []
    for i in range(0, len(samples) - BLOCK + 1, BLOCK):
        # Goertzel power at 1 kHz separates the tone from broadband claps.
        a = b = power = peak = 0.0
        for value in samples[i:i + BLOCK]:
            a, b = value + coefficient * a - b, a
            power += value * value
            peak = max(peak, abs(value))
        rms = math.sqrt(power / BLOCK)
        narrow = math.sqrt(max(0, 2 * (a * a + b * b - coefficient * a * b))) / BLOCK
        blocks.append((i / RATE, rms, peak, narrow))
    return blocks


def beeps(blocks):
    times = []
    start = None
    for time, rms, _, narrow in blocks + [(len(blocks) / 100, 0, 0, 0)]:
        if narrow >= max(0.0005, 0.48 * rms):
            if start is None:
                start = time
        elif start is not None:
            if 0.025 <= time - start <= 0.22:
                times.append(start)
            start = None
    return times


def clap_candidates(blocks, cue, offset):
    if cue is None:
        return []
    nearby = [b for b in blocks if abs(b[0] - cue) < 1.4]
    if not nearby:
        return []
    floor = max(0.001, 4 * median(b[1] for b in nearby))
    candidates = []
    for time, rms, peak, narrow in sorted(nearby, key=lambda b: -b[2]):
        if rms < floor or narrow > rms * 0.48:
            continue
        if any(abs(c["time_s"] - time) < 0.25 for c in candidates):
            continue
        item = {"time_s": time, "peak_dbfs": round(20 * math.log10(peak), 1)}
        if offset is not None:
            item["camera_s"] = round(time + offset, 4)
        candidates.append(item)
        if len(candidates) >= 3:
            break
    return candidates


def analyze(path, roi, offset):
    info = json.loads(run("ffprobe", "-v", "error", "-protocol_whitelist", "file,pipe",
                          "-show_entries", "stream=index,codec_type", "-of", "json", str(path)))
    audio = [s["index"] for s in info["streams"] if s["codec_type"] == "audio"]
    video = align(flashes(path, roi))
    # Require the distinctive missing ninth-second flash before suggesting
    # a clap window. A short trimmed excerpt may have an ambiguous phase.
    clap = None
    if 7 in video and 11 in video and len(video) >= 5:
        clap = median(time - cue for cue, time in video.items()) + 9
    tracks = []
    for index in audio:
        blocks = audio_blocks(path, index)
        tones = beeps(blocks)
        loudest = max(blocks, key=lambda b: b[2], default=None)
        peak = None
        if loudest and loudest[2] > 0:
            peak = {"time_s": loudest[0], "peak_dbfs": round(20 * math.log10(loudest[2]), 1)}
        pairs = []
        for cue, flash in video.items():
            tone = min(tones, key=lambda t: abs(t - flash), default=None)
            if tone is not None and abs(tone - flash) <= 0.6:
                pairs.append({"cue": cue, "flash_s": flash, "tone_s": tone,
                              "delta_ms": round((tone - flash) * 1000, 1)})
        deltas = [p["delta_ms"] for p in pairs]
        tracks.append({"index": index, "tones_s": tones, "peak": peak, "pairs": pairs,
                       "median_ms": round(median(deltas), 1) if deltas else None,
                       "max_abs_ms": max(map(abs, deltas), default=None),
                       "clap_candidates": clap_candidates(blocks, clap, offset)})
    return {"flashes_s": video, "estimated_clap_cue_s": clap, "audio": tracks,
            "camera_sync_verified": False}


def report(data):
    print(f"Matched {len(data['flashes_s'])}/8 flashes. A−V in ms, positive = audio late.")
    print("Timing resolution: one source frame for video, 10 ms for audio.")
    if data["estimated_clap_cue_s"] is not None:
        print(f"Estimated clap cue {data['estimated_clap_cue_s']:.3f} s. Inspect the clap itself, not the cue.")
    if not data["audio"]:
        print("No audio streams. A/V sync unverified.")
    for track in data["audio"]:
        pairs = track["pairs"]
        print(f"Audio stream 0:{track['index']} | {len(track['tones_s'])} tones | {len(pairs)}/8 pairs")
        peak = track["peak"]
        if peak:
            print(f"  Mono peak {peak['peak_dbfs']:.1f} dBFS at {peak['time_s']:.3f} s")
        if pairs:
            print("  flash (s)   tone (s)    A−V (ms)")
            for pair in pairs:
                print(f"  {pair['flash_s']:9.3f}  {pair['tone_s']:9.3f}  {pair['delta_ms']:+10.1f}")
            print(f"  Median {track['median_ms']:+.1f} ms, max absolute {track['max_abs_ms']:.1f} ms")
        else:
            print("  No matches within ±600 ms. A/V sync unverified.")
        if not track["clap_candidates"]:
            print("  No reliable clap candidate.")
        for candidate in track["clap_candidates"]:
            camera = f", camera sidecar {candidate['camera_s']:.3f} s" if "camera_s" in candidate else ""
            print(f"  Possible clap {candidate['time_s']:.3f} s ({candidate['peak_dbfs']} dBFS{camera})")
    print("Mixed audio cannot identify individual inputs. Camera sync needs visual confirmation of hand contact.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("movie", type=Path)
    parser.add_argument("--roi", default="0.44,0.44,0.12,0.12", help="normalized x,y,width,height from top left")
    parser.add_argument("--camera-offset", type=float, help="camera.json offset in seconds, for the original MOV only")
    parser.add_argument("--limit-ms", type=float, help="fail if any matched absolute delta exceeds this value")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    try:
        roi = tuple(float(s) for s in args.roi.split(","))
        x, y, w, h = roi
        if not (0 <= x < x + w <= 1 and 0 <= y < y + h <= 1):
            raise ValueError("ROI must be a positive rectangle inside the video.")
        if args.limit_ms is not None and not (0 <= args.limit_ms < math.inf):
            raise ValueError("Timing tolerance must be finite and nonnegative.")
        if args.camera_offset is not None and not math.isfinite(args.camera_offset):
            raise ValueError("Camera offset must be a finite number of seconds.")
        if not args.movie.is_file():
            raise ValueError("Choose a local MOV or MP4 file.")
        result = analyze(args.movie.resolve(), roi, args.camera_offset)
    except (ValueError, OSError) as error:
        parser.error(str(error))
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        report(result)
    complete = result["audio"] and all(len(track["pairs"]) == len(CUES) and (
        args.limit_ms is None or track["max_abs_ms"] <= args.limit_ms) for track in result["audio"])
    return 0 if complete else 1


if __name__ == "__main__":
    sys.exit(main())
