"""Run with python3 Tests/SyncAnalysis/test_check_sync.py. Creates only synthetic media."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

CHECKER = Path(__file__).resolve().parents[2] / "script/check_sync.py"
CUES = (1, 3, 5, 7, 11, 13, 15, 17)


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", *args], check=True)


def fixture(path):
    def gate(duration):
        return "+".join(f"between(t,{t},{t + duration})" for t in CUES)

    flashes = f"drawbox=x=120:y=90:w=80:h=60:color=white:t=fill:enable='{gate(0.15)}'"
    tone = f"sin(2*PI*1000*t)*({gate(0.08)})"
    impulse = "0.4*sin(2*PI*4321*t)*between(t,9.3,9.325)"
    ffmpeg("-f", "lavfi", "-i", "color=c=black:s=320x240:r=30:d=18," + flashes,
           "-f", "lavfi", "-i", f"aevalsrc='0.25*{tone}':s=48000:d=18",
           "-itsoffset", "0.095", "-f", "lavfi", "-i", f"aevalsrc='0.02*{tone}+{impulse}':s=48000:d=18",
           "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=18",
           "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:a",
           "-c:v", "mpeg4", "-c:a", "aac", str(path))


class SyncAnalysisTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.folder = Path(temp.name)
        cls.source = cls.folder / "sync sample.mov"
        fixture(cls.source)

    def check(self, path, *options, status=0):
        result = subprocess.run([sys.executable, str(CHECKER), str(path), "--json", *options],
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return json.loads(result.stdout)

    def test_distinct_stream_timestamps_silence_and_clap(self):
        result = self.check(self.source, "--camera-offset", "0.25", status=1)
        self.assertFalse(result["camera_sync_verified"])
        self.assertEqual(len(result["flashes_s"]), 8)
        first, second, silent = result["audio"]
        self.assertEqual(len(first["pairs"]), 8)
        self.assertAlmostEqual(first["median_ms"], 0, delta=11)
        self.assertEqual(first["clap_candidates"], [])
        self.assertEqual(len(second["pairs"]), 8)
        self.assertAlmostEqual(second["median_ms"], 95, delta=11)
        clap = second["clap_candidates"][0]
        self.assertAlmostEqual(clap["time_s"], 9.395, delta=0.03)
        self.assertAlmostEqual(clap["camera_s"], 9.645, delta=0.03)
        self.assertEqual(silent["pairs"], [])
        self.assertIsNone(silent["median_ms"])

    def test_mixed_mp4_audio_and_tolerance(self):
        mixed = self.folder / "mixed.mp4"
        ffmpeg("-i", str(self.source), "-filter_complex", "[0:a:0][0:a:1]amix=inputs=2[mix]",
               "-map", "0:v", "-map", "[mix]", "-c:v", "copy", "-c:a", "aac", str(mixed))
        result = self.check(mixed, "--limit-ms", "20")
        self.assertEqual(len(result["audio"]), 1)
        self.assertEqual(len(result["audio"][0]["pairs"]), 8)
        self.assertTrue(result["audio"][0]["clap_candidates"])
        delayed = self.folder / "delayed.mp4"
        ffmpeg("-i", str(self.source), "-map", "0:v", "-map", "0:a:1", "-c", "copy", str(delayed))
        self.check(delayed, "--limit-ms", "20", status=1)

    def test_no_audio_and_unrelated_roi_are_unverified(self):
        video = self.folder / "silent.mov"
        ffmpeg("-i", str(self.source), "-map", "0:v", "-c", "copy", str(video))
        result = self.check(video, "--roi", "0,0,0.1,0.1", status=1)
        self.assertEqual(result["flashes_s"], {})
        self.assertEqual(result["audio"], [])
        self.assertIsNone(result["estimated_clap_cue_s"])


if __name__ == "__main__":
    unittest.main()
