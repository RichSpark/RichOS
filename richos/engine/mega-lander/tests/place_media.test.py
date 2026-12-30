"""Independent unit cases for the design ledger and edit timeline."""
import copy
import importlib.util
import unittest
import os
import tempfile
from unittest.mock import patch
from pathlib import Path

spec = importlib.util.spec_from_file_location("media", Path(__file__).resolve().parents[2] / "skills/richplace/media.py")
media = importlib.util.module_from_spec(spec)
spec.loader.exec_module(media)


class Design(unittest.TestCase):
    def test_assets_are_offline_by_default_and_only_from_the_catalogue(self):
        with tempfile.TemporaryDirectory() as temp, patch.dict(os.environ, RICHOS_APP_STATE=temp):
            with patch("urllib.request.build_opener") as net:
                with self.assertRaisesRegex(ValueError, "unknown Poly Haven"):
                    media.library(dict(objects=[dict(asset="https://example.invalid")]), lambda: None, fetch=True)
                scene = dict(objects=[dict(asset="sofa_02")])
                with self.assertRaisesRegex(ValueError, "unavailable locally"):
                    media.library(scene, lambda: None)
                net.assert_not_called()
                net.return_value.open.return_value.__enter__.return_value.read.return_value = b"invalid"
                with self.assertRaisesRegex(ValueError, "invalid downloaded"):
                    media.library(scene, lambda: None, fetch=True)
                self.assertEqual(list((Path(temp) / "place-library").iterdir()), [])

    def test_shopping_limits_and_evidence(self):
        item = dict(action="Buy", what="Shade", quantity=2, price="9.95", fits=True,
                    currency="EUR", available=True, dimensions="15 cm", source="Store", checked="Today")
        plan = dict(currency="EUR", budget="19.90", actions=[item], idea="Reduce glare",
                    excluded="Installation", assumptions="Use existing fittings")
        self.assertIn("EUR 19.90", media.shopping(plan))
        with self.assertRaisesRegex(ValueError, "exceeds"):
            media.shopping(dict(plan, budget=19))
        for change in (dict(available=False), dict(fits=False), dict(currency="USD"),
                       dict(price="NaN"), dict(price=-1), dict(quantity=True)):
            with self.assertRaises(ValueError):
                media.shopping(dict(plan, actions=[dict(item, **change)]))

    def test_swept_envelopes_include_intermediate_collisions_and_uncertainty(self):
        obstacle = dict(id="fixed", size=[.2, 1, 2], position=[0, .5, 0], shape="box")
        use = dict(task="Pull out", path=[[-1, .5, 0], [1, .5, 0]], size=[.2, .5, .2])
        scene = dict(objects=[obstacle], tests=[use])
        self.assertEqual(media.clearances(scene)[0]["conflicts"], ["fixed"])
        use["path"] = [[.25, .5, 0]]
        self.assertEqual(media.clearances(scene)[0]["conflicts"], [])
        use["uncertainty"] = .1
        self.assertEqual(media.clearances(scene)[0]["conflicts"], ["fixed"])
        use["uncertainty"] = 0
        obstacle["rotation"] = [0, 90, 0]
        self.assertEqual(media.clearances(scene)[0]["conflicts"], ["fixed"])
        obstacle["state"] = "before"
        self.assertEqual(media.clearances(scene)[0]["conflicts"], [])

        scene["tests"].append(use)
        with self.assertRaisesRegex(ValueError, "duplicate use test"):
            media.clearances(scene)

    def test_phone_delivery_budget(self):
        self.assertEqual(media.film_rate(24 * 20), 9_000_000)
        self.assertEqual(media.film_rate(24 * 180), 4_000_000)
        for count in range(12, 4321):
            self.assertLessEqual(media.film_rate(count) * count, 90_000_000 * 8 * 24)
        # No large fixture files. Check the actual transport boundary.
        with tempfile.TemporaryDirectory() as folder, patch.object(Path, "stat") as stat:
            target = Path(folder) / "Film.mp4"
            stat.return_value.st_size = 100_000_000
            media.check_phone_file(target)
            stat.return_value.st_size += 1
            with self.assertRaisesRegex(ValueError, "phone download"):
                media.check_phone_file(target)

    def test_timeline_and_conservative_visibility(self):
        start = {"eye":[0, 1, 4], "at":[0, 1, 0]}
        end = {"eye":[1, 1, 4], "at":[0, 1, 0]}
        obj = dict(id="shade", position=[0, 1, 0], size=[.2, .1, .2], color="#313131", shape="cone")
        scene = dict(objects=[obj], view=start, evidence="Known dimensions")
        shot = {"from":start, "to":end, "seconds":1, "focus":["shade"],
                "moves":[{"id":"shade", "delta":[0, .3, 0]}]}
        project = dict(scene=scene, cut=dict(shots=[shot, shot]), mode="film")
        self.assertEqual(media.validate(project), 48)
        first, second = media.analyse(scene, [shot, shot])
        self.assertGreater(first["max_m_s"], 1)
        self.assertGreater(first["max_degrees_s"], 0)
        self.assertEqual(second["first_frame"], 24)
        self.assertEqual(second["cut_position_changes"], ["shade"])
        self.assertEqual(first["projected_bounds_before_occlusion"]["shade"]["seconds"], 1)
        # 16.5 frames must give 17 in both the encoded cut and review index.
        shot["seconds"] = .6875
        self.assertEqual(media.validate(project), 34)
        self.assertEqual(media.analyse(scene, [shot, shot])[1]["first_frame"], 17)
        bad = copy.deepcopy(project)
        bad["scene"]["objects"].append(obj)
        with self.assertRaisesRegex(ValueError, "duplicate"):
            media.validate(bad)
        shot["from"]["eye"] = [0, 1, 0]
        with self.assertRaisesRegex(ValueError, "direction"):
            media.validate(project)


if __name__ == "__main__":
    unittest.main()
