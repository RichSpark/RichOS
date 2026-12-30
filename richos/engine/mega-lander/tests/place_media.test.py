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

    def test_detailed_scene_notes_fit_within_the_existing_source_bound(self):
        scene = dict(view=dict(eye=[0,1,3], at=[0,1,0]), evidence="Measured.\n" * 650,
                     objects=[dict(id="frame", shape="box", size=[1,1,1],
                                   position=[0,.5,0], color="#123456")])
        self.assertEqual(media.validate(dict(scene=scene, mode="preview")), 0)
        for bad in (" ", [], "bad\x00text"):
            with self.assertRaisesRegex(ValueError, "scene evidence"):
                media.validate(dict(scene=dict(scene,evidence=bad), mode="preview"))

    def test_plan_preserves_detailed_notes_and_rejects_malformed_items(self):
        plan = dict(idea="Fit the desk.\nLeave room for a visitor.", currency="EUR",
                    assumptions=["Check door swing. " * 90, "Reuse chair."],
                    excluded=["Delivery", "Assembly"],
                    actions=[dict(action="Keep", what="Desk\nCheck cable length.")])
        result = media.shopping(plan)
        self.assertIn(plan["idea"], result)
        self.assertIn(plan["assumptions"][0].strip() + "\nReuse chair.", result)
        self.assertIn("Delivery\nAssembly", result)
        self.assertIn("Desk\nCheck cable length.", result)
        for bad in ([], [" "], ["ok", {}], "bad\x00", 1, None):
            with self.assertRaisesRegex(ValueError, "assumptions"):
                media.shopping(dict(plan, assumptions=bad))

    def test_large_brief_checks_the_final_action_and_the_end_of_a_long_route(self):
        plan = dict(idea="Reuse the furnishings.", assumptions="Clear route", excluded="Work outside",
                    actions=[dict(action="Keep", what=f"Seat {i}") for i in range(201)])
        self.assertIn("201. Keep  Seat 200", media.shopping(plan))
        wall = dict(id="panel", shape="box", position=[40,1,0], size=[.1,2,4])
        tests = [dict(task=str(i), path=[[0,1,0]], size=[1,1,1]) for i in range(121)]
        tests[-1]["path"] = [[i,1,0] for i in range(41)]
        scene = dict(objects=[wall], tests=tests)
        self.assertEqual(media.clearances(scene)[-1]["conflicts"], ["panel"])
        tests.append(tests[0])
        with self.assertRaisesRegex(ValueError, "duplicate use test"):
            media.clearances(scene)

    def test_concept_needs_no_commerce_or_currency(self):
        plan = dict(idea="Open a view to the garden.", assumptions="Keep the existing furniture.",
                    excluded="Fixed work", actions=[dict(action="Move", what="Turn the bench.")])
        for concept in (plan, dict(plan, currency="GBP", budget=None)):
            result = media.shopping(concept)
            self.assertTrue(result.startswith(plan["idea"]))
            self.assertIn("Turn the bench.", result)
            self.assertNotRegex(result, "Confirmed items|Budget|GBP|ordering|purchases")
        for changed in (dict(budget=100), dict(actions=[dict(action="Optional", what="Art", estimate=5)])):
            with self.assertRaisesRegex(ValueError, "currency"):
                media.shopping(dict(plan, **changed))

    def test_shopping_separates_alternatives_estimates_and_unpriced_items(self):
        item = dict(action="Optional", what="Art")
        plan = dict(idea="Display art", assumptions="Rental", excluded="Labor",
                    first=["Measure the wall", "Check the rail"], currency="EUR", budget=80,
                    actions=[item])
        summary = media.shopping(plan)
        self.assertNotIn("EUR 0", summary)
        self.assertIn("full cost is unknown", summary)
        option = dict(item, estimate=30, currency="EUR", choice="frame")
        plan["actions"] = [option, dict(option, estimate=90),
                           dict(item, estimate=5, currency="EUR", what="Delivery", details="Ground floor"),
                           dict(action="Buy", what="Hook", price=2, quantity=2, fits=True, available=True,
                                currency="EUR", dimensions="1 cm", source="Store", checked="Today")]
        summary = media.shopping(plan)
        self.assertIn("EUR 39 to 99", summary.splitlines()[0])
        self.assertIn("exceed the budget", summary)
        self.assertIn("Confirmed items   EUR 4", summary)
        self.assertLess(summary.index("Check first"), summary.index("1. Optional"))
        self.assertIn("3. Ground floor", summary)
        for bad in (dict(currency="USD"), dict(action="Buy"), dict(price=3), dict(estimate=-1)):
            with self.assertRaises(ValueError):
                media.shopping(dict(plan, actions=[dict(option, **bad)]))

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

    def test_placement_is_checked_at_the_actual_item_including_each_purchased_unit(self):
        desk = dict(id="desk", position=[0, .5, 0], shape="desk", size=[2, 1, .4])
        seat = dict(id="seat", position=[0, .5, 1], shape="chair", size=[.5, 1, .5])
        trial = dict(task="Install", item="seat")
        scene = dict(objects=[desk, seat], tests=[trial])
        buy = dict(action="Buy", objects=["seat"], quantity=1)
        measured = media.clearances(scene)
        media.check_placements([buy], measured)
        media.check_placements([dict(action="Keep")], [])
        for actions in ([dict(buy, objects=["desk"])], [dict(buy, quantity=2)], [buy, buy],
                        [dict(buy, objects=["seat", "seat"], quantity=2)], [dict(action="Move")]):
            with self.assertRaises(ValueError):
                media.check_placements(actions, measured)
        for claim in ([], [{"task":"Install", "conflicts":[] }]):
            with self.assertRaises(ValueError):
                media.check_placements([buy], claim)
        for change in (dict(size=[.01,.01,.01]), dict(moving=["desk"]), dict(item="absent")):
            with self.assertRaises(ValueError):
                media.clearances(dict(scene, tests=[dict(trial, **change)]))
        desk["rotation"] = [0,90,0]
        self.assertEqual(media.clearances(scene)[0]["conflicts"], ["desk"])
        with self.assertRaises(ValueError):
            media.check_placements([buy], media.clearances(scene))
        seat["state"] = "before"
        with self.assertRaises(ValueError):
            media.clearances(scene)

    def test_desktop_export_is_independent_of_phone_transport(self):
        # Simulate both encodes without rendering thousands of frames. The
        # longest cut must keep the same quality settings as the short one.
        import json
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, RICHOS_RESOURCE_READER="/fixture"), \
                patch.object(media.subprocess, "Popen") as start, patch.object(media.subprocess, "run") as probe:
            start.return_value.wait.return_value = 0
            probe.return_value.stderr = b""
            for count in (480, 4320):
                with (Path(folder) / "Film.mp4").open("wb") as film:
                    film.truncate(200_000_000 if count == 4320 else 18_000_000)
                probe.return_value.stdout = json.dumps({"streams": [dict(nb_read_frames=count,
                    width=1920, height=1080, codec_name="h264", avg_frame_rate="24/1")]})
                self.assertEqual(media.frames(Path(folder), {"scene":{"objects":[]}}, count, lambda: None), "Film.mp4")
                command = start.call_args.args[0]
                self.assertEqual(command[command.index("-b:v") + 1], "18M")
            draft = {"mode":"animatic", "scene":{"objects":[]}}
            with self.assertRaisesRegex(ValueError, "wrong export"):
                media.frames(Path(folder), draft, count, lambda: None)
            probe.return_value.stdout = json.dumps({"streams": [dict(nb_read_frames=count,
                width=640, height=360, codec_name="h264", avg_frame_rate="24/1")]})
            self.assertEqual(media.frames(Path(folder), draft, count, lambda: None), "Animatic.mp4")
            command = start.call_args.args[0]
            self.assertEqual(command[command.index("-b:v") + 1], "2M")

    def test_daylight_direction_and_parquet_are_physical_scene_inputs(self):
        light = dict(direction=[0,.4,1], target=[1,1,0], color="#ffeedd", span=9, power=5)
        floor = dict(id="floor", shape="box", size=[6,.04,5], position=[3,-.02,2.5],
                     color="#775533", finish="herringbone", boardWidth=.08)
        scene = dict(view=dict(eye=[1,1,3], at=[0,1,0]), evidence="Window orientation estimated",
                     daylight=light, objects=[floor])
        self.assertEqual(media.validate(dict(mode="preview", scene=scene)), 0)
        for update in (dict(direction=[0,0,0]), dict(power=float("nan")), dict(span=-1), dict(color="url")):
            with self.assertRaises(ValueError):
                media.validate(dict(mode="preview", scene=dict(scene, daylight=dict(light, **update))))
        for update in (dict(boardWidth=0), dict(shape="chair")):
            with self.assertRaisesRegex(ValueError, "floor box"):
                media.validate(dict(mode="preview", scene=dict(scene, objects=[dict(floor, **update)])))

    def test_export_with_repeated_or_missing_presentation_timestamp_is_refused(self):
        rows = [dict(first_frame=0, frames=2)]
        for second in (0, 2/24):
            stamps = [dict(best_effort_timestamp_time=t) for t in (0,second)]
            with patch.object(media.subprocess, "run") as probe:
                probe.return_value.stdout = media.json.dumps(dict(frames=stamps))
                with self.assertRaisesRegex(ValueError, "playback timestamps"):
                    media.playback(Path("."), rows, lambda: None)

    def test_instrument_finds_holds_and_excludes_the_cut_from_motion(self):
        rows = [dict(first_frame=0, frames=4), dict(first_frame=4, frames=3)]
        trace = media.playback_report(rows, [(0,0,0), (1/24,0,0), (2/24,0,0), (3/24,80,80),
                                             (4/24,255,175), (5/24,250,5), (6/24,230,20)])
        self.assertEqual(trace["samples"][-1][0], 6/24)
        self.assertEqual(trace["shots"][0]["held_intervals"], 2)
        self.assertEqual(trace["shots"][0]["brightness_step"], 3)
        self.assertEqual(trace["shots"][1]["largest_step"], 6)
        self.assertEqual(trace["shots"][1]["last"], 6)

    def test_direction_is_independent_of_the_number_of_views_actors_and_style_frames(self):
        view = dict(eye=[0,1,3], at=[0,1,0])
        parts = [dict(id=f"part{i}", position=[i,0,0], size=[1,1,1], shape="box", color="#123456")
                 for i in range(101)]
        scene = dict(objects=parts, view=view, evidence="Layout")
        action = {"from":view, "to":view, "seconds":50,
                  "moves":[dict(id=obj["id"], delta=[0,1,0]) for obj in parts]}
        detail = {"from":view, "to":view, "seconds":.25}
        project = dict(scene=scene, cut=dict(shots=[action]+[detail]*60), mode="film")
        self.assertEqual(media.validate(project), 1560)
        project.update(mode="style", cut=dict(shots=[action]), selection=[0,12,24,1199])
        with patch.object(media, "frames", side_effect=lambda _, inputs, *args: inputs["selection"][0]):
            self.assertEqual(media.render(None, project, lambda: None), project["selection"])
        for invalid in (.03, float("nan"), -1):
            action["seconds"] = invalid
            with self.assertRaisesRegex(ValueError, "frames"):
                media.validate(project)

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
