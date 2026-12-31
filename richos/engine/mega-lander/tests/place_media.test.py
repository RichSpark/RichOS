"""Local media helpers, without an app launch or a network connection."""
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("media", Path(__file__).resolve().parents[2] / "skills/richplace/media.py")
media = importlib.util.module_from_spec(spec)
spec.loader.exec_module(media)


def active():
    pass


class Media(unittest.TestCase):
    def test_worker_yields_to_interactive_tasks(self):
        parent = os.nice(0)
        child = media.run([sys.executable, "-c", "import os; print(os.nice(0))"], active)
        self.assertGreaterEqual(int(child), min(parent + 10, 19))
        self.assertEqual(os.nice(0), parent)

    @unittest.skipUnless(shutil.which("ffmpeg"), "FFmpeg unavailable")
    def test_image_references_are_only_pixels_and_preview_keeps_alpha(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "image.png"
            rgba = bytes([22, 111, 233, 0, 192, 18, 12, 255])
            data = subprocess.check_output([*media.FFMPEG, "-f", "rawvideo", "-pix_fmt", "rgba",
                "-s", "2x1", "-i", "pipe:0", "-c:v", "png", "-f", "image2pipe", "-"], input=rgba)
            path.write_bytes(data + b"private trailing data")
            for preview in (False, True):
                clean = media.project_pixels(path, active, preview=preview)
                self.assertNotIn(b"private trailing data", clean)
                pixels = subprocess.check_output([*media.FFMPEG, "-i", "pipe:0", "-pix_fmt", "rgba",
                    "-f", "rawvideo", "-"], input=clean)
                self.assertEqual(pixels, rgba)
            path.write_bytes(b"not an image")
            with self.assertRaises(ValueError):
                media.project_pixels(path, active)

    @unittest.skipUnless(shutil.which("ffmpeg"), "FFmpeg unavailable")
    def test_trace_passes_only_scene_data_to_the_bundled_helper(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            reader = root/"desktop"
            helper = root/"richplace-render"
            # Stand-ins for the two signed processes. Exercise the actual pipes and PNG encoder.
            reader.write_text("""#!/usr/bin/env python3
import json,sys
args=json.load(sys.stdin)
assert args["trace"] and args["first"]==4 and args["frames"]==1
assert "detail.jpg" not in args["files"]
sys.stdout.buffer.write(b"LOOKscene")
""")
            helper.write_text("""#!/usr/bin/env python3
import json,sys
from pathlib import Path
scene,config=map(Path,sys.argv[1:])
assert scene.read_bytes()==b"LOOKscene"
options=json.loads(config.read_text())
assert options["textures"]=={"a.png":"abc","detail.jpg":"map"} and options["frames"]==1
if options["samples"]==2:
    sys.exit("bad scene")
sys.stdout.buffer.write(bytes([187,62,42,255])*options["width"]*options["height"])
""")
            reader.chmod(0o700)
            helper.chmod(0o700)
            with patch.dict(os.environ, RICHOS_RESOURCE_READER=str(reader)):
                def render(name, **options):
                    media.draw(["source"], {"a.png":"abc","other.js":"def"}, 4, 12, root/name, active,
                               trace=dict(width=64, height=48, **options), textures={"detail.jpg":"map"})
                render("view.png")
                rgb = subprocess.check_output([*media.FFMPEG, "-i", str(root/"view.png"), "-pix_fmt", "rgb24",
                                               "-f", "rawvideo", "-"])
                self.assertEqual(rgb, bytes([187,62,42])*64*48)
                with self.assertRaisesRegex(ValueError, "bad scene"):
                    render("failed.png", samples=2)
                with self.assertRaisesRegex(ValueError, "unknown trace"):
                    render("unsafe.png", shader="other")
                self.assertEqual(set(root.iterdir()), {reader, helper, root/"view.png"})

    def test_large_request_and_frame_rate_are_independent_of_duration(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            reader = root/"desktop"
            reader.write_text("""#!/usr/bin/env python3
import json,sys
request=json.load(sys.stdin)
assert request["trace"] is False
assert request["fps"]==30 and request["frames"]==5400
assert len(request["files"]["data"])>24*1024*1024
""")
            reader.chmod(0o700)
            def verify(renderer, options, output, count, check):
                self.assertEqual(options[options.index("-framerate")+1], "30")
                renderer.stdout.close()
                self.assertEqual(renderer.wait(), 0)
            with patch.dict(os.environ, RICHOS_RESOURCE_READER=str(reader)), patch.object(media,"encode",verify):
                media.draw([], {"data":"A"*(24*1024*1024+4)}, 0, 5400, root/"clip.mp4",active,fps=30)
                for rate in (0, -1, True, "1/0", "abc", float("inf"), 24):
                    with self.assertRaises(ValueError):
                        media.draw([], {}, 0, 5400, root/"clip.mp4",active,fps=rate)
                with self.assertRaisesRegex(ValueError,"three minutes"):
                    media.draw([], {}, 0, 5401, root/"long.mp4",active,fps=30)
            self.assertEqual(str(media.frame_rate("30000/1001")), "30000/1001")

    def test_cast_expands_only_known_stock_files(self):
        assets = list(media.asset_names(["human", "props", "specific.png"]))
        self.assertIn("human/base.obj", assets)
        self.assertIn("human/default.mhskel", assets)
        self.assertIn("human/default_weights.mhw", assets)
        self.assertEqual(assets[-2:], ["props", "specific.png"])
        with tempfile.TemporaryDirectory() as temp, patch.dict(os.environ, RICHOS_APP_STATE=temp):
            with patch("urllib.request.build_opener") as net:
                net.return_value.open.return_value.__enter__.return_value.read.return_value = b"invalid"
                with self.assertRaisesRegex(ValueError, "invalid downloaded"):
                    media.library(["human"], active)
                self.assertEqual(list((Path(temp) / "place-library").iterdir()), [])

    def test_stock_does_not_send_arbitrary_requests(self):
        with tempfile.TemporaryDirectory() as temp, patch.dict(os.environ, RICHOS_APP_STATE=temp):
            with patch("urllib.request.build_opener") as net:
                with self.assertRaisesRegex(ValueError, "unknown model"):
                    media.library(["https://example.invalid"], active)
                net.assert_not_called()
                net.return_value.open.return_value.__enter__.return_value.read.return_value = b"invalid"
                with self.assertRaisesRegex(ValueError, "invalid downloaded"):
                    media.library(["sofa_02"], active)
                self.assertEqual(list((Path(temp) / "place-library").iterdir()), [])

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "FFmpeg unavailable")
    def test_export_matrix_matches_the_pixels(self):
        rgb = bytes([190, 60, 40])
        video = subprocess.check_output([*media.FFMPEG, "-f", "rawvideo", "-pix_fmt", "rgb24",
            "-s", "64x48", "-i", "pipe:0", *media.HD_COLOR, "-pix_fmt", "yuv420p", "-f", "rawvideo", "-"],
            input=rgb * 64 * 48)
        decoded = subprocess.check_output([*media.FFMPEG, "-f", "rawvideo", "-pix_fmt", "yuv420p",
            "-s", "64x48", "-i", "pipe:0", "-vf", "scale=in_color_matrix=bt709:in_range=tv",
            "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], input=video)
        self.assertEqual(len(decoded), 64 * 48 * 3)
        self.assertLessEqual(max(abs(a-b) for a, b in zip(decoded, rgb * 64 * 48)), 3)

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "FFmpeg unavailable")
    def test_join_and_read_real_frames(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            clips = [root/"one.mp4", root/"two.mp4"]
            for clip, color in zip(clips, ["blue", "yellow"]):
                subprocess.run([*media.FFMPEG, "-f", "lavfi", "-i", f"color={color}:s=64x48:r=24",
                                "-frames:v", "3", "-c:v", "mpeg4", str(clip)], check=True)
            out = root / "finished.mp4"
            media.join(clips, out, active)
            self.assertEqual(media.inspect(out, active), 6)
            self.assertNotEqual(media.look(out, 2, 1, active)[0], media.look(out, 3, 1, active)[0])
            sheet, timing = media.look(out, 4, 5, active)
            self.assertTrue(sheet.startswith(b"\x89PNG"))
            self.assertIn("Frames 4–5 (zero-based) of 6", timing)
            self.assertIn("Presentation times (s):", timing)


if __name__ == "__main__":
    unittest.main()
