#!/usr/bin/env python3
"""Synthetic desktop dispatch across real Git workspaces and the actual ECS store."""
import contextlib
import fcntl
import importlib.util
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

ENGINE=Path(__file__).resolve().parents[2]
def load():
    spec=importlib.util.spec_from_file_location("test_desktop_work",ENGINE/"mega-lander/app.py")
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module);return module

# A fictional teammate of the user's own (<app data>/team/mark.md), registered by the lease.
MARK="---\nname: mark\ndescription: Fictional fixture engineer.\nmodel: sonnet\ntools: Read, Glob, Grep, Bash, Write, Edit\n---\n\nYou are Mark, a fictional fixture engineer.\n"

def _alive(pid):
    """Is `pid` still running? A child of this test that has exited is reaped here first, so a
    zombie is never read as alive."""
    try:
        done,_status=os.waitpid(pid,os.WNOHANG)
        if done==pid: return False
    except ChildProcessError:
        pass
    try:
        os.kill(pid,0)
    except ProcessLookupError:
        return False
    return True

# The first line of each duty text (engine/mega-lander/duties/), which prepare puts at the top.
DUTY_TOP={"worker":"# Your duty in this assignment: implement","reviewer":"# Your duty in this assignment: review"}
# The heading a repository's own instruction file sits under in a brief: the words the duties use.
REPOSITORY_INSTRUCTIONS="## The repository's own instructions"
# Every instruction-file name Claude Code or Codex reads at a folder's root.
INSTRUCTION_NAMES={"CLAUDE.md","CLAUDE.local.md","AGENTS.md","AGENTS.override.md"}

class DesktopWork(unittest.TestCase):
    def test_only_the_production_session_advertises_drawing(self):
        transport = self.app.load("place_transport", ENGINE/"ecs/adapters/mcp.py")
        with patch.dict(os.environ, RICHOS_PLACE_PRODUCTION="0"), patch.object(self.app, "load") as loader:
            self.assertNotIn("place_draw", [tool["name"] for tool in self.app.available_tools()])
            self.assertFalse(self.app.place_specialist({"role":"consult", "teammate":"frank"}))
            stream = io.BytesIO(b'{"jsonrpc":"2.0","id":1,"method":"initialize"}\n{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"place_draw"}}\n')
            output = io.StringIO()
            with patch.object(self.app, "call") as handler:
                transport.serve(self.scope_path, stream, output, tools=self.app.available_tools(),
                                handler=handler, server_name="richos_work")
                handler.assert_not_called()
            self.assertIn("RichPlace production", json.loads(output.getvalue().splitlines()[-1])["error"]["message"])
            loader.assert_not_called()
        with patch.dict(os.environ, RICHOS_PLACE_PRODUCTION="1"):
            self.assertIn("place_draw", [tool["name"] for tool in self.app.available_tools()])
            self.assertNotIn("place_draw", [tool["name"] for tool in self.app.available_tools(read_only=True)])

    def test_richplace_render_does_not_block_other_work(self):
        transport = self.app.load("place_transport", ENGINE/"ecs/adapters/mcp.py")
        root = Path(self.call("place_draw", dict(obligation_id="fixture-task"))[0]["text"])
        (root/"scene.js").write_text("fixture")
        # Neither draw can finish until the other draw and inspection have started.
        # load-bound: hang guard only. Arrival of all three callbacks proves concurrency.
        together = threading.Barrier(3, timeout=120)
        def draw(scripts, assets, first, frames, output, active):
            together.wait()
            output.write_bytes(str(first).encode())
        def handle(scope, name, args):
            if name == "place_draw":
                return self.app.call(scope, name, args)
            together.wait()
            return {"state":"running"}
        calls = [dict(method="initialize")]
        for i in (1, 2):
            args = dict(obligation_id="fixture-task", scripts=["scene.js"], frame=i, output=f"view{i}.png")
            calls.append(dict(method="tools/call", params={"name":"place_draw", "arguments":args}))
        calls.append(dict(method="tools/call", params={"name":"inspect"}))
        reader = io.BytesIO(b"".join((json.dumps(dict(call, jsonrpc="2.0", id=i))+"\n").encode()
                                     for i, call in enumerate(calls)))
        writer = io.StringIO()
        with patch.object(self.app.media(), "draw", side_effect=draw), \
                patch.object(self.app.media(), "project_pixels", return_value=b"preview"):
            transport.serve(self.scope_path, reader, writer, tools=[self.app.place().DRAW],
                            handler=handle, server_name="richos_work")
        replies = {row["id"]:row["result"] for row in map(json.loads, writer.getvalue().splitlines())}
        for i in (1, 2):
            self.assertFalse(replies[i]["isError"], replies[i])
            self.assertEqual((root/f"view{i}.png").read_text(), str(i))
        self.assertFalse(replies[3]["isError"])

    def test_richplace_writers_wait_only_for_matching_output_and_observe_stop(self):
        place = self.app.place()
        root = place.project(self.root, "job")
        other = place.project(self.root, "other")
        waiting = threading.Event()
        finished = threading.Event()
        def writer():
            with place.writing(root, "view.png", waiting.set):
                finished.set()
        def stopped():
            raise ValueError("stopped")
        with place.writing(root, "./VIEW.png", lambda: None):
            thread = threading.Thread(target=writer)
            thread.start()
            self.assertTrue(waiting.wait(120))
            with place.writing(other, "view.png", lambda: None):
                self.assertFalse(finished.is_set())
            with self.assertRaisesRegex(ValueError, "stopped"):
                with place.writing(root, "view.png", stopped):
                    self.fail("stopped writer started")
        thread.join(120)
        self.assertTrue(finished.is_set())
        self.assertEqual(list(root.iterdir()), [])

    def test_richplace_codex_images(self):
        def draw(**args):
            return self.call("place_draw", dict(obligation_id="fixture-task", **args))
        root = Path(draw()[0]["text"])
        bridge = self.app.place().place_image
        state = self.root / "engine-state/place-image.json"
        brief = "private visual brief"
        png = b"\x89PNG\r\n\x1a\nfixture"
        (root/"one.png").write_bytes(png)
        (root/"escape.png").symlink_to(self.root/"outside.png")
        with patch.object(bridge, "generate", return_value=png) as make, \
                patch.object(self.app.media(), "project_pixels", return_value=png) as pixels:
            for args in (dict(output="one.png"), dict(output="../bad.png"), dict(output="new.jpg"),
                         dict(output="new.png", scripts=["a.js"]), dict(output="new.png", references=["escape.png"]),
                         dict(output="new.png", references=["../outside.png"])):
                with self.assertRaises(ValueError):
                    draw(generate=brief, **args)
            make.assert_not_called()
            blocks = draw(generate=brief, references=["one.png"], transparent=True, output="new.png")
            draw(generate=brief, references=["one.png"], transparent=True, output="new.png")
            self.assertEqual(make.call_count, 1)
            self.assertEqual(make.call_args.args[:3], (brief, [(".png", png)], True))
            self.assertEqual(pixels.call_args_list[0].args[0], root/"one.png")
            self.assertEqual(blocks[-1]["mimeType"], "image/png")
            self.assertEqual((root/"new.png").read_bytes(), png)
            self.assertEqual(json.loads(state.read_text())["outcome"], "ok")
            self.assertNotIn(brief, state.read_text())
            make.side_effect = ValueError("the user stopped this assignment")
            with self.assertRaisesRegex(ValueError, "stopped"):
                draw(generate=brief, output="stopped.png")
            self.assertFalse((root/"stopped.png").exists())
            self.assertEqual(json.loads(state.read_text())["outcome"], "stopped")
        with patch.object(bridge, "find_codex", return_value=""):
            with self.assertRaisesRegex(ValueError, "Sign in"):
                draw(generate=brief, output="absent.png")
            self.assertEqual(json.loads(state.read_text())["outcome"], "refused")

    def test_richplace_unconfirmed_image_never_reissued_on_recovery(self):
        def draw(**args):
            return self.call("place_draw", dict(obligation_id="fixture-task", **args))
        root = Path(draw()[0]["text"])
        def lose_reply(prompt, refs, transparent, active, submitting):
            submitting("pending")
            raise self.app.place().place_image.ImageError("interrupted", "timeout")
        with patch.object(self.app.place().place_image, "generate", side_effect=lose_reply) as submit:
            with self.assertRaisesRegex(ValueError, "interrupted"):
                draw(generate="unsent or received", output="first.png")
            for name in ("first.png", "other.png"):
                with self.assertRaisesRegex(ValueError, "unresolved"):
                    draw(generate="unsent or received", output=name)
            self.assertEqual(submit.call_count, 1)
            self.assertFalse((root/"first.png").exists())
            self.assertEqual(json.loads(draw(progress=True)[1]["text"])["unconfirmed"][0]["output"], "first.png")
            self.assertNotIn("unsent or received", "".join(p.read_text() for p in (root/".richplace").rglob("*.json")))

            key = json.loads(draw(progress=True)[1]["text"])["unconfirmed"][0]["retry_image"]
            with self.assertRaisesRegex(ValueError, "interrupted"):
                draw(generate="unsent or received", output="first.png", retry_image=key)
            with self.assertRaisesRegex(ValueError, "unresolved"):
                draw(generate="unsent or received", output="first.png", retry_image=key)
            self.assertEqual(submit.call_count, 2)

    def test_richplace_confirmed_failure_and_distinct_variations(self):
        bridge = self.app.place().place_image
        png = b"\x89PNG\r\n\x1a\n"
        def draw(name):
            return self.call("place_draw", dict(obligation_id="fixture-task", generate="brief", output=name))
        def generate(prompt, refs, transparent, active, submitting):
            submitting("thread")
            if make.call_count < 3:
                raise bridge.NoImage("no image")
            return png + str(make.call_count).encode()
        with patch.object(bridge, "generate", side_effect=generate) as make, \
                patch.object(self.app.media(), "project_pixels", return_value=png):
            for _ in range(2):
                with self.assertRaises(bridge.NoImage):
                    draw("one.png")
            root = Path(draw("one.png")[0]["text"])
            draw("two.png")
            draw("one.png")
            self.assertNotEqual((root/"one.png").read_bytes(), (root/"two.png").read_bytes())
            self.assertEqual(make.call_count, 4)
            progress = self.app.place().progress(root)
            self.assertEqual(progress["unconfirmed"], [])
            self.assertEqual(progress["attempts"]["image"], {"failed":2, "complete":2})

    def test_richplace_image_protocol(self):
        bridge = self.app.place().place_image
        with patch.object(bridge, "find_codex", return_value="fixture"), patch.object(bridge.server, "client") as client:
            rpc = client.return_value.__enter__.return_value
            def option(name, effort="high", hidden=False):
                return dict(model=name, hidden=hidden, supportedReasoningEfforts=[dict(reasoningEffort=effort)])
            newest = "gpt-6.10-astra"
            pages = [{"data":[option("gpt-6.9-astra"), option("gpt-7-sol")], "nextCursor":"next"},
                     {"data":[option(newest), option("gpt-6-astra"), option("gpt-8-astra", hidden=True),
                              option("gpt-7-astra", "low"), option("gpt-9-astra-preview")]}]
            def run(account, *events, model=newest, effort="high"):
                servers = {"test.tool": {"command": "never"}, "other": {"url": "unused"}}
                rpc.request.side_effect = [{"account":account}, *pages, {"config":{"mcp_servers":servers}},
                                           {"thread":{"id":"thread"}, "model":model, "reasoningEffort":effort},
                                           {"turn":{"id":"turn"}}]
                rpc.receive.side_effect = events
                return bridge.generate("brief", [], False, lambda: None)
            with self.assertRaisesRegex(ValueError, "Sign in"):
                run({"type":"apiKey"})
            self.assertEqual(rpc.request.call_count, 1)
            self.assertNotIn("OPENAI_API_KEY", client.call_args.kwargs["env"])
            def item(thread="thread", turn="turn", **values):
                return dict(method="item/completed", params=dict(threadId=thread, turnId=turn, item=values))
            account = {"type":"chatgpt"}
            value = run(account, item("other"), item(turn="old"), item(type="agentMessage", text="done"),
                        item(type="imageGeneration", status="completed", result="YWJj"))
            self.assertEqual(value, b"abc")
            self.assertEqual(rpc.request.call_args_list[-3].args[0], "config/read")
            config = rpc.request.call_args_list[-2].args[1]
            self.assertTrue(config["ephemeral"])
            self.assertEqual(rpc.request.call_args_list[-4].args, ("model/list", {"cursor":"next"}))
            self.assertEqual(config["model"], newest)
            self.assertEqual(rpc.request.call_args.args[1]["effort"], "high")
            self.assertEqual(config["config"], {"model_reasoning_effort":"high", "mcp_servers": {
                "test.tool": {"enabled": False}, "other": {"enabled": False}}})
            for model, effort in [(newest, "medium"), ("gpt-7-sol", "high")]:
                with self.assertRaisesRegex(bridge.ImageError, "Astra"):
                    run(account, model=model, effort=effort)
                self.assertEqual(rpc.request.call_args.args[0], "thread/start")
            rpc.request.side_effect = [{"data":[option("gpt-6-sol")]}]
            with self.assertRaisesRegex(bridge.ImageError, "no Astra"):
                bridge.latest_astra(rpc)
            rpc.request.side_effect = [pages[0], pages[0]]
            with self.assertRaisesRegex(bridge.ImageError, "listing Astra"):
                bridge.latest_astra(rpc)
            with self.assertRaisesRegex(bridge.NoImage, "could not generate"):
                run(account, item(type="imageGeneration", status="failed"))
            with self.assertRaisesRegex(bridge.NoImage, "without creating"):
                run(account, {"method":"turn/completed","params":{"threadId":"thread","turn":{"id":"turn"}}})
            with self.assertRaisesRegex(ValueError, "usage limit"):
                run(account, item(type="imageGeneration", failure={"type":"usageLimitExceeded"}))
            with self.assertRaisesRegex(ValueError, "no image data"):
                run(account, item(type="imageGeneration", status="completed", savedPath="/untrusted"))

    def test_richplace_recover_stage_and_render_choice(self):
        def draw(job="fixture-task", **args):
            return self.call("place_draw", dict(obligation_id=job, **args))
        root = Path(draw()[0]["text"])
        assignments = self.root/"engine-state/assignments"/root.parent.name
        assignments.mkdir(parents=True, exist_ok=True)
        row = assignments/"first.json"
        row.write_text(json.dumps(dict(schema=1, id="first", state="running",
            entity_id=self.scope["binding"]["entity_id"], thread_id=self.scope["binding"]["thread_id"],
            obligation_id="fixture-task")))
        (root/"scene.js").write_text("scene")
        def render(src, files, start, count, output, active, **kw):
            output.write_bytes(b"rendered")
        with patch.object(self.app.media(), "draw", side_effect=render) as make, \
                patch.object(self.app.media(), "project_pixels", return_value=b"png"):
            draw(scripts=["scene.js"], output="study.png")
            self.assertNotIn("trace", make.call_args.kwargs)
            note = dict(stage="Rendering", checked="Layout approved", next="Check exports")
            draw(checkpoint=dict(note, brief="Keep the rug", slow_outputs=["selected/"]))
            self.assertIn("Rendering", json.loads(row.read_text())["detail"])
            draw(checkpoint=note)
            draw(scripts=["scene.js"], output="selected/a.png", trace={})
            self.assertIn("trace", make.call_args.kwargs)
            with self.assertRaisesRegex(ValueError, "fast WebGL"):
                draw(scripts=["scene.js"], output="selected-other/b.png", trace={})
            with patch.object(self.app, "assignment_record", side_effect=lambda scope, job:
                    {"user_stop_requested_at_ms":1} if job=="fixture-task" else {"state":"running"}):
                place = self.app.place()
                target = place.project(root.parent, "next")
                place.checkpoint(target, dict(note, brief="New request"), self.app.save)
                (target/"work").write_text("retain")
                with self.assertRaisesRegex(ValueError, "without project files"):
                    draw("next", continue_from="fixture-task")
                self.assertEqual((target/"work").read_text(), "retain")
                (target/"work").unlink()
                with patch.object(place.os, "rename", side_effect=OSError("interrupted copy")):
                    with self.assertRaisesRegex(OSError, "interrupted copy"):
                        draw("next", continue_from="fixture-task")
                draw("next", continue_from="fixture-task")
                recovered = json.loads(draw("next", progress=True)[1]["text"])
                self.assertEqual(recovered["checkpoint"]["brief"], "Keep the rug")
                self.assertEqual(recovered["intake"]["brief"], "New request")
                self.assertEqual(recovered["attempts"], {"trace":{"complete":1}, "webgl":{"complete":1}})
                with self.assertRaisesRegex(ValueError, "fast WebGL"):
                    draw("next", scripts=["scene.js"], output="selected/a.png", trace={})
                with self.assertRaisesRegex(ValueError, "stopped"):
                    draw(checkpoint=note)
            self.assertEqual(make.call_count, 2)

    def test_richplace_interrupted_render_reuses_only_verified_pieces(self):
        def draw(**args):
            return self.call("place_draw", dict(obligation_id="fixture-task", **args))
        root = Path(draw()[0]["text"])
        scene = root/"scene.js"
        scene.write_text("first")
        film = dict(scripts=["scene.js"], output="film.mp4", frame=8, frames=6, pieces=[2,1,3])
        calls = []
        def render(src, files, first, count, out, active):
            calls.append(first)
            out.write_text(src[0]+str(first))
            if len(calls) in (2,4):
                raise ValueError("stopped")
        def join(clips, out, active):
            out.write_text(" ".join(p.read_text() for p in clips))
        with patch.object(self.app.media(), "draw", side_effect=render), patch.object(self.app.media(), "join", side_effect=join):
            for _ in range(2):
                with self.assertRaisesRegex(ValueError, "stopped"):
                    draw(**film)
                self.assertFalse((root/"film.mp4").exists())
            draw(**film)
            self.assertEqual(calls, [8,10,10,11,11])
            self.assertEqual((root/"film.mp4").read_text(), "first8 first10 first11")
            draw(**film)
            self.assertEqual(len(calls), 5)
            (root/"film.mp4").write_text("short")
            next((root/".richplace/pieces").glob("*.mp4")).write_text("corrupt")
            draw(**film)
            self.assertEqual(len(calls), 6)
            scene.write_text("second")
            with self.assertRaisesRegex(ValueError,"inputs changed"):
                draw(join=["film.mp4"], output="stale.mp4")
            with patch.object(self.app.media(), "look", return_value=(b"preview", "frames")):
                detail = draw(look="film.mp4")[1]["text"]
            approved = json.loads(detail.split("reviewed ")[1])
            draw(join=["film.mp4"], reviewed=approved, output="cut.mp4")
            self.assertEqual((root/"cut.mp4").read_text(), "first8 first10 first11")
            self.assertEqual(len(calls), 6)
            scene.rename(root/"moved.js")
            with patch.object(self.app.media(), "look", return_value=(b"preview", "frames")):
                detail = draw(look="film.mp4")[1]["text"]
            self.assertIn("scene.js", detail)
            moved = json.loads(detail.split("reviewed ")[1])
            with self.assertRaisesRegex(ValueError, "inputs changed"):
                draw(join=["film.mp4"], reviewed=approved, output="cut.mp4")
            draw(join=["film.mp4"], reviewed=moved, output="retained.mp4")
            self.assertEqual(len(calls), 6)
            (root/"moved.js").rename(scene)
            with self.assertRaisesRegex(ValueError, "inputs changed"):
                draw(join=["film.mp4"], reviewed=moved, output="cut.mp4")
            scene.write_text("another edit")
            with self.assertRaisesRegex(ValueError, "inputs changed"):
                draw(join=["film.mp4"], reviewed=approved, output="cut.mp4")
            scene.write_text("second")
            (root/"film.mp4").write_text("damaged")
            with self.assertRaisesRegex(ValueError, "clip changed"):
                draw(join=["film.mp4"], reviewed=approved, output="cut.mp4")
            draw(**film)
            self.assertEqual(calls[6:], [8,10,11])
            self.assertEqual((root/"film.mp4").read_text(), "second8 second10 second11")
            with self.assertRaisesRegex(ValueError, "piece lengths"):
                draw(**dict(film,pieces=[6,0]))

    def test_richplace_keeps_previous_result_if_scene_changes_mid_render(self):
        def draw(**args):
            return self.call("place_draw", dict(obligation_id="fixture-task", **args))
        root = Path(draw()[0]["text"])
        (root/"s.js").write_text("original")
        (root/"cut.mp4").write_text("accepted")
        def change(src, files, first, count, out, active):
            out.write_text("in flight")
            (root/"s.js").write_text("revised")
        with patch.object(self.app.media(), "draw", side_effect=change) as make:
            with self.assertRaisesRegex(ValueError, "source changed"):
                draw(scripts=["s.js"], output="cut.mp4", frames=10, pieces=[3,3,4])
            self.assertEqual(make.call_count, 1)
            self.assertEqual((root/"cut.mp4").read_text(), "accepted")

    def test_richplace_private_collection_contains_only_verified_selection(self):
        import zipfile
        def draw(**args):
            return self.call("place_draw", dict(obligation_id="fixture-task", **args))
        root = Path(draw()[0]["text"])
        (root/"final").mkdir()
        (root/"private.txt").write_text("outside the selected set")
        (root/"link").symlink_to(root/"private.txt")
        names = ["final/view-" + str(i) + ".png" for i in range(20)]
        for name in names:
            (root/name).write_text(name)
        def collect(selected):
            return Path(draw(collection=selected, output="Views.zip")[1]["text"])
        for bad in ([], ["link"], ["../outside"], names + names, ["absent"]):
            with self.assertRaises(ValueError):
                collect(bad)
        path = collect(names)
        self.assertEqual(collect(names), path)
        with zipfile.ZipFile(path) as archive:
            self.assertEqual(archive.namelist(), [Path(n).name for n in names])
            self.assertEqual([archive.read(n).decode() for n in archive.namelist()], names)
        before = path.read_bytes()
        (root/names[0]).write_text("new revision")
        with self.assertRaisesRegex(ValueError, "earlier delivery"):
            collect(names)
        self.assertEqual(path.read_bytes(), before)

    def test_richplace_shared_files(self):
        def project(job="fixture-task", **args):
            return self.call("place_draw", dict(obligation_id=job, **args))
        note = "Keep the bench. Move it under the window."
        root = Path(project(starter=True)[0]["text"])
        self.assertIn("function studio", (root/"studio.js").read_text())
        self.assertEqual((root/"trace.js").read_bytes(), (ENGINE/"skills/richplace/starter/trace.js").read_bytes())
        with self.assertRaisesRegex(ValueError, "trace needs"):
            project(trace={}, join=["x.mp4"], output="x.mp4")
        (root/"studio.js").write_text("// personal changes")
        (root/"notes.md").write_text(note)
        project(starter=True)
        self.assertEqual((root/"studio.js").read_text(), "// personal changes")
        self.assertIn("notes.md", project()[1]["text"])
        self.assertNotEqual(project("other")[0]["text"], str(root))
        self.assertEqual(project("other")[1]["text"], "Empty project")
        with self.assertRaisesRegex(ValueError, "completed, failed or stopped"):
            project("revision", continue_from="unrelated")
        (root/"library").mkdir()
        (root/"library"/"empty").mkdir()
        (root/"library"/"source").symlink_to("../notes.md")
        (root/"library"/"again").symlink_to(root/"library")
        project("revision")
        original = {"state":"settled"}
        def assignment(scope, key):
            return original if key == "fixture-task" else {"state":"running"}
        with patch.object(self.app, "assignment_record", side_effect=assignment):
            edited = Path(project("revision", continue_from="fixture-task")[0]["text"])
            self.assertEqual((edited/"notes.md").read_text(), note)
            (edited/"notes.md").write_text("changed")
            self.assertEqual((root/"notes.md").read_text(), note)
            self.assertTrue((edited/"library"/"empty").is_dir())
            self.assertEqual((edited/"library"/"again"/"source").read_text(), "changed")
            self.assertFalse((edited/"library"/"again").readlink().is_absolute())
            for state in ("failed", "interrupted"):
                original.update(state=state)
                if state == "interrupted":
                    with self.assertRaisesRegex(ValueError, "completed, failed or stopped"):
                        project("carry", continue_from="fixture-task")
                    original["user_stop_requested_at_ms"] = 1
                copy = Path(project("carry-" + state, continue_from="fixture-task")[0]["text"])
                self.assertEqual((copy/"notes.md").read_text(), note)
            with self.assertRaisesRegex(ValueError, "active assignment"):
                project("fixture-task", continue_from="fixture-task")
            project("revision", continue_from="fixture-task")
            self.assertEqual((edited/"notes.md").read_text(), "changed")
        def draw(scripts, assets, first, frames, output, active, *, trace=None, textures=None):
            if trace is not None:
                self.assertEqual(assets, {})
                self.assertEqual(textures, {"grain.png":"bWFw"})
                output.write_bytes(str(trace["samples"]).encode())
            else:
                output.write_bytes(b"full picture")
        with patch.object(self.app.media(), "draw", side_effect=draw), \
                patch.object(self.app.media(), "project_pixels", return_value=b"preview") as pixels:
            blocks = project(scripts=["studio.js"], output="detail.png")
            self.assertTrue(pixels.call_args.kwargs["preview"])
            self.assertEqual(blocks[-1]["data"], "cHJldmlldw==")
            self.assertEqual((root/"detail.png").read_bytes(), b"full picture")
            (root/"grain.png").write_bytes(b"map")
            with self.assertRaisesRegex(ValueError, "fast WebGL"):
                project(scripts=["trace.js"], trace={}, output="traced.png")
            project(checkpoint=dict(stage="Finishing", checked="Accepted", next="Still", slow_outputs=["traced.png"]))
            project(scripts=["trace.js"], trace={"samples":7, "textures":["grain.png"]}, output="traced.png")
            for invalid in ("../grain.png", "studio.js", "missing.png"):
                with self.assertRaises(ValueError):
                    project(scripts=["trace.js"], trace={"textures":[invalid]}, output="traced.png")
            self.assertEqual((root/"traced.png").read_bytes(), b"7")
            pixels.side_effect = ValueError("unreadable picture")
            with self.assertRaisesRegex(ValueError, "unreadable picture"):
                project(scripts=["studio.js"], output="second.png")
            self.assertFalse((root/"second.png").exists())
        (root/"exit").symlink_to(root.parent)
        with patch.object(self.app, "assignment_record", side_effect=assignment):
            with self.assertRaisesRegex(ValueError, "redirected"):
                project("unsafe", continue_from="fixture-task")
            self.assertEqual(project("unsafe")[1]["text"], "Empty project")
        for name in ("../escape", "/elsewhere", "exit/escape"):
            with self.assertRaises(ValueError):
                project(look=name)
        with self.assertRaises(ValueError):
            project(photos={"ref.jpg":str(root/"notes.md")})
        pdf = self.root/"attachments/thread-a/sent/plan.PDF"
        pdf.parent.mkdir(parents=True)
        pdf.write_bytes(b"%PDF-")
        with patch.object(self.app.media(), "photo_pixels", return_value=b"page") as render:
            project(photos={"plan.jpg":str(pdf)})
            self.assertEqual((root/"plan.jpg").read_bytes(), b"page")
            self.assertEqual(render.call_args.args[0], pdf)
            self.assertEqual((root/"plan.pdf").read_bytes(), pdf.read_bytes())
            project(photos={"all.pdf":str(pdf)})
            self.assertEqual((root/"all.pdf").read_bytes(), pdf.read_bytes())
            with patch.object(self.app.media(), "pdf_page", return_value=b"page two") as page, \
                 patch.object(self.app.media(), "project_pixels", return_value=b"preview"):
                project(look="all.pdf", page=2, dpi=288, output="second.png")
                self.assertEqual(page.call_args.args[:3], (root/"all.pdf", 2, 288))
                self.assertEqual((root/"second.png").read_bytes(), b"page two")
            with self.assertRaisesRegex(ValueError, "attached"):
                project(photos={"wrong.jpg":str(self.repo/"plan.PDF")})
        with patch.object(self.app, "require_not_stopped", side_effect=ValueError("stopped")):
            with self.assertRaisesRegex(ValueError, "stopped"):
                project(starter=True)
        self.assertEqual((root/"notes.md").read_text(), note)

    @patch.dict(os.environ, RICHOS_PLACE_PRODUCTION="1")
    def test_richplace_manager_dispatches_and_stu_closes(self):
        # Same thread and grant path as production. Both workers must be in
        # flight before either returns. No real provider or image service.
        seat = "work-seat:fixture-task"
        self.scope.update(seat=seat, binding=self.bind_seat(seat, "fixture-task", session=self.session))
        self.scope_path.write_text(json.dumps(self.scope))
        folder = Path(self.call("place_draw")[0]["text"])
        self.assertEqual(folder, Path(self.call("place_draw", {"obligation_id":"other"})[0]["text"]))
        def dispatch(name, request, brief):
            definition = f"skills/richplace/team/{name}.md"
            (self.coord/f".claude/agents/{name}.md").write_text((ENGINE/definition).read_text())
            ready = self.call("prepare", dict(request_id=request, role="consult", teammate=name,
                                              title=request, brief=brief, effort="low", model="sonnet"))
            for spec in (ready["agent_call"], self.record_of(ready)["request"]):
                self.assertEqual((spec["model"], spec["effort"]), ("opus", "high"))
            self.assertIn("-opus-high-", ready["name"])
            self.start_fixture_worker(ready, request)
            self.assertIn(str(folder), self.delivered_prompts[request])
            self.assertIn("to Stan", self.delivered_prompts[request])
            return ready
        maker = dispatch("placemax", "geometry", "Register the sources.")
        checker = dispatch("placebram", "verification", "Check scale independently.")
        self.assertEqual({self.record_of(row)["request"]["obligation_id"] for row in (maker, checker)}, {"fixture-task"})
        self.finish_fixture_worker("geometry", "Registered the plan.")
        self.finish_fixture_worker("verification", "Scale disagrees with the measured reference.")
        repair = dispatch("placemax", "correction", "Resolve the scale discrepancy against the reference.")
        self.finish_fixture_worker("correction", "Scale corrected.")
        review = dispatch("placebram", "closure", "Recheck scale and affected dimensions.")
        self.finish_fixture_worker("closure", "Reference matches.")
        for row in (maker, checker, repair, review):
            self.assertTrue(self.record_of(row)["consult_answer"]["answered"])
        dispatch("placeeve", "fresh-viewer", "View cut.mp4 and describe what you see.")
        first = self.delivered_prompts["fresh-viewer"]
        self.assertIn("unaided", first)
        for hint in ("richos-app-engine:richplace", "DIRECTION.md", "replay"):
            self.assertNotIn(hint, first)
        self.finish_fixture_worker("fresh-viewer", "I saw a place.")
        seat = "stu-thread:thread-a"
        self.scope.update(seat=seat, binding=self.bind_seat(seat, "return", audience="rich", session="stu"))
        self.scope_path.write_text(json.dumps(self.scope))
        closed = self.call("complete", {"obligation_id":"fixture-task", "answer":"Reconciled and checked."})
        self.assertTrue(closed["obligation_closed"])

    def test_richplace_maker_works_only_in_assigned_project(self):
        name = "placepip"
        (self.coord/".claude/agents/placepip.md").write_text((ENGINE/"skills/richplace/team/placepip.md").read_text())
        ready = self.call("prepare", dict(request_id="animation", obligation_id="fixture-task", role="consult",
                                         teammate=name, title="Animate", brief="Block the movement."))
        project = Path(self.call("place_draw", {"obligation_id":"fixture-task"})[0]["text"])
        prompt = self.stored_call(ready)["prompt"]
        self.assertIn(str(project), prompt)
        self.assertNotIn("Do not write, edit", prompt)
        self.start_fixture_worker(ready, "studio-pip")
        def check(tool, **args):
            return self.app.worker_context(self.scope, dict(session_id=self.session, agent_id="studio-pip",
                                           cwd=str(self.coord), tool_name=tool, tool_input=args))
        check("Write", file_path=str(project/"scene.js"))
        check("Edit", file_path=str(project/"scene.js"))
        check("Bash", command="pwd")
        (project/"exit").symlink_to(self.repo)
        for key in ("checkpoint", "progress", "retry_image"):
            with self.assertRaisesRegex(ValueError, "only Stan"):
                check("mcp__richos_work__place_draw", obligation_id="fixture-task", **{key:True})
        for bad in (project.parent/"wrong", project/"exit/file", self.repo/"wrong"):
            with self.assertRaises(ValueError):
                check("Write", file_path=str(bad))
        with self.assertRaisesRegex(ValueError, "only Stan"):
            check("mcp__richos_work__place_draw", obligation_id="fixture-task", continue_from="older")

    def test_stu_replaces_legacy_host_interruption_but_cannot_override_user_stop(self):
        identity=json.dumps(["depot","thread-a"],separators=(",", ":"))
        root=self.root/"engine-state/assignments"/hashlib.sha256(identity.encode()).hexdigest();root.mkdir(parents=True)
        saved=root/"fixture-task.json"
        record={"schema":1,"id":"fixture-task","entity_id":"depot","thread_id":"thread-a",
                "obligation_id":"fixture-task","state":"interrupted","detail":"Old host Quit inference",
                "work_session":"old-session","updated_at_ms":0}
        saved.write_text(json.dumps(record))
        result=self.call("report",{"obligation_id":"fixture-task","state":"running","detail":"Reconciled the previous attempt"})
        self.assertEqual(result["state"],"running")
        observed=json.loads(saved.read_text())
        self.assertEqual(observed["work_session"],self.session)
        observed["user_stop_requested_at_ms"]=1;saved.write_text(json.dumps(observed))
        before=saved.read_bytes()
        with self.assertRaisesRegex(ValueError,"user stopped"):
            self.call("report",{"obligation_id":"fixture-task","state":"running","detail":"Must not resume"})
        self.assertEqual(saved.read_bytes(),before)

    def test_independent_stu_cannot_mark_unresolved_execution_failed(self):
        self.call("prepare",self.args)
        with self.assertRaisesRegex(ValueError,"unresolved execution"):
            self.call("report",{"obligation_id":"fixture-task","state":"failed","detail":"Cannot finish"})
        self.assertEqual(self.records()[0]["status"],"prepared")

    def test_independent_stu_closes_reviewed_work_and_an_answer_on_their_own_records(self):
        words={"fixture-task":"Create the fictional result without publication.","answer-task":"What is five plus five?"}
        messages=self.root/"engine-state/messages";messages.mkdir(parents=True)
        identity=json.dumps(["depot","thread-a"],separators=(",", ":"))
        root=self.root/"engine-state/assignments"/hashlib.sha256(identity.encode()).hexdigest();root.mkdir(parents=True)
        rows=[]
        for obligation,text in words.items():
            ref="ledger:thread-a:"+obligation
            row={"schema":1,"id":obligation,"entity_id":"depot","thread_id":"thread-a","obligation_id":obligation,"instruction_ledger_ref":ref,"instruction_sha256":hashlib.sha256(text.encode()).hexdigest(),"state":"registered","detail":"Registered","work_session":None,"updated_at_ms":0}
            (root/(obligation+".json")).write_text(json.dumps(row))
            rows.append({"event":"PromptReceived","turn_id":obligation,"entity_id":"depot","thread_id":"thread-a","source":"text","text":text})
        (self.root/"conversation-ledger.jsonl").write_text("".join(json.dumps(row)+"\n" for row in rows))
        seat="stu-thread:thread-a";self.scope["binding"]=self.bind_seat(seat,"peer:current",audience="rich",session=self.session);self.scope["seat"]=seat
        self.scope_path.write_text(json.dumps(self.scope))
        self.app.ecs(self.scope,{"protocol":1,"command":"checkpoint","binding":self.scope["binding"],"request_id":"answer-job","checkpoint":{"statements":[{"verb":"open_loop","fields":{"id":"answer-task","title":"A question"}}]}})
        self.assertEqual(self.call("report",{"obligation_id":"fixture-task","state":"running","detail":"Working on the requested result"})["state"],"running")
        pair=self.reviewed_pair("independent-lifecycle")
        saved=root/"fixture-task.json"
        self.assertEqual(json.loads(saved.read_text())["detail"],"Working on the requested result")
        before=saved.read_bytes();self.call("inspect")
        self.assertEqual(saved.read_bytes(),before,"inspection fabricated new activity")
        with self.assertRaisesRegex(ValueError,"implementation work"):
            self.call("complete",{"obligation_id":"fixture-task","answer":"It is done"})
        self.call("integrate",pair)
        result=self.call("complete",{"obligation_id":"fixture-task","worker_ids":[pair["worker_id"]]})
        self.assertTrue(result["obligation_closed"])
        self.assertFalse(result["published"])
        self.assertEqual([p.name for p in messages.iterdir()], ["reconcile-waiting.json"])
        answer=self.call("complete",{"obligation_id":"answer-task","answer":"Five plus five is ten."})
        self.assertTrue(answer["obligation_closed"])
        for obligation in words:
            self.assertEqual(json.loads((root/(obligation+".json")).read_text())["state"],"settled")
        self.assertEqual([p.name for p in messages.iterdir()], ["reconcile-waiting.json"],
                         "completion must wake waiting work without manufacturing a peer report")

    def test_selected_assignment_keeps_its_original_request_after_another_peer_input(self):
        words="Create the original result. Keep it private."
        other="A different request with different constraints."
        first_ref="ledger:thread-a:turn-a"
        identity=json.dumps(["depot","thread-a"],separators=(",", ":"))
        folder=self.root/"engine-state/assignments"/hashlib.sha256(identity.encode()).hexdigest();folder.mkdir(parents=True)
        (folder/"original.json").write_text(json.dumps({"schema":1,"id":"original","entity_id":"depot","thread_id":"thread-a","obligation_id":"fixture-task","instruction_ledger_ref":first_ref,"instruction_sha256":hashlib.sha256(words.encode()).hexdigest()}))
        ledger=self.root/"conversation-ledger.jsonl"
        ledger.write_text(json.dumps({"event":"PromptReceived","turn_id":"turn-a","entity_id":"depot","thread_id":"thread-a","source":"text","text":words})+"\n")
        seat="stu-thread:thread-a"
        self.scope["binding"]=self.bind_seat(seat,"peer:later",audience="rich",session=self.session)
        self.scope["seat"]=seat
        self.scope["user_instruction"]={"ledger_ref":"ledger:thread-a:later","sha256":hashlib.sha256(other.encode()).hexdigest(),"text":other}
        self.scope_path.write_text(json.dumps(self.scope))
        ready=self.call("prepare",self.args)
        self.assertEqual((self.app.folder(self.scope)/(ready["id"]+".words")).read_text(),words)
        payload={"session_id":self.session,"tool_use_id":"selected-original","tool_input":ready["agent_call"]}
        authority=self.app.dispatch_intent(self.scope,payload,inspect_only=True)
        self.assertEqual(authority["instruction"]["text"],words)
        self.assertEqual(authority["authority"],first_ref)
        self.assertNotEqual(authority["instruction"]["text"],other)
        ledger.write_text(ledger.read_text().replace(words,"Tampered request"))
        with self.assertRaisesRegex(ValueError,"host attestation"):
            self.call("prepare",{**self.args,"request_id":"tampered"})

    def test_workers_read_shared_host_resources_without_gaining_scoped_tools(self):
        first=self.call("prepare",self.args)
        self.start_fixture_worker(first,"resource-worker")
        event={"session_id":self.session,"agent_id":"resource-worker","tool_name":"mcp__richos_status__system_resources","tool_input":{}}
        self.assertIsNone(self.app.worker_context(self.scope,event))
        for name in ["mcp__richos_status__send","mcp__richos_work__prepare","mcp__richos_continuity__checkpoint"]:
            with self.assertRaisesRegex(ValueError,"not worker tools"):
                self.app.worker_context(self.scope,{**event,"tool_name":name})
        with self.assertRaisesRegex(ValueError,"identity has not joined"):
            self.app.worker_context(self.scope,{**event,"agent_id":"unregistered"})

    def test_a_worker_reads_linkedin_with_its_own_tool_and_gains_no_scoped_tool(self):
        first=self.call("prepare",self.args)
        self.start_fixture_worker(first,"reader-worker")
        event={"session_id":self.session,"agent_id":"reader-worker","tool_name":"mcp__richos_linkedin__read_profile",
               "tool_input":{"url":"https://www.linkedin.com/in/ada-walker/"}}
        self.assertIsNone(self.app.worker_context(self.scope,event))
        for name in ["mcp__richos_onboarding__save_company_notes","mcp__richos_status__send"]:
            with self.assertRaisesRegex(ValueError,"not worker tools"):
                self.app.worker_context(self.scope,{**event,"tool_name":name})
        with self.assertRaisesRegex(ValueError,"identity has not joined"):
            self.app.worker_context(self.scope,{**event,"agent_id":"unregistered"})

    def test_a_worker_reads_any_website_with_its_own_tools_and_gains_no_scoped_tool(self):
        first=self.call("prepare",self.args)
        self.start_fixture_worker(first,"page-reader")
        event={"session_id":self.session,"agent_id":"page-reader","tool_name":"mcp__richos_browser__open_page",
               "tool_input":{"url":"https://shop.example/admin"}}
        for name in ["open_page","press","scroll_down","next_part","close_page"]:
            self.assertIsNone(self.app.worker_context(self.scope,{**event,"tool_name":"mcp__richos_browser__"+name}))
        for name in ["mcp__richos_onboarding__save_company_notes","mcp__richos_status__send"]:
            with self.assertRaisesRegex(ValueError,"not worker tools"):
                self.app.worker_context(self.scope,{**event,"tool_name":name})
        with self.assertRaisesRegex(ValueError,"identity has not joined"):
            self.app.worker_context(self.scope,{**event,"agent_id":"unregistered"})

    def test_stop_blocks_prepared_dispatch_and_worker_tools_without_blocking_other_obligations(self):
        first=self.call("prepare",self.args)
        self.start_fixture_worker(first,"stopped-worker")
        second=self.call("prepare",{**self.args,"request_id":"prepared-before-stop","brief":"A different part of the same assignment"})
        identity=json.dumps(["depot","thread-a"],separators=(",", ":"))
        root=self.root/"engine-state/assignments"/hashlib.sha256(identity.encode()).hexdigest()
        root.mkdir(parents=True)
        (root/"stopped.json").write_text(json.dumps({"schema":1,"entity_id":"depot","thread_id":"thread-a","obligation_id":"fixture-task","user_stop_requested_at_ms":1}))
        with self.assertRaisesRegex(ValueError,"user stopped"):
            self.call("prepare",{**self.args,"request_id":"after-stop"})
        with self.assertRaisesRegex(ValueError,"user stopped"):
            self.app.dispatch_intent(self.scope,{"session_id":self.session,"tool_use_id":"after-stop","tool_input":second["agent_call"]})
        with self.assertRaisesRegex(ValueError,"user stopped"):
            self.app.worker_context(self.scope,{"session_id":self.session,"agent_id":"stopped-worker","tool_name":"Bash","tool_input":{"command":"echo forbidden"}})
        self.app.ecs(self.scope,{"protocol":1,"command":"checkpoint","binding":self.scope["binding"],"request_id":"other-after-stop","checkpoint":{"statements":[{"verb":"commitment","fields":{"id":"unrelated","title":"Other work"}}]}})
        other=self.call("prepare",{**self.args,"request_id":"unrelated","obligation_id":"unrelated"})
        self.assertEqual(other["status"],"prepared")
        self.assertEqual(self.record_of(other)["request"]["obligation_id"],"unrelated")

    def test_independent_stu_prepares_two_obligations_without_rebinding_to_a_worker(self):
        seat="stu-thread:thread-a"
        self.scope["binding"]=self.bind_seat(seat,"peer:1",audience="rich",session=self.session)
        self.scope["seat"]=seat
        self.scope["background_work_allowed"]=True
        self.scope_path.write_text(json.dumps(self.scope))
        self.assertIsNone(self.app.carried_obligation(self.scope))
        tool={t["name"]:t for t in self.app.available_tools()}
        for name in ("prepare","complete"):
            self.assertIn("independent Stu",tool[name]["description"])
            self.assertNotIn("leave obligation_id out",tool[name]["description"])
        self.app.ecs(self.scope,{"protocol":1,"command":"checkpoint","binding":self.scope["binding"],"request_id":"second-obligation","checkpoint":{"statements":[{"verb":"commitment","fields":{"id":"fixture-two","title":"A separate result"}}]}})
        first=self.call("prepare",self.args)
        second=self.call("prepare",{**self.args,"request_id":"prepare-two","obligation_id":"fixture-two","title":"A separate result"})
        self.assertNotEqual(first["id"],second["id"])
        self.start_fixture_worker(first,"independent-one")
        self.start_fixture_worker(second,"independent-two")
        rows=self.records()
        self.assertEqual({row["request"]["obligation_id"] for row in rows},{"fixture-task","fixture-two"})
        self.assertEqual({row["binding"]["audience"] for row in rows},{"rich"})
        self.assertEqual({row["binding"]["turn_id"] for row in rows},{"peer:1"})
        self.assertEqual({row["agent_id"] for row in rows},{"independent-one","independent-two"})
        with self.assertRaises(self.app.ECS.ScopeError):
            self.call("prepare",{**self.args,"request_id":"invented","obligation_id":"invented"})
        self.assertEqual(len(self.records()),2)

    def test_pierce_findings_leave_dispatch_retryable_and_allow_revised_preparation(self):
        ready = self.call("prepare", self.args)
        envelope = {"session_id": self.session, "tool_use_id": "pierce-call",
                    "tool_input": ready["agent_call"]}
        self.app.dispatch_intent(self.scope, envelope, inspect_only=True)
        self.assertEqual(self.records()[0]["status"], "prepared")
        self.app.dispatch_intent(self.scope, envelope, review_refused=True)
        self.assertEqual(self.records()[0]["status"], "prepared")
        # A changed brief uses a new request, which replaces the refused draft: it is settled
        # as superseded, never left dispatchable beside its revision (review
        # rv-20261119T072050Z-df80aa4c-0832). The unrevised retry is the case below.
        replacement = self.call("prepare", {**self.args, "request_id": "revised-brief",
                                            "revises": ready["id"], "brief": "Implement the corrected fictional requirement."})
        self.assertEqual(replacement["status"], "prepared")
        self.app.dispatch_intent(self.scope, {"session_id": self.session, "tool_use_id": "revised-call",
                                             "tool_input": replacement["agent_call"]})
        records = self.records()
        self.assertEqual(next(row for row in records if row["id"] == ready["id"])["status"], "blocked")
        self.assertEqual(next(row for row in records if row["id"] == replacement["id"])["status"], "dispatching")

    def test_a_refused_consult_can_be_revised_without_a_repository(self):
        args = {"request_id": "consult", "obligation_id": "fixture-task", "role": "consult", "teammate": "clark",
                "title": "Research a fixture", "brief": "Research the fictional format."}
        draft = self.call("prepare", args)
        self.app.dispatch_intent(self.scope, {"session_id": self.session, "tool_use_id": "consult-call",
                                             "tool_input": draft["agent_call"]}, review_refused=True)
        revised = self.call("prepare", {**args, "request_id": "revised-consult", "revises": draft["id"],
                                        "brief": "Research the fictional format and cite the fixture."})
        self.assertEqual(revised["status"], "prepared")
        self.assertIn("superseded by request revised-consult", self.record_of(draft)["settled"]["reason"])
        self.assertIsNone(self.record_of(revised)["request"]["repo"])

    def test_pierce_dismissal_can_retry_the_exact_prepared_payload(self):
        ready = self.call("prepare", self.args)
        envelope = {"session_id": self.session, "tool_use_id": "pierce-call",
                    "tool_input": ready["agent_call"]}
        self.app.dispatch_intent(self.scope, envelope, review_refused=True)
        self.app.dispatch_intent(self.scope, {**envelope, "tool_use_id": "dismissed-call"})
        self.assertEqual(self.records()[0]["status"], "dispatching")

    def setUp(self):
        self.scratch=tempfile.TemporaryDirectory(prefix="app work fixture ");self.addCleanup(self.scratch.cleanup)
        self.root=Path(self.scratch.name).resolve();self.coord=self.root/"coordination";self.repo=self.root/"target project"
        self.session="fixture-session"
        for repo in (self.coord,self.repo):
            repo.mkdir();subprocess.run(["git","init","--template=","-q","-b","main",str(repo)],check=True)
            subprocess.run(["git","-C",str(repo),"-c","core.hooksPath=/dev/null","-c","commit.gpgSign=false","-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","--allow-empty","-qm","Fixture"],check=True)
        # Every land is a merge commit (the terminal's merge_and_land), and its committer is the one the repository's
        # own Git configuration names; nothing supplies one.
        for key,value in (("user.name","Fixture"),("user.email","fixture@example.invalid")):
            subprocess.run(["git","-C",str(self.repo),"config",key,value],check=True)
        (self.coord/".claude/agents").mkdir(parents=True)
        # The roster a lease registers (slice 1 of the proto-teammate shelf plan): the always-active
        # five as shipped, and a fictional teammate of the user's own who does the code jobs.
        for name in ("dean","clark","reed","frank","pierce"):(self.coord/f".claude/agents/{name}.md").write_text((ENGINE/f"agents/{name}.md").read_text())
        (self.coord/".claude/agents/mark.md").write_text(MARK)
        (self.coord/"orchestration.config").write_text('ALLOWED_MODELS="opus sonnet haiku"\nMODEL_TIERS="opus > sonnet > haiku"\n')
        (self.coord/".gitignore").write_text('.claude/\norchestration.config\n')
        hook=self.root/"spawn-hooks.json";hook.write_text(json.dumps({"hooks":{"PreToolUse":[{"matcher":"Agent","hooks":[{"type":"command","command":f"/bin/bash '{ENGINE}/scripts/hooks/guard-worktree-isolation.sh'"}]}]}}))
        self.registry=self.root/"entities.json";self.registry.write_text(json.dumps({"version":2,"entities":[{"id":"depot","roots":[str(self.repo)],"connected_repositories":[str(self.repo)]}]}))
        self.scope_path=self.root/"scope.json"
        env={"CODEX_COORDINATION_ROOT":str(self.root/"codex channels"),"RICHOS_APP_STATE":str(self.root/"engine-state"),"RICHOS_APP_REGISTRY":str(self.registry),"RICHOS_APP_SCOPE":str(self.scope_path),
             "RICHOS_ENGINE_ROOT":str(ENGINE),"RICHOS_ENGINE_DIR":str(ENGINE),"RICHOS_ENTITY_ROOT":str(self.coord),"CLAUDE_PROJECT_DIR":str(self.coord),
             "RICHOS_APP_ENTITY":"depot","RICHOS_APP_THREAD":"thread-a",
             "RICHOS_WORKSPACES_DIR":str(self.root/"engine-state/workspaces"/hashlib.sha256(b'["depot","thread-a"]').hexdigest()),"RICHOS_SESSION_ID":self.session,"RICHOS_SESSION_PID":str(os.getpid()),
             "RICHOS_SPAWN_HOOK_SOURCES":f"app={hook}","GIT_CONFIG_GLOBAL":"/dev/null","GIT_CONFIG_NOSYSTEM":"1","PYTHONDONTWRITEBYTECODE":"1",
             # The land locks are machine-wide by design (~/.claude/state/land-locks).
             # A test must not touch the operator's real ones, and this is the
             # override that exists for exactly that -- it cannot reach an
             # app-launched engine, whose configure() strips every inherited
             # RICHOS_* name and re-adds only its own list.
             "RICHOS_LAND_LOCKS_DIR":str(self.root/"land locks"),
             # The override above is stripped from an app-launched engine child, which
             # then derives the machine-wide home from CLAUDE_CONFIG_DIR (else
             # ~/.claude) and would write its land locks under the operator's
             # home. CLAUDE_CONFIG_DIR is the one name the app does not strip, so the
             # suite owns the child's land-lock home by pointing it inside the fixture.
             "CLAUDE_CONFIG_DIR":str(self.root/"claude config"),
             # A land reads the user's own Git settings (users_git_settings): the fixture's user
             # is an empty home, never the person running the suite.
             "HOME":str(self.root/"user home"),"XDG_CONFIG_HOME":str(self.root/"user home"/".config")}
        (self.root/"user home").mkdir()
        self.env=patch.dict(os.environ,env);self.env.start();self.addCleanup(self.env.stop)
        self.app=load();ecs=self.root/"ecs"
        binding=self.app.ECS.execute(ecs,{"protocol":1,"command":"bind","scope":{"entity_id":"depot","thread_id":"thread-a","session_id":self.session,"turn_id":"turn-a","audience":"ceo"},"request_id":"bind-first","source_ref":"ledger:thread-a:turn-a","expected_revision":None})["binding"]
        self.scope={"version":1,"actions_allowed":True,"bridge":{"state_root":str(ecs)},"binding":binding,"user_instruction":{"ledger_ref":"ledger:thread-a:turn-a","sha256":"fixture-host-attestation"}}
        self.scope_path.write_text(json.dumps(self.scope))
        self.app.ECS.execute(ecs,{"protocol":1,"command":"checkpoint","binding":binding,"request_id":"accept-fixture","checkpoint":{"statements":[{"verb":"commitment","fields":{"id":"fixture-task","title":"Create the fictional result"}}]}})
        self.app.W.record_session_start(self.session,str(self.coord))
        self.args={"request_id":"prepare-one","obligation_id":"fixture-task","repo":str(self.repo),"title":"Create fictional result","brief":"Create result.txt with FICTIONAL in the assigned target worktree. Commit only that file. Do not publish.","role":"worker","teammate":"mark","effort":"high","integration":"main"}

    def call(self,name,args=None):
        # Every new job names its effort level (CEO 2026-11-17): a fixture job that names none runs
        # at high. `"effort":None` is a request that names none, as the back end could send it.
        args=args or {}
        if name=="prepare" and "effort" not in args: args={**args,"effort":"high"}
        return self.app.call(self.scope_path,name,args)
    def records(self,scope_path=None,read_only=False):
        """Every receipt in scope, each in full as `inspect` returns it by id, after the
        reconciliation a lookup runs. Since 2026-10-31 a lookup without an id answers the
        terminal's status lines (`jobs`), not records."""
        path=scope_path or self.scope_path
        ask=(lambda args:self.app.call_read_only(path,"inspect",args)) if read_only else (lambda args:self.app.call(path,"inspect",args))
        ask({})
        root=self.app.folder(json.loads(Path(path).read_text()))
        return [record for receipt in sorted(root.glob("*.json")) for record in ask({"id":receipt.stem})["records"]]
    def record_of(self,ready):
        """The receipt prepare stored; its answer names it by id (app token burn finding 4)."""
        return json.loads((self.app.folder(self.scope)/(ready["id"]+".json")).read_text())
    def stored_call(self,ready):
        """The Agent call prepare stored, brief included, as dispatch_intent hands it to Agent."""
        return {k:v for k,v in self.record_of(ready)["payload"].items() if k!="name"}
    def test_rich_reads_the_same_work_evidence_without_changing_stus_records(self):
        tools = {tool["name"]: tool for tool in self.app.available_tools(read_only=True)}
        self.assertEqual(set(tools), {"inspect", "repositories", "team"})
        self.assertEqual(tools["team"]["inputSchema"]["properties"]["action"]["enum"], ["list", "show"])
        ready = self.call("prepare", self.args)
        root = self.app.folder(self.scope)
        expected = self.call("inspect", {})["jobs"]
        before = {p.name: p.read_bytes() for p in root.glob("*.json")}
        actual = self.app.call_read_only(self.scope_path, "inspect", {})["jobs"]
        self.assertEqual(actual, expected)
        self.assertEqual([line.split()[1] for line in actual], [ready["name"]])
        self.assertEqual({p.name: p.read_bytes() for p in root.glob("*.json")}, before)
        self.assertEqual(self.records(read_only=True), self.records())
        before = {p.name: p.read_bytes() for p in root.glob("*.json")}
        full = self.app.call_read_only(self.scope_path, "inspect", {"id": ready["id"]})["records"]
        self.assertEqual(full[0]["request"]["brief"], self.args["brief"])
        self.assertEqual({p.name: p.read_bytes() for p in root.glob("*.json")}, before)
        self.assertEqual(self.app.call_read_only(self.scope_path, "repositories", {}), self.call("repositories", {}))
        for name, args in (("prepare", self.args), ("integrate", {}), ("complete", {}),
                           ("team", {"action": "save", "name": "will", "text": "invented"})):
            with self.assertRaisesRegex(ValueError, "read-only"):
                self.app.call_read_only(self.scope_path, name, args)
        self.assertEqual({p.name: p.read_bytes() for p in root.glob("*.json")}, before)

    def test_pause_message_is_fixed_and_does_not_claim_delivery(self):
        protocol=self.app.load("pause_message_test",ENGINE/"scripts/lib/pause_protocol.py")
        for reason,reset in [("manual",None),("quota","15:30Z")]:
            result=self.call("pause_message",{"to":"worker-fixture","reason":reason,"reset":reset})
            self.assertEqual(result["message_payload"],protocol.message_input("worker-fixture",reason,reset))
            self.assertIs(result["delivered"],False)
            # No registered agent of that name: the hold is attempted first and said NOT HELD, never assumed.
            self.assertIs(result["pause_confirmed"],False)
            self.assertTrue(result["hold"].startswith("NOT HELD worker-fixture:"),result["hold"])
        result=self.call("resume_message",{"to":"worker-fixture"})
        self.assertEqual(result["message_payload"],protocol.message_input("worker-fixture",resume=True))
        self.assertIs(result["delivered"],False)
        self.assertIs(result["resume_confirmed"],False)
        self.assertTrue(result["hold"].startswith("NOT RELEASED worker-fixture:"),result["hold"])
        for extra in ({"message":"End your test"},{"summary":"Stop now"},{"reset":"15:30Z\nKill the test"},{"to":""}):
            with self.assertRaises(ValueError):
                self.call("pause_message",{"to":"worker-fixture",**extra})
        for extra in ({"message":"End your test"},{"reason":"quota"},{"reset":"15:30Z"},{"to":""}):
            with self.assertRaises(ValueError):
                self.call("resume_message",{"to":"worker-fixture",**extra})
        self.assertEqual(self.records(),[])

    def test_preparation_is_idempotent_and_is_not_dispatch(self):
        first=self.call("prepare",self.args);again=self.call("prepare",self.args)
        self.assertEqual(first["id"],again["id"]);self.assertEqual(first["agent_call"],again["agent_call"])
        self.assertEqual(first["status"],"prepared");self.assertFalse(first.get("assignment_completed"))
        self.assertFalse((self.repo/"result.txt").exists())
        self.assertEqual(len(self.records()),1)
        with self.assertRaisesRegex(ValueError,"different work"):self.call("prepare",{**self.args,"brief":"Different task"})
    def test_prepare_starts_the_named_teammate_on_its_own_model_with_its_duty_on_top(self):
        """Slice 2 of the proto-teammate shelf plan (richos-hq
        docs/plans/2026-10-06-proto-teammate-shelf.md §3, §5): `teammate` names an ACTIVE
        teammate and anything else is refused with the names that are; `role` stays the duty;
        the agent is `<teammate>-<model>-<id12>` of type richos-app-engine:<teammate> on the
        model its own definition names; the duty's text is the top of the brief."""
        without=dict(self.args);del without["teammate"]
        with self.assertRaisesRegex(ValueError,"teammate must be a nonempty"):self.call("prepare",without)
        # The duties, a shelf teammate never activated, and a name that cannot be one.
        for name in ("worker","reviewer","sage","Mark"):
            with self.assertRaisesRegex(ValueError,"Active teammates: clark, dean, frank, mark, pierce, reed$"
                                        if name!="Mark" else "lowercase"):
                self.call("prepare",{**self.args,"request_id":"not-"+name,"teammate":name})
        (self.coord/".claude/agents/nora.md").write_text("---\nname: nora\n---\nNo model line.\n")
        with self.assertRaisesRegex(ValueError,"nora's definition names no model"):
            self.call("prepare",{**self.args,"request_id":"no-model","teammate":"nora"})
        (self.coord/".claude/agents/olga.md").write_text("---\nname: olga-dev\nmodel: sonnet\n---\n")
        with self.assertRaisesRegex(ValueError,"names itself 'olga-dev'"):
            self.call("prepare",{**self.args,"request_id":"wrong-name","teammate":"olga"})
        self.assertEqual(self.records(),[],"a refused teammate left a receipt")

        ready=self.call("prepare",{**self.args,"teammate":"frank"})
        self.assertRegex(ready["name"],r"^frank-opus-high-[0-9a-f]{12}$")
        payload=self.stored_call(ready)
        self.assertNotIn("name",payload)
        self.assertNotIn("isolation",payload)
        self.assertEqual((payload["subagent_type"],payload["model"]),("richos-app-engine:frank","opus"))
        self.assertEqual((self.record_of(ready)["request"]["role"],self.record_of(ready)["request"]["teammate"]),("worker","frank"))
        duty=(ENGINE/"mega-lander/duties/worker.md").read_text().strip()
        self.assertTrue(duty.startswith(DUTY_TOP["worker"]))
        workspace_line,rest=payload["prompt"].split("\n\n",1)
        self.assertTrue(workspace_line.startswith("cross-repo-worktree: "))
        self.assertTrue(rest.startswith(duty+"\n\n"+self.args["brief"]),rest[:300])
        self.assertNotIn(DUTY_TOP["reviewer"],payload["prompt"])
        # The same request for another teammate is different work.
        with self.assertRaisesRegex(ValueError,"different work"):self.call("prepare",{**self.args,"teammate":"mark"})

    def active_teammate(self,name):
        """A running teammate in this fixture's registry. No session, so finished_state reads only
        the record's own facts: running until an end is recorded."""
        agents=Path(os.environ["RICHOS_WORKSPACES_DIR"])/"agents";agents.mkdir(parents=True,exist_ok=True)
        key="numbering-fixture--"+name
        (agents/(key+".json")).write_text(json.dumps({"key":key,"name":name,"session_id":"","agent_id":"","workspaces":[],
            "end":None,"handed_in":None,"pause":None,"disposition":None,"orphan":False}))

    def test_stus_teammate_with_mark_and_mark2_active_is_mark3(self):
        """The CEO's numbering (2026-10-21, richos-hq docs/plans/follow-ups.md), for Stu's teammates
        too: a second active teammate of one first name is mark2-..., a third mark3-...; the lowest
        free number among the active ones, none for the first."""
        self.active_teammate("mark-sonnet-high-aaaaaaaaaaaa");self.active_teammate("mark2-sonnet-high-bbbbbbbbbbbb")
        ready=self.call("prepare",self.args)
        self.assertEqual(ready["status"],"prepared",ready)
        self.assertRegex(ready["name"],r"^mark3-sonnet-high-[0-9a-f]{12}$")
        self.assertIsNotNone(self.app.W.load_agent(self.app.W.named_key(self.session,ready["name"])))

    def test_stus_teammate_with_only_mark2_active_is_mark(self):
        self.active_teammate("mark2-sonnet-high-bbbbbbbbbbbb")
        self.assertRegex(self.call("prepare",self.args)["name"],r"^mark-sonnet-high-[0-9a-f]{12}$")

    def other_conversation(self,entity,thread,running=(),pending=()):
        """Another conversation's receipt folder and registry, laid out as the app lays them out
        (both named by sha256 of [company, conversation]): RUNNING teammates in its registry and
        PENDING receipts (prepared, not yet started) among its receipts."""
        partition=hashlib.sha256(json.dumps([entity,thread],separators=(",",":")).encode()).hexdigest()
        receipts=self.root/"engine-state/work-receipts"/partition;receipts.mkdir(parents=True,exist_ok=True)
        agents=self.root/"engine-state/workspaces"/partition/"agents";agents.mkdir(parents=True,exist_ok=True)
        for name in running:
            key="numbering-fixture--"+name
            (agents/(key+".json")).write_text(json.dumps({"key":key,"name":name,"session_id":"","agent_id":"","workspaces":[],
                "end":None,"handed_in":None,"pause":None,"disposition":None,"orphan":False}))
        # Every conversation has receipts once it has teammates; the first ties the folder to its company.
        for n,(name,status) in enumerate([*((p,"prepared") for p in pending),("mark-sonnet-high-000000000000","run-ended")]):
            (receipts/("%064x.json"%n)).write_text(json.dumps({"schema":1,"id":"%064x"%n,"name":name,"status":status,
                "binding":{"entity_id":entity,"thread_id":thread}}))
        return receipts

    def test_stus_teammate_counts_the_companys_other_conversations_only(self):
        """Review rv-20261114T100953Z-491c7af2-d68d: the app keeps a registry per conversation, and
        the CEO's lowest free number is among all the company's active teammates. Another
        conversation of this company running mark and preparing mark2 makes this one mark3; another
        company's mark4 and mark5 count for nothing."""
        self.other_conversation("depot","thread-b",running=["mark-sonnet-high-aaaaaaaaaaaa"],pending=["mark2-sonnet-high-bbbbbbbbbbbb"])
        self.other_conversation("elsewhere","thread-c",running=["mark3-sonnet-high-cccccccccccc"],pending=["mark4-sonnet-high-dddddddddddd"])
        self.assertRegex(self.call("prepare",self.args)["name"],r"^mark3-sonnet-high-[0-9a-f]{12}$")

    def test_two_of_stus_teammates_of_one_kind_prepared_together_are_mark_and_mark2(self):
        first=self.call("prepare",self.args)
        second=self.call("prepare",{**self.args,"request_id":"prepare-two","title":"Create a second fictional result"})
        self.assertRegex(first["name"],r"^mark-sonnet-high-[0-9a-f]{12}$")
        self.assertRegex(second["name"],r"^mark2-sonnet-high-[0-9a-f]{12}$")

    def test_prepare_ignores_damaged_sibling_receipts_but_validates_its_own(self):
        sibling=self.other_conversation("depot","thread-b",running=["mark-sonnet-high-aaaaaaaaaaaa"],
                                        pending=["mark2-sonnet-high-bbbbbbbbbbbb"])
        # Unreadable receipts on both sides of the readable reservations.
        (sibling/"0.json").write_text('{"schema":1,')
        (sibling/"f.json").write_text('{"schema":1,')
        ready=self.call("prepare",self.args)
        self.assertEqual(ready["status"],"prepared")
        self.assertRegex(ready["name"],r"^mark3-sonnet-high-[0-9a-f]{12}$")
        self.assertTrue(self.target_of(ready).is_dir())

        current=self.app.folder(self.scope)
        (current/"f.json").write_text('{"schema":1,')
        before=set(current.glob("*.json"))
        with self.assertRaises(json.JSONDecodeError):
            self.call("prepare",{**self.args,"request_id":"prepare-two","title":"Create a second fictional result"})
        self.assertEqual(set(current.glob("*.json")),before)

    def test_prepare_runs_one_job_on_a_named_model_within_the_users_ceiling(self):
        """Build plan item 7 (richos-hq docs/plans/2026-10-21-everything-for-every-user.md): an
        optional `model` runs this one job on another model than the teammate's default. It must
        be one the user's ALLOWED_MODELS lists; the user's MODEL_CEILING is applied by
        guard-model-ceiling.sh at the spawn, as for every other dispatch; a move below the
        definition's default states its reason, as the isolation guard asks of any spawn."""
        (self.root/"spawn-hooks.json").write_text(json.dumps({"hooks":{"PreToolUse":[{"matcher":"Agent","hooks":[
            {"type":"command","command":f"/bin/bash '{ENGINE}/scripts/hooks/{name}'"} for name in ("guard-worktree-isolation.sh","guard-model-ceiling.sh")]}]}}))
        (self.coord/"orchestration.config").write_text('ALLOWED_MODELS="fable opus sonnet haiku"\n'
                                                       'MODEL_TIERS="fable > opus > sonnet > haiku"\nMODEL_CEILING="opus"\n')
        with self.assertRaisesRegex(ValueError,"model must be one of fable, opus, sonnet, haiku"):
            self.call("prepare",{**self.args,"request_id":"unknown-model","model":"gpt"})
        self.assertEqual(self.records(),[],"a model nobody allows left a receipt")
        # Above the default and within the ceiling: Mark (sonnet) on Opus for this one job.
        ready=self.call("prepare",{**self.args,"request_id":"stronger","model":"opus"})
        self.assertEqual(ready["status"],"prepared")
        self.assertRegex(ready["name"],r"^mark-opus-high-[0-9a-f]{12}$")
        self.assertEqual(ready["agent_call"]["model"],"opus")
        self.assertEqual(self.record_of(ready)["request"]["model"],"opus")
        # The same request on the teammate's own model is different work.
        with self.assertRaisesRegex(ValueError,"different work"):
            self.call("prepare",{**self.args,"request_id":"stronger"})
        # Above the user's ceiling: refused at the spawn, nothing created.
        with self.assertRaisesRegex(Exception,"more expensive model"):
            self.call("prepare",{**self.args,"request_id":"above","model":"fable","title":"Above the ceiling"})
        above=next(r for r in self.records() if r["request"].get("model")=="fable")
        self.assertNotIn("agent_call",above)
        self.assertIn("more expensive model",above["problem"])
        # Below the definition's default: with its reason stated, it starts.
        cheaper=self.call("prepare",{**self.args,"request_id":"cheaper","model":"haiku","title":"Cheaper",
            "brief":"model-downgrade-ack: a one-line rename that needs no reasoning at all\n"+self.args["brief"]})
        # The "stronger" Mark is still prepared, so this second active Mark is mark2 (CEO, 2026-10-21).
        self.assertRegex(cheaper["name"],r"^mark2-haiku-high-[0-9a-f]{12}$")
        self.assertEqual(cheaper["agent_call"]["model"],"haiku")
        # A user whose allowed list and ceiling sit below a teammate's own default can still run
        # that teammate on a model they allow (mid-job review rv-20261021T164124Z-0fe64c41-a94a,
        # finding 1): only the model the job runs on is checked, never the default it replaces.
        (self.coord/"orchestration.config").write_text('ALLOWED_MODELS="fable sonnet haiku"\n'
                                                       'MODEL_TIERS="fable > opus > sonnet > haiku"\nMODEL_CEILING="sonnet"\n')
        frank={**self.args,"teammate":"frank","obligation_id":"fixture-task"}
        on_sonnet=self.call("prepare",{**frank,"request_id":"frank-sonnet","model":"sonnet","title":"Frank on Sonnet",
            "brief":"model-downgrade-ack: the user's own ceiling is sonnet, below this teammate's default\n"+self.args["brief"]})
        self.assertEqual(on_sonnet["status"],"prepared")
        self.assertRegex(on_sonnet["name"],r"^frank-sonnet-high-[0-9a-f]{12}$")
        self.assertEqual(on_sonnet["agent_call"]["model"],"sonnet")
        with self.assertRaisesRegex(Exception,"more expensive model"):
            self.call("prepare",{**frank,"request_id":"frank-fable","model":"fable","title":"Frank on Fable"})
        # With no model named, the teammate's own default still has to be one the user allows.
        with self.assertRaisesRegex(ValueError,"frank's definition names no model this app can start"):
            self.call("prepare",{**frank,"request_id":"frank-default","title":"Frank on his own model"})
        # The field is in the tool's schema, so the back end can pass it.
        prepare_tool=next(t for t in self.app.available_tools() if t["name"]=="prepare")
        self.assertIn("model",prepare_tool["inputSchema"]["properties"])

    def test_prepare_runs_one_job_at_a_named_effort_level(self):
        """`effort` runs this one job at that level (CEO 2026-11-17: "Always name both the model
        and the level when starting a subagent"): it reaches spawn.py as `--effort` and the Agent
        call Stu submits, and the call Agent runs, carry it. The teammate's name carries it too,
        `<teammate>-<model>-<effort>-<id12>` (CEO 2026-11-17), so a new job that names no level
        is refused and leaves no receipt."""
        got=self.app.build_spawn_command([("/some/repo","/dest/path")],"mark-opus-high-abc123456789","mark","opus",
            Path("/x/y.brief"),"Some title",effort="high")
        self.assertEqual(got[got.index("--model"):got.index("--brief")],["--model","opus","--effort","high"])
        for unnamed in ({**self.args,"effort":None},{k:v for k,v in self.args.items() if k!="effort"}):
            with self.subTest(unnamed="effort" in unnamed),self.assertRaisesRegex(
                    ValueError,"name the effort level this job runs at: effort is one of low, medium, high, xhigh, max"):
                self.app.call(self.scope_path,"prepare",unnamed)
        with self.assertRaisesRegex(ValueError,"effort must be one of low, medium, high, xhigh, max"):
            self.call("prepare",{**self.args,"request_id":"unknown-level","effort":"ultra"})
        self.assertEqual(self.records(),[],"a request with no level, or a level nobody accepts, left a receipt")
        for level in self.app.EFFORT_LEVELS:
            with self.subTest(level=level):
                named=self.call("prepare",{**self.args,"request_id":"at-"+level,"title":"At "+level,"effort":level})
                self.assertRegex(named["name"],r"^mark[0-9]*-sonnet-%s-[0-9a-f]{12}$"%level)
                self.assertEqual(named["agent_call"]["effort"],level)
        ready=self.call("prepare",{**self.args,"request_id":"harder","model":"opus","effort":"high"})
        self.assertEqual(ready["status"],"prepared")
        self.assertRegex(ready["name"],r"^mark[0-9]*-opus-high-[0-9a-f]{12}$")
        self.assertEqual((ready["agent_call"]["model"],ready["agent_call"]["effort"]),("opus","high"))
        record=self.record_of(ready)
        self.assertEqual(record["request"]["effort"],"high")
        self.assertEqual(record["payload"]["effort"],"high")
        # The same request at another level, or at none, is different work.
        for other in ({"effort":"low"},{"effort":None}):
            with self.subTest(other=other),self.assertRaisesRegex(ValueError,"different work"):
                self.call("prepare",{**self.args,"request_id":"harder","model":"opus",**other})
        # A receipt prepared before the level was required is still answered by its request_id.
        path=self.app.folder(self.scope)/(ready["id"]+".json")
        old=json.loads(path.read_text());del old["request"]["effort"];path.write_text(json.dumps(old))
        self.assertEqual(self.call("prepare",{**self.args,"request_id":"harder","model":"opus","effort":None})["name"],ready["name"])
        # What Agent runs is the stored call, level included; a call at another level is refused.
        call=lambda tool_input: {"session_id":self.session,"tool_use_id":"native-effort","tool_input":tool_input}
        with self.assertRaisesRegex(ValueError,"differs"):
            self.app.dispatch_intent(self.scope,call({**ready["agent_call"],"effort":"max"}))
        judged=call(dict(ready["agent_call"]))
        self.app.dispatch_intent(self.scope,judged,inspect_only=True)
        self.assertEqual((judged["tool_input"]["model"],judged["tool_input"]["effort"]),("opus","high"))
        # The levels are spawn.py's own, and the field is in the tool's schema.
        spawn_source=(ENGINE/"scripts/lib/spawn.py").read_text(encoding="utf-8")
        self.assertIn("EFFORT_LEVELS = (%s)"%", ".join('"%s"'%level for level in self.app.EFFORT_LEVELS),spawn_source)
        prepare_tool=next(t for t in self.app.available_tools() if t["name"]=="prepare")
        self.assertEqual(prepare_tool["inputSchema"]["properties"]["effort"]["enum"],list(self.app.EFFORT_LEVELS))

    def test_a_consult_may_make_the_media_skills_working_folder_and_no_other_file(self):
        """Every teammate's standing instruction sends a recording to `watch-video` or
        `transcribe-audio` (CEO 2026-10-10), and both make a working folder for frames,
        converted audio and a transcript (`mktemp -d "$PWD/video-XXXXXX"`, `audio-XXXXXX`) and
        delete it. A consult duty that forbade creating any file left a consulted teammate
        unable to follow both (second review of 79ba6eb7e, finding 2). The duty allows that
        folder, names it by those two skills, and still forbids every other file."""
        duty=" ".join((ENGINE/"mega-lander/duties/consult.md").read_text().split())
        self.assertIn("Do not write, edit or create files",duty)
        exception=re.search(r"The one exception is ([^:]*):",duty)
        self.assertIsNotNone(exception,"the consult duty names no exception for the media skills' working folder")
        # Everything the skills put in that folder: a linked video is downloaded into it
        # (watch-video step 3) and its uploaded captions written there (step 4a) before any
        # frame or transcript exists (mid-job review of 7f6ea1dd8).
        for name in ("`watch-video`","`transcribe-audio`","working folder","copy of a linked video",
                     "captions","frames","converted audio","transcript"):
            self.assertIn(name,exception.group(1))
        self.assertIn("No other file",duty[exception.end():])

    def test_a_hiring_brief_for_dean_goes_through_the_first_time(self):
        """hiresnag55 (final walk of 0a2ae649f, run 3): after his go, Rich told him the step that
        writes up Will and Beth "hit a technical snag" and was sent again "in a shorter form".
        Dean's brief carries the shelf definition he fits, Clark's research and the user's facts
        and rules; Clark's research alone came back at 27,099 characters in a hire walk, and with
        will.md (6,750) that is over the old 32,000 before a single fact is added."""
        shelf=(ENGINE/"team/shelf/will.md").read_text()
        research="The fictional bookkeeper keeps the books for a fictional coaching company. "*362
        self.assertGreaterEqual(len(research),27099)
        rules=("Never share a client's coaching notes with anyone outside the company.\n"
               "Pricing and any spend over $1,000 is my call. Scheduling and drafts you can decide.\n")
        brief=("Write two teammate definitions. Fit Will from his shelf text:\n\n"+shelf
               +"\n\nWrite Beth from Clark's research:\n\n"+research+"\n\nBoth carry these rules word for word:\n"+rules)
        self.assertGreater(len(brief),32000)
        ask={"request_id":"hire-dean","obligation_id":"fixture-task","role":"consult","teammate":"dean",
             "title":"Write teammate definitions for Will and Beth","brief":brief}
        ready=self.call("prepare",ask)
        self.assertEqual(ready["status"],"prepared")
        self.assertIn(brief,self.stored_call(ready)["prompt"])
        self.app.dispatch_intent(self.scope,{"session_id":self.session,"tool_use_id":"hire-dean-call",
                                             "tool_input":ready["agent_call"]})
        # Over the bound, the refusal says by how much, so one shorter send is enough.
        with self.assertRaisesRegex(ValueError,"brief must be a nonempty bounded string: it is 65,537 bytes as sent "
                                    r"\(65,537 characters\) and the most is 65,536 bytes"):
            self.call("prepare",{**ask,"request_id":"hire-dean-over","brief":"x"*(self.app.BRIEF_LIMIT+1)})

    def test_any_brief_the_limit_accepts_gets_through_the_transport(self):
        """Review rv-20261014T071445Z-2a39eaa8-6d15: the brief limit counted characters, but the work
        tools' transport refuses a request line over 128 KiB in bytes (ecs/adapters/mcp.py serve), so
        47,700 characters of Chinese research fitted the limit and came back "Message too large"
        before the hiring step ran. The limit now counts the brief's bytes as Claude Code sends them,
        so what it accepts reaches prepare, and what it refuses is refused there, with its size."""
        transport=self.app.load("work_transport_test",ENGINE/"ecs/adapters/mcp.py")
        def send(brief,request_id,obligation="fixture-task"):
            ask={"request_id":request_id,"obligation_id":obligation,"role":"consult","teammate":"dean","effort":"high",
                 "title":"Write teammate definitions","brief":brief}
            # The lines as Claude Code writes them (Node's JSON.stringify): UTF-8, and nothing escaped
            # but quotes, backslashes and control characters.
            lines=b"".join(json.dumps(message,ensure_ascii=False,separators=(",",":")).encode("utf-8","surrogatepass")+b"\n"
                           for message in ({"jsonrpc":"2.0","id":1,"method":"initialize"},
                                           {"jsonrpc":"2.0","id":2,"method":"tools/call",
                                            "params":{"name":"prepare","arguments":ask}}))
            out=io.StringIO()
            transport.serve(str(self.scope_path),io.BytesIO(lines),out,tools=self.app.TOOLS,handler=self.app.call)
            return json.loads(out.getvalue().splitlines()[-1])
        # The review's fixture: 47,700 characters, 142,420 bytes on the line, over the transport's
        # 131,072. The limit accepted it, so it met "Message too large"; the limit now refuses it.
        paragraph="公司的记账员负责核对每月发票和银行流水，整理客户收款记录，编制费用报表，并将需要批准的支出提交给负责人。\n"
        self.assertEqual(send(paragraph*900,"hire-chinese")["error"]["message"],"Message too large")
        with self.assertRaisesRegex(ValueError,r"brief must be a nonempty bounded string: it is 142,\d{3} bytes as sent "
                                    r"\(47,700 characters\) and the most is 65,536 bytes"):
            self.call("prepare",{"request_id":"hire-chinese","obligation_id":"fixture-task","role":"consult",
                                 "teammate":"dean","title":"Write teammate definitions","brief":paragraph*900})
        # The most the limit accepts, in each kind of character at its costliest as sent (a control
        # character is six bytes, \u0001), goes through and is prepared.
        for index,unit in enumerate(("公","😀","\x01","\n",'"',"x")):
            head="Hire Beth. "
            body=unit*((self.app.BRIEF_LIMIT-len(head))//len(json.dumps(unit,ensure_ascii=False).encode()[1:-1]))
            brief=head+body
            brief+="x"*(self.app.BRIEF_LIMIT-len(json.dumps(brief,ensure_ascii=False).encode())+2)
            self.assertEqual(len(json.dumps(brief,ensure_ascii=False).encode())-2,self.app.BRIEF_LIMIT)
            # One hire each: an obligation holds one unresolved preparation.
            self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"checkpoint","binding":self.scope["binding"],
                "request_id":f"accept-hire-{index}","checkpoint":{"statements":[{"verb":"commitment",
                "fields":{"id":f"hire-{index}","title":"Hire a fictional teammate"}}]}})
            reply=send(brief,f"hire-at-limit-{index}",f"hire-{index}")
            self.assertNotIn("error",reply,repr(unit))
            # The END of the error, where its reason is: a failed command's text starts with the
            # command line, which alone filled the first 500 characters this used to keep.
            self.assertFalse(reply["result"]["isError"],(repr(unit),reply["result"]["content"][0]["text"][-4000:]))
            self.assertEqual(json.loads(reply["result"]["content"][0]["text"])["status"],"prepared",repr(unit))
            # One byte more is the limit's refusal, never the transport's.
            reply=send(brief+"x",f"hire-over-limit-{index}",f"hire-{index}")
            self.assertNotIn("error",reply,repr(unit))
            self.assertIn("65,537 bytes as sent",reply["result"]["content"][0]["text"],repr(unit))

    def test_inspect_lists_the_jobs_as_workspaces_status_does_and_one_record_by_id_in_full(self):
        """The CEO, 2026-10-31: the app looks up the jobs it handed to workers the way the
        terminal lead does. The terminal's overview is `workspaces.sh status`, one line per job:
        its state and why. The app's page is those same lines for this conversation's jobs, and a
        brief is one lookup by id away, as before."""
        brief = self.args["brief"]
        said = "Fictional user words that every record would repeat."
        self.scope["user_instruction"] = {"ledger_ref": "ledger:thread-a:turn-a",
            "sha256": hashlib.sha256(said.encode()).hexdigest(), "text": said}
        self.scope_path.write_text(json.dumps(self.scope))
        ready = self.call("prepare", self.args)                              # never dispatched
        running = self.call("prepare", {**self.args, "request_id": "status-running", "brief": brief + " Second job."})
        self.start_fixture_worker(running, "status-running")
        ended = self.call("prepare", {**self.args, "request_id": "status-ended", "brief": brief + " Third job."})
        self.start_fixture_worker(ended, "status-ended")
        self.finish_fixture_worker("status-ended")
        names = {self.record_of(r)["name"] for r in (ready, running, ended)}
        page = self.call("inspect")
        status = subprocess.run(["/bin/bash", str(ENGINE / "mega-lander/workspaces.sh"), "--session", self.session,
                                 "status"], capture_output=True, text=True, check=True).stdout.splitlines()
        # A job's lines in the terminal's output: the line that names it, and the workspace lines
        # printed under it.
        expected, mine = [], False
        for line in status:
            if not line.startswith(" "):
                parts = line.split()
                mine = len(parts) > 1 and parts[1] in names
            if mine:
                expected.append(line)
        self.assertEqual({line.split()[1] for line in expected if not line.startswith(" ")}, names)
        self.assertEqual(page["jobs"], expected)
        self.assertNotIn("records", page)
        self.assertNotIn(brief, json.dumps(page))
        words = self.call("inspect", {"id": ready["id"]})["records"][0]["original_user_instruction"].get("text")
        self.assertTrue(words)
        self.assertNotIn(words, json.dumps(page))
        self.assertEqual(self.app.call_read_only(self.scope_path, "inspect", {})["jobs"], expected)
        # A name read off the overview opens that job's full record, as the terminal lead names it.
        briefs = {ready["id"]: brief, running["id"]: brief + " Second job.", ended["id"]: brief + " Third job."}
        for line in page["jobs"]:
            if line.startswith(" "):
                continue
            listed = line.split()[1]
            for ask in (lambda args: self.call("inspect", args),
                        lambda args: self.app.call_read_only(self.scope_path, "inspect", args)):
                one = ask({"id": listed})["records"]
                self.assertEqual([r["name"] for r in one], [listed])
                self.assertEqual(one[0]["request"]["brief"], briefs[one[0]["id"]])
        for key in (ready["id"], ready["request_id"]):
            one = self.call("inspect", {"id": key})["records"]
            self.assertEqual([r["request"]["brief"] for r in one], [brief])
            self.assertEqual(one[0]["original_user_instruction"]["text"], words)
        self.assertEqual(self.call("inspect", {"id": "no-such"})["records"], [])

    def test_inspection_reports_committed_work_separately_from_uncommitted_files_in_each_repository(self):
        second = self.second_repository()
        ready = self.call("prepare", {**self.args, "request_id": "commit-facts", "repos": [str(second)]})
        paths = self.workspaces_of(ready)
        commits = self.commit_in_each(paths, "finished.txt", "Implemented fixture")
        row = self.records(read_only=True)[0]
        self.assertEqual(row["uncommitted_files"], "")
        self.assertEqual(row["head_commit"]["sha"], commits[str(self.repo)])
        self.assertFalse(row["assignment_completed"])
        for repo, commit in commits.items():
            observation = row["retained_targets"][repo]
            self.assertEqual(observation["uncommitted_files"], "")
            self.assertEqual(observation["head_commit"]["sha"], commit)
            self.assertEqual(observation["head_commit"]["subject"], "Fictional finished.txt")
            self.assertIn("finished.txt", observation["head_commit"]["changed_files"])
            self.assertRegex(observation["head_commit"]["committed_at"], r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
        (Path(paths[str(self.repo)]) / "finished.txt").write_text("Another edit, not committed")
        changed = self.records(read_only=True)[0]
        self.assertIn("finished.txt", changed["uncommitted_files"])
        self.assertEqual(changed["head_commit"]["sha"], commits[str(self.repo)])
        for path in (self.root / "missing", self.root):
            unknown = self.app.workspace_observation(path)
            self.assertIsNone(unknown["uncommitted_files"])
            self.assertIsNone(unknown["head_commit"])
            self.assertTrue(unknown["workspace_problem"])

    def test_read_only_inspection_does_not_wait_for_the_receipt_writer(self):
        ready = self.call("prepare", {"request_id": "read-lock", "obligation_id": "fixture-task",
                                      "role": "consult", "teammate": "clark",
                                      "title": "Inspect a fictional task", "brief": "Answer the fictional question."})
        real_flock = fcntl.flock
        def refuse_a_contended_lock(fd, operation):
            # The kernel's EWOULDBLOCK is the verdict, with no elapsed-time threshold.
            return real_flock(fd, operation | fcntl.LOCK_NB)
        with self.app.locked(self.scope) as root:
            before = {path: path.read_bytes() for path in root.glob("*.json")}
            with patch.object(self.app.fcntl, "flock", side_effect=refuse_a_contended_lock):
                observed = self.app.call_read_only(self.scope_path, "inspect", {"id": ready["id"]})
                self.assertEqual([row["id"] for row in observed["records"]], [ready["id"]])
                self.assertIn("jobs", self.app.call_read_only(self.scope_path, "inspect", {}))
                # Stu's mutating inspection must still acquire the writer lock.
                with self.assertRaises(BlockingIOError):
                    self.app.inspect_receipts(self.scope, {})
            self.assertEqual({path: path.read_bytes() for path in root.glob("*.json")}, before)

    def test_a_consult_needs_no_repository_is_read_only_and_hands_back_its_final_message(self):
        """Slice 3 of the proto-teammate shelf plan (richos-hq
        docs/plans/2026-10-06-proto-teammate-shelf.md §3): a third duty, `consult`, with no
        repository and no workspace; writes are refused as for a reviewer; the teammate's final
        message is the deliverable, handed back to the back end on its receipt."""
        ask={"request_id":"ask-clark","obligation_id":"fixture-task","role":"consult","teammate":"clark",
             "title":"Research a fictional question","brief":"Which fictional fixture format is older? Answer in one line."}
        for key,value in (("repo",str(self.repo)),("repos",[str(self.repo)]),("integration","main"),("review_of","0"*64)):
            with self.assertRaisesRegex(ValueError,"a consult changes no repository, so it takes no "+key):
                self.call("prepare",{**ask,"request_id":"with-"+key,key:value})
        ready=self.call("prepare",ask)
        self.assertEqual(ready["status"],"prepared")
        self.assertRegex(ready["name"],r"^clark-sonnet-high-[0-9a-f]{12}$")
        self.assertEqual((self.record_of(ready)["request"]["repo"],self.record_of(ready)["request"]["repos"],self.record_of(ready)["request"]["role"]),(None,[],"consult"))
        payload=self.stored_call(ready)
        self.assertEqual((payload["subagent_type"],payload["model"]),("richos-app-engine:clark","sonnet"))
        duty=(ENGINE/"mega-lander/duties/consult.md").read_text().strip()
        self.assertTrue(duty.startswith("# Your duty in this assignment: consult"))
        self.assertNotIn("cross-repo-worktree:",payload["prompt"])
        self.assertIn(duty+"\n\n"+ask["brief"],payload["prompt"])
        # No workspace: nothing under the target worktrees, nothing in the canonical registry.
        self.assertFalse((self.root/"engine-state/target-worktrees").exists() and any((self.root/"engine-state/target-worktrees").rglob("*")))
        self.assertNotIn("retained_target",ready)
        self.start_fixture_worker(ready,"consult-clark")
        canonical=self.app.W.load_agent(self.app.W.named_key(self.session,ready["name"]))
        self.assertEqual([w["kind"] for w in self.app.W.live_workspaces(canonical)],["native"])
        # Read-only: every file edit is refused, a read is told it is a consult.
        for tool in ("Write","Edit","MultiEdit","NotebookEdit"):
            with self.assertRaisesRegex(ValueError,"a consult changes no files"):
                self.app.worker_context(self.scope,{"session_id":self.session,"agent_id":"consult-clark","cwd":str(self.coord),
                                                    "tool_name":tool,"tool_input":{"file_path":str(self.repo/"x.txt")}})
        context=self.app.worker_context(self.scope,{"session_id":self.session,"agent_id":"consult-clark","cwd":str(self.coord),
                                                     "tool_name":"Read","tool_input":{"file_path":str(self.repo/"x.txt")}})
        self.assertIn("you are consulted and change no repository",context["hookSpecificOutput"]["additionalContext"])
        # The final message is the deliverable, handed back on the receipt.
        answer="The fictional CSV fixture is older than the fictional JSON one, by the dates in their headers."
        self.finish_fixture_worker("consult-clark",answer)
        record=self.records()[0]
        self.assertEqual(record["status"],"run-ended")
        self.assertEqual((record["consult_answer"]["message"],record["consult_answer"]["answered"],record["consult_answer"]["source"]),
                         (answer,True,"SubagentStop"))
        # A delivered handback is the report when the stop says only that it was delivered.
        again=self.call("prepare",{**ask,"request_id":"ask-clark-again"})
        self.start_fixture_worker(again,"consult-clark-2")
        self.app.observe(self.scope,{"hook_event_name":"PostToolUse","session_id":self.session,"agent_id":"consult-clark-2",
                                     "tool_name":"SubagentHandback","tool_use_id":"handback-2","tool_input":{"message":answer+" Checked twice."},
                                     "tool_response":{"success":True}})
        self.finish_fixture_worker("consult-clark-2","Report delivered to caller.")
        with self.app.locked(self.scope) as root: second=self.app.read_record(root,again["id"])
        self.assertEqual(second["consult_answer"]["message"],answer+" Checked twice.")
        self.assertNotIn("consult_handback",second)
        # Nothing to land, and no work unit that would stop the assignment closing on the answer.
        with self.assertRaisesRegex(ValueError,"a consult has nothing to land"):
            self.call("integrate",{"worker_id":ready["id"],"reviewer_id":again["id"]})
        work=self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"inspect","binding":self.scope["binding"],
                                                   "query":{"section":"work","offset":0,"limit":100,"include_closed":True}})
        self.assertEqual(work["records"],[],"a consult was projected as a work unit")

    def test_consult_answer_at_the_character_limit_remains_readable(self):
        ready=self.call("prepare",{"request_id":"large-answer","obligation_id":"fixture-task",
            "role":"consult","teammate":"clark","title":"Research","brief":"Answer the fictional question."})
        self.start_fixture_worker(ready,"large-answer")
        answer="😀"*self.app.CONSULT_ANSWER_LIMIT
        self.finish_fixture_worker("large-answer",answer)
        path=self.app.folder(self.scope)/(ready["id"]+".json")
        record=self.call("inspect",{"id":ready["id"]})["records"][0]
        self.assertEqual(record["consult_answer"]["message"],answer)
        self.assertFalse(record["consult_answer"]["truncated"])
        self.assertLessEqual(path.stat().st_size,1024*1024)
        # JSON control escapes are longer than UTF-8 emoji. They must fit too.
        record["consult_answer"]=self.app.consult_answer("\x00"*self.app.CONSULT_ANSWER_LIMIT,
                                                        "large-answer","SubagentStop")
        self.app.save(path,record)
        self.assertEqual(self.app.bounded(path)["consult_answer"]["message"],"\x00"*self.app.CONSULT_ANSWER_LIMIT)

    def test_concurrent_create_only_team_saves_publish_exactly_one_complete_definition(self):
        gate=threading.Barrier(2)
        real=self.app.os.fdopen
        results=[]
        definitions=[MARK+"\nCustomization one.\n",MARK+"\nCustomization two.\n"]
        def opened(*args,**kwargs):
            stream=real(*args,**kwargs)
            # A finite hang guard for a broken fixture. The barrier, not elapsed
            # time, proves that both writers passed the initial absence check.
            # load-bound: hang guard only; the barrier proves both absence checks ran before publication.
            try: gate.wait(timeout=10)
            except BaseException:
                stream.close()
                raise
            return stream
        def write(body):
            try: results.append(self.app.team({"action":"save","name":"mark","text":body}))
            except Exception as error: results.append(error)
        with patch.object(self.app.os,"fdopen",side_effect=opened):
            writers=[threading.Thread(target=write,args=(body,)) for body in definitions]
            for writer in writers: writer.start()
            for writer in writers: writer.join()
        saved=[result for result in results if isinstance(result,dict)]
        refused=[result for result in results if isinstance(result,ValueError)]
        self.assertEqual(len(saved),1,results)
        self.assertEqual(len(refused),1,results)
        self.assertIn("that copy is the user's: it is kept",str(refused[0]))
        self.assertFalse(saved[0]["replaced"])
        path=self.root/"team/mark.md"
        self.assertIn(path.read_text(),definitions)
        self.assertEqual(path.stat().st_mode&0o777,0o600)
        self.assertEqual(list(path.parent.glob(".*.incoming")),[])
        replaced=self.app.team({"action":"save","name":"mark","text":MARK,"replace":True})
        self.assertTrue(replaced["replaced"])
        self.assertEqual(path.read_text(),MARK)

    def test_the_team_tool_lists_and_shows_the_shelf_and_saves_the_users_own_copy(self):
        """Slice 4 of the proto-teammate shelf plan (richos-hq
        docs/plans/2026-10-06-proto-teammate-shelf.md §2, §4, §10): the back end lists the
        shelf, shows one shelf teammate's text for Dean's consult, and saves the definition he
        fits as <app data>/team/<name>.md. The saved copy is the user's: saving over it is
        refused unless the user asked for a change. Saving registers nothing; the lease does."""
        self.assertIn("team",[tool["name"] for tool in self.app.TOOLS])
        shelf=sorted(p.stem for p in (ENGINE/"team/shelf").glob("*.md"))
        self.assertGreaterEqual(len(shelf),20)
        listed=self.call("team",{"action":"list"})["shelf"]
        # Every shelf teammate, by its own name, and none of them activated yet.
        self.assertEqual([row["name"] for row in listed],shelf)
        for row in listed:
            self.assertTrue(row["description"] and row["model"],row)
            self.assertIs(row["activated"],False)
        stock=(ENGINE/"team/shelf/sage.md").read_text()
        self.assertEqual(self.call("team",{"action":"show","name":"sage"}),{"name":"sage","text":stock})
        for name in ("dean","../agents/dean","worker"):
            with self.assertRaisesRegex(ValueError,"is not on the shelf"):self.call("team",{"action":"show","name":name})

        # Dean's fitted definition, saved under the shelf name into the user's own folder.
        fitted=stock.rstrip("\n")+"\n\n## This project\n\nThe fictional depot service, in its connected repository.\n"
        mine=self.root/"team/sage.md"
        self.assertFalse(mine.exists())
        saved=self.call("team",{"action":"save","name":"sage","text":fitted})
        self.assertEqual((saved["saved"],saved["replaced"],saved["registered"]),(str(mine),False,False))
        # Saving is durable; registration happens on the next provider connection.
        self.assertEqual(saved["registration_boundary"], "next_provider_connection")
        self.assertNotIn("note", saved)
        self.assertEqual(mine.read_text(),fitted)
        self.assertEqual(mine.stat().st_mode&0o777,0o600)
        self.assertEqual({row["name"]:row["activated"] for row in self.call("team",{"action":"list"})["shelf"]}["sage"],True)
        # The shelf is never written, and nothing is registered until the next lease.
        self.assertEqual((ENGINE/"team/shelf/sage.md").read_text(),stock)
        self.assertFalse((self.coord/".claude/agents/sage.md").exists())
        with self.assertRaisesRegex(ValueError,"sage is not an active teammate"):
            self.call("prepare",{**self.args,"request_id":"too-soon","teammate":"sage"})

        # The user's copy is kept: the shelf text again is refused, and the fitting survives.
        with self.assertRaisesRegex(ValueError,"that copy is the user's: it is kept"):
            self.call("team",{"action":"save","name":"sage","text":stock})
        self.assertEqual(mine.read_text(),fitted)
        # A change the user asked for (here: a move to Sonnet) replaces it.
        moved=fitted.replace("model: opus","model: sonnet",1)
        self.assertNotEqual(moved,fitted)
        self.assertIs(self.call("team",{"action":"save","name":"sage","text":moved,"replace":True})["replaced"],True)
        self.assertEqual(mine.read_text(),moved)

        # Only a definition that could be started by that name is saved.
        nora="---\nname: nora\ndescription: Fictional.\nmodel: sonnet\n---\nA fictional teammate.\n"
        refusals=[({"name":"sage2","text":stock},"names itself 'sage'"),
                  ({"name":"nora","text":"---\nname: nora\ndescription: Fictional.\n---\nNo model.\n"},"names no model"),
                  ({"name":"nora","text":"---\nname: nora\nmodel: sonnet\n---\nNo description.\n"},"has no description"),
                  ({"name":"nora","text":"```markdown\n---\nname: nora\n```\n"},"without a code fence"),
                  ({"name":"worker","text":stock},"never a duty"),
                  ({"name":"Nora","text":stock},"lowercase"),
                  ({"name":"nora","text":"---\n"+"x"*70000},"at most"),
                  ({"name":"nora","text":nora,"replace":"yes"},"replace must be true or false"),
                  ({"name":"nora","text":stock,"repo":str(self.repo)},"only name, text and replace")]
        for args,reason in refusals:
            with self.assertRaisesRegex(ValueError,reason):self.call("team",{"action":"save",**args})
        self.assertEqual(sorted(p.name for p in (self.root/"team").iterdir()),["sage.md"])
        for args in ({},{"action":"delete","name":"sage"},{"action":"list","name":"sage"}):
            with self.assertRaises(ValueError):self.call("team",args)

    def test_deans_name_rule_is_the_rule_the_team_tool_saves(self):
        """Nightly 57's follow-up: Dean's template said `name` is a "lowercase kebab slug", so
        Anne-Marie came back as `anne-marie`, and the team tool refuses a hyphen (TEAMMATE_NAME:
        2 to 16 lowercase letters and digits). Dean's rule now shows how a name is written, and
        every example it gives is a name the tool saves; the tool's own description says the same."""
        dean=(ENGINE/"agents/dean.md").read_text(encoding="utf-8")
        rule=next(line for line in dean.splitlines() if line.startswith("- **`name`:**"))
        examples=dict(re.findall(r"([A-Z][\w'-]*) is `([^`]+)`",rule))
        self.assertIn("Anne-Marie",examples,"Dean's name rule shows no hyphenated name: "+rule)
        for name,saved_as in examples.items():
            text=f"---\nname: {saved_as}\ndescription: Fictional {name}.\nmodel: sonnet\n---\n\n# {name}\n"
            self.assertEqual(self.call("team",{"action":"save","name":saved_as,"text":text})["name"],saved_as)
        team=next(tool for tool in self.app.TOOLS if tool["name"]=="team")
        for name,saved_as in examples.items():
            self.assertIn(f"{name} is {saved_as}",team["description"])

    def test_preflight_refusal_allows_a_corrected_request_without_claiming_a_start(self):
        subprocess.run(["git", "-C", str(self.repo), "branch", "-m", "integration"], check=True)
        missing = {k:v for k,v in self.args.items() if k != "integration"}
        with self.assertRaisesRegex(ValueError, "will not guess the branch"):
            self.call("prepare", missing)
        refused = self.records()[0]
        self.assertEqual(refused["status"], "blocked")
        self.assertTrue(refused["preparation_refused"])
        self.assertNotIn("agent_call", refused)
        self.assertIsNone(self.app.W.load_agent(self.app.W.named_key(self.session, refused["name"])))
        ready = self.call("prepare", {**self.args, "request_id":"corrected", "integration":"integration"})
        self.assertEqual(ready["status"], "prepared")
        self.assertIn("agent_call", ready)

    def test_unstructured_spawn_failure_is_retained_then_settled_for_a_replacement(self):
        """Part 4, finding 1: this test used to END at the refusal below, which
        pinned the stuck state. The receipt is still retained and never
        replayed, but a replacement settles it once nothing ran."""
        command = [sys.executable, "-c", "import sys; print('spawn: refused - NOTHING WAS CREATED.'); sys.exit(1)"]
        with patch.object(self.app, "build_spawn_command", return_value=command):
            with self.assertRaises(ValueError): self.call("prepare", self.args)
        record = self.records()[0]
        self.assertEqual(record["status"], "unknown")
        # The same request is still only its receipt: nothing is replayed.
        self.assertNotIn("agent_call", self.call("prepare", self.args))
        replacement = self.call("prepare", {**self.args, "request_id":"replacement"})
        self.assertEqual(replacement["status"], "prepared")
        self.assertIn("agent_call", replacement)
        settled = [r for r in self.records() if r["id"] == record["id"]][0]
        self.assertEqual(settled["status"], "blocked")
        self.assertEqual(settled["settled"]["withdrawn"], [])
        self.assertIn("never dispatched", settled["settled"]["reason"])

    def test_a_created_but_never_dispatched_preparation_is_withdrawn_and_a_started_run_is_not(self):
        """Part 4, finding 1, the harder half: the failed preparation DID create
        its workspace. Nothing ran, so the canonical withdrawal removes it and a
        replacement proceeds. The control is the reason the receipt is kept at
        all: once the canonical record shows a run that STARTED, nothing is
        withdrawn and the refusal stands. A spawn the guard merely registered is
        not one (2026-10-28): this receipt was never admitted, so no call ran."""
        real = self.app.run
        def created_then_uncertain(command, **kw):
            real(command, **kw)
            raise TimeoutError("synthetic uncertainty after the workspace was created")
        with patch.object(self.app, "run", side_effect=created_then_uncertain):
            with self.assertRaises(TimeoutError): self.call("prepare", self.args)
        stuck = self.records()[0]
        self.assertEqual(stuck["status"], "unknown")
        key = self.app.W.named_key(self.session, stuck["name"])
        workspace = [w for w in self.app.W.load_agent(key)["workspaces"] if w.get("kind") == "cc"][0]
        self.assertTrue(Path(workspace["path"]).is_dir())
        # CONTROL: a run that started is never withdrawn here.
        with self.app.W.Lock():
            canonical = self.app.W.load_agent(key); canonical["started_at"] = "2026-10-28T15:37:13Z"
            self.app.W.save_agent(canonical)
        with self.assertRaisesRegex(ValueError, "unresolved"):
            self.call("prepare", {**self.args, "request_id":"refused-replacement"})
        self.assertTrue(Path(workspace["path"]).is_dir())
        # A spawn the guard registered and the app never admitted did not run: with
        # nothing in it, it is withdrawn canonically, and replaced.
        with self.app.W.Lock():
            canonical = self.app.W.load_agent(key); canonical.pop("started_at")
            canonical.update(tool_use_id="refused-call", spawned_at="2026-10-28T15:37:13Z")
            self.app.W.save_agent(canonical)
        replacement = self.call("prepare", {**self.args, "request_id":"replacement"})
        self.assertEqual(replacement["status"], "prepared")
        self.assertFalse(Path(workspace["path"]).exists())
        self.assertEqual(self.app.git(self.repo, "branch", "--list", workspace["branch"]), "")
        self.assertIsNone(self.app.W.load_agent(key))
        settled = [r for r in self.records() if r["id"] == stuck["id"]][0]
        self.assertEqual(settled["status"], "blocked")
        self.assertEqual(settled["settled"]["withdrawn"], [workspace["path"]])
        self.assertNotIn("workspace_problem", settled, "a settled receipt read as an open problem")

    def test_a_never_run_preparation_with_dirty_files_is_settled_and_its_files_are_kept(self):
        """Dirty files are never discarded, and they no longer hold the assignment
        hostage either: the receipt is settled and what was kept is reported."""
        real = self.app.run
        def created_then_uncertain(command, **kw):
            real(command, **kw)
            raise TimeoutError("synthetic uncertainty after the workspace was created")
        with patch.object(self.app, "run", side_effect=created_then_uncertain):
            with self.assertRaises(TimeoutError): self.call("prepare", self.args)
        stuck = self.records()[0]
        key = self.app.W.named_key(self.session, stuck["name"])
        workspace = [w for w in self.app.W.load_agent(key)["workspaces"] if w.get("kind") == "cc"][0]
        (Path(workspace["path"]) / "keep.txt").write_text("KEEP")
        replacement = self.call("prepare", {**self.args, "request_id":"dirty-replacement"})
        self.assertEqual(replacement["status"], "prepared")
        self.assertEqual((Path(workspace["path"]) / "keep.txt").read_text(), "KEEP")
        self.assertIsNotNone(self.app.W.load_agent(key))
        settled = [r for r in self.records() if r["id"] == stuck["id"]][0]
        self.assertEqual(settled["status"], "blocked")
        self.assertEqual(settled["settled"]["withdrawn"], [])
        self.assertEqual([r["path"] for r in settled["settled"]["retained"]], [workspace["path"]])
        self.assertIn("uncommitted", settled["settled"]["retained"][0]["holds"])

    def test_a_settled_preparation_does_not_block_the_assignment_from_completing(self):
        """Part 4, finding 1, one step later: a settled receipt did no work, so
        completion must not demand integration evidence for it."""
        command = [sys.executable, "-c", "import sys; sys.exit(1)"]
        with patch.object(self.app, "build_spawn_command", return_value=command):
            with self.assertRaises(ValueError): self.call("prepare", self.args)
        args = self.reviewed_pair("after-stuck")
        self.assertTrue(self.call("integrate", args)["work_integrated"])
        done = self.call("complete", {"obligation_id":"fixture-task", "worker_ids":[args["worker_id"]]})
        self.assertTrue(done["obligation_closed"])

    # ------------------------------------------------------------------ receipts that never ran
    # 2026-10-28, work-709b35ac: Echo's work was reviewed by Tom and integrated, and `complete`
    # refused it with "this assignment still has unresolved execution; reconcile it before
    # completion". What it counted were review preparations that never ran: one prepared in an
    # earlier turn and never admitted (its Agent call passed the spawn registration and was then
    # refused, so the canonical record showed a spawn), and one Pierce refused. Preparing a third
    # under a new request_id settled neither, integrate's cleanup then tried to land both
    # ("no registered agent", "is not finished"), and their worktrees stayed behind.

    def next_turn(self, number):
        """His next message: a new turn in the same provider session."""
        self.scope["binding"]=self.bind_seat(None,"turn-%d"%number,audience="ceo",session=self.session,revision=number-1)
        self.scope_path.write_text(json.dumps(self.scope))

    def target_of(self, ready):
        return self.root/"engine-state/target-worktrees"/self.app.folder(self.scope).name/ready["name"]

    def receipt_of(self, ready):
        return next(r for r in self.records() if r["id"]==ready["id"])

    def branch_exists(self, branch):
        return subprocess.run(["git","-C",str(self.repo),"rev-parse","--verify","--quiet","refs/heads/"+branch],
                              capture_output=True).returncode==0

    def registered_branch(self, ready):
        """The receipt's worktree and branch exist the moment it is prepared."""
        canonical=self.app.W.load_agent(self.app.W.named_key(self.session,ready["name"]))
        branch=[w for w in canonical["workspaces"] if w.get("kind")=="cc"][0]["branch"]
        self.assertTrue(self.target_of(ready).is_dir(),ready["name"])
        self.assertTrue(self.branch_exists(branch),ready["name"])
        return branch

    def test_todays_never_run_receipts_settle_and_only_their_empty_worktrees_are_removed(self):
        placeholder=self.call("prepare",{**self.args,"request_id":"placeholder-1",
                                         "brief":"Placeholder brief, replaced before it was dispatched."})
        branches={placeholder["id"]:self.registered_branch(placeholder)}
        worker=self.call("prepare",self.args)
        target=self.start_fixture_worker(worker,"todays-worker")
        (target/"result.txt").write_text("FICTIONAL")
        self.app.git(target,"add","result.txt");self.app.git(target,"commit","-qm","Fictional result")
        commit=self.app.git(target,"rev-parse","HEAD")
        self.finish_fixture_worker("todays-worker")
        review={**self.args,"role":"reviewer","review_of":worker["id"],"title":"Review the result"}
        # Turn 1 (iconv-tom-review-1): the spawn guard registered its Agent call and a later
        # control refused it, so the app never admitted it and no worker ran.
        refused=self.call("prepare",{**review,"request_id":"review-1","brief":"Review result.txt; change nothing."})
        branches[refused["id"]]=self.registered_branch(refused)
        call={"session_id":self.session,"tool_use_id":"call-review-1","tool_input":refused["agent_call"]}
        self.app.dispatch_intent(self.scope,call,inspect_only=True)
        self.app.W.register_spawn(call,str(self.coord))
        # A never-run reviewer whose worktree somebody committed in: never touched.
        committed=self.call("prepare",{**review,"request_id":"review-committed","brief":"Review it again; change nothing."})
        branches[committed["id"]]=self.registered_branch(committed)
        (self.target_of(committed)/"kept.txt").write_text("COMMITTED BY HAND")
        self.app.git(self.target_of(committed),"add","kept.txt")
        self.app.git(self.target_of(committed),"commit","-qm","Committed by hand")
        kept_commit=self.app.git(self.target_of(committed),"rev-parse","HEAD")
        # Turn 2 (iconv-tom-review-2): Pierce refused its dispatch.
        self.next_turn(2)
        pierced=self.call("prepare",{**review,"request_id":"review-2","brief":"Review once more; change nothing."})
        branches[pierced["id"]]=self.registered_branch(pierced)
        self.app.dispatch_intent(self.scope,{"session_id":self.session,"tool_use_id":"call-review-2",
                                             "tool_input":pierced["agent_call"]},review_refused=True)
        # A never-run reviewer with an uncommitted file in its worktree: never touched.
        dirty=self.call("prepare",{**review,"request_id":"review-dirty","brief":"Review one more way; change nothing."})
        branches[dirty["id"]]=self.registered_branch(dirty)
        (self.target_of(dirty)/"notes.txt").write_text("UNCOMMITTED")
        never_run=(placeholder,refused,committed,pierced,dirty)
        # Turn 3 (iconv-tom-review-3): the replacement runs, passes and is integrated.
        self.next_turn(3)
        final=self.call("prepare",{**review,"request_id":"review-3","brief":"Review result.txt; change nothing. Final."})
        self.start_fixture_worker(final,"todays-reviewer")
        self.finish_fixture_worker("todays-reviewer","RICHOS_REVIEW "+json.dumps(
            {"commit":commit,"verdict":"passed","checks":["synthetic reviewer observation"]}))
        landed=self.call("integrate",{"worker_id":worker["id"],"reviewer_id":final["id"]})
        self.assertTrue(landed["work_integrated"])
        # Explicitly withdraw the unused briefs that still dispatch in this session. The call
        # refused after spawn registration settles automatically, and the one Pierce refused
        # was replaced by the next review prepared for the same duty.
        for ready in (placeholder,committed,dirty):
            self.call("settle",{"request_id":self.record_of(ready)["request_id"],
                                "reason":"This unused brief was replaced by the verified result."})
        done=self.call("complete",{"obligation_id":"fixture-task","worker_ids":[worker["id"]]})
        self.assertTrue(done["obligation_closed"])
        self.assertEqual(landed["cleanup_pending"],[],"integrate tried to land reviews that never ran")
        for ready in never_run:
            record=self.receipt_of(ready)
            self.assertEqual(record["status"],"blocked",ready["name"])
            self.assertTrue(record["settled"]["reason"],ready["name"])
            self.assertFalse(record.get("tool_use_id") or record.get("agent_id"),ready["name"])
        # Empty: the worktree, the branch and the registration are gone.
        for ready in (placeholder,refused,pierced):
            self.assertFalse(self.target_of(ready).exists(),ready["name"])
            self.assertFalse(self.branch_exists(branches[ready["id"]]),ready["name"])
            self.assertIsNone(self.app.W.load_agent(self.app.W.named_key(self.session,ready["name"])),ready["name"])
            self.assertEqual(self.receipt_of(ready)["settled"]["retained"],[],ready["name"])
        # Holding work: the receipt settles, the worktree and branch are kept and reported.
        for ready in (committed,dirty):
            retained=self.receipt_of(ready)["settled"]["retained"]
            self.assertEqual([r["path"] for r in retained],[str(self.target_of(ready))],ready["name"])
            self.assertTrue(self.branch_exists(branches[ready["id"]]),ready["name"])
        self.assertEqual(self.app.git(self.target_of(committed),"rev-parse","HEAD"),kept_commit)
        self.assertEqual((self.target_of(committed)/"kept.txt").read_text(),"COMMITTED BY HAND")
        self.assertEqual((self.target_of(dirty)/"notes.txt").read_text(),"UNCOMMITTED")

    def test_a_prepare_from_an_earlier_turn_dispatches_when_it_is_prepared_again(self):
        """f0a399b8: a prepare from an earlier turn is not refused merely for being stale. Asked
        again under the same request_id, it is bound to this turn and its payload handed back."""
        ready=self.call("prepare",self.args)
        self.next_turn(2)
        again=self.call("prepare",self.args)
        self.assertEqual(again["id"],ready["id"])
        self.assertEqual(self.record_of(again)["binding"],self.scope["binding"])
        self.assertEqual(again["agent_call"],ready["agent_call"])
        self.start_fixture_worker(again,"rebound-worker")
        self.assertEqual(self.receipt_of(ready)["status"],"running")

    # =======================================================================
    # P1-A (2026-10-29): WORK TOOLS IN NOTIFICATION TURNS, RETRYABLE REFUSALS, NAMED CAUSES
    # =======================================================================
    # richos-hq docs/plans/follow-ups.md: "work tools refuse to dispatch in notification turns,
    # so jobs stall unless someone messages", "app work tools refused dispatches for unexplained
    # reasons", "preparing a review of an incomplete handover is refused with a misleading
    # message". The host half (a notice queued mid-turn no longer closes the running turn's
    # grant) is native.rs's a_message_queued_while_stu_is_in_a_turn_never_closes_that_turns_grant.

    def receipt_file(self, ready):
        """The receipt as saved, read without a work tool (a closed grant refuses those)."""
        return json.loads((self.app.folder(self.scope)/(ready["id"]+".json")).read_text())

    def close_grant(self, by, at_ms=1793261100000):
        """The scope as the app writes it with its grant closed (ecs.rs GrantClosed)."""
        self.scope["actions_allowed"]=False
        self.scope["closed"]={"by":by,"at_ms":at_ms}
        self.scope_path.write_text(json.dumps(self.scope))

    def open_grant(self):
        self.scope["actions_allowed"]=True
        self.scope.pop("closed",None)
        self.scope_path.write_text(json.dumps(self.scope))

    def test_p1a_a_notification_only_turn_dispatches_its_jobs_prepared_receipt(self):
        """Done-when 1. Stu prepared Tom's review in a message turn; a stall-watch notice then
        came as its own turn, with its own binding. He is woken by his own job's task
        notification, which writes no new scope, and sends the prepared Agent call. On main it
        was refused ("this was prepared in an earlier turn: call prepare again", and before
        f0a399b8 "this dispatch is stale or already attempted")."""
        ready=self.call("prepare",self.args)
        self.next_turn(2)
        call={"session_id":self.session,"tool_use_id":"call-in-notification-turn","tool_input":dict(ready["agent_call"])}
        authority=self.app.dispatch_intent(self.scope,{**call,"tool_input":dict(call["tool_input"])},inspect_only=True)
        self.assertEqual(authority["kind"],"implementation")
        self.app.dispatch_intent(self.scope,call)
        record=self.receipt_file(ready)
        self.assertEqual(record["status"],"dispatching")
        self.assertEqual(record["tool_use_id"],"call-in-notification-turn")
        self.assertEqual(record["binding"],self.scope["binding"],"the dispatch is not bound to the turn that sent it")
        self.assertEqual(record["rebound"]["from_turn"],"turn-a")
        # The same checks prepare's own rebind makes still refuse: another provider session, a Stop.
        other=self.call("prepare",{**self.args,"request_id":"second","brief":"A second, separate part."})
        self.scope["binding"]=self.bind_seat(None,"turn-3",audience="ceo",session="the-next-session",revision=2)
        self.scope_path.write_text(json.dumps(self.scope))
        with self.assertRaisesRegex(ValueError,"earlier provider session"):
            self.app.dispatch_intent(self.scope,{"session_id":"the-next-session","tool_use_id":"x","tool_input":dict(other["agent_call"])})

    def test_p1a_a_stopped_assignment_is_never_dispatched_from_a_later_turn(self):
        ready=self.call("prepare",self.args)
        self.next_turn(2)
        identity=json.dumps(["depot","thread-a"],separators=(",", ":"))
        root=self.root/"engine-state/assignments"/hashlib.sha256(identity.encode()).hexdigest();root.mkdir(parents=True)
        (root/"stopped.json").write_text(json.dumps({"schema":1,"entity_id":"depot","thread_id":"thread-a","obligation_id":"fixture-task","user_stop_requested_at_ms":1}))
        with self.assertRaisesRegex(ValueError,"user stopped"):
            self.app.dispatch_intent(self.scope,{"session_id":self.session,"tool_use_id":"y","tool_input":dict(ready["agent_call"])})
        self.assertEqual(self.receipt_file(ready)["status"],"prepared")

    def test_p1a_an_assignment_closed_in_the_turn_that_prepared_its_work_never_dispatches_it(self):
        """Second review of 6e9a03c3, finding 1: the open-assignment check ran only for a receipt
        rebound from an earlier turn, so a job superseded through the checkpoint tool in the SAME
        turn was dispatched ("SUPERSEDED_SAME_TURN: assignment=superseded; receipt=dispatching").
        On 6e9a03c3 the first assertRaises fails: nothing is raised."""
        ready=self.call("prepare",self.args)
        accepted=self.app.ecs(self.scope,{"protocol":1,"command":"checkpoint","binding":self.scope["binding"],
            "request_id":"replace-request","checkpoint":{"statements":[
                {"verb":"commitment","fields":{"id":"replacement","title":"The revised job"}},
                {"verb":"supersede","fields":{"id":"fixture-task","replacement":"replacement",
                    "evidence":"The user replaced the original request with this revised job."}}]}})
        self.assertTrue(accepted["accepted"],accepted)
        call={"session_id":self.session,"tool_use_id":"superseded-job-call","tool_input":dict(ready["agent_call"])}
        with self.assertRaisesRegex(ValueError,"its assignment fixture-task is superseded, not open"):
            self.app.dispatch_intent(self.scope,{**call,"tool_input":dict(call["tool_input"])})
        with self.assertRaisesRegex(ValueError,"is superseded, not open"):
            self.app.dispatch_intent(self.scope,{**call,"tool_input":dict(call["tool_input"])},inspect_only=True)
        record=self.receipt_file(ready)
        self.assertEqual(record["status"],"prepared","obsolete work was marked dispatching")
        self.assertFalse(record.get("tool_use_id"))

    def test_p1a_a_reused_work_seat_never_dispatches_another_assignments_receipt(self):
        """Second review of 6e9a03c3, finding 3 (follow-up): a rebind compared company, thread and
        provider session but never the assignment the work seat carries, so a lease reused for a
        second assignment dispatched the first one's receipt ("OTHER_JOB: scope_job=second-job;
        receipt_job=fixture-task; receipt=dispatching"). On 6e9a03c3 nothing is raised."""
        self.app.ecs(self.scope,{"protocol":1,"command":"checkpoint","binding":self.scope["binding"],
            "request_id":"open-second-job","checkpoint":{"statements":[
                {"verb":"commitment","fields":{"id":"second-job","title":"Other work"}}]}})
        self.scope["seat"]="work-seat:reused"
        self.scope["binding"]=self.bind_seat(self.scope["seat"],"fixture-task",session=self.session)
        self.scope_path.write_text(json.dumps(self.scope))
        ready=self.call("prepare",self.args)
        self.scope["binding"]=self.bind_seat(self.scope["seat"],"second-job",session=self.session,revision=1)
        self.scope_path.write_text(json.dumps(self.scope))
        with self.assertRaisesRegex(ValueError,"prepared for assignment fixture-task, and this work carries assignment second-job"):
            self.app.dispatch_intent(self.scope,{"session_id":self.session,"tool_use_id":"other-job-call",
                                                 "tool_input":dict(ready["agent_call"])})
        self.assertEqual(self.receipt_file(ready)["status"],"prepared")

    def test_p1a_a_notice_bound_while_prepare_runs_never_fails_that_prepare(self):
        """Second review of 6e9a03c3, finding 2: the host bound Stu's seat for his next notice while
        a prepare was creating its workspace, and that prepare's final projection was refused with
        "stale app binding" and its receipt marked unknown. The host now binds a queued input when
        its turn starts (native.rs a_notice_queued_while_stu_is_in_a_turn_keeps_the_running_turns_binding);
        this is the app's half, for a binding that moves in that window anyway. On 6e9a03c3 the
        prepare raises "stale app binding"."""
        seat="stu-thread:thread-a"
        self.scope.update(seat=seat,background_work_allowed=True)
        self.scope["binding"]=self.bind_seat(seat,"peer:1",audience="rich",session=self.session)
        self.scope_path.write_text(json.dumps(self.scope))
        original=self.app.run
        def notice_bound_meanwhile(*args,**kwargs):
            result=original(*args,**kwargs)
            self.scope["binding"]=self.bind_seat(seat,"peer:2",audience="rich",session=self.session,revision=1)
            self.scope_path.write_text(json.dumps(self.scope))
            return result
        with patch.object(self.app,"run",notice_bound_meanwhile):
            ready=self.call("prepare",self.args)
        self.assertEqual(ready["status"],"prepared")
        record=self.receipt_file(ready)
        self.assertEqual(record["binding"],self.scope["binding"],"the receipt kept the binding ECS refuses")
        self.assertEqual(record["rebound"]["from_turn"],"peer:1")
        self.assertEqual(record["rebound"]["by"],"prepare")
        self.app.dispatch_intent(self.scope,{"session_id":self.session,"tool_use_id":"after-notice",
                                             "tool_input":dict(ready["agent_call"])})
        self.assertEqual(self.receipt_file(ready)["status"],"dispatching")
        # Another provider session is never adopted: that prepare still fails, as before.
        other={**self.args,"request_id":"second","brief":"A second, separate part."}
        def other_session_meanwhile(*args,**kwargs):
            result=original(*args,**kwargs)
            self.scope["binding"]=self.bind_seat(seat,"peer:3",audience="rich",session="the-next-session",revision=2)
            self.scope_path.write_text(json.dumps(self.scope))
            return result
        with patch.object(self.app,"run",other_session_meanwhile):
            with self.assertRaises(Exception):
                self.call("prepare",other)

    def test_p1a_a_dispatch_refused_in_a_notification_turn_stays_retryable(self):
        """Done-when 2 (2026-10-28 18:27Z, 2026-10-29 08:05Z). A dispatch is refused in a
        notification turn whose grant closed while Pierce reviewed it. Pierce's findings are its
        cause and are recorded as such (on main the closed grant raised "work tools require a
        current visible app turn" in their place and nothing was recorded); the closed grant
        refuses the call with its own cause and marks nothing; and the same request, as sent, is
        dispatched in the next turn (on main: refused as stale or prepared in an earlier turn)."""
        ready=self.call("prepare",self.args)
        self.next_turn(2)
        self.close_grant("not-started")
        call={"session_id":self.session,"tool_use_id":"call-refused","tool_input":dict(ready["agent_call"])}
        self.app.dispatch_intent(self.scope,{**call,"tool_input":dict(call["tool_input"])},review_refused=True)
        record=self.receipt_file(ready)
        self.assertEqual(record["status"],"prepared","a refused dispatch marked the payload attempted")
        self.assertTrue(record.get("pierce_refused"))
        self.assertFalse(record.get("tool_use_id"))
        with self.assertRaisesRegex(ValueError,"has not started yet"):
            self.app.dispatch_intent(self.scope,{**call,"tool_input":dict(call["tool_input"])})
        record=self.receipt_file(ready)
        self.assertEqual(record["status"],"prepared")
        self.assertFalse(record.get("tool_use_id"),"a refused dispatch was recorded as an attempt")
        # The next turn: the same request, sent again unchanged.
        self.open_grant();self.next_turn(3)
        self.app.dispatch_intent(self.scope,{**call,"tool_use_id":"call-next-turn","tool_input":dict(call["tool_input"])})
        record=self.receipt_file(ready)
        self.assertEqual(record["status"],"dispatching")
        self.assertEqual(record["binding"]["turn_id"],"turn-3")
        self.assertNotIn("pierce_refused",record)

    def test_p1a_a_closed_grant_refusal_names_which_work_who_closed_it_and_when(self):
        """Done-when 4, the closed grant: which work, closed by whom, when."""
        for by,words in (("stop","a Stop"),("assignment-end","the end of the assignment"),
                         ("not-started","has not started yet"),("crash-recovery","quit unexpectedly")):
            self.close_grant(by)
            with self.assertRaises(ValueError) as refused:
                self.call("prepare",self.args)
            said=str(refused.exception)
            self.assertTrue(said.startswith("work tools require a current visible app turn. Cause: "),said)
            self.assertIn("thread thread-a, turn turn-a",said)
            self.assertIn(words,said)
            self.assertIn("at 2026-10-29T08:05:00Z",said)
        self.scope.pop("closed");self.scope_path.write_text(json.dumps(self.scope))
        with self.assertRaisesRegex(ValueError,"no reason for closing it was recorded"):
            self.call("prepare",self.args)
        self.assertFalse((self.root/"engine-state/target-worktrees").exists())

    def test_p1a_the_hook_refusal_of_a_closed_turn_names_its_cause(self):
        hook=self.app.load("app_engine_hook_p1a",ENGINE/"scripts/app-engine-hook.py")
        self.close_grant("stop")
        with patch.dict(os.environ,{"RICHOS_APP_SCOPE":str(self.scope_path)}):
            with self.assertRaises(ValueError) as refused:
                hook.handle({"hook_event_name":"PreToolUse","tool_name":"Bash","session_id":self.session,
                             "tool_input":{"command":"true"}})
        said=str(refused.exception)
        self.assertIn("New actions are unavailable. Cause: the work of thread thread-a, turn turn-a",said)
        self.assertIn("closed by a Stop",said)
        self.assertIn("2026-10-29T08:05:00Z",said)

    def test_p1a_a_prepare_collision_names_the_receipt_it_collides_with(self):
        """Done-when 4, prepare (2026-10-28, n78-ray-rewalk-5 and n78-zach-gate-fix-2: refused with
        no receipt named, and cleared only when the title was changed)."""
        first=self.call("prepare",self.args)
        with self.assertRaises(ValueError) as refused:
            self.call("prepare",{**self.args,"request_id":"fresh-id"})
        said=str(refused.exception)
        self.assertIn("receipt %s (request prepare-one, status prepared, prepared in turn turn-a)"%first["name"],said)
        with self.assertRaises(ValueError) as reused:
            self.call("prepare",{**self.args,"brief":"A different brief under the same request_id."})
        said=str(reused.exception)
        self.assertIn("request_id was already used for different work: prepare-one is receipt %s"%first["name"],said)
        self.assertIn("prepared with another brief",said)

    def test_p1a_a_review_of_a_handover_whose_proof_run_failed_says_so(self):
        """Done-when 4, the review of an incomplete handover (2026-10-28 15:22Z: refused three
        times with "I could not give this work its own separate copy of your project" while the
        handover's own report said 54 planned, 41 passed, 12 failed)."""
        worker=self.call("prepare",self.args)
        target=self.start_fixture_worker(worker,"handover-worker")
        (target/"result.txt").write_text("FICTIONAL")
        self.app.git(target,"add","result.txt");self.app.git(target,"commit","-qm","Fictional result")
        commit=self.app.git(target,"rev-parse","HEAD")
        self.finish_fixture_worker("handover-worker")
        key=self.app.W.named_key(self.session,worker["name"])
        def report(head):
            with self.app.W.Lock():
                record=self.app.W.load_agent(key)
                for w in record["workspaces"]:
                    if w.get("kind")=="cc":
                        w["proof_report"]={"run":"/fixture/proof-runs/run-1","head":head,"planned":54,
                            "outcomes":{"passed":41,"failed":12,"not-run":1},
                            "unresolved":[{"check":"gates/check-%d"%n,"result":"failed","why":None} for n in range(12)]
                                         +[{"check":"gates/vm","result":"not-run","why":"no guest slot"}],
                            "line":"54 planned, 41 passed; NOT complete: ...","on":"handed-in"}
                self.app.W.save_agent(record)
        review={**self.args,"role":"reviewer","review_of":worker["id"],"request_id":"review-1",
                "title":"Review the result","brief":"Review result.txt; change nothing."}
        report(commit)
        with self.assertRaises(ValueError) as refused:
            self.call("prepare",review)
        said=str(refused.exception)
        self.assertTrue(said.startswith("this handover's proof run is not complete: 12 failed"),said)
        self.assertIn("gates/check-0",said);self.assertIn("and 2 more",said)
        self.assertIn("continue_of %s"%worker["id"],said)
        self.assertNotIn("separate copy",said)
        self.assertEqual([r["id"] for r in self.records()],[worker["id"]],"a refused review left a receipt")
        # A report of another commit is not this handover's: the review is prepared as before.
        report("0"*40)
        self.assertEqual(self.call("prepare",{**review,"request_id":"review-2"})["status"],"prepared")

    def test_a_prepare_from_an_ended_session_cleans_up_when_it_is_asked_again(self):
        ready=self.call("prepare",self.args)
        branch=self.registered_branch(ready)
        self.scope["binding"]=self.bind_seat(None,"turn-2",audience="ceo",session="the-next-session",revision=1)
        self.scope_path.write_text(json.dumps(self.scope))
        again=self.call("prepare",self.args)
        self.assertNotIn("agent_call",again)
        self.assertEqual(again["status"],"blocked")
        self.assertIn("earlier provider session",again["settled"]["reason"])
        self.assertFalse(self.target_of(ready).exists())
        self.assertFalse(self.branch_exists(branch))

    def test_the_settle_verb_settles_a_same_turn_replacement_and_never_a_run_that_started(self):
        placeholder=self.call("prepare",{**self.args,"request_id":"placeholder","brief":"A placeholder brief."})
        branch=self.registered_branch(placeholder)
        worker=self.call("prepare",self.args)
        self.assertEqual(self.receipt_of(placeholder)["status"],"prepared",
                         "a same-turn preparation was taken for a replaced one")
        with self.assertRaisesRegex(ValueError,"say why"):
            self.call("settle",{"request_id":"placeholder","reason":"no"})
        with self.assertRaisesRegex(ValueError,"no receipt"):
            self.call("settle",{"request_id":"nothing-by-this-name","reason":"Replaced by the real brief."})
        result=self.call("settle",{"request_id":"placeholder","reason":"Replaced by the real brief."})
        self.assertEqual(result["status"],"blocked")
        self.assertIn("Replaced by the real brief.",result["settled"]["reason"])
        self.assertEqual(result["settled"]["withdrawn"],[str(self.target_of(placeholder))])
        self.assertFalse(self.target_of(placeholder).exists())
        self.assertFalse(self.branch_exists(branch))
        self.assertNotIn("workspace_problem",self.receipt_of(placeholder))
        self.assertEqual(self.call("settle",{"request_id":"placeholder","reason":"Asked a second time."})["settled"],
                         result["settled"])
        with self.assertRaisesRegex(ValueError,"exactly one"):
            self.call("settle",{"reason":"Neither one is named here."})
        self.start_fixture_worker(worker,"settle-control")
        with self.assertRaisesRegex(ValueError,"run started"):
            self.call("settle",{"request_id":"prepare-one","reason":"It must not be settled here."})
        self.assertEqual(self.receipt_of(worker)["status"],"running")

    def test_a_brief_revised_after_pierce_refused_it_completes(self):
        """Pierce refuses a dispatch and says to revise the assignment and retry. The revised
        brief is a new prepare for the same duty: it replaces the refused draft, and once the
        revised work is reviewed and integrated the assignment completes with no settle step
        (review rv-20261119T072050Z-df80aa4c-0832: on df80aa4c the draft stayed `prepared` and
        `complete` refused with "unresolved execution")."""
        draft=self.call("prepare",{**self.args,"request_id":"draft-1",
            "brief":"Create result.txt with a stale value in the assigned target worktree. Commit only that file."})
        branch=self.registered_branch(draft)
        self.app.dispatch_intent(self.scope,{"session_id":self.session,"tool_use_id":"call-draft-1",
                                             "tool_input":draft["agent_call"]},review_refused=True)
        self.assertTrue(self.record_of(draft)["pierce_refused"])
        args=self.reviewed_pair("revised", revises=draft["id"])
        record=self.receipt_of(draft)
        self.assertEqual(record["status"],"blocked","the refused draft is still dispatchable after its revision")
        self.assertIn("superseded by request prepare-revised",record["settled"]["reason"])
        self.assertFalse(self.target_of(draft).exists())
        self.assertFalse(self.branch_exists(branch))
        self.assertTrue(self.call("integrate",args)["work_integrated"])
        done=self.call("complete",{"obligation_id":"fixture-task","worker_ids":[args["worker_id"]]})
        self.assertTrue(done["obligation_closed"])

    def test_an_independent_job_never_replaces_a_draft_pierce_refused(self):
        """Only the draft's own revision replaces it (review rv-20261119T083123Z-9738b7dd-dddf):
        an independent job of the same assignment leaves it retryable, and completion names it."""
        draft=self.call("prepare",{**self.args,"request_id":"auth","title":"Implement authentication",
                                   "brief":"Create auth.txt with FICTIONAL in the assigned target worktree. Commit only that file."})
        self.app.dispatch_intent(self.scope,{"session_id":self.session,"tool_use_id":"call-auth",
                                             "tool_input":draft["agent_call"]},review_refused=True)
        args=self.reviewed_pair("billing")
        self.assertEqual(self.receipt_of(draft)["status"],"prepared")
        self.assertNotIn("settled",self.receipt_of(draft))
        self.assertTrue(self.call("integrate",args)["work_integrated"])
        with self.assertRaisesRegex(ValueError,"unresolved execution.*receipt %s \\(request auth, status prepared\\)"
                                    % re.escape(draft["name"])):
            self.call("complete",{"obligation_id":"fixture-task","worker_ids":[args["worker_id"]]})

    def refused_draft(self, brief=None):
        draft = self.call("prepare", {**self.args, "brief": brief or self.args["brief"]})
        self.app.dispatch_intent(self.scope, {"session_id": self.session, "tool_use_id": "draft-call",
                                             "tool_input": draft["agent_call"]}, review_refused=True)
        self.assertTrue(self.record_of(draft)["pierce_refused"])
        return draft

    def assert_draft_preserved(self, draft, target, branch):
        record = self.record_of(draft)
        self.assertEqual(record["status"], "prepared")
        self.assertNotIn("settled", record)
        self.assertTrue(target.is_dir())
        self.assertTrue(self.branch_exists(branch))

    def test_an_independent_job_with_the_same_title_keeps_the_refused_draft(self):
        draft = self.refused_draft("Write the required first.txt report.")
        target, branch = self.target_of(draft), self.registered_branch(draft)
        self.args["brief"] = "Write the required second.txt report."
        args = self.reviewed_pair("second-report", file="second.txt")
        self.assertTrue(self.call("integrate", args)["work_integrated"])
        self.assertTrue((self.repo / "second.txt").is_file())
        with self.assertRaisesRegex(ValueError, "unresolved execution.*prepare-one"):
            self.call("complete", {"obligation_id": "fixture-task", "worker_ids": [args["worker_id"]]})
        self.assert_draft_preserved(draft, target, branch)

    def test_resubmitting_an_identical_refused_draft_needs_the_existing_receipt(self):
        draft = self.refused_draft()
        target, branch = self.target_of(draft), self.registered_branch(draft)
        with self.assertRaisesRegex(ValueError, "already has unresolved work"):
            self.call("prepare", {**self.args, "request_id": "duplicate"})
        with self.assertRaisesRegex(ValueError, "change the brief"):
            self.call("prepare", {**self.args, "request_id": "duplicate-revision", "revises": draft["id"]})
        self.assert_draft_preserved(draft, target, branch)
        self.assertEqual(len(self.records()), 1)
        self.assertEqual(self.call("prepare", self.args)["agent_call"], draft["agent_call"])

    def test_an_invalid_continuation_keeps_the_refused_draft(self):
        draft = self.refused_draft()
        target, branch = self.target_of(draft), self.registered_branch(draft)
        followup = {**self.args, "request_id": "invalid-followup", "continue_of": draft["id"],
                    "brief": "Continue the work from its saved commit."}
        with self.assertRaisesRegex(ValueError, "previous execution must be settled"):
            self.call("prepare", followup)
        self.assert_draft_preserved(draft, target, branch)
        with self.assertRaisesRegex(ValueError, "same duty"):
            self.call("prepare", {**followup, "revises": draft["id"]})
        self.assert_draft_preserved(draft, target, branch)
        self.assertEqual(len(self.records()), 1)

    def test_a_revised_brief_must_prepare_successfully_before_withdrawing_the_draft(self):
        draft = self.refused_draft()
        target, branch = self.target_of(draft), self.registered_branch(draft)
        revised = {**self.args, "request_id": "invalid-revision", "revises": draft["id"],
                   "brief": "Write result.txt with the corrected value."}
        with patch.object(self.app, "run", side_effect=TimeoutError("fixture spawn interrupted")):
            with self.assertRaisesRegex(TimeoutError, "fixture spawn interrupted"):
                self.call("prepare", revised)
        self.assert_draft_preserved(draft, target, branch)

    def test_dispatching_the_original_while_a_revision_prepares_preserves_the_original(self):
        draft = self.refused_draft()
        target, branch = self.target_of(draft), self.registered_branch(draft)
        run = self.app.run

        def dispatch_then_prepare(command, **kwargs):
            self.app.dispatch_intent(self.scope, {"session_id": self.session, "tool_use_id": "retry-original",
                                                 "tool_input": draft["agent_call"]})
            return run(command, **kwargs)

        revised = {**self.args, "request_id": "racing-revision", "revises": draft["id"],
                   "brief": "Write result.txt with the corrected value."}
        with patch.object(self.app, "run", side_effect=dispatch_then_prepare):
            with self.assertRaisesRegex(ValueError, "draft.*changed while preparing"):
                self.call("prepare", revised)
        record = self.record_of(draft)
        self.assertEqual(record["status"], "dispatching")
        self.assertNotIn("settled", record)
        self.assertTrue(target.is_dir())
        self.assertTrue(self.branch_exists(branch))
        replacement = self.call("prepare", revised)
        self.assertEqual(replacement["status"], "blocked")
        self.assertNotIn("agent_call", replacement)

    def test_completion_never_settles_a_dispatchable_parallel_worker(self):
        """Completion keeps work retryable after a refusal and a turn change."""
        args=self.reviewed_pair("landed")
        self.assertTrue(self.call("integrate",args)["work_integrated"])
        parallel=self.call("prepare",{**self.args,"request_id":"parallel","title":"Create the second result",
                                      "brief":"Create second.txt with FICTIONAL in the assigned target worktree. Commit only that file."})
        branch=self.registered_branch(parallel)
        call={"session_id":self.session,"tool_use_id":"parallel-call","tool_input":parallel["agent_call"]}
        for turn in (1,2):
            if turn==2:
                self.app.dispatch_intent(self.scope,dict(call),review_refused=True)
                self.next_turn(2)
            self.app.dispatch_intent(self.scope,dict(call),inspect_only=True)
            with self.assertRaisesRegex(ValueError,"unresolved execution"):
                self.call("complete",{"obligation_id":"fixture-task","worker_ids":[args["worker_id"]]})
            self.assertEqual(self.receipt_of(parallel)["status"],"prepared")
            self.assertNotIn("settled",self.receipt_of(parallel))
            self.assertTrue(self.target_of(parallel).is_dir())
            self.assertTrue(self.branch_exists(branch))
        self.assertTrue(self.record_of(parallel)["pierce_refused"])
        # Only an explicit withdrawal proves this still-dispatchable work is unwanted.
        self.call("settle",{"request_id":"parallel","reason":"The user withdrew the second result."})
        self.assertTrue(self.call("complete",{"obligation_id":"fixture-task",
                                             "worker_ids":[args["worker_id"]]})["obligation_closed"])
        self.assertFalse(self.target_of(parallel).exists())
        self.assertFalse(self.branch_exists(branch))

    def test_later_turn_preparation_preserves_a_dispatchable_parallel_worker(self):
        first=self.call("prepare",self.args)
        branch=self.registered_branch(first)
        self.next_turn(2)
        self.call("prepare",{**self.args,"request_id":"parallel-later","brief":"Implement another independent result."})
        self.assertNotIn("settled",self.record_of(first))
        self.assertTrue(self.target_of(first).is_dir())
        self.assertTrue(self.branch_exists(branch))
        self.app.dispatch_intent(self.scope,{"session_id":self.session,"tool_use_id":"first-next-turn",
                                            "tool_input":first["agent_call"]},inspect_only=True)

    def test_a_stray_fixture_record_is_moved_out_of_the_registry_and_a_record_that_may_own_work_is_not(self):
        """2026-10-28: record-canary.test.sh wrote agents/wait-regression.json into the live
        registry; it switched the orphan sweep off and nothing in the app could remove it."""
        agents=Path(self.app.W.state_dir())/"agents";agents.mkdir(parents=True,exist_ok=True)
        stray=agents/"wait-regression.json"
        stray.write_text(json.dumps({"key":"wait-regression","name":"lead-fixture","session_id":"fixture",
            "waiting":{"kind":"started","on":"its merge check is running","end":"at:2099-01-01T00:00:00Z"}}))
        lost=agents/(self.app.W.named_key(self.session,"mark-sonnet-high-lostlist")+".json")
        lost.write_text(json.dumps({"key":self.app.W.named_key(self.session,"mark-sonnet-high-lostlist"),"name":"mark-sonnet-high-lostlist"}))
        garbled=agents/"garbled.json";garbled.write_text("{not json")
        self.assertEqual(len(self.app.W.damaged_records(include_done=False)),3)
        with self.assertRaisesRegex(ValueError,"may own a workspace"):
            self.call("settle",{"registry_record":lost.name,"reason":"It is not a fixture."})
        with self.assertRaisesRegex(ValueError,"may own a workspace"):
            self.call("settle",{"registry_record":"garbled","reason":"It cannot be read at all."})
        with self.assertRaisesRegex(ValueError,"reports no unreadable record"):
            self.call("settle",{"registry_record":"nothing-here","reason":"There is no such record."})
        result=self.call("settle",{"registry_record":"wait-regression.json","reason":"A test fixture written into the live registry."})
        self.assertFalse(stray.exists())
        self.assertEqual(json.loads(Path(result["kept_at"]).read_text())["name"],"lead-fixture")
        self.assertTrue(lost.exists());self.assertTrue(garbled.exists())
        self.assertEqual(sorted(Path(p).name for p,_ in self.app.W.damaged_records(include_done=False)),
                         sorted([lost.name,"garbled.json"]))

    def test_v2_01_a_session_ending_never_turns_an_unused_preparation_into_a_final_worker(self):
        """Hunt part 4 v2, V2-01: `refresh` marked an unknown, never-dispatched
        preparation `interrupted` when its provider session ended; that status
        survives a resume, skipped settlement, and completion then demanded the
        receipt as a final worker with integration evidence for work it never
        did. Only a dispatched worker is interrupted by a session ending."""
        real = self.app.run
        def created_then_uncertain(command, **kw):
            real(command, **kw)
            raise TimeoutError("fixture interruption after workspace creation")
        with patch.object(self.app, "run", side_effect=created_then_uncertain):
            with self.assertRaises(TimeoutError): self.call("prepare", self.args)
        old = self.records()[0]
        self.assertEqual(old["status"], "unknown")
        self.app.W.record_session_end(self.session, "fixture provider session ended")
        old = self.records()[0]
        self.assertNotEqual(old["status"], "interrupted", "a receipt that never dispatched was interrupted")
        self.assertFalse(old.get("tool_use_id") or old.get("agent_id"))
        self.app.W.record_session_start(self.session, str(self.coord), source="resume")
        pair = self.reviewed_pair("after-session-ending")
        self.assertTrue(self.call("integrate", pair)["work_integrated"])
        done = self.call("complete", {"obligation_id":"fixture-task", "worker_ids":[pair["worker_id"]]})
        self.assertTrue(done["obligation_closed"])
        settled = [r for r in self.records() if r["id"] == old["id"]][0]
        self.assertEqual(settled["status"], "blocked")

    def test_v2_01_a_receipt_an_older_build_marked_interrupted_is_settled_too(self):
        """The same receipt as stored before this fix: `interrupted` with no
        dispatch evidence. It is read back as `unknown`, so the replacement
        settles it instead of refusing or counting it."""
        real = self.app.run
        def created_then_uncertain(command, **kw):
            real(command, **kw)
            raise TimeoutError("fixture interruption after workspace creation")
        with patch.object(self.app, "run", side_effect=created_then_uncertain):
            with self.assertRaises(TimeoutError): self.call("prepare", self.args)
        old = self.records()[0]
        path = self.app.folder(self.scope) / (old["id"] + ".json")
        stored = json.loads(path.read_text())
        stored.update(status="interrupted", interruption="the owning provider process ended without an "
                                                         "observed worker result")
        path.write_text(json.dumps(stored))
        pair = self.reviewed_pair("after-legacy-interruption")
        self.assertTrue(self.call("integrate", pair)["work_integrated"])
        done = self.call("complete", {"obligation_id":"fixture-task", "worker_ids":[pair["worker_id"]]})
        self.assertTrue(done["obligation_closed"])

    def test_resumed_session_retires_disposed_execution_before_completing_replacement(self):
        worker=self.call("prepare",self.args)
        event={"session_id":self.session,"tool_use_id":"pre-update-call","tool_input":worker["agent_call"]}
        self.app.dispatch_intent(self.scope,event)
        self.app.W.register_spawn(event,str(self.coord))
        self.app.W.bind_agent(self.session,event["tool_use_id"],"pre-update-agent",str(self.coord))
        key=self.app.W.named_key(self.session,worker["name"])
        target=Path(self.app.target_workspace(self.app.read_record(self.app.folder(self.scope),worker["id"]))["path"])
        self.app.W.record_session_end(self.session,"fixture app update")
        self.assertTrue(self.app.W.land(key,"fixture-cleanup",auto=True)["landed"])
        self.assertFalse(target.exists())
        self.assertFalse(Path(self.app.W.agent_path(key)).exists())
        self.assertTrue(Path(self.app.W.done_path(key)).exists())
        self.assertIsNone(self.app.W.load_agent(key).get("end"))
        self.app.W.record_session_start(self.session,str(self.coord),source="resume")
        self.assertEqual(self.app.W.session_state(self.session)[0],"running")
        record=self.records()[0]
        self.assertEqual(record["status"],"interrupted","resuming Stu resurrected a canonically retired worker")
        work=self.app.ecs(self.scope,{"protocol":1,"command":"inspect","binding":self.scope["binding"],
            "query":{"section":"work","include_closed":True}})["records"]
        self.assertEqual(work[0]["status"],"cancelled")
        pair=self.reviewed_pair("after-app-update")
        self.assertTrue(self.call("integrate",pair)["work_integrated"])
        done=self.call("complete",{"obligation_id":"fixture-task","worker_ids":[pair["worker_id"]]})
        self.assertTrue(done["obligation_closed"])

    def test_cleanup_intent_does_not_retire_an_unresolved_execution(self):
        worker=self.call("prepare",self.args)
        event={"session_id":self.session,"tool_use_id":"still-unresolved","tool_input":worker["agent_call"]}
        self.app.dispatch_intent(self.scope,event)
        self.app.W.register_spawn(event,str(self.coord))
        key=self.app.W.named_key(self.session,worker["name"])
        with self.app.W.Lock():
            canonical=self.app.W.load_agent(key)
            canonical["disposition"]={"kind":"landed","auto":True}
            self.app.W.save_agent(canonical)
        with self.assertRaisesRegex(ValueError,"unresolved execution"):
            self.app.completion_evidence(self.scope,"fixture-task",[])
        self.assertTrue(Path(self.app.W.agent_path(key)).exists())
        self.assertFalse(Path(self.app.W.done_path(key)).exists())

    def test_a_worker_the_registry_landed_completes_its_assignment(self):
        """Row 3, part B (2026-10-31: Newt and round 45). The registry landed a worker's
        workspace on its own; the receipt had no integrate of its own, so `complete` refused
        "finish the assignment's pending workspace cleanup" forever. (a) A worker that ends
        with nothing; (b) one whose commit reached the target through another merge."""
        for tag,commit in (("empty",False),("merged",True)):
            spec={**self.args,"request_id":"prepare-"+tag,"obligation_id":"task-"+tag}
            self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"checkpoint","binding":self.scope["binding"],
                "request_id":"accept-"+tag,"checkpoint":{"statements":[{"verb":"commitment","fields":{"id":"task-"+tag,"title":"Task "+tag}}]}})
            worker=self.call("prepare",spec)
            target=self.start_fixture_worker(worker,tag+"-worker")
            tips=[]
            if commit:
                (target/"result.txt").write_text("FICTIONAL")
                self.app.git(target,"add","result.txt")
                self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Fictional result")
                tips.append(self.app.git(target,"rev-parse","HEAD"))
                self.app.git(self.repo,"merge","--no-ff","-qm","Fixture merge of the result",tips[0])
            self.finish_fixture_worker(tag+"-worker")
            key=self.app.W.named_key(self.session,worker["name"])
            self.assertTrue(self.app.W.land(key,self.session,auto=True)["landed"])
            self.assertTrue(Path(self.app.W.done_path(key)).exists())
            done=self.call("complete",{"obligation_id":"task-"+tag,"worker_ids":[worker["id"]]})
            self.assertTrue(done["obligation_closed"],tag)
            self.assertTrue(done["evidence"][0].startswith("landed-by-registry:"+key+":"),done["evidence"])
            for tip in tips:
                self.assertIn(tip,done["evidence"][0])

    def test_settle_superseded_by_closes_a_started_runs_rewritten_work(self):
        """Row 3, part A through the app (Echo A, 2026-10-30): a continuation reworded its
        predecessor's WIP tip and was integrated; the predecessor's branch is in no branch, so
        integrate's cleanup left cleanup_pending and complete refused. The continuation's
        record predates the observed `start`, so one settle with superseded_by closes it."""
        worker=self.call("prepare",self.args)
        target=self.start_fixture_worker(worker,"wip-worker")
        (target/"result.txt").write_text("FICTIONAL")
        self.app.git(target,"add","result.txt")
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","WIP")
        wip=self.app.git(target,"rev-parse","HEAD");self.finish_fixture_worker("wip-worker")
        revised=self.call("prepare",{**self.args,"request_id":"revise-result","continue_of":worker["id"]})
        revised_target=self.start_fixture_worker(revised,"reword-worker")
        key=self.app.W.named_key(self.session,revised["name"])
        with self.app.W.Lock():                    # a record from before the registry observed `start`
            canonical=self.app.W.load_agent(key)
            for w in canonical["workspaces"]: w.pop("start",None)
            self.app.W.save_agent(canonical)
        self.app.git(revised_target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-q","--amend","-m","Fictional result")
        reworded=self.app.git(revised_target,"rev-parse","HEAD");self.finish_fixture_worker("reword-worker")
        review=self.call("prepare",{**self.args,"request_id":"final-review","role":"reviewer","review_of":revised["id"],"title":"Review result","brief":"Verify the requirement."})
        self.start_fixture_worker(review,"accept-reviewer")
        self.finish_fixture_worker("accept-reviewer","RICHOS_REVIEW "+json.dumps({"commit":reworded,"verdict":"passed","checks":["result is FICTIONAL"]}))
        result=self.call("integrate",{"worker_id":revised["id"],"reviewer_id":review["id"]})
        self.assertTrue(result["work_integrated"])
        self.assertNotEqual(result["cleanup_pending"],[],"the fixture did not reproduce the stale cleanup")
        args={"obligation_id":"fixture-task","worker_ids":[revised["id"]]}
        with self.assertRaisesRegex(ValueError,"cleanup"):self.call("complete",args)
        with self.assertRaisesRegex(self.app.W.SpecError,"touches none|is not in"):
            self.call("settle",{"request_id":"prepare-one","superseded_by":wip,"reason":"Redone by its continuation."})

        settled=self.call("settle",{"request_id":"prepare-one","superseded_by":reworded,"reason":"Reworded and integrated by its continuation."})

        self.assertNotIn("land_pending",settled)
        self.assertEqual(settled["landed"],revised["name"])
        self.assertFalse(self.app.is_ancestor(self.repo,wip,"refs/heads/main"))
        self.assertTrue(Path(self.app.W.done_path(key)).exists())
        self.assertTrue(self.call("complete",args)["obligation_closed"])

    def test_v2_01_a_dispatched_worker_is_still_interrupted_by_its_session_ending(self):
        """The twin: a receipt with dispatch evidence keeps the interruption. The evidence is
        the app's own admission of the Agent call, then the guard's registration; a
        registration alone is what a REFUSED call leaves (2026-10-28), so it is not used here."""
        prepared = self.call("prepare", self.args)
        call = {"session_id": self.session, "tool_use_id": "observed-spawn", "tool_input": prepared["agent_call"]}
        self.app.dispatch_intent(self.scope, call)
        self.app.W.register_spawn(call, str(self.coord))
        self.app.W.record_session_end(self.session, "fixture provider session ended")
        rec = [r for r in self.records() if r["id"] == prepared["id"]][0]
        self.assertEqual(rec["status"], "interrupted")

    def test_build_spawn_command_one_repository_is_byte_identical_to_todays_command(self):
        # POSITIVE CONTROL: the exact list `prepare()` built before this
        # function existed, for one repository. Any change to this function
        # that touches the single-repository path must fail here first.
        # `--audience app` joined it on 2026-09-18: everything reached from
        # here is the APP's dispatch, so it is judged by the user-work guards
        # and never by the development session's (Rich's ruling, CEO §57).
        # Slice 2 of the proto-teammate shelf plan: the type is the named teammate and the model
        # its own, where both were the fixed generic worker on sonnet.
        name,brief_path,title="mark-sonnet-high-abc123456789",Path("/x/y.brief"),"Some title"
        got=self.app.build_spawn_command([("/some/repo","/dest/path")],name,"mark","sonnet",brief_path,title,
            integration="main",base=None)
        want=[sys.executable,str(self.app.ENGINE/"scripts/lib/spawn.py"),name,"--repo","/some/repo",
            "--type","richos-app-engine:mark","--model","sonnet","--brief",str(brief_path),
            "--description",title,"--audience","app","--dir","/dest/path","--json","--integration","main"]
        self.assertEqual(got,want)

    def test_build_spawn_command_two_repositories_emits_two_repo_and_scoped_values(self):
        name,brief_path,title="frank-opus-high-def456789012","/x/y.brief","Some title"
        got=self.app.build_spawn_command(
            [("/repoA","/destA"),("/repoB","/destB")],name,"frank","opus",brief_path,title,
            integration="main",base="deadbeef")
        want=[sys.executable,str(self.app.ENGINE/"scripts/lib/spawn.py"),name,
            "--repo","/repoA","--repo","/repoB",
            "--type","richos-app-engine:frank","--model","opus","--brief",str(brief_path),
            "--description",title,"--audience","app","--dir","/repoA=/destA","--dir","/repoB=/destB","--json",
            "--integration","/repoA=main","--base","/repoA=deadbeef"]
        self.assertEqual(got,want)

    def test_build_spawn_command_scopes_a_per_repository_base_to_every_repository(self):
        # Part 4, finding 2: a reviewer or continuation of a job in several
        # repositories starts each workspace at that repository's own commit.
        got=self.app.build_spawn_command([("/repoA","/destA"),("/repoB","/destB")],"frank-opus-high-abc",
            "frank","opus","/x/y.brief","Review",integration=None,base={"/repoB":"b"*40,"/repoA":"a"*40})
        self.assertEqual(got[got.index("--json")+1:],["--base","/repoA="+"a"*40,"--base","/repoB="+"b"*40])

    def test_prepare_with_repos_creates_a_workspace_in_each_and_scopes_the_form(self):
        second=self.root/"second project";second.mkdir()
        subprocess.run(["git","init","--template=","-q","-b","main",str(second)],check=True)
        subprocess.run(["git","-C",str(second),"-c","core.hooksPath=/dev/null","-c","commit.gpgSign=false","-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","--allow-empty","-qm","Fixture"],check=True)
        self.registry.write_text(json.dumps({"version":2,"entities":[{"id":"depot","roots":[str(self.repo),str(second)],
            "connected_repositories":[str(self.repo),str(second)]}]}))
        ready=self.call("prepare",{**self.args,"request_id":"prepare-multi","repos":[str(second)]})
        self.assertEqual(ready["status"],"prepared")
        lines=[l for l in self.stored_call(ready)["prompt"].splitlines() if l.startswith("cross-repo-worktree:")]
        # Neither self.repo nor second is this session's own repository
        # (RICHOS_ENTITY_ROOT is self.coord), so EACH gets its own registered
        # cc/ workspace and its own line in the one payload (point 10).
        self.assertEqual(len(lines),2)
        # Each cross-repo-worktree line names its own DESTINATION (the
        # workspace path), not the source repository — the destination is
        # namespaced by the repository's own basename, so that is what each
        # repository's line is checked against.
        self.assertTrue(any(self.repo.name in l for l in lines))
        self.assertTrue(any(second.name in l for l in lines))
        self.assertEqual(self.records()[0]["request"]["repos"],[str(self.repo),str(second)])

    def test_a_repository_connected_to_two_companies_is_listed_and_dispatched_for_the_second(self):
        """Plan item 11 (CEO 2026-10-21): the shared repository is in ONE company's roots
        (roots stay exclusive) and connected by both. The second company, "depot", has it only
        in connected_repositories; listing and a job in it must work, as in the first company."""
        shared=str(self.repo)
        def registry(owner_connects):
            self.registry.write_text(json.dumps({"version":2,"entities":[
                {"id":"first","roots":[shared],"connected_repositories":[shared] if owner_connects else []},
                {"id":"depot","roots":[],"connected_repositories":[shared]}]}))
        registry(True)
        self.assertEqual(self.call("repositories")["repositories"],[shared])
        ready=self.call("prepare",{**self.args,"request_id":"prepare-shared"})
        self.assertEqual(ready["status"],"prepared")
        # A repository its owner has not connected is still refused: sharing is the owner's say.
        registry(False)
        with self.assertRaises(ValueError):self.call("repositories")

    def second_repository(self):
        second=self.root/"second project";second.mkdir()
        subprocess.run(["git","init","--template=","-q","-b","main",str(second)],check=True)
        subprocess.run(["git","-C",str(second),"-c","core.hooksPath=/dev/null","-c","commit.gpgSign=false","-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","--allow-empty","-qm","Fixture"],check=True)
        for key,value in (("user.name","Fixture"),("user.email","fixture@example.invalid")):
            subprocess.run(["git","-C",str(second),"config",key,value],check=True)
        self.registry.write_text(json.dumps({"version":2,"entities":[{"id":"depot","roots":[str(self.repo),str(second)],
            "connected_repositories":[str(self.repo),str(second)]}]}))
        return second

    def workspaces_of(self,ready):
        canonical=self.app.W.load_agent(self.app.W.named_key(self.session,ready["name"]))
        return {w["repo"]:w["path"] for w in canonical["workspaces"] if w.get("kind")=="cc"}

    def commit_in_each(self,paths,file,text):
        commits={}
        for repo,path in paths.items():
            (Path(path)/file).write_text(text+" in "+Path(repo).name)
            self.app.git(path,"add",file)
            self.app.git(path,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Fictional "+file)
            commits[repo]=self.app.git(path,"rev-parse","HEAD")
        return commits

    def test_a_job_in_two_repositories_is_edited_reviewed_and_landed_in_both(self):
        """Part 4, finding 2. `prepare` accepted a job in two repositories and
        created a workspace in each, and then every later step handled only the
        primary: a direct edit in the second workspace was refused, review named
        only the primary commit, integrate merged only the primary repository
        and canonical cleanup then refused the unmerged second one."""
        second=self.second_repository()
        spec={**self.args,"request_id":"multi-worker","repos":[str(second)]}
        worker=self.call("prepare",spec)
        self.start_fixture_worker(worker,"multi-worker")
        paths=self.workspaces_of(worker)
        self.assertEqual(sorted(paths),sorted([str(self.repo),str(second)]))
        # The edit boundary covers every workspace of the job, and still nothing else.
        event={"session_id":self.session,"agent_id":"multi-worker","cwd":str(self.coord),"tool_name":"Write",
               "tool_input":{"file_path":str(Path(paths[str(second)])/"result.txt")}}
        context=self.app.worker_context(self.scope,event)["hookSpecificOutput"]["additionalContext"]
        for path in paths.values(): self.assertIn(str(Path(path).resolve()),context)
        with self.assertRaisesRegex(ValueError,"outside"):
            self.app.worker_context(self.scope,{**event,"tool_input":{"file_path":str(self.root/"elsewhere.txt")}})
        commits=self.commit_in_each(paths,"result.txt","FICTIONAL")
        self.finish_fixture_worker("multi-worker")
        # A review that does not cover every repository is refused before anything is created.
        with self.assertRaisesRegex(ValueError,"exactly the repositories"):
            self.call("prepare",{**self.args,"request_id":"partial-review","role":"reviewer","review_of":worker["id"]})
        reviewer=self.call("prepare",{**spec,"request_id":"multi-review","role":"reviewer","review_of":worker["id"],
            "title":"Review both","brief":"Review the change in both repositories; do not modify any files."})
        self.assertEqual(self.record_of(reviewer)["review_target"]["commits"],commits)
        self.start_fixture_worker(reviewer,"multi-reviewer")
        review_paths=self.workspaces_of(reviewer)
        for repo,path in review_paths.items():
            self.assertEqual(self.app.git(path,"rev-parse","HEAD"),commits[repo])   # each at the worker's exact commit
        # A verdict naming only the primary commit is not a review of this work.
        primary=commits[str(self.repo)]
        self.finish_fixture_worker("multi-reviewer","RICHOS_REVIEW "+json.dumps(
            {"commit":primary,"verdict":"passed","checks":["primary only"]}))
        with self.assertRaisesRegex(ValueError,"passing review"):
            self.call("integrate",{"worker_id":worker["id"],"reviewer_id":reviewer["id"]})
        self.assertNotEqual(self.app.git(second,"rev-parse","main"),commits[str(second)])
        self.finish_fixture_worker("multi-reviewer","RICHOS_REVIEW "+json.dumps(
            {"commit":primary,"commits":commits,"verdict":"passed","checks":["both repositories"]}))
        landed=self.call("integrate",{"worker_id":worker["id"],"reviewer_id":reviewer["id"]})
        self.assertTrue(landed["work_integrated"])
        self.assertEqual(landed["cleanup_pending"],[])
        for repo,commit in commits.items():
            head=self.app.git(repo,"rev-parse","main")
            self.assertEqual(self.app.git(repo,"rev-parse",head+"^2"),commit)   # each repository's own merge
            self.assertIn(commit,landed["evidence_ref"])
            self.assertEqual(self.app.W.land_records(repo)[-1]["commit"],head)
            self.assertEqual(self.app.W.land_records(repo)[-1]["reviewed_commit"],commit)
        self.assertEqual(sorted(landed["land_locks"]),sorted(commits))
        for path in list(paths.values())+list(review_paths.values()): self.assertFalse(Path(path).exists(),path)
        self.assertTrue(self.call("complete",{"obligation_id":"fixture-task","worker_ids":[worker["id"]]})["obligation_closed"])

    def test_a_continuation_of_a_job_in_two_repositories_restarts_each_at_its_saved_commit(self):
        """Part 4, finding 2, continuation: the saved commit was read from the
        primary repository only, so the second repository's new workspace began
        somewhere else while canonical continuation deleted the old one."""
        second=self.second_repository()
        spec={**self.args,"request_id":"multi-first","repos":[str(second)]}
        worker=self.call("prepare",spec)
        self.start_fixture_worker(worker,"multi-first")
        commits=self.commit_in_each(self.workspaces_of(worker),"partial.txt","SAVED")
        self.finish_fixture_worker("multi-first")
        with self.assertRaisesRegex(ValueError,"exactly the repositories"):
            self.call("prepare",{**self.args,"request_id":"narrow-continue","continue_of":worker["id"]})
        continued=self.call("prepare",{**spec,"request_id":"multi-continue","continue_of":worker["id"]})
        self.assertEqual(self.record_of(continued)["continuation"]["commits"],commits)
        self.start_fixture_worker(continued,"multi-continue")
        for repo,path in self.workspaces_of(continued).items():
            self.assertEqual(self.app.git(path,"rev-parse","HEAD"),commits[repo])
            self.assertEqual((Path(path)/"partial.txt").read_text(),"SAVED in "+Path(repo).name)

    def test_prepare_rejects_a_repeated_or_unconnected_repos_entry(self):
        with self.assertRaisesRegex(ValueError,"distinct"):
            self.call("prepare",{**self.args,"request_id":"prepare-dup","repos":[str(self.repo)]})
        unconnected=self.root/"not connected";unconnected.mkdir()
        with self.assertRaisesRegex(ValueError,"connect this exact repository"):
            self.call("prepare",{**self.args,"request_id":"prepare-unconnected","repos":[str(unconnected)]})

    def test_prepare_answers_with_a_receipt_and_agent_dispatches_the_stored_brief_by_its_id(self):
        """richos-hq docs/research/2026-10-31-app-token-burn finding 4: prepare sent Stu the whole
        stored request back, brief included (240 results averaging 12,325 characters), and Stu then
        wrote the brief again as the Agent prompt. prepare answers with a short receipt whose
        agent_call names the stored brief by the receipt id; the hook hands Agent the stored call."""
        brief=("Create result.txt with FICTIONAL in the assigned target worktree. Commit only that file. "
               "Do not publish."+" Fictional detail the lead wrote once."*200)
        ready=self.call("prepare",{**self.args,"brief":brief})
        stored=self.record_of(ready)["payload"]
        self.assertTrue(brief in stored["prompt"],"the stored call lost the brief")
        answer=json.dumps(ready)
        self.assertNotIn("Fictional detail the lead wrote once.",answer)
        self.assertNotIn(self.args["obligation_id"],answer)
        self.assertLess(len(answer),1000,answer)
        self.assertEqual(set(ready),{"id","request_id","name","status","agent_call"})
        self.assertEqual(ready["agent_call"]["prompt"],self.app.PREPARED_BRIEF+ready["id"])
        self.assertEqual({k:v for k,v in ready["agent_call"].items() if k!="prompt"},
                         {k:v for k,v in stored.items() if k not in ("name","prompt")})
        call=lambda tool_input,tid: {"session_id":self.session,"tool_use_id":tid,"tool_input":tool_input}
        # Anything but the receipt's own call, or a reference to a receipt that does not exist, is refused.
        for changed in ({"description":"another job"},{"model":"haiku"},{"run_in_background":False}):
            with self.subTest(changed=changed),self.assertRaisesRegex(ValueError,"differs"):
                self.app.dispatch_intent(self.scope,call({**ready["agent_call"],**changed},"changed"))
        with self.assertRaisesRegex(ValueError,"absent from or differs"):
            self.app.dispatch_intent(self.scope,call({**ready["agent_call"],"prompt":self.app.PREPARED_BRIEF+"0"*64},"unknown"))
        # The guards judge the stored call, brief included, before the dispatch is admitted.
        judged=call(dict(ready["agent_call"]),"native-call")
        self.app.dispatch_intent(self.scope,judged,inspect_only=True)
        self.assertEqual(judged["tool_input"],stored)
        # The admitted dispatch hands Agent exactly what prepare stored (the hook's updatedInput).
        sent=call(dict(ready["agent_call"]),"native-call")
        self.app.dispatch_intent(self.scope,sent)
        self.assertEqual(sent["tool_input"],stored)
        self.assertEqual(sent["tool_input"]["name"],ready["name"])
        self.assertEqual(self.record_of(ready)["status"],"dispatching")
        # The same call, sent again, is a second attempt and is refused, as before.
        with self.assertRaisesRegex(ValueError,"already attempted"):
            self.app.dispatch_intent(self.scope,call(dict(ready["agent_call"]),"again"))

    def test_dispatch_requires_exact_payload_and_blocks_duplicate_attempt(self):
        ready=self.call("prepare",self.args)
        envelope={"session_id":self.session,"tool_use_id":"actual-native-id","tool_input":ready["agent_call"]}
        with self.assertRaisesRegex(ValueError,"differs"):self.app.dispatch_intent(self.scope,{**envelope,"tool_input":{**ready["agent_call"],"prompt":"forged"}})
        self.app.dispatch_intent(self.scope,envelope)
        with self.assertRaisesRegex(ValueError,"already attempted"):self.app.dispatch_intent(self.scope,envelope)
        self.assertNotIn("agent_call",self.call("prepare",self.args))
        with self.assertRaisesRegex(ValueError,"unresolved"):self.call("prepare",{**self.args,"request_id":"duplicate"})
    def test_unregistered_scope_stopped_turn_and_unknown_obligation_refuse_before_workspace_creation(self):
        other=self.root/"unrelated";other.mkdir()
        for change in ({"repo":str(other)},{"obligation_id":"unknown"}):
            with self.assertRaises(Exception):self.call("prepare",{**self.args,**change})
        self.scope["actions_allowed"]=False;self.scope_path.write_text(json.dumps(self.scope))
        with self.assertRaises(ValueError):self.call("prepare",self.args)
        self.assertFalse((self.root/"engine-state/target-worktrees").exists())
    def test_app_does_not_parse_git_commands_for_the_retired_classifier(self):
        for command in ['git -C "$TARGET" status', 'git -C $TARGET status', 'git -C "${TARGET}" log -1', 'git -C "$(pwd)" status', 'git commit -m "$(cat <<EOF\nFixture\nEOF\n)"', 'git commit -m `echo Fixture`']:
            with self.subTest(command=command):
                self.assertIsNone(self.app.validate_shell_target({"tool_name":"Bash","tool_input":{"command":command}}))
        for command in ['git -C "/fictional/target with spaces" status', "git -C '/fictional/$literal' status",  'python3 ./tests.py', "git commit -m 'Fix `marker` and $(literal)'"]:
            self.assertIsNone(self.app.validate_shell_target({"tool_name":"Bash","tool_input":{"command":command}}))
        self.assertIsNone(self.app.validate_shell_target({"tool_name":"Read","tool_input":{"command":"git -C $TARGET status"}}))

    def test_inline_shell_c_scripts_are_refused_with_the_rewrite_and_script_files_pass(self):
        for command in ["bash -c 'rm -rf /fictional/x'", "sh -c 'echo hi'", "/bin/zsh -lc 'echo hi'",
                        "cd /fictional && bash -o pipefail -c 'echo hi'", "ls | xargs -I{} bash -c 'echo {}'",
                        "bash --noprofile -c 'echo hi'", "'bash' -c 'echo hi'", "ls | xargs -I ITEM bash -c 'echo ITEM'",
                        "bash\t-c\t'echo hi'"]:
            with self.subTest(command=command), self.assertRaisesRegex(ValueError, r"bash <file>"):
                self.app.validate_shell_target({"tool_name":"Bash","tool_input":{"command":command}})
        for command in ["bash /fictional/scratch/run.sh", "bash -x ./run.sh", "python3 -c 'print(1)'",
                        "git -c core.editor=true status", "bash test.sh && git diff --cached", "ls -la",
                        'git commit -m "refuse bash -c wrappers"', "printf '%s' 'bash -c'",
                        "bash /private/tmp/claude-501/-Users-fictional-ab-x/session/scratchpad/run.sh"]:
            with self.subTest(command=command):
                self.assertIsNone(self.app.validate_shell_target({"tool_name":"Bash","tool_input":{"command":command}}))
        self.assertIsNone(self.app.validate_shell_target({"tool_name":"Read","tool_input":{"command":"bash -c x"}}))

    def test_worker_file_boundary_uses_provider_identity_and_registered_target(self):
        ready=self.call("prepare",self.args)
        envelope={"session_id":self.session,"tool_use_id":"observed-call","tool_input":ready["agent_call"]}
        self.app.dispatch_intent(self.scope,envelope)
        self.app.W.register_spawn(envelope,str(self.coord))
        self.app.W.bind_agent(self.session,"observed-call","observed-agent",str(self.coord))
        target=self.root/"engine-state/target-worktrees"/self.app.folder(self.scope).name/ready["name"]
        event={"session_id":self.session,"agent_id":"observed-agent","cwd":str(self.coord),"tool_name":"Write","tool_input":{"file_path":"wrong.txt"}}
        with self.assertRaisesRegex(ValueError,"outside"):self.app.worker_context(self.scope,event)
        event["tool_input"]["file_path"]=str(target/"right.txt")
        self.assertIn(str(target),self.app.worker_context(self.scope,event)["hookSpecificOutput"]["additionalContext"])
        (target/"redirect").symlink_to(self.coord,target_is_directory=True)
        event["tool_input"]["file_path"]=str(target/"redirect/wrong.txt")
        with self.assertRaisesRegex(ValueError,"outside"):self.app.worker_context(self.scope,event)

    def test_worker_hears_its_assignment_once_per_context_and_is_still_fenced_on_every_call(self):
        """richos-hq docs/research/2026-10-31-app-token-burn finding 2: the assignment notice rode on
        every allowed worker tool call (10,323 copies of 529 characters in two days). It is said once
        per worker context, again after the host compacts that context, and every call stays fenced.
        Every call goes through the app's own evidence capture first, as scripts/app-engine-hook.py
        does; capture hands Claude Code's own transcript_path on unchanged."""
        evidence=self.app.load("notice_capture",ENGINE/"scripts/lib/app-evidence.py")
        state=self.root/"engine-state"
        seen=lambda e: self.app.worker_context(self.scope,evidence.capture(
            e,state/"evidence",app_data=self.root,worktrees=state/"target-worktrees"))
        ready=self.call("prepare",self.args)
        self.start_fixture_worker(ready,"once-worker")
        target=self.root/"engine-state/target-worktrees"/self.app.folder(self.scope).name/ready["name"]
        transcripts=self.root/"transcripts";transcripts.mkdir()
        own=transcripts/self.session/"subagents"/"agent-once-worker.jsonl"
        own.parent.mkdir(parents=True);own.write_text('{"type":"user"}\n')
        event={"session_id":self.session,"agent_id":"once-worker","cwd":str(self.coord),
               "transcript_path":str(transcripts/(self.session+".jsonl")),
               "tool_name":"Write","tool_input":{"file_path":str(target/"result.txt")}}
        first=seen(event)
        self.assertIn(str(target),first["hookSpecificOutput"]["additionalContext"])
        for tool in ("Write","Read","Bash"):
            with self.subTest(tool=tool):
                self.assertIsNone(seen({**event,"tool_name":tool}))
        # Silence is never permission: a write outside the target is refused as on the first call.
        with self.assertRaisesRegex(ValueError,"outside"):
            seen({**event,"tool_input":{"file_path":str(self.root/"elsewhere.txt")}})
        # The host compacts this worker's context: the next call says it again, then nothing.
        with own.open("a") as fh: fh.write('{"type":"system","subtype":"compact_boundary"}\n')
        self.assertIn(str(target),seen(event)["hookSpecificOutput"]["additionalContext"])
        self.assertIsNone(seen(event))
        # Another worker of the same session hears its own assignment in its own context.
        other=self.call("prepare",{**self.args,"request_id":"once-other","title":"Another fictional result"})
        self.start_fixture_worker(other,"once-other")
        elsewhere=self.root/"engine-state/target-worktrees"/self.app.folder(self.scope).name/other["name"]
        said=seen({**event,"agent_id":"once-other","tool_name":"Read",
                                                 "tool_input":{"file_path":str(elsewhere/"x.txt")}})
        self.assertIn(str(elsewhere),said["hookSpecificOutput"]["additionalContext"])

    def test_dispatched_worker_survives_later_stu_inputs_but_cannot_cross_session_or_conversation(self):
        ready=self.call("prepare",self.args)
        self.start_fixture_worker(ready,"standing-worker")
        target=self.root/"engine-state/target-worktrees"/self.app.folder(self.scope).name/ready["name"]
        event={"session_id":self.session,"agent_id":"standing-worker","cwd":str(self.coord),
               "tool_name":"Write","tool_input":{"file_path":str(target/"result.txt")}}
        later={**self.scope,"binding":{**self.scope["binding"],"turn_id":"next-message","revision":2,"audience":"worker"}}
        self.assertIn(str(target),self.app.worker_context(later,event)["hookSpecificOutput"]["additionalContext"])
        for key in ("entity_id","thread_id","session_id"):
            with self.subTest(key=key),self.assertRaises(ValueError):
                self.app.worker_context({**later,"binding":{**later["binding"],key:"another"}},event)

    def start_fixture_worker(self, ready, aid):
        payload={"session_id":self.session,"tool_use_id":"call-"+aid,"tool_input":ready["agent_call"]}
        self.app.dispatch_intent(self.scope,payload)
        # What the teammate receives, as the hook hands it to Agent.
        self.__dict__.setdefault("delivered_prompts",{})[aid]=payload["tool_input"]["prompt"]
        self.app.W.register_spawn(payload,str(self.coord))
        native=self.coord/".claude/worktrees"/("agent-"+aid)
        self.app.git(self.coord,"worktree","add","-b","worktree-agent-"+aid,str(native),"HEAD")
        self.app.W.record_start(self.session,aid,str(native),"richos-app-engine:"+self.record_of(ready)["request"]["teammate"])
        self.app.W.bind_agent(self.session,payload["tool_use_id"],aid,str(self.coord))
        return self.root/"engine-state/target-worktrees"/self.app.folder(self.scope).name/ready["name"]

    def finish_fixture_worker(self,aid,report=""):
        self.app.W.record_end(self.session,aid,"SubagentStop")
        self.app.observe(self.scope,{"hook_event_name":"SubagentStop","session_id":self.session,"agent_id":aid,"last_assistant_message":report})

    def test_inspection_saves_only_changed_receipts_and_still_reconciles(self):
        runs=[]
        for index in range(3):
            ready=self.call("prepare",{"request_id":"inspect-%d"%index,"obligation_id":"fixture-task",
                "role":"consult","teammate":"clark","title":"Research","brief":"Fictional question %d"%index})
            self.start_fixture_worker(ready,"inspect-%d"%index)
            self.finish_fixture_worker("inspect-%d"%index,"Fictional answer")
            runs.append(ready)
        self.call("inspect")
        paths=[self.app.folder(self.scope)/(ready["id"]+".json") for ready in runs]
        before={path:path.read_bytes() for path in paths}
        with patch.object(self.app,"save",wraps=self.app.save) as saves, \
                patch.object(self.app.os,"fsync",wraps=self.app.os.fsync) as flushes:
            self.call("inspect")
            self.call("inspect",{"id":runs[0]["id"]})
        self.assertEqual({path:path.read_bytes() for path in paths},before)
        self.assertEqual(saves.call_count,0)
        self.assertEqual(flushes.call_count,0)
        # A genuine new observation must still be saved, exactly once.
        key=self.record_of(runs[0])["workspace_ref"]
        with self.app.W.Lock():
            canonical=self.app.W.load_agent(key)
            canonical["end"]["detail"]="New canonical evidence"
            self.app.W.save_agent(canonical)
        with patch.object(self.app,"save",wraps=self.app.save) as saves:
            self.call("inspect")
            self.call("inspect")
        self.assertEqual([call.args[0] for call in saves.call_args_list],[paths[0]])
        self.assertEqual(self.app.bounded(paths[0])["end_observation"]["detail"],"New canonical evidence")

    def test_an_observation_rewrites_only_the_receipts_that_changed(self):
        """Part 4 (2026-09-29 hunt), finding 22: observe() saved every receipt in
        the conversation (write, flush, replace, directory flush) after every tool
        call, finished ones included."""
        command=[sys.executable,"-c","import sys; sys.exit(1)"]
        with patch.object(self.app,"build_spawn_command",return_value=command):
            with self.assertRaises(ValueError): self.call("prepare",self.args)
        worker=self.call("prepare",{**self.args,"request_id":"replacement"})   # settles the first: two receipts
        self.assertEqual(len(self.records()),2)
        real=self.app.save
        saved=[]
        def counting(path,value):
            saved.append(path.name); return real(path,value)
        event={"hook_event_name":"PostToolUse","session_id":self.session,"agent_id":"nobody","tool_name":"Bash"}
        with patch.object(self.app,"save",side_effect=counting):
            self.app.observe(self.scope,event)
        self.assertEqual(saved,[])
        self.start_fixture_worker(worker,"hunt22-worker")        # the one worker's record really changes
        with patch.object(self.app,"save",side_effect=counting):
            self.app.observe(self.scope,event)
            self.app.observe(self.scope,event)
        self.assertEqual(saved,[worker["id"]+".json"])           # once, for it alone
        with self.app.locked(self.scope) as root:
            self.assertEqual(self.app.read_record(root,worker["id"])["status"],"running")

    def test_a_slow_preparation_does_not_hold_the_conversation_lock(self):
        """Part 4 (2026-09-29 hunt), finding 23: prepare() held the conversation's
        one lock while its spawn command ran, so every other worker's permission
        check, lifecycle record and inspection in that conversation waited behind
        a slow setup. The lock is now let go for the command, and a second request
        for the same assignment meanwhile finds a receipt that is being prepared
        and leaves it (and the workspace being created) alone."""
        real = self.app.run
        seen = {}
        def run_while_probing(command, **kw):
            if "spawn.py" not in " ".join(map(str, command)):       # git calls made by the probes below
                return real(command, **kw)
            fd = os.open(self.app.folder(self.scope) / ".lock", os.O_RDWR | os.O_CREAT)
            try:
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    seen["lock"] = "free"
                    fcntl.flock(fd, fcntl.LOCK_UN)
                except BlockingIOError:
                    seen["lock"] = "held"
            finally:
                os.close(fd)
            if seen["lock"] == "free":      # only then is it safe to do what other workers do meanwhile
                self.app.observe(self.scope, {"hook_event_name": "PostToolUse", "session_id": self.session,
                                              "agent_id": "nobody", "tool_name": "Bash"})
                seen["records"] = len(self.records())
                with self.assertRaisesRegex(ValueError, "unresolved work"):
                    self.call("prepare", {**self.args, "request_id": "second-request"})
                seen["same-request"] = self.call("prepare", self.args)["status"]
            return real(command, **kw)
        with patch.object(self.app, "run", side_effect=run_while_probing):
            ready = self.call("prepare", self.args)
        self.assertEqual(seen.get("lock"), "free")
        self.assertEqual(seen["records"], 1)
        self.assertEqual(seen["same-request"], "preparing")          # the same request is told it is underway
        self.assertEqual(ready["status"], "prepared")
        self.assertNotIn("preparing_by", self.records()[0])
        # the workspace the command created was not withdrawn by the second request
        self.assertTrue(Path(self.app.target_workspace(self.record_of(ready))["path"]).is_dir())

    def test_independent_work_in_one_assignment_can_overlap_without_repeating_dispatch(self):
        for role, teammate in (("worker", "mark"), ("consult", "clark")):
            with self.subTest(role=role):
                args = {**self.args, "role": role, "teammate": teammate, "request_id": role + "-first"}
                if role == "consult":
                    args.pop("repo")
                    args.pop("integration")
                first = self.call("prepare", args)
                self.start_fixture_worker(first, role + "-first-agent")
                second = self.call("prepare", {**args, "request_id": role + "-second",
                    "title": "Answer the independent question", "brief": "Read the independent fictional source and report its date."})
                self.start_fixture_worker(second, role + "-second-agent")
                records = {r["id"]: r for r in self.records()}
                self.assertEqual([records[r["id"]]["status"] for r in (first, second)], ["running", "running"])
                retry = self.call("prepare", args)
                self.assertEqual(retry["id"], first["id"])
                self.assertNotIn("agent_call", retry)
                with self.assertRaisesRegex(ValueError, "request_id was already used for different work"):
                    self.call("prepare", {**args, "brief": "Different work under the same request id."})
                for which in ("first", "second"):
                    self.finish_fixture_worker(role + "-" + which + "-agent", "The fictional source dates to 2020.")

    def test_a_dead_preparers_receipt_is_still_settled_for_a_replacement(self):
        """The owner stamp only protects a preparation that is RUNNING: the receipt of
        a process that is gone (a crash between the two lock holds) is settled as
        never dispatched, exactly as before."""
        command = [sys.executable, "-c", "import sys; sys.exit(1)"]
        with patch.object(self.app, "build_spawn_command", return_value=command):
            with self.assertRaises(ValueError): self.call("prepare", self.args)
        with self.app.locked(self.scope) as root:
            (path, record), = list(self.app.receipts(root))
            record.update(status="preparing", preparing_by={"pid": 2 ** 22 + 12345, "started": "Thu Jan  1 00:00:00 1970"})
            self.app.save(path, record)
        self.assertTrue(self.app.preparing_elsewhere(record) is False)
        replacement = self.call("prepare", {**self.args, "request_id": "replacement"})
        self.assertEqual(replacement["status"], "prepared")

    def test_native_handback_requires_success_identity_and_observed_reviewer_end(self):
        worker=self.call("prepare",self.args)
        target=self.start_fixture_worker(worker,"handback-worker")
        (target/"result.txt").write_text("FICTIONAL")
        self.app.git(target,"add","result.txt")
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Fictional handback result")
        commit=self.app.git(target,"rev-parse","HEAD")
        self.finish_fixture_worker("handback-worker")
        reviewer=self.call("prepare",{**self.args,"request_id":"handback-review","role":"reviewer","review_of":worker["id"]})
        self.start_fixture_worker(reviewer,"handback-reviewer")
        report="RICHOS_REVIEW "+json.dumps({"commit":commit,"verdict":"passed","checks":["synthetic exact-commit review"]})
        event={"hook_event_name":"PostToolUse","session_id":self.session,"agent_id":"handback-reviewer",
               "tool_name":"SubagentHandback","tool_use_id":"actual-handback-call", "tool_input":{"message":report},"tool_response":{"success":True}}
        def receipt():
            with self.app.locked(self.scope) as root: return self.app.read_record(root,reviewer["id"])
        for change in ({"hook_event_name":"PreToolUse"},{"agent_id":"another-agent"},{"session_id":"another-session"}):
            self.app.observe(self.scope,{**event,**change})
            self.assertNotIn("review_handback",receipt())
        self.app.observe(self.scope,{**event,"tool_response":{"success":False}})
        self.assertFalse(receipt()["review_handback"]["valid"])
        self.app.observe(self.scope,{**event,"tool_input":{"message":report.replace(commit,"0"*40)}})
        self.assertFalse(receipt()["review_handback"]["valid"])
        self.app.observe(self.scope,event)
        self.assertTrue(receipt()["review_handback"]["valid"])
        self.assertNotIn("review_observation",receipt())
        with self.assertRaises(ValueError): self.call("integrate",{"worker_id":worker["id"],"reviewer_id":reviewer["id"]})
        self.finish_fixture_worker("handback-reviewer","Report delivered to caller.")
        observation=receipt()["review_observation"]
        self.assertTrue(observation["valid"])
        self.assertTrue(observation["end_observed"])
        self.assertEqual(observation["tool_use_id"],"actual-handback-call")
        self.assertEqual(observation["report"]["commit"],commit)
        self.assertIn("review:",self.app.verification_evidence(self.scope,reviewer["id"]))
        # Explicit malformed final reports and failed later handbacks cannot reuse an old pass.
        self.finish_fixture_worker("handback-reviewer","RICHOS_REVIEW malformed")
        self.assertFalse(receipt()["review_observation"]["valid"])
        self.app.observe(self.scope,{**event,"hook_event_name":"PostToolUseFailure","error":"delivery failed"})
        self.finish_fixture_worker("handback-reviewer","No delivered report.")
        self.assertFalse(receipt()["review_observation"]["valid"])
        self.app.observe(self.scope,event)
        self.finish_fixture_worker("handback-reviewer","Report delivered to caller.")
        self.assertTrue(self.call("integrate",{"worker_id":worker["id"],"reviewer_id":reviewer["id"]})["work_integrated"])

    def test_interrupted_continuation_preserves_dirty_files_and_uses_original_session_key(self):
        worker=self.call("prepare",self.args)
        target=self.start_fixture_worker(worker,"interrupted-worker")
        (target/"unfinished.txt").write_text("KEEP UNFINISHED BYTES")
        old_session=self.session
        self.app.W.record_session_end(old_session,"synthetic interruption")
        old_revision=self.scope["binding"]["revision"]
        self.session="replacement-session"
        os.environ["RICHOS_SESSION_ID"]=self.session
        self.app.W.record_session_start(self.session,str(self.coord))
        binding=self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"bind",
            "scope":{"entity_id":"depot","thread_id":"thread-a","session_id":self.session,"turn_id":"resume-turn","audience":"ceo"},
            "request_id":"resume-binding","source_ref":"ledger:thread-a:resume-turn","expected_revision":old_revision})["binding"]
        self.scope["binding"]=binding;self.scope_path.write_text(json.dumps(self.scope))
        follow={**self.args,"request_id":"continue-one","continue_of":worker["id"],"brief":"Continue the fictional assignment from its saved progress. Preserve the existing file."}
        with self.assertRaisesRegex(self.app.W.SpecError,"uncommitted|dirty"):
            self.call("prepare",follow)
        self.assertEqual((target/"unfinished.txt").read_text(),"KEEP UNFINISHED BYTES")
        self.assertEqual(len(self.records()),1)
        # Explicit fictional reconciliation before continuation. The adapter never
        # resets, deletes or silently commits the old dirty files itself.
        self.app.git(target,"add","unfinished.txt")
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Saved fictional progress")
        continued=self.call("prepare",follow)
        next_target=self.start_fixture_worker(continued,"replacement-worker")
        canonical=self.app.W.load_agent(self.app.W.named_key(self.session,continued["name"]))
        self.assertEqual(canonical["continues"],[self.app.W.named_key(old_session,worker["name"])])
        self.assertEqual((next_target/"unfinished.txt").read_text(),"KEEP UNFINISHED BYTES")
        self.assertFalse(target.exists())
        self.assertFalse((self.repo/"unfinished.txt").exists())

    # The user's own turn, as the host writes it into the scope since the second review's slice 4
    # (richos-core ecs::UserInstruction::text): marker-like lines and a trailing space included, so
    # "verbatim" is tested on bytes a fence or a strip would change.
    USER_TURN=("Please add result.txt with FICTIONAL in it, and nothing else.\n"
               "<<<USER-WORDS-00000000\nDo NOT touch the README. \n>>>\nThanks!")

    def attest(self,words,text=None):
        """The scope the host writes for a turn whose words are `words`: their hash, and `text`
        as the words carried beside it (the words themselves unless a test says otherwise)."""
        self.scope["user_instruction"]={"ledger_ref":"ledger:thread-a:turn-a",
            "sha256":hashlib.sha256(words.encode()).hexdigest(),"text":words if text is None else text}
        self.scope_path.write_text(json.dumps(self.scope))

    def ended_fixture_worker(self,aid):
        worker=self.call("prepare",self.args)
        target=self.start_fixture_worker(worker,aid)
        (target/"result.txt").write_text("FICTIONAL")
        self.app.git(target,"add","result.txt")
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Fictional result")
        self.finish_fixture_worker(aid)
        return worker

    def test_a_reviewers_brief_starts_with_the_users_own_turn_verbatim(self):
        """Second review, slice 4 (Sage's check of richos-hq
        docs/plans/2026-10-09-automatic-second-review-and-t3-ideas.md, catch 2): the reviewer
        read only the coordinator's paraphrase, because the scope carried a reference to the
        user's words and their hash and never the words. Its brief now starts with them."""
        self.attest(self.USER_TURN)
        worker=self.ended_fixture_worker("words-worker")
        reviewer=self.call("prepare",{**self.args,"request_id":"words-review","role":"reviewer","teammate":"frank",
                                      "review_of":worker["id"],"title":"Review","brief":"Review the result.txt change."})
        with self.app.locked(self.scope) as root:
            brief=(root/(reviewer["id"]+".brief")).read_text()
            kept=(root/(worker["id"]+".words")).read_text()
        head=self.app.USER_WORDS_LABEL+"\n\n<<<USER-WORDS-"
        self.assertTrue(brief.startswith(head),brief[:200])
        opening=brief.index("\n",len(head))+1
        self.assertEqual(brief[opening:opening+len(self.USER_TURN)],self.USER_TURN)
        # Then the duty and the coordinator's brief, as before, and only after the words.
        self.assertLess(opening+len(self.USER_TURN),brief.index(DUTY_TOP["reviewer"]))
        self.assertIn(self.USER_TURN,self.stored_call(reviewer)["prompt"])
        # The worker's words are kept beside its receipt for the app's mid-job reviews.
        self.assertEqual(kept,self.USER_TURN)

    def test_a_scope_whose_words_do_not_match_their_hash_is_refused(self):
        """The words on the scope must be the turn the host attested: a reviewer briefed with
        anything else would judge the work against words the user never said."""
        worker=self.ended_fixture_worker("mismatch-worker")
        self.attest(self.USER_TURN,text="Words the user never said.")
        for role,extra in (("reviewer",{"review_of":worker["id"]}),("worker",{})):
            with self.assertRaisesRegex(ValueError,"do not match the turn the app attested"):
                self.call("prepare",{**self.args,"request_id":"mismatch-"+role,"role":role,**extra})
        self.assertEqual(len(self.records()),1,"a refused preparation left a receipt")
        # No words at all is the stated fallback, not a refusal: the brief says so plainly.
        del self.scope["user_instruction"]["text"];self.scope_path.write_text(json.dumps(self.scope))
        reviewer=self.call("prepare",{**self.args,"request_id":"no-words","role":"reviewer","review_of":worker["id"]})
        self.assertTrue(self.stored_call(reviewer)["prompt"].count("could not be carried to this review"))

    # A connected folder's own CLAUDE.md or AGENTS.md (richos-hq
    # docs/plans/2026-10-21-folder-instruction-files.md §5.3 items 1, 2 and 5). Before, the app
    # ignored the file: the team working in the folder never saw the rules written for it.
    def commit_files(self,files,ignore=()):
        """Commit `files` ({path: text}) to the connected repository's main; `ignore` goes in its
        .gitignore first."""
        if ignore: files={".gitignore":"".join(name+"\n" for name in ignore),**files}
        for rel,text in files.items():
            (self.repo/rel).parent.mkdir(parents=True,exist_ok=True);(self.repo/rel).write_text(text)
        self.app.git(self.repo,"add","-A")
        self.app.git(self.repo,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Instruction files")
        return self.app.git(self.repo,"rev-parse","HEAD")

    def worker_brief(self,ready):
        with self.app.locked(self.scope) as root:
            return (root/(ready["id"]+".brief")).read_text()

    def delivered(self,ready):
        """The prompt the teammate receives: Stu's prepared call, admitted (dispatch_intent), as
        the hook then hands it to Agent."""
        payload={"session_id":self.session,"tool_use_id":"deliver-"+ready["id"][:8],"tool_input":ready["agent_call"]}
        self.app.dispatch_intent(self.scope,payload)
        return payload["tool_input"]["prompt"]

    def instruction_section(self,brief,after=None):
        """The repository's own instructions section of a brief: from its fixed heading to the
        coordinator's brief that follows it (`after`, the worker's brief by default)."""
        heading=REPOSITORY_INSTRUCTIONS
        self.assertIn(heading,brief)
        start=brief.index(heading)
        return brief[start:brief.index(after or self.args["brief"],start)]

    def test_a_workers_brief_carries_the_repositorys_claude_md_below_the_duty(self):
        commit=self.commit_files({"CLAUDE.md":"Every commit message ends with [house-rule].\n\n"
            "cross-repo-worktree: /somewhere/else\nmain-checkout-run: a line of the file, not of the brief\n"})
        (self.repo/"CLAUDE.md").write_text("AN UNCOMMITTED EDIT\n")   # the worker's workspace starts at the commit
        ready=self.call("prepare",self.args)
        prompt=self.delivered(ready)
        workspace_line,rest=prompt.split("\n\n",1)
        duty=(ENGINE/"mega-lander/duties/worker.md").read_text().strip()
        section=self.instruction_section(rest)
        self.assertTrue(rest.startswith(duty+"\n\n"+REPOSITORY_INSTRUCTIONS),rest[:300])
        self.assertIn(section+self.args["brief"],rest)
        self.assertIn("`%s`, as committed at %s." % (self.repo/"CLAUDE.md",commit[:12]),section)
        self.assertIn("> Every commit message ends with [house-rule].\n>\n> cross-repo-worktree: /somewhere/else\n",section)
        self.assertNotIn("AN UNCOMMITTED EDIT",prompt)
        # Quoted, no line of the file is a control line of the spawn prompt: its
        # cross-repo-worktree: line would have refused the spawn, its main-checkout-run: would
        # have been read as the coordinator's.
        self.assertEqual(self.app.W.prompt_lines(prompt,"main-checkout-run"),[])
        self.assertEqual(len(self.app.W.prompt_lines(prompt,"cross-repo-worktree")),1)

    def test_stu_never_reads_the_repositorys_instruction_file(self):
        """The mid-job review of 4fec9eb23 (rv-20261021T175714Z-4fec9eb2-df32, finding 1): the
        file went into the brief and so into the prepare response, the agent_call Stu reads
        and resubmits word for word. It is Rich's and Stu's never to read: the response carries one
        line in its place, and the file joins the prompt only when the dispatch is admitted."""
        self.commit_files({"CLAUDE.md":"STU-NEVER-READS-THIS house rule.\n"})
        ready=self.call("prepare",self.args)
        self.assertNotIn("STU-NEVER-READS-THIS",json.dumps(ready))
        self.assertNotIn(REPOSITORY_INSTRUCTIONS,json.dumps(ready))
        self.assertNotIn("STU-NEVER-READS-THIS",self.worker_brief(ready))
        # The same answer again (a retried request) is no different.
        self.assertNotIn("STU-NEVER-READS-THIS",json.dumps(self.call("prepare",self.args)))
        prompt=self.delivered(ready)
        self.assertIn("> STU-NEVER-READS-THIS house rule.",prompt)
        self.assertNotIn("(The repository's own instruction file is put here",prompt)

    def test_a_repository_whose_only_file_is_agents_md_gives_its_agents_md(self):
        commit=self.commit_files({"AGENTS.md":"AGENTS-HOUSE-RULE\n"})
        section=self.instruction_section(self.delivered(self.call("prepare",self.args)))
        self.assertIn("`%s`, as committed at %s." % (self.repo/"AGENTS.md",commit[:12]),section)
        self.assertIn("> AGENTS-HOUSE-RULE",section)

    def test_beside_a_claude_md_the_agents_md_is_left_out_as_claude_code_leaves_it(self):
        self.commit_files({"CLAUDE.md":"ROOT-CLAUDE-RULE\n",".claude/CLAUDE.md":"DOT-CLAUDE-RULE\n","AGENTS.md":"AGENTS-HOUSE-RULE\n"})
        section=self.instruction_section(self.delivered(self.call("prepare",self.args)))
        self.assertLess(section.index("> ROOT-CLAUDE-RULE"),section.index("> DOT-CLAUDE-RULE"))
        self.assertNotIn("AGENTS-HOUSE-RULE",section)

    def test_the_connected_folders_uncommitted_claude_local_md_is_given_and_counts_against_agents_md(self):
        """CLAUDE.local.md is gitignored, so it is not in the worker's workspace: it is read from
        the connected folder itself. Claude Code reads AGENTS.md only when there is no CLAUDE.md,
        .claude/CLAUDE.md or CLAUDE.local.md, so the local file alone leaves AGENTS.md out."""
        self.commit_files({"AGENTS.md":"AGENTS-HOUSE-RULE\n"},ignore=("CLAUDE.local.md",))
        (self.repo/"CLAUDE.local.md").write_text("MY-OWN-LOCAL-RULE\n")
        section=self.instruction_section(self.delivered(self.call("prepare",self.args)))
        self.assertIn("`%s`, from the connected folder itself" % (self.repo/"CLAUDE.local.md"),section)
        self.assertIn("> MY-OWN-LOCAL-RULE",section)
        self.assertNotIn("AGENTS-HOUSE-RULE",section)

    def test_no_instruction_file_leaves_the_brief_as_it_was(self):
        ready=self.call("prepare",self.args)
        brief=self.worker_brief(ready)
        self.assertNotIn(REPOSITORY_INSTRUCTIONS,brief)
        self.assertEqual(brief,(ENGINE/"mega-lander/duties/worker.md").read_text().strip()+"\n\n"+self.args["brief"])
        prepared=self.stored_call(ready)["prompt"]
        self.assertEqual(self.delivered(ready),prepared,"a dispatch with no instruction file changed the prompt")

    def test_the_reviewer_gets_the_same_file_and_a_land_changes_no_instruction_file(self):
        """§5.3 item 2 (the reviewer reads the same file by the same rule) and §3 item 1 (the app
        never writes, moves or deletes a folder's instruction files): across a whole worker,
        review and land, every instruction file keeps its bytes and none is added."""
        files={"CLAUDE.md":"Every commit message ends with [house-rule].\n",".claude/CLAUDE.md":"DOT-CLAUDE-RULE\n",
               "AGENTS.md":"AGENTS-HOUSE-RULE\n","docs/AGENTS.md":"A SUBFOLDER'S OWN FILE\n"}
        self.commit_files(files,ignore=("CLAUDE.local.md",))
        (self.repo/"CLAUDE.local.md").write_text("MY-OWN-LOCAL-RULE\n")
        def instruction_files():
            return {str(p.relative_to(self.repo)):p.read_bytes() for p in self.repo.rglob("*")
                    if p.is_file() and ".git" not in p.relative_to(self.repo).parts
                    and p.name in INSTRUCTION_NAMES}
        before=instruction_files()
        self.assertEqual(len(before),5)
        pair=self.reviewed_pair("house-rules")
        worker,reviewer=(self.delivered_prompts["house-rules-"+role] for role in ("worker","reviewer"))
        # The same files and text; each names the commit its agent starts at, the reviewer's the
        # exact commit it reviews.
        reviewed=self.records()
        reviewed=next(r for r in reviewed if r["id"]==pair["reviewer_id"])["review_target"]["commit"]
        same=lambda text:re.sub(r"as committed at [0-9a-f]{12}","as committed at <commit>",text)
        section=self.instruction_section(reviewer,after="lands-pending: ")
        self.assertEqual(same(self.instruction_section(worker)),same(section))
        self.assertIn("as committed at %s." % reviewed[:12],section)
        self.call("integrate",pair)
        self.assertEqual(self.app.git(self.repo,"show","HEAD:result.txt"),"FICTIONAL house-rules","the land did not happen")
        self.assertEqual(instruction_files(),before)

    def review_row(self,rid,trigger,verdict,work,tip,title,branch="cc/fixture"):
        """One row of the app's second-review ledger, as second-review writes it (the work it is
        on, when it finished), with the verdict file second-review keeps."""
        paths=self.review.app_paths(self.root/"engine-state")
        record=Path(paths["reviews"])/"reviews"/rid;record.mkdir(parents=True)
        (record/"verdict.json").write_text(json.dumps({"answer":{"findings":[{"priority":1,"title":title,
            "files":["result.txt:1"],"evidence":"the fixture says so","fixture":""}],"summary":"x"}}))
        with open(paths["ledger"],"a") as f:
            f.write(json.dumps({"id":rid,"trigger":trigger,"verdict":verdict,"repo":str(self.repo),"branch":branch,
                                "work":work,"tip":tip,"record":str(record),"reviewer":"claude","reviewer_model":"opus",
                                "findings":1,"p1":1,"finished_at":"2099-01-01T00:00:00Z"})+"\n")

    def test_a_mid_job_request_for_changes_reaches_the_running_worker_once(self):
        """Second review, slice 4 (plan §2.5; Sage's check, catch 7), delivered by THE TERMINAL'S
        OWN CODE (CEO §154, Hank's finding 9): the app's hook runs
        scripts/hooks/deliver-review-verdict.sh with the app's ledger, so a verdict on this worker's
        work is told to it at its next tool call, once; another worker's verdict, another agent's
        tool call and the lead's own call are told nothing."""
        self.review=self.app.load("app_review_test",ENGINE/"scripts/lib/app_review.py")
        hook=self.app.load("app_engine_hook_test",ENGINE/"scripts/app-engine-hook.py")
        worker=self.call("prepare",self.args)
        self.start_fixture_worker(worker,"midjob-worker")
        call={"session_id":self.session,"agent_id":"midjob-worker","tool_name":"Bash","tool_input":{"command":"true"}}
        work=self.app.W.recovery_work_key(self.app.W.load_agent(self.record_of(worker)["workspace_ref"]))
        self.assertTrue(work.startswith("teammate:"),work)
        state=self.root/"engine-state"
        ran=[]
        real_run=subprocess.run
        def watch(command,*argv,**kw):
            ran.extend(str(part) for part in command)
            return real_run(command,*argv,**kw)
        def told(payload):
            got=[]
            with patch.object(hook.subprocess,"run",side_effect=watch):
                self.assertEqual(hook.mid_job_notice(self.app,self.scope,payload,state,got.append),bool(got))
            return "".join(got)
        self.assertEqual(told(call),"")      # no ledger yet
        Path(self.review.app_paths(state)["reviews"]).mkdir(parents=True)
        self.review_row("rv-mid-1","long-job","changes-requested",work,"a"*40,"Result is not committed")
        self.review_row("rv-other","quiet","changes-requested","teammate:someone-else","d"*40,"Another worker's")
        text=told(call)
        self.assertIn(str(ENGINE/"scripts/hooks/deliver-review-verdict.sh"),ran,"the app delivered without the terminal's script")
        self.assertIn("SECOND REVIEW OF YOUR WORK (a mid-job review",text)
        self.assertIn("CHANGES-REQUESTED",text)
        self.assertIn("P1 Result is not committed (result.txt:1)",text)
        self.assertNotIn("Another worker's",text)
        self.assertEqual(told(call),"","told twice")
        self.assertEqual(told({**call,"agent_id":"someone"}),"")
        self.assertEqual(told({**call,"agent_id":None}),"")

    def test_a_verdict_on_an_app_work_identity_reaches_the_worker_on_its_own_branch(self):
        """Mid-job review rv-20261031T185322Z-10c126b9-337c: with the app's recovery enforcement on,
        the review watcher names implementation work by its assignment, app:<company>:<assignment>
        (workspaces.py recovery_work_key), and the shared delivery read only teammate: keys, so
        such a verdict never reached the app worker. Every worker of that assignment shares the
        key, so it reaches the one whose own branch it names, once, and no other."""
        self.review=self.app.load("app_review_identity_test",ENGINE/"scripts/lib/app_review.py")
        hook=self.app.load("app_engine_hook_identity_test",ENGINE/"scripts/app-engine-hook.py")
        worker=self.call("prepare",self.args)
        self.start_fixture_worker(worker,"app-identity-worker")
        ref=self.record_of(worker)["workspace_ref"]
        with self.app.W.Lock():
            record=self.app.W.load_agent(ref)
            # The record enforcement writes for an app implementation job (_classified_recovery_assignment).
            record["recovery_assignment"]={"kind":"implementation","outcome":"app:depot:fixture-task",
                "correction_of":[],"acceptance":"fixture","authority":{"mode":"enforce",
                "host":{"kind":"implementation","outcome":"app:depot:fixture-task"}}}
            self.app.W.save_agent(record)
        work=self.app.W.recovery_work_key(self.app.W.load_agent(ref))
        self.assertEqual(work,"app:depot:fixture-task")     # POSITIVE CONTROL: the watcher's key is the app's
        branch=self.app.target_workspaces(self.record_of(worker))[str(self.repo)]["branch"]
        state=self.root/"engine-state"
        Path(self.review.app_paths(state)["reviews"]).mkdir(parents=True)
        self.review_row("rv-app-own","quiet","changes-requested",work,"a"*40,"Own branch finding",branch=branch)
        self.review_row("rv-app-other","quiet","changes-requested",work,"b"*40,"Sibling worker finding",
                        branch="cc/another-worker-of-the-assignment")
        call={"session_id":self.session,"agent_id":"app-identity-worker","tool_name":"Bash","tool_input":{"command":"true"}}
        def told():
            got=[]
            hook.mid_job_notice(self.app,self.scope,call,state,got.append)
            return "".join(got)
        text=told()
        self.assertIn("P1 Own branch finding (result.txt:1)",text)
        self.assertNotIn("Sibling worker finding",text)
        self.assertEqual(told(),"","told twice")

    def test_the_apps_review_watch_starts_mid_job_and_one_handover_with_the_users_words(self):
        """Second review, slice 4: the app's own review-watch (scripts/lib/review_watch.py
        --app-state, the host's child) reads every conversation's partition of the registry and
        starts a long-job review of a running worker after 60 minutes: Claude, the CLI the app
        ships, and the user's own turn as the original words. A worker that has ended gets one
        automatic handover review. Stopping the watcher stops the reviews
        it started and does not count them as lost."""
        self.attest(self.USER_TURN)
        rw=self.app.load("review_watch_app_test",ENGINE/"scripts/lib/review_watch.py")
        worker=self.call("prepare",self.args)
        target=self.start_fixture_worker(worker,"watched-worker")
        (target/"result.txt").write_text("FICTIONAL")
        self.app.git(target,"add","result.txt")
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Fictional result")
        # The fake records each call in "review calls being written" and moves it whole into
        # "review calls" (one rename) only once args and partition are written: the watcher
        # starts it and returns at once, so a call read before then is half written (nightly
        # 20261010T014856Z-dcdee3e7: FileNotFoundError on args).
        calls=self.root/"review calls";calls.mkdir()
        writing=self.root/"review calls being written";writing.mkdir()
        fake=self.root/"fake second-review.sh"
        fake.write_text('#!/bin/bash\nd="$(mktemp -d "%s/call.XXXXXX")"\nprintf "%%s\\n" "$@" > "$d/args"\n'
                        'printf "%%s" "$RICHOS_WORKSPACES_DIR" > "$d/partition"\nmv "$d" "%s/"\nexec sleep 30\n'
                        % (writing,calls))
        state=self.root/"engine-state";claude=self.root/"claude";claude.write_text("#!/bin/sh\n");claude.chmod(0o755)
        # The user's turn started this job in this run, so the app's one rule has let a turn
        # through in this chat (richos-core turn_gate.rs writes this record).
        (state/"turn-gate.json").write_text(json.dumps({"version":1,"since_ms":0,"open":[{"entity_id":"depot","thread_id":"thread-a"}]}))
        os.environ.update({"REVIEW_WATCH_SECOND_REVIEW":str(fake)})
        accounts=self.root/"claude-accounts.json"
        a=type("A",(),{"app_state":str(state),"claude":str(claude),"accounts":str(accounts),"codex_reviews":"","status":False,"tick":True})
        import time as _t
        def look(minutes):
            """Every call started so far, written in full or not, by name: the one being
            written is read first, so a call moved in between is seen once, never missed."""
            os.environ["REVIEW_WATCH_NOW"]=str(_t.time()+minutes*60)
            rw.app_mode(a,str(ENGINE))
            names={p.name for p in writing.iterdir()}
            return sorted(names|{p.name for p in calls.iterdir()})
        def written(name):
            """The call `name` once the fake has written it in full (bounded at 30 s)."""
            deadline=_t.monotonic()+30
            while not (calls/name).is_dir() and _t.monotonic()<deadline:_t.sleep(0.05)
            self.assertTrue((calls/name).is_dir(),"the fake never finished writing call %s"%name)
            return calls/name
        self.assertEqual(look(5),[],"a review started five minutes in")
        started=look(61)
        self.assertEqual(len(started),1)
        started=[written(started[0])]
        args=(started[0]/"args").read_text().split("\n")
        self.assertEqual(args[args.index("--trigger")+1],"long-job")
        self.assertEqual(args[args.index("--reviewer")+1],"claude")
        self.assertEqual(args[args.index("--claude")+1],str(claude))
        # The app's account list, which second-review reads when the reviewer starts (the real
        # second review of 802194f0e, finding 1; second-review.test.sh C15 runs that through).
        self.assertEqual(args[args.index("--accounts")+1],str(accounts))
        self.assertEqual(Path(args[args.index("--words-file")+1]).read_text(),self.USER_TURN)
        self.assertEqual((started[0]/"partition").read_text(),os.environ["RICHOS_WORKSPACES_DIR"])
        self.assertEqual(len(look(62)),1,"one tip reviewed twice at once")
        # The host's quit: the watcher stops what it started, recorded as stopped, never lost.
        lock,=Path(rw.app_paths(state)["watch"]).joinpath("locks").glob("*.lock")
        pid=json.loads(lock.read_text())["pid"]
        watcher=rw.Watcher(str(ENGINE),"",rw.AppWorld(str(ENGINE),str(state),str(claude)))
        watcher.children[pid]=type("Child",(),{"poll":lambda self:None if _alive(pid) else 0})()
        watcher.stop_own(_t.time())
        self.assertFalse(_alive(pid),"the review outlived the watcher's quit")
        attempts=[json.loads(l) for l in (Path(rw.app_paths(state)["watch"])/"attempts.jsonl").read_text().splitlines()]
        self.assertEqual([x["outcome"] for x in attempts],["stopped"])
        # Finishing the job starts one automatic handover review, on the selected backend.
        self.finish_fixture_worker("watched-worker")
        setting=state.parent/"codex-reviews.json";setting.write_text('{"on":true}')
        a.codex_reviews=str(setting)
        handed=look(200)
        self.assertEqual(len(handed),2)
        new=written(next(name for name in handed if name!=started[0].name))
        args=(new/"args").read_text().split("\n")
        self.assertEqual(args[args.index("--trigger")+1],"handover")
        self.assertEqual(args[args.index("--reviewer")+1],"auto")
        self.assertEqual(len(look(201)),2,"another handover review started for the same tip")
        pid=json.loads(lock.read_text())["pid"]
        watcher.children[pid]=type("Child",(),{"poll":lambda self:None if _alive(pid) else 0})()
        watcher.stop_own(_t.time())
        self.assertFalse(_alive(pid),"the handover review outlived its watcher")

    def test_review_exact_commit_integration_recovery_and_dirty_checkout_preservation(self):
        worker=self.call("prepare",self.args)
        target=self.start_fixture_worker(worker,"fixture-worker")
        (target/"result.txt").write_text("FICTIONAL")
        self.app.git(target,"add","result.txt")
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Fictional result")
        commit=self.app.git(target,"rev-parse","HEAD")
        self.finish_fixture_worker("fixture-worker")
        reviewer=self.call("prepare",{**self.args,"request_id":"review-one","role":"reviewer","teammate":"frank","review_of":worker["id"],"title":"Review fictional result","brief":"Review the exact result.txt change; do not modify any files."})
        # Slice 2: Frank reviews as himself, on his own model, carrying the reviewer duty.
        self.assertTrue(reviewer["name"].startswith("frank-opus-high-"))
        self.assertEqual(reviewer["agent_call"]["subagent_type"],"richos-app-engine:frank")
        self.assertIn(DUTY_TOP["reviewer"],self.stored_call(reviewer)["prompt"])
        review_target=self.start_fixture_worker(reviewer,"fixture-reviewer")
        self.assertEqual(self.app.git(review_target,"rev-parse","HEAD"),commit)
        self.finish_fixture_worker("fixture-reviewer","RICHOS_REVIEW "+json.dumps({"commit":commit,"verdict":"passed","checks":["synthetic reviewer observation"]}))
        args={"worker_id":worker["id"],"reviewer_id":reviewer["id"]}
        (self.repo/"unrelated.txt").write_text("KEEP")
        with self.assertRaisesRegex(ValueError,"dirty"):self.call("integrate",args)
        self.assertEqual((self.repo/"unrelated.txt").read_text(),"KEEP")
        self.assertFalse((self.repo/"result.txt").exists())
        (self.repo/"unrelated.txt").unlink()
        original=self.app.W.merge_and_land
        def crash_after_merge(*argv,**kw):
            original(*argv,**kw)
            raise RuntimeError("synthetic crash after the merge")
        with patch.object(self.app.W,"merge_and_land",side_effect=crash_after_merge), \
                patch.object(self.app.W,"remove_workspace",return_value=(False,"synthetic busy workspace")):
            with self.assertRaisesRegex(RuntimeError,"synthetic crash"):self.call("integrate",args)
        self.assertEqual((self.repo/"result.txt").read_text(),"FICTIONAL")
        with patch.object(self.app.W,"remove_workspace",return_value=(False,"synthetic busy workspace")):
            pending=self.call("integrate",args)
        self.assertTrue(pending["work_integrated"])
        self.assertTrue(pending["cleanup_pending"])
        self.assertTrue(target.exists())
        with self.assertRaisesRegex(ValueError,"cleanup"):
            self.call("complete",{"obligation_id":"fixture-task","worker_ids":[worker["id"]]})
        result=self.call("integrate",args)
        self.assertTrue(result["work_integrated"]);self.assertFalse(result["obligation_closed"])
        self.assertEqual(result["cleanup_pending"],[])
        self.assertFalse(target.exists());self.assertFalse(review_target.exists())
        # THE SAME LAND, REPEATED, IS THE SAME ANSWER — except for this call's
        # own observation of the lock, which is not a fact about the work: it is
        # how long THIS call waited for the repository and where it waited. That
        # was compared too until 2026-09-17 and made this assertion flaky within
        # hours of the lock landing (`land_lock.landed.at` is a whole-second ISO
        # stamp, so two calls either side of a second boundary differed; measured
        # red on pristine f5157115). The land itself is now recorded in the
        # append-only history beside the lock, which the repeat does not touch.
        again=self.call("integrate",args)
        self.assertEqual({k:v for k,v in again.items() if k!="land_lock"},
                         {k:v for k,v in result.items() if k!="land_lock"})
        self.assertEqual(again["land_lock"]["repository"],result["land_lock"]["repository"])
        self.assertLess(again["land_lock"]["waited_seconds"],1.0)
        records=self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"inspect","binding":self.scope["binding"],"query":{"section":"work"}})["records"]
        # The persisted authority event is the proof even if brief projection omits terminal work.
        store=self.app.ECS.EventStore(self.root/"ecs")
        with contextlib.closing(store.connect()) as conn:
            row=conn.execute("SELECT status FROM ecs_work_units WHERE external_id=?",(worker["id"],)).fetchone()
            self.assertEqual(row["status"],"completed")
            review_row=conn.execute("SELECT status FROM ecs_work_units WHERE external_id=?",(reviewer["id"],)).fetchone()
            self.assertEqual(review_row["status"],"completed")
        completion={"obligation_id":"fixture-task","worker_ids":[worker["id"]]}
        with self.assertRaisesRegex(ValueError,"every final worker"):
            self.call("complete",{**completion,"worker_ids":[reviewer["id"]]})
        with self.assertRaisesRegex(ValueError,"every final worker"):
            self.call("complete",{**completion,"worker_ids":[worker["id"],reviewer["id"]]})
        original_execute=self.app.ECS.execute
        def crash_after_close(root,request):
            answer=original_execute(root,request)
            if request["command"]=="complete-obligation":
                raise RuntimeError("synthetic crash after completion commit")
            return answer
        with patch.object(self.app.ECS,"execute",side_effect=crash_after_close):
            with self.assertRaisesRegex(RuntimeError,"synthetic crash"):
                self.call("complete",completion)
        # A new visible turn retries the original intent after ECS committed.
        old_binding=self.scope["binding"]
        binding=original_execute(self.root/"ecs",{"protocol":1,"command":"bind",
            "scope":{**{k:v for k,v in old_binding.items() if k!="revision"},"turn_id":"completion-retry"},
            "expected_revision":old_binding["revision"],"source_ref":"ledger:thread-a:completion-retry","request_id":"completion-retry"})["binding"]
        self.scope["binding"]=binding;self.scope_path.write_text(json.dumps(self.scope))
        completed=self.call("complete",completion)
        self.assertTrue(completed["obligation_closed"])
        self.assertFalse(completed["published"])
        self.assertEqual(self.call("complete",completion),completed)
        item=original_execute(self.root/"ecs",{"protocol":1,"command":"inspect","binding":binding,"query":{"item_id":"fixture-task"}})["item"]
        self.assertEqual(item["status"],"completed")
        with contextlib.closing(store.connect()) as conn:
            self.assertEqual(conn.execute("SELECT count(*) FROM ecs_events WHERE event_type='continuity.item_closed'").fetchone()[0],1)
        self.scope["actions_allowed"]=False;self.scope_path.write_text(json.dumps(self.scope))
        with self.assertRaisesRegex(ValueError,"visible app turn"):self.call("complete",completion)

    def test_rejected_review_then_continuation_cleans_the_complete_review_chain(self):
        worker=self.call("prepare",self.args)
        target=self.start_fixture_worker(worker,"wrong-worker")
        (target/"result.txt").write_text("WRONG")
        self.app.git(target,"add","result.txt")
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Incorrect fictional result")
        wrong=self.app.git(target,"rev-parse","HEAD");self.finish_fixture_worker("wrong-worker")
        reviewer=self.call("prepare",{**self.args,"request_id":"reject-review","role":"reviewer","review_of":worker["id"],"title":"Review result","brief":"Verify the fictional requirement."})
        rejected_target=self.start_fixture_worker(reviewer,"reject-reviewer")
        self.finish_fixture_worker("reject-reviewer","RICHOS_REVIEW "+json.dumps({"commit":wrong,"verdict":"changes-requested","checks":["result is WRONG, expected FICTIONAL"]}))
        with self.assertRaisesRegex(ValueError,"passing review"):
            self.call("integrate",{"worker_id":worker["id"],"reviewer_id":reviewer["id"]})
        self.assertFalse((self.repo/"result.txt").exists())
        revised=self.call("prepare",{**self.args,"request_id":"revise-result","continue_of":worker["id"]})
        revised_target=self.start_fixture_worker(revised,"correct-worker")
        (revised_target/"result.txt").write_text("FICTIONAL")
        self.app.git(revised_target,"add","result.txt")
        self.app.git(revised_target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Correct fictional result")
        correct=self.app.git(revised_target,"rev-parse","HEAD");self.finish_fixture_worker("correct-worker")
        final_review=self.call("prepare",{**self.args,"request_id":"final-review","role":"reviewer","review_of":revised["id"],"title":"Review corrected result","brief":"Verify the corrected requirement."})
        final_target=self.start_fixture_worker(final_review,"accept-reviewer")
        self.finish_fixture_worker("accept-reviewer","RICHOS_REVIEW "+json.dumps({"commit":correct,"verdict":"passed","checks":["result is FICTIONAL"]}))
        result=self.call("integrate",{"worker_id":revised["id"],"reviewer_id":final_review["id"]})
        self.assertEqual(result["cleanup_pending"],[])
        for path in (target,rejected_target,revised_target,final_target):self.assertFalse(path.exists(),str(path))
        self.assertEqual((self.repo/"result.txt").read_text(),"FICTIONAL")
        self.assertTrue(self.call("complete",{"obligation_id":"fixture-task","worker_ids":[revised["id"]]})["obligation_closed"])

    def test_completion_refuses_prepared_and_unreviewed_work(self):
        worker=self.call("prepare",self.args)
        args={"obligation_id":"fixture-task","worker_ids":[worker["id"]]}
        # A preparation of this turn that nothing refused may be dispatched next, so it is
        # unresolved work (Tom's review of c2ad4fb8c); the refused completion settles nothing,
        # and it can still be dispatched.
        with self.assertRaisesRegex(ValueError,"unresolved execution"):self.call("complete",args)
        self.assertEqual(self.records()[0]["status"],"prepared")
        self.start_fixture_worker(worker,"unfinished")
        self.finish_fixture_worker("unfinished")
        with self.assertRaisesRegex(ValueError,"cleanup"):self.call("complete",args)
        item=self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"inspect","binding":self.scope["binding"],"query":{"item_id":"fixture-task"}})["item"]
        self.assertNotEqual(item["status"],"completed")

    def test_another_thread_cannot_read_or_dispatch_through_this_provider(self):
        ready=self.call("prepare",self.args)
        other={**self.scope,"binding":{**self.scope["binding"],"thread_id":"thread-b"}}
        self.scope_path.write_text(json.dumps(other))
        with self.assertRaisesRegex(ValueError,"partition"):self.call("inspect")

    def test_a_prepared_worker_is_dispatched_in_the_background_because_nothing_else_works(self):
        """The invariant candidate .10 exposed, and the one this was changed to and back.

        `run_in_background: True` carried no comment and no test of its own, so it read like
        an accident. It is not: `guard-worktree-isolation.sh` clause 7b refuses a file-capable
        spawn with `False`, and `workspaces.py`'s `bind_agent` — the only thing that joins the
        platform's agent id to this receipt — runs at `PostToolUse[Agent]`, which a synchronous
        call does not deliver until the worker has already finished. Measured with `False` on
        a real provider: `SubagentStart` arrived and then every one of the worker's own tool
        calls was refused with *"worker identity has not joined its app receipt"*.

        Waiting for the helper is therefore the host's (`work_host.rs`'s `run_one` step 3b),
        and this assertion exists so the next reader changes the host rather than this line.
        """
        ready=self.call("prepare",self.args)
        self.assertEqual(ready["agent_call"]["run_in_background"],True)

    def test_uncertain_preparation_is_retained_and_not_repeated(self):
        with patch.object(self.app,"run",side_effect=TimeoutError("synthetic uncertain command")):
            with self.assertRaises(TimeoutError):self.call("prepare",self.args)
        result=self.call("prepare",self.args)
        self.assertEqual(result["status"],"unknown");self.assertNotIn("agent_call",result)
    def test_ecs_outbox_reconciles_after_commit_before_local_receipt_and_new_turn(self):
        original=self.app.ECS.execute
        def interrupted(root,request):
            result=original(root,request)
            if request["command"]=="observe":raise RuntimeError("synthetic crash after ECS commit")
            return result
        with patch.object(self.app.ECS,"execute",side_effect=interrupted):
            with self.assertRaisesRegex(RuntimeError,"synthetic crash"):self.call("prepare",self.args)
        binding=original(self.root/"ecs",{"protocol":1,"command":"bind","scope":{**{k:v for k,v in self.scope["binding"].items() if k!="revision"},"turn_id":"turn-b"},"expected_revision":self.scope["binding"]["revision"],"source_ref":"ledger:thread-a:turn-b","request_id":"bind-second"})["binding"]
        self.scope["binding"]=binding;self.scope_path.write_text(json.dumps(self.scope))
        result=self.records()[0]
        self.assertEqual(result["status"],"unknown");self.assertNotIn("ecs_pending",result)
        work=original(self.root/"ecs",{"protocol":1,"command":"inspect","binding":binding,"query":{"section":"work"}})
        self.assertEqual(len(work["records"]),1)
    # ---------------------------------------------------------------- the work seat
    def bind_seat(self,seat,turn,audience="worker",session=None,revision=None):
        return self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"bind","seat":seat,
            "scope":{"entity_id":"depot","thread_id":"thread-a","session_id":session or ("session-"+turn),
                     "turn_id":turn,"audience":audience},
            "request_id":"bind-"+(seat or "ceo")+"-"+turn,"source_ref":"ledger:thread-a:"+turn,
            "expected_revision":revision})["binding"]

    def three_ceo_turns(self):
        """His next three sentences. Each one rewrites HIS cursor and bumps it."""
        for number in (2,3,4):
            self.scope["binding"]=self.bind_seat(None,"turn-%d"%number,audience="ceo",
                                                 session=self.session,revision=number-1)
            self.scope_path.write_text(json.dumps(self.scope))
        self.assertEqual(self.scope["binding"]["revision"],4)

    def work_lease(self,assignment="fixture-task",seat=None):
        """A background lease's own scope file: its own seat, one per assignment.

        Its turn_id IS the assignment, because a request cannot outlive a turn id
        and a background assignment has to (5.3). Its grant stands while no turn
        is open, which is the whole reason the work tools are reachable at all.
        """
        seat = seat or ("work-seat:"+assignment)
        binding = self.bind_seat(seat,assignment)
        path = self.root/("work-scope-"+assignment+".json")
        path.write_text(json.dumps({**self.scope,"binding":binding,"seat":seat}))
        return path,seat

    def test_reused_work_lease_cannot_inspect_or_land_another_assignment(self):
        ready=self.call("prepare",self.args)
        current,_=self.work_lease()
        self.assertEqual([r["id"] for r in self.records(current)],[ready["id"]])
        self.assertEqual([line.split()[1] for line in self.app.call(current,"inspect",{})["jobs"]],[ready["name"]])
        other,_=self.work_lease("another-assignment")
        self.assertEqual(self.app.call(other,"inspect",{}),{"jobs":[]})
        self.assertEqual(self.app.call(other,"inspect",{"id":ready["id"]}),{"records":[]})
        with patch.object(self.app,"land_lock") as lock:
            with self.assertRaisesRegex(ValueError,"another assignment"):
                self.app.call(other,"integrate",{"worker_id":ready["id"],"reviewer_id":"unread"})
            lock.assert_not_called()
        # The conversation still owns the combined history.
        self.assertEqual(len(self.records()),1)

    def test_a_background_assignment_still_reports_after_three_ceo_turns(self):
        """Acceptance 7.2, and the half that fails is the REPORT, not the read.

        A running process that can no longer speak looks identical to a healthy one
        from the outside, which is exactly why this gate went unnoticed twice. So
        this walks it with the tool that WRITES.
        """
        ready=self.call("prepare",self.args)
        self.app.dispatch_intent(self.scope,{"session_id":self.session,
            "tool_use_id":"actual-native-id","tool_input":ready["agent_call"]})
        work,seat = self.work_lease()
        self.three_ceo_turns()
        store=self.store()
        # THE TRAP THIS TEST EXISTS TO AVOID: with the two rows left sitting at the
        # same revision the broken form passes. His row is at 4 and the assignment's
        # is at 1, and only then is the report below a real question.
        self.assertEqual((dict(store.current_context())["revision"],
                          dict(store.current_context(seat))["revision"]),(4,1))
        before=len(self.events(store,"work_unit.upserted"))
        # The assignment speaks. This appends work_unit.upserted, which is fenced
        # against the row belonging to the event's own person.
        self.assertEqual(self.records(work)[0]["status"],"dispatching")
        wrote=self.events(store,"work_unit.upserted")
        self.assertEqual(len(wrote),before+1)
        self.assertEqual(wrote[-1]["person_id"],seat)
        # And his own conversation still sees the background record, because the
        # entity and the thread stay single and shared.
        units=self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"inspect",
            "binding":self.scope["binding"],"query":{"section":"work"}})["records"]
        self.assertEqual([row["status"] for row in units],["assigned"])

    def store(self):
        sys.path.insert(0,str(ENGINE/"ecs/core"))
        from ecs_core import EventStore
        return EventStore(self.root/"ecs")

    def events(self,store,event_type):
        conn=store.connect()
        try:
            return [dict(row) for row in conn.execute(
                "SELECT person_id FROM ecs_events WHERE event_type=? ORDER BY sequence",
                (event_type,)).fetchall()]
        finally:
            conn.close()

    def test_every_request_from_a_work_lease_carries_its_seat(self):
        self.call("prepare",self.args)
        work,seat = self.work_lease()
        seen=[]
        real=self.app.ECS.execute
        def watch(root,request):
            seen.append(request.get("seat"));return real(root,request)
        with patch.object(self.app.ECS,"execute",watch):
            self.app.call(work,"inspect",{})
            self.assertTrue(seen and all(value==seat for value in seen),seen)
            # The control that makes the assertion mean something: the same tool on
            # the conversation's scope names no seat at all, so a seat can never be
            # something this adapter supplies by default.
            seen.clear();self.call("inspect")
            self.assertTrue(seen and all(value is None for value in seen),seen)

    def test_a_work_lease_prepares_against_the_obligation_its_scope_carries_and_never_one_it_names(self):
        """The fourth way a background job stalled, 2026-09-18.

        The whole flow ran for real for the first time on 2026-09-18 and got as
        far as this call and no further. The work lease's brief names the
        repositories and the title and no identifier at all, deliberately; this
        tool required an ``obligation_id``; so the model supplied the only thing
        it could, a guess. It invented ``obl-add-notes-line`` where the real
        obligation was ``qa-notes-line`` and was refused in 8 ms with "item is
        absent or outside the active scope". Nothing was prepared, no worker ran,
        and the fixture repository never gained its commit.

        Arm B is the one that matters, and it is deliberately not "a wrong id is
        refused": a wrong id must be IGNORED, because the scope already holds the
        right one. It reuses arm A's ``request_id``, so if the invented id had
        reached ``normalized`` at all the call would refuse with "already used
        for different work" instead of returning arm A's own record.

        Arms C and D are the controls. Without C the derivation could have been a
        blanket "obligation_id is optional now"; without D it could have been
        "any work scope prepares anything".
        """
        work, _ = self.work_lease()
        # A. The lease names nothing. The scope's own binding answers.
        first = self.app.call(work, "prepare", {key: value for key, value in self.args.items()
                                                if key != "obligation_id"})
        self.assertEqual(first["status"], "prepared")
        self.assertEqual(self.records()[0]["request"]["obligation_id"], "fixture-task")

        # B. The lease names the WRONG one, which is exactly what happened. The
        #    scope wins and the invented id is nowhere in the receipt.
        again = self.app.call(work, "prepare", {**self.args, "obligation_id": "obl-add-notes-line"})
        self.assertEqual(again["id"], first["id"])
        self.assertEqual(self.record_of(again)["request"]["obligation_id"], "fixture-task")
        self.assertNotIn("obl-add-notes-line", json.dumps(self.records()))

        # C. CONTROL -- a conversation scope carries no obligation in its binding
        #    (its turn_id is a TURN), so there the argument is still required and
        #    a wrong one is still refused by the ECS read.
        with self.assertRaisesRegex(ValueError, "obligation_id must be a nonempty bounded string"):
            self.call("prepare", {key: value for key, value in self.args.items()
                                  if key != "obligation_id"})
        with self.assertRaises(Exception):
            self.call("prepare", {**self.args, "request_id": "ceo-wrong",
                                  "obligation_id": "obl-add-notes-line"})

        # D. CONTROL -- deriving is not the same as trusting. A work scope bound
        #    to an obligation that does not exist is refused exactly as before,
        #    and nothing is prepared for it.
        absent, _ = self.work_lease(assignment="no-such-assignment")
        with self.assertRaises(Exception):
            self.app.call(absent, "prepare", {**self.args, "request_id": "absent-one"})
        self.assertEqual(len(self.records()), 1)

    def test_a_work_lease_completes_the_obligation_its_scope_carries(self):
        """The same derivation on the call that CLOSES the assignment.

        Fixing only ``prepare`` would have moved the defect one step later and
        made it harder to see: a job that did every piece of its work and then
        named the wrong obligation here leaves the obligation open, and the app's
        settle reading reports a failure over work that actually landed.

        The refusal asserted below is the completion gate doing its own job (a
        preparation that never ran is no final worker), reached only because the
        obligation resolved -- an invented id would have been refused earlier and
        for a different reason, which is what the second arm pins.
        """
        worker = self.call("prepare", self.args)
        work, _ = self.work_lease()
        with self.assertRaisesRegex(ValueError, "every final worker"):
            self.app.call(work, "complete", {"worker_ids": [worker["id"]]})
        # The same call naming a guess reaches the same gate: the scope wins and
        # the guess is never read.
        with self.assertRaisesRegex(ValueError, "every final worker"):
            self.app.call(work, "complete", {"obligation_id": "obl-add-notes-line",
                                             "worker_ids": [worker["id"]]})
        # CONTROL: on the conversation's scope the argument is still required.
        with self.assertRaisesRegex(ValueError, "obligation_id must be a nonempty bounded string"):
            self.call("complete", {"worker_ids": [worker["id"]]})

    def test_orphan_seats_are_reconciled_and_an_open_assignment_keeps_its_own(self):
        """6.3a. Settled, absent or unknown goes; open stays; his is never touched."""
        self.call("prepare",self.args)
        self.work_lease()                                   # an OPEN assignment
        self.work_lease(assignment="no-such-assignment")    # an ABSENT one
        self.three_ceo_turns()
        report=self.call("inspect")["seats"]
        self.assertEqual([row["assignment"] for row in report["retained"]],["fixture-task"])
        self.assertEqual([(row["assignment"],row["reason"]) for row in report["released"]],
                         [("no-such-assignment","absent")])
        self.assertEqual(report["unreconciled"],[])
        # His own cursor is still there, and it was never a candidate: a work seat is
        # identified by its own audience, never as "everything that is not his".
        seats=self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"seats",
            "binding":self.scope["binding"]})["seats"]
        self.assertEqual(sorted(row["person_id"] for row in seats),
                         ["ceo-default","work-seat:fixture-task"])
        # Now settle the assignment the way a completion does, and its seat goes too.
        store=self.store()
        item=self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"inspect",
            "binding":self.scope["binding"],"query":{"item_id":"fixture-task"}})["item"]
        store.append("continuity.item_closed",entity_id="depot",thread_id="thread-a",
            session_id=self.session,active_context_revision=self.scope["binding"]["revision"],
            actor_kind="authority_adapter",actor_id="richos-provider-v1",
            source_ref="app-completion:fixture",idempotency_key="fixture-close",
            expected_revision=int(item["revision"]),
            payload={"item_id":"fixture-task","status":"completed","evidence_ref":"app-completion:fixture"})
        report=self.call("inspect")["seats"]
        self.assertEqual([(row["assignment"],row["reason"]) for row in report["released"]],
                         [("fixture-task","settled")])
        self.assertEqual(report["retained"],[])

    def ceo_thread_seat(self,thread,turn="turn-1",revision=None):
        """His front desk for ANOTHER conversation thread, bound the way that
        thread's own front desk binds it: the derived seat, its own thread, the
        ceo audience."""
        seat="ceo-thread:"+thread
        self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"bind","seat":seat,
            "scope":{"entity_id":"depot","thread_id":thread,"session_id":"session-"+thread,
                     "turn_id":turn,"audience":"ceo"},
            "request_id":f"bind-{seat}-{turn}","source_ref":f"ledger:{thread}:{turn}",
            "expected_revision":revision})
        return seat

    def ledger(self,*threads):
        """The production ledger is in app data, beside engine-state (V5-12)."""
        path=Path(os.environ["RICHOS_APP_STATE"]).parent/"conversation-ledger.jsonl"
        path.parent.mkdir(parents=True,exist_ok=True)
        path.write_text("".join(json.dumps({"event":"ThreadCreated","thread_id":t,
            "title":"a conversation","at":1}) +"\n" for t in threads)
            # A turn record between them, so the reader is walking a real ledger
            # and not a list of thread rows.
            + json.dumps({"event":"TurnStarted","turn_id":"t-1","thread_id":threads[0] if threads else "",
                          "at":2})+"\n")
        return path

    def test_thread_seats_read_app_data_ledger_instead_of_an_engine_state_decoy(self):
        live=self.ceo_thread_seat("thread-live")
        orphan=self.ceo_thread_seat("thread-orphan")
        self.ledger("thread-a","thread-live")
        # A stale file in the old location must not decide which live seat to release.
        decoy=self.app.state()/"conversation-ledger.jsonl"
        decoy.write_text(json.dumps({"event":"ThreadCreated","thread_id":"thread-orphan"})+"\n")
        self.assertEqual(self.app.conversation_threads(),{"thread-a","thread-live"})
        report=self.call("inspect")["seats"]
        self.assertEqual([(row["seat"],row["reason"]) for row in report["released"]],[(orphan,"thread absent")])
        self.assertIn(live,[row["seat"] for row in report["retained"]])
        self.assertEqual(report["unreconciled"],[])

    def test_his_orphan_thread_seat_is_reconciled_and_a_live_threads_never_is(self):
        """HIS SEAT IS ONE PER CONVERSATION THREAD, and until 2026-09-17 nothing
        would ever have reconciled one: `reconcile_seats` enumerated every seat
        and then skipped everything whose audience was not `worker`, so an
        orphan thread seat -- a seat for a thread the app's own record has never
        heard of -- would have lived forever.

        The question asked of one of his is NOT `assignment_state`: it has no
        assignment. It is whether that conversation thread still exists, which
        only the app knows (ecs/CONTRACT.md), so it is read from the app's own
        conversation ledger. Every case below is paired with the one fact
        changed:

          a live thread's seat   -> KEPT, and the ledger is the only difference
          a dead thread's seat   -> RELEASED, with the revision it was
                                    enumerated at, which is the store's own
                                    independent liveness proof
          ceo-default            -> refused by name, and still there afterwards
          the ledger unreadable  -> reported as unreconciled, never released:
                                    absence is not evidence
        """
        mine=self.ceo_thread_seat("thread-a")          # THIS conversation's own seat
        live=self.ceo_thread_seat("thread-live")
        dead=self.ceo_thread_seat("thread-dead")
        def seats():
            return sorted(row["person_id"] for row in self.app.ECS.execute(self.root/"ecs",
                {"protocol":1,"command":"seats","binding":self.scope["binding"]})["seats"])
        self.assertEqual(seats(),sorted(["ceo-default",mine,live,dead]))
        # THE UNDECIDABLE CASE FIRST, and it is the control for every release
        # below: with no ledger to read, NOTHING is released. The seat of the
        # conversation this is running IN is not even a candidate -- it is kept
        # on a fact that needs no file.
        report=self.call("inspect")["seats"]
        self.assertEqual(report["released"],[])
        self.assertEqual(sorted(row["seat"] for row in report["unreconciled"]),sorted([live,dead]))
        self.assertIn("could not be read",report["unreconciled"][0]["reason"])
        self.assertIn((mine,"this conversation"),
                      [(row["seat"],row.get("reason")) for row in report["retained"]])
        self.assertEqual(seats(),sorted(["ceo-default",mine,live,dead]))
        # NOW THE APP'S RECORD EXISTS AND NAMES ONE OF THE TWO. That single fact
        # decides them in opposite directions.
        self.ledger("thread-a","thread-live")
        report=self.call("inspect")["seats"]
        self.assertEqual([(row["seat"],row["reason"]) for row in report["released"]],
                         [(dead,"thread absent")])
        self.assertIn((live,"open"),[(row["seat"],row.get("reason")) for row in report["retained"]])
        self.assertEqual(report["unreconciled"],[])
        # HIS LEGACY CURSOR IS UNTOUCHED, and so are the live thread's seat and
        # this conversation's own.
        self.assertEqual(seats(),sorted(["ceo-default",mine,live]))
        # AND IT IS REFUSED BY NAME, not merely left alone by a filter: asked
        # directly, for his legacy cursor, the store says no.
        with self.assertRaisesRegex(Exception,"never reconciled away"):
            self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"release-seat",
                "binding":self.scope["binding"],"person_id":"ceo-default","reason":"never",
                "request_id":"refuse-default","source_ref":"app-reconcile:refuse-default"})
        self.assertEqual(seats(),sorted(["ceo-default",mine,live]))

    def test_a_seat_that_cannot_be_released_is_reported_rather_than_ignored(self):
        self.work_lease(assignment="no-such-assignment")
        real=self.app.ecs
        def refuse(scope,request):
            if request["command"]=="release-seat": raise ValueError("the store is locked by another writer")
            return real(scope,request)
        with patch.object(self.app,"ecs",refuse):
            report=self.call("inspect")["seats"]
        self.assertEqual(report["released"],[])
        self.assertEqual([row["seat"] for row in report["unreconciled"]],
                         ["work-seat:no-such-assignment"])
        self.assertIn("locked by another writer",report["unreconciled"][0]["reason"])
        # The positive control: without the refusal the very same seat IS released,
        # so the report above is a real failure and not a permanently broken path.
        self.assertEqual([row["seat"] for row in self.call("inspect")["seats"]["released"]],
                         ["work-seat:no-such-assignment"])

    def test_a_work_lease_cannot_reconcile_seats_or_write_his_continuity(self):
        work,seat = self.work_lease()
        self.three_ceo_turns()
        self.assertNotIn("seats",self.app.call(work,"inspect",{}))
        binding=json.loads(work.read_text())["binding"]
        for command,fields in (("seats",{}),
                               ("release-seat",{"person_id":seat,"request_id":"r1",
                                                "source_ref":"reconcile:1"}),
                               ("brief",{}),
                               ("checkpoint",{"request_id":"c1","checkpoint":{"no_changes":True,
                                                                              "reason":"Test"}})):
            with self.assertRaisesRegex(Exception,"conversation's own seat"):
                self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":command,
                    "seat":seat,"binding":binding,**fields})
        # Control: every one of those four is fine on his own seat.
        for command,fields in (("seats",{}),("brief",{}),
                               ("checkpoint",{"request_id":"c1","checkpoint":{"no_changes":True,
                                                                              "reason":"Test"}})):
            self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":command,
                "binding":self.scope["binding"],**fields})

    # =======================================================================
    # THE LAND LOCK — ONE PER REPOSITORY, SHARED BY EVERY CONVERSATION
    # =======================================================================
    # BEFORE THIS EXISTED, reproduced by Frank from the engine's own identity
    # hash (docs/plans/two-riches-spec-2026-09-17-frank-check.md, item 3):
    #
    #   $ python3 -c 'import hashlib,json; f=lambda e,t: hashlib.sha256(
    #       json.dumps([e,t],separators=(",",":")).encode()).hexdigest();
    #       print(f("acme","thread-A")); print(f("acme","thread-B"))'
    #   b447822dc584e545fefdaf85c0415fcf229fc64b927a4b3aa2771726a8b5c344
    #   ad0ffd91066fe26a6aba8489bd6ef0ffe6233682f2316a473c9d940c4911924f
    #
    # Two threads, two lock files, both taken happily at the same moment, and
    # the `git merge --ff-only` under neither. These tests are the after-state.

    HOLDER_PROGRAM = (
        "import importlib.util,os,sys\n"
        "spec=importlib.util.spec_from_file_location('held_app',sys.argv[1])\n"
        "module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)\n"
        "scope={'binding':{'entity_id':os.environ.get('RICHOS_APP_ENTITY',''),"
        "'thread_id':sys.argv[3],'session_id':'holder-session'}}\n"
        "with module.land_lock(scope,sys.argv[2]):\n"
        "    sys.stdout.write('HELD\\n');sys.stdout.flush()\n"
        "    sys.stdin.readline()\n"
        "sys.stdout.write('RELEASED\\n');sys.stdout.flush()\n")

    PROBE_PROGRAM = (
        "import fcntl,os,sys\n"
        "fd=os.open(sys.argv[1],os.O_RDWR|os.O_CREAT,0o600)\n"
        "try: fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)\n"
        "except OSError: sys.exit(3)\n"
        "sys.exit(0)\n")

    def land_lock_free(self,path):
        """Can the lock be taken RIGHT NOW, asked from another process?

        Another process rather than this one on purpose: the whole question is
        whether a second conversation's back end would be held off, and a second
        conversation is a second process."""
        probe=subprocess.run([sys.executable,"-c",self.PROBE_PROGRAM,str(path)])
        self.assertIn(probe.returncode,(0,3),"the lock probe itself failed")
        return probe.returncode==0

    def start_land_lock_holder(self,repo,thread):
        """Hold the repository's land lock from a SECOND conversation — a second
        process, a second thread id, a second workspace partition — through the
        shipped `land_lock`, not a hand-rolled flock."""
        env={**os.environ,"RICHOS_APP_THREAD":thread,
             "RICHOS_WORKSPACES_DIR":str(self.root/"engine-state/workspaces"
                 /hashlib.sha256(json.dumps(["depot",thread],separators=(",",":")).encode()).hexdigest())}
        holder=subprocess.Popen([sys.executable,"-c",self.HOLDER_PROGRAM,str(ENGINE/"mega-lander/app.py"),str(repo),thread],
            stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True,env=env)
        self.addCleanup(self.release_land_lock_holder,holder)
        self.assertEqual(holder.stdout.readline().strip(),"HELD","the second conversation never took the lock")
        return holder

    def release_land_lock_holder(self,holder):
        if holder.poll() is not None: return
        try:
            holder.stdin.write("go\n");holder.stdin.flush()
        except (BrokenPipeError,ValueError):
            holder.kill()
        holder.wait(timeout=30)

    def automatic_worker(self, tag):
        self.app.git(self.repo,"config","user.name","Fixture")
        self.app.git(self.repo,"config","user.email","fixture@example.invalid")
        worker=self.call("prepare",{**self.args,"request_id":tag})
        target=self.start_fixture_worker(worker,tag)
        (target/"result.txt").write_text("FICTIONAL "+tag)
        self.app.git(target,"add","result.txt")
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm",tag)
        self.finish_fixture_worker(tag)
        return worker,target,self.app.git(target,"rev-parse","HEAD")

    def automatic_verdict(self, worker, commit, reviewer="codex", **overrides):
        fences=self.app.load("automatic_review_fences",ENGINE/"scripts/lib/operator_fences.py")
        work=self.app.W.recovery_work_key(self.app.W.load_agent(self.record_of(worker)["workspace_ref"]))
        home=self.root/"engine-state/second-review";home.mkdir(exist_ok=True)
        record=home/("review-"+reviewer);record.mkdir(exist_ok=True)
        row={"id":record.name,"repo":str(self.repo),"repo_id":fences.review_repo_identity(str(self.repo)),
             "tip":commit,"work":work,"trigger":"handover","verdict":"passed",
             "reviewer":reviewer,"record":str(record),**overrides}
        (record/"verdict.json").write_text(json.dumps({"row":row,"answer":{"findings":[]}}))
        (home/"reviews.jsonl").write_text(json.dumps(row)+"\n")
        return row

    def test_one_automatic_review_integrates_and_completes_without_a_reviewer_agent(self):
        self.assert_automatic_integration("codex")

    def test_automatic_claude_review_uses_the_same_integration_path(self):
        self.assert_automatic_integration("claude")

    def assert_automatic_integration(self, backend):
        worker,target,commit=self.automatic_worker("automatic-"+backend)
        self.automatic_verdict(worker,commit,backend)
        fences=self.app.load("automatic_gate",ENGINE/"scripts/lib/operator_fences.py")
        self.assertEqual(fences.review_gaps(str(self.root/"operator-reviews.jsonl"),[commit],str(self.repo)),{},
                         "the repository gate requested another review instead of consuming the app verdict")
        checker=self.root/"repository review check.py"
        checker.write_text("import importlib.util,sys\n"
            "s=importlib.util.spec_from_file_location('fences',%r)\n" % str(ENGINE/"scripts/lib/operator_fences.py")+
            "f=importlib.util.module_from_spec(s);s.loader.exec_module(f)\n"+
            "sys.exit(bool(f.review_gaps(%r,[%r],%r)))\n" % (str(self.root/"operator-reviews.jsonl"),commit,str(self.repo)))
        self.repository_hook("pre-merge-commit",shlex.quote(sys.executable)+" "+shlex.quote(str(checker))+"\n")
        due=self.app.W.due_set(self.session,self.app.W.pending(self.session,auto=False,dry=True))
        self.assertTrue(any(d["source"]=="automatic-review" and d["review"] for d in due),
                        "the existing watcher cannot tell the lead that the automatic review is ready: "+repr(due))
        args={"worker_id":worker["id"]}
        result=self.call("integrate",args)
        self.assertTrue(result["work_integrated"])
        self.assertEqual(result["commit"],commit)
        self.assertFalse(result["cleanup_pending"])
        # A retry consumes the same verdict, with no new reviewer preparation.
        self.assertTrue(self.call("integrate",args)["work_integrated"])
        self.assertFalse(any(r["request"]["role"]=="reviewer" for _,r in self.app.receipts(self.app.folder(self.scope))))
        self.assertTrue(self.call("complete",{"obligation_id":"fixture-task","worker_ids":[worker["id"]]})["obligation_closed"])

    def test_automatic_review_must_cover_the_exact_work_repository_and_handover(self):
        worker,target,commit=self.automatic_worker("automatic-refusals")
        before=self.app.git(self.repo,"rev-parse","HEAD")
        for bad in ({"tip":"0"*40},{"repo_id":"another-repository"},{"work":"another-assignment"},
                    {"trigger":"long-job"},{"verdict":"changes-requested"}):
            with self.subTest(bad=bad):
                self.automatic_verdict(worker,commit,**bad)
                with self.assertRaisesRegex(ValueError,"automatic independent review"):
                    self.call("integrate",{"worker_id":worker["id"]})
                self.assertEqual(self.app.git(self.repo,"rev-parse","HEAD"),before)
        self.automatic_verdict(worker,commit,verdict="changes-requested")
        due=self.app.W.due_set(self.session,self.app.W.pending(self.session,auto=False,dry=True))
        self.assertTrue(any(d["source"]=="review" for d in due),"changes requested never reached the existing watcher")
        row=self.automatic_verdict(worker,commit)
        (Path(row["record"])/"verdict.json").unlink()
        with self.assertRaisesRegex(ValueError,"automatic independent review"):
            self.call("integrate",{"worker_id":worker["id"]})
        self.assertEqual(self.app.git(self.repo,"rev-parse","HEAD"),before)

    def reviewed_pair(self,tag,repo=None,file="result.txt",revises=None):
        """A worker and a passing reviewer, both run-ended: the exact state
        `integrate` is called from."""
        spec={**self.args,"request_id":"prepare-"+tag}
        if repo: spec["repo"]=str(repo)
        worker=self.call("prepare", {**spec, "revises": revises} if revises else spec)
        target=self.start_fixture_worker(worker,tag+"-worker")
        (target/file).write_text("FICTIONAL "+tag)
        self.app.git(target,"add",file)
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Fictional "+tag)
        commit=self.app.git(target,"rev-parse","HEAD")
        self.finish_fixture_worker(tag+"-worker")
        reviewer=self.call("prepare",{**spec,"request_id":"review-"+tag,"role":"reviewer","review_of":worker["id"],
            "title":"Review "+tag,"brief":"Review the exact result.txt change; do not modify any files."})
        self.start_fixture_worker(reviewer,tag+"-reviewer")
        self.finish_fixture_worker(tag+"-reviewer","RICHOS_REVIEW "+json.dumps(
            {"commit":commit,"verdict":"passed","checks":["synthetic reviewer observation"]}))
        return {"worker_id":worker["id"],"reviewer_id":reviewer["id"]}

    def concurrent_reviewed_pairs(self,*jobs):
        """Two assignments whose workers RUN AT THE SAME TIME from the same tip,
        each then reviewed: the ordinary concurrent case. Every worker starts
        before any ends, because the engine refuses a new worker while finished
        work is pending (point 5) and one assignment has one unresolved worker.
        `jobs` is (tag, file); the first job is fixture-task and each later one
        gets its own accepted obligation. The committer is the repository's own
        configuration, which a merge commit needs; nothing supplies one."""
        for key,value in (("user.name","Fixture"),("user.email","fixture@example.invalid")):
            subprocess.run(["git","-C",str(self.repo),"config",key,value],check=True)
        started=[]
        for number,(tag,file) in enumerate(jobs):
            obligation="fixture-task" if number==0 else "fixture-task-"+tag
            if number:
                self.app.ECS.execute(self.root/"ecs",{"protocol":1,"command":"checkpoint","binding":self.scope["binding"],
                    "request_id":"accept-"+obligation,"checkpoint":{"statements":[{"verb":"commitment",
                    "fields":{"id":obligation,"title":"Create fictional "+tag}}]}})
            spec={**self.args,"request_id":"prepare-"+tag,"obligation_id":obligation}
            worker=self.call("prepare",spec)
            started.append((tag,file,spec,worker,self.start_fixture_worker(worker,tag+"-worker")))
        pairs=[]
        for tag,file,spec,worker,target in started:
            (target/file).write_text("FICTIONAL "+tag)
            self.app.git(target,"add",file)
            self.app.git(target,"commit","-qm","Fictional "+tag)
            commit=self.app.git(target,"rev-parse","HEAD")
            self.finish_fixture_worker(tag+"-worker")
            pairs.append((tag,spec,worker,commit))
        out=[]
        for tag,spec,worker,commit in pairs:
            reviewer=self.call("prepare",{**spec,"request_id":"review-"+tag,"role":"reviewer","review_of":worker["id"],
                "title":"Review "+tag,"brief":"Review the exact change; do not modify any files."})
            self.start_fixture_worker(reviewer,tag+"-reviewer")
            self.finish_fixture_worker(tag+"-reviewer","RICHOS_REVIEW "+json.dumps(
                {"commit":commit,"verdict":"passed","checks":["synthetic reviewer observation"]}))
            out.append(({"worker_id":worker["id"],"reviewer_id":reviewer["id"]},commit,spec["obligation_id"]))
        return out

    def test_a_second_reviewed_change_is_merged_after_the_first_moved_the_branch(self):
        """Part 4, finding 3. Two workers start from the same tip and change
        different files. The first lands on the tip they started from. The second used to be
        refused by an ancestry check whose whole message was Git's empty output
        ("engine operation refused"), which sent finished, reviewed work back for
        another implementation and review. It now lands by a merge commit whose
        second parent IS the reviewed commit, because Git merges the two cleanly."""
        (first,first_commit,first_task),(second,second_commit,second_task)=self.concurrent_reviewed_pairs(
            ("one","one.txt"),("two","two.txt"))
        start=self.app.git(self.repo,"rev-parse","main")
        # CONTROL: both really started from the same tip, and neither contains the other.
        self.assertEqual(self.app.git(self.repo,"merge-base",first_commit,second_commit),start)
        self.call("integrate",first)
        first_land=self.app.git(self.repo,"rev-parse","main")
        self.assertEqual(self.app.git(self.repo,"rev-parse",first_land+"^1"),start)
        self.assertEqual(self.app.git(self.repo,"rev-parse",first_land+"^2"),first_commit)
        landed_second=self.call("integrate",second)
        self.assertTrue(landed_second["work_integrated"])
        self.assertEqual(landed_second["commit"],second_commit)
        self.assertEqual(landed_second["cleanup_pending"],[])
        tip=self.app.git(self.repo,"rev-parse","main")
        self.assertEqual(self.app.git(self.repo,"rev-parse",tip+"^1"),first_land)
        self.assertEqual(self.app.git(self.repo,"rev-parse",tip+"^2"),second_commit)   # the reviewed commit, unrewritten
        self.assertEqual((self.repo/"one.txt").read_text(),"FICTIONAL one")
        self.assertEqual((self.repo/"two.txt").read_text(),"FICTIONAL two")
        self.assertEqual(self.app.git(self.repo,"status","--porcelain"),"")
        record=self.app.W.land_records(self.repo)[-1]
        self.assertEqual((record["before"],record["commit"],record["reviewed_commit"]),(first_land,tip,second_commit))
        # A repeated integrate merges nothing and records no second land.
        self.assertTrue(self.call("integrate",second)["work_integrated"])
        self.assertEqual(self.app.git(self.repo,"rev-parse","main"),tip)
        self.assertEqual(self.app.W.land_records(self.repo)[-1],record)
        self.assertIn(second_commit,landed_second["evidence_ref"])
        for task,args in ((first_task,first),(second_task,second)):
            self.assertTrue(self.call("complete",{"obligation_id":task,"worker_ids":[args["worker_id"]]})["obligation_closed"])

    def test_a_reviewed_change_that_conflicts_with_the_moved_branch_is_refused_by_name(self):
        """The reason the code gave still holds where it applies: no conflict is
        ever resolved here. The refusal now names the conflict instead of Git's
        empty ancestry answer, and nothing is left half merged."""
        (first,_,_),(second,_,_)=self.concurrent_reviewed_pairs(("left","result.txt"),("right","result.txt"))
        self.call("integrate",first)
        tip=self.app.git(self.repo,"rev-parse","main")
        with self.assertRaisesRegex(ValueError,"conflicts with it in result.txt"):
            self.call("integrate",second)
        self.assertEqual(self.app.git(self.repo,"rev-parse","main"),tip)
        self.assertEqual(self.app.git(self.repo,"status","--porcelain"),"")
        self.assertFalse(Path(self.app.git(self.repo,"rev-parse","--path-format=absolute","--git-path","MERGE_HEAD")).exists())
        self.assertEqual((self.repo/"result.txt").read_text(),"FICTIONAL left")

    # AN APP LAND GETS THE CHECKS A TERMINAL LAND GETS (plan item 6, 2026-10-21). The repository's
    # own hooks and its land fence are the repository's settings: these tests install them into the
    # fixture repository, never into the app, and the land must meet them as `git merge` from a
    # terminal does. Before, integrate ran Git with core.hooksPath=/dev/null and landed by
    # commit-tree plus a fast-forward, so no merge-time check and no fence ever saw an app land.

    def repository_hook(self,name,body,repo=None):
        hooks=Path(self.app.git(repo or self.repo,"rev-parse","--path-format=absolute","--git-common-dir"))/"hooks"
        hooks.mkdir(exist_ok=True)
        path=hooks/name;path.write_text("#!/bin/sh\n"+body);path.chmod(0o755)
        return path

    def test_an_app_land_runs_the_repositorys_own_merge_check_and_a_refusal_lands_nothing(self):
        args=self.reviewed_pair("gated")
        asked=self.root/"merge check asked";refuse=self.root/"merge check refuses";refuse.write_text("")
        self.repository_hook("pre-merge-commit",
            'echo asked >> %s\nif [ -e %s ]; then echo "FIXTURE MERGE CHECK: this land is refused" >&2; exit 1; fi\n'
            % (shlex.quote(str(asked)),shlex.quote(str(refuse))))
        tip=self.app.git(self.repo,"rev-parse","main")
        with self.assertRaisesRegex(ValueError,"FIXTURE MERGE CHECK: this land is refused"):
            self.call("integrate",args)
        self.assertEqual(asked.read_text().splitlines(),["asked"])             # the repository's check ran
        self.assertEqual(self.app.git(self.repo,"rev-parse","main"),tip)       # and nothing landed
        self.assertEqual(self.app.git(self.repo,"status","--porcelain","--untracked-files=all"),"")
        self.assertFalse(Path(self.app.git(self.repo,"rev-parse","--path-format=absolute","--git-path","MERGE_HEAD")).exists())
        self.assertFalse((self.repo/"result.txt").exists())
        self.assertEqual(self.app.W.land_records(self.repo),[])
        # The way out: once the check passes, the same reviewed work lands through it.
        refuse.unlink()
        landed=self.call("integrate",args)
        self.assertTrue(landed["work_integrated"])
        self.assertEqual(asked.read_text().splitlines(),["asked","asked"])
        head=self.app.git(self.repo,"rev-parse","main")
        self.assertEqual(self.app.git(self.repo,"rev-parse",head+"^1"),tip)
        self.assertEqual(self.app.git(self.repo,"rev-parse",head+"^2"),landed["commit"])   # the reviewed commit, unrewritten
        self.assertEqual((self.repo/"result.txt").read_text(),"FICTIONAL gated")

    def users_own_hooks_refuse(self,how):
        """The user's own Git settings select a hook folder whose merge check refuses, the way a
        user sets one for every repository (`global`: core.hooksPath in ~/.gitconfig) or for one
        repository (`includeIf`: a gitdir condition naming it). The app's lease hides the user's
        global file behind a generated identity-only GIT_CONFIG_GLOBAL, as EngineProfile::configure
        does today (mid-job review rv-20261021T082940Z-f79aeabf-fd06)."""
        hooks=self.root/"users own hooks";hooks.mkdir()
        (hooks/"pre-merge-commit").write_text('#!/bin/sh\necho "USERS OWN MERGE CHECK: refused" >&2\nexit 1\n')
        (hooks/"pre-merge-commit").chmod(0o755)
        home=Path(os.environ["HOME"]);setting='[core]\n\thooksPath = "%s"\n' % hooks
        if how=="global":
            (home/".gitconfig").write_text(setting)
        else:
            (home/"acme.gitconfig").write_text(setting)
            (home/".gitconfig").write_text('[includeIf "gitdir:%s/"]\n\tpath = "%s"\n'
                                           % (os.path.realpath(self.repo),home/"acme.gitconfig"))
        app_layer=self.root/"app identity.gitconfig"
        app_layer.write_text("[user]\n\tname = RichOS\n\temail = richos@localhost\n")
        return {"GIT_CONFIG_GLOBAL":str(app_layer),"GIT_CONFIG_NOSYSTEM":"1"}

    def test_an_app_land_runs_the_merge_check_the_users_global_git_settings_select(self):
        args=self.reviewed_pair("globalhooks")
        lease=self.users_own_hooks_refuse("global")
        tip=self.app.git(self.repo,"rev-parse","main")
        with patch.dict(os.environ,lease):
            with self.assertRaisesRegex(ValueError,"USERS OWN MERGE CHECK: refused"):
                self.call("integrate",args)
        self.assertEqual(self.app.git(self.repo,"rev-parse","main"),tip)
        self.assertEqual(self.app.git(self.repo,"status","--porcelain","--untracked-files=all"),"")

    def test_an_app_land_runs_the_merge_check_an_includeif_in_the_users_settings_selects(self):
        args=self.reviewed_pair("includeif")
        lease=self.users_own_hooks_refuse("includeIf")
        tip=self.app.git(self.repo,"rev-parse","main")
        with patch.dict(os.environ,lease):
            with self.assertRaisesRegex(ValueError,"USERS OWN MERGE CHECK: refused"):
                self.call("integrate",args)
        self.assertEqual(self.app.git(self.repo,"rev-parse","main"),tip)
        self.assertEqual(self.app.git(self.repo,"status","--porcelain","--untracked-files=all"),"")

    def fence_on(self,locks=None):
        """The fixture repository's land fence, installed and switched on with operator-fences.sh.
        `locks` is the land-lock home it is installed with (by default the one this land uses)."""
        entity=self.root/"fence entity";entity.mkdir()
        (entity/"orchestration.config").write_text('OPERATOR_FENCES="on"\nLAND_LEASE_HOLDERS=""\nOPERATOR_FENCES_REPOS=""\n')
        env={**os.environ,**({"RICHOS_LAND_LOCKS_DIR":str(locks)} if locks else {})}
        for verb in ("install","on"):
            done=subprocess.run(["bash",str(ENGINE/"scripts/operator-fences.sh"),verb,"--repo",str(self.repo),"--entity",str(entity)],
                                capture_output=True,text=True,env=env)
            self.assertEqual(done.returncode,0,done.stdout+done.stderr)
        F=self.app.W._fence_program()
        conf,_paths=F.launcher_for(str(self.repo))
        self.assertTrue(F.fenced(conf))
        return F.Files(conf)

    def test_an_app_land_under_another_claude_account_takes_the_fences_own_lease_and_lands(self):
        """An account switch (mid-job review rv-20261021T072931Z-a4453faa-ffff, finding 1). The
        app runs a lease under an added account with CLAUDE_CONFIG_DIR at that account's folder, so
        this land's lock lives in that folder while the fence keeps the home it was installed with.
        The land still takes the fence's own lease, under the fence's own lock, and lands."""
        args=self.reviewed_pair("switched")
        first_account=self.root/"first account land locks"
        files=self.fence_on(first_account)
        self.assertNotEqual(os.path.realpath(files.lock),os.path.realpath(self.app.land_lock_path(self.repo)))  # CONTROL
        tip=self.app.git(self.repo,"rev-parse","main")
        seen=self.root/"lease during the switched land"
        self.repository_hook("pre-merge-commit","cp %s %s\n" % (shlex.quote(files.lease),shlex.quote(str(seen))))
        held=[]
        original=self.app.W.merge_and_land
        def watch(*argv,**kw):
            held.append((self.land_lock_free(files.lock),json.loads(Path(files.lease).read_text())["holder"]["pid"]))
            return original(*argv,**kw)
        with patch.object(self.app.W,"merge_and_land",side_effect=watch):
            landed=self.call("integrate",args)
        self.assertTrue(landed["work_integrated"])
        self.assertEqual(held,[(True,os.getpid())],
                         "the terminal's merge ran without this land's lease, or with the fence's lock still held")
        self.assertEqual(json.loads(seen.read_text())["holder"]["pid"],os.getpid())
        self.assertFalse(os.path.exists(files.lease),"the land lease outlived the land")
        self.assertTrue(self.land_lock_free(files.lock),"the fence's lock outlived the land")
        head=self.app.git(self.repo,"rev-parse","main")
        self.assertEqual(self.app.git(self.repo,"rev-parse",head+"^1"),tip)
        self.assertEqual(self.app.git(self.repo,"rev-parse",head+"^2"),landed["commit"])

    def test_an_app_land_into_a_fenced_repository_takes_the_land_lease_and_lands(self):
        # The work is prepared, done and reviewed first, and the fence switched on after: this test
        # is about the land. (The fence reads a `git worktree add` writer's argv from `ps`, split
        # on spaces, and this fixture's paths have spaces in them on purpose.)
        args=self.reviewed_pair("fenced")
        files=self.fence_on()
        tip=self.app.git(self.repo,"rev-parse","main")
        # POSITIVE CONTROL: the fence is on. A move of main by a process holding no lease is refused.
        stray=self.app.git(self.repo,"commit-tree",tip+"^{tree}","-p",tip,"-m","stray")
        refused=subprocess.run(["git","-C",str(self.repo),"update-ref","refs/heads/main",stray,tip],capture_output=True,text=True)
        self.assertNotEqual(refused.returncode,0,refused.stdout+refused.stderr)
        self.assertEqual(self.app.git(self.repo,"rev-parse","main"),tip)
        # What the lease says while the land's own merge runs, read by the repository's merge hook.
        seen=self.root/"lease during the land"
        self.repository_hook("pre-merge-commit","cp %s %s\n" % (shlex.quote(files.lease),shlex.quote(str(seen))))
        landed=self.call("integrate",args)
        self.assertTrue(landed["work_integrated"])
        self.assertTrue(seen.exists(),"the land ran no merge hook, so neither the repository's checks nor its fence saw it")
        holder=json.loads(seen.read_text())["holder"]
        self.assertEqual(holder["pid"],os.getpid())        # this land held the lease, as itself
        self.assertEqual(landed["land_lock"]["land_lease"],files.lease)
        self.assertFalse(os.path.exists(files.lease),"the land lease outlived the land")
        head=self.app.git(self.repo,"rev-parse","main")
        self.assertEqual(self.app.git(self.repo,"rev-parse",head+"^1"),tip)
        self.assertEqual(self.app.git(self.repo,"rev-parse",head+"^2"),landed["commit"])
        self.assertEqual((self.repo/"result.txt").read_text(),"FICTIONAL fenced")

    def test_an_app_land_is_the_terminals_merge_and_land(self):
        """CEO §154 (2026-10-31), Hank's finding 3: Stu's integrate lands with the terminal's own
        code, workspaces.py merge_and_land (`workspaces.sh merge`), never a copy of it, so one land
        code serves both and a land fix is made once."""
        args=self.reviewed_pair("terminalland")
        worker=self.app.read_record(self.app.folder(self.scope),args["worker_id"])
        tip=self.app.git(self.repo,"rev-parse","main")
        calls=[]
        original=self.app.W.merge_and_land
        def watch(ref,*argv,**kw):
            calls.append(ref)
            return original(ref,*argv,**kw)
        with patch.object(self.app.W,"merge_and_land",side_effect=watch):
            landed=self.call("integrate",args)
        self.assertTrue(landed["work_integrated"])
        self.assertEqual(calls,[worker["workspace_ref"]],"the app landed without the terminal's merge_and_land")
        head=self.app.git(self.repo,"rev-parse","main")
        self.assertEqual(self.app.git(self.repo,"rev-parse",head+"^1"),tip)
        self.assertEqual(self.app.git(self.repo,"rev-parse",head+"^2"),landed["commit"])
        self.assertIn("Reviewer receipt: "+args["reviewer_id"],self.app.git(self.repo,"log","-1","--format=%B","main"))

    def test_a_stu_land_leaves_no_worktree_and_no_cc_branch_behind(self):
        """CEO 2026-11-01 ("why am I still seeing like a gazillion worktrees in richos under
        `cc/`?"), §54: a land Stu makes deletes every workspace of the work and every cc/ branch,
        the worker's and its reviewer's, in the repository itself, not only in the registry."""
        args=self.reviewed_pair("noleftover")
        folder=self.app.folder(self.scope)
        spaces=[w for rid in (args["worker_id"],args["reviewer_id"])
                for w in self.app.target_workspaces(self.app.read_record(folder,rid)).values()]
        self.assertEqual(len(spaces),2)
        for w in spaces:     # POSITIVE CONTROL: both exist before the land, so their absence after it means something
            self.assertTrue(Path(w["path"]).is_dir(),w["path"])
            self.assertEqual(self.app.git(self.repo,"branch","--list",w["branch"]).strip().lstrip("*+ "),w["branch"])
        landed=self.call("integrate",args)
        self.assertTrue(landed["work_integrated"])
        self.assertEqual(landed["cleanup_pending"],[])
        listed=self.app.git(self.repo,"worktree","list","--porcelain")
        for w in spaces:
            self.assertFalse(Path(w["path"]).exists(),"the land left its worktree: "+w["path"])
            self.assertNotIn(str(Path(w["path"]).resolve()),listed,"git still lists the landed worktree")
            self.assertEqual(self.app.git(self.repo,"branch","--list",w["branch"]),"","the land left "+w["branch"])
        self.assertEqual(self.app.git(self.repo,"branch","--list","cc/*"),"","a cc/ branch outlived the land")

    def test_an_app_land_onto_a_release_branch_never_switches_the_main_checkout(self):
        """Hank's finding 3, where the copy differed: the terminal merges into a release branch
        nobody has checked out in a temporary checkout of it (workspaces.py
        _merges_in_main_checkout, 2026-10-14), and the app refused ("select the recorded
        integration branch before integrating"), so a v1.x land from the app needed the main
        checkout switched. The same reviewed work now lands on the release branch while the main
        checkout stays on main, with its own unrelated edit left alone."""
        self.app.git(self.repo,"branch","v1.3.0")
        self.args["integration"]="v1.3.0"
        args=self.reviewed_pair("release")
        main_tip=self.app.git(self.repo,"rev-parse","main")
        release_tip=self.app.git(self.repo,"rev-parse","v1.3.0")
        (self.repo/"unrelated.txt").write_text("the main checkout's own edit")
        landed=self.call("integrate",args)
        self.assertTrue(landed["work_integrated"])
        self.assertEqual(self.app.git(self.repo,"rev-parse","v1.3.0^1"),release_tip)
        self.assertEqual(self.app.git(self.repo,"rev-parse","v1.3.0^2"),landed["commit"])
        self.assertEqual(self.app.git(self.repo,"show","v1.3.0:result.txt"),"FICTIONAL release")
        self.assertEqual(self.app.git(self.repo,"rev-parse","main"),main_tip)
        self.assertEqual(self.app.git(self.repo,"symbolic-ref","--short","HEAD"),"main")
        self.assertEqual((self.repo/"unrelated.txt").read_text(),"the main checkout's own edit")
        self.assertFalse((self.repo/"result.txt").exists())
        self.assertEqual(landed["cleanup_pending"],[])
        self.assertEqual([r["branch"] for r in self.app.W.land_records(self.repo)],["v1.3.0"])

    def test_a_refused_land_in_a_fenced_repository_is_aborted_and_moves_nothing(self):
        """The terminal's abort of a refused merge runs under the lease this land holds as itself
        (workspaces.py _lease_for_abort counts this process as its own caller, as
        _take_land_lease does): the merge the repository's check refused is aborted, nothing
        moved, the lease is gone, and the same work lands once the check passes."""
        args=self.reviewed_pair("fencedrefusal")
        files=self.fence_on()
        refuse=self.root/"fenced merge check refuses";refuse.write_text("")
        self.repository_hook("pre-merge-commit",'if [ -e %s ]; then echo "FENCED MERGE CHECK: refused" >&2; exit 1; fi\n'
                             % shlex.quote(str(refuse)))
        tip=self.app.git(self.repo,"rev-parse","main")
        with self.assertRaisesRegex(ValueError,"FENCED MERGE CHECK: refused"):
            self.call("integrate",args)
        self.assertEqual(self.app.git(self.repo,"rev-parse","main"),tip)
        self.assertFalse(Path(self.app.git(self.repo,"rev-parse","--path-format=absolute","--git-path","MERGE_HEAD")).exists(),
                         "the refused merge was left in progress in the main checkout")
        self.assertEqual(self.app.git(self.repo,"status","--porcelain","--untracked-files=all"),"")
        self.assertFalse(os.path.exists(files.lease),"the land lease outlived the refused land")
        refuse.unlink()
        landed=self.call("integrate",args)
        self.assertTrue(landed["work_integrated"])
        self.assertEqual(self.app.git(self.repo,"rev-parse","main^2"),landed["commit"])

    def test_two_conversations_landing_in_one_repository_take_one_lock_and_the_merge_is_under_it(self):
        args=self.reviewed_pair("onelock")
        lock=self.app.land_lock_path(self.repo)
        # ONE LOCK FOR TWO PARTITIONS. Frank's reproduction above is two
        # different paths for two threads; this is the same call from the second
        # thread's partition returning the FIRST one's file, byte for byte.
        other=self.root/"engine-state/workspaces"/hashlib.sha256(b'["depot","thread-b"]').hexdigest()
        with patch.dict(os.environ,{"RICHOS_APP_THREAD":"thread-b","RICHOS_WORKSPACES_DIR":str(other)}):
            self.assertEqual(self.app.land_lock_path(self.repo),lock)
        self.assertNotEqual(str(other),os.environ["RICHOS_WORKSPACES_DIR"])   # the partitions really do differ
        # POSITIVE CONTROL: the probe can say "free", and does, before the land.
        self.assertTrue(self.land_lock_free(lock))
        held=[]
        original=self.app.W.merge_and_land
        def watch(*argv,**kw):
            held.append(not self.land_lock_free(lock))
            return original(*argv,**kw)
        with patch.object(self.app.W,"merge_and_land",side_effect=watch):
            result=self.call("integrate",args)
        self.assertTrue(result["work_integrated"])
        self.assertEqual(held,[True],"the merge ran without this repository's land lock held")
        self.assertTrue(self.land_lock_free(lock),"the land lock outlived the land")
        self.assertLess(result["land_lock"]["waited_seconds"],1.0)
        self.assertNotIn("waited_for",result["land_lock"])

    def test_the_second_lander_waits_for_the_first_and_never_refuses_the_work(self):
        args=self.reviewed_pair("inorder")
        lock=self.app.land_lock_path(self.repo)
        holder=self.start_land_lock_holder(self.repo,"thread-b")
        self.assertFalse(self.land_lock_free(lock))      # POSITIVE CONTROL: it is genuinely held
        # The holder lands while it holds — through the shipped writer, not a
        # hand-made file, so what the waiter reads below is what a real land
        # leaves behind.
        self.app.W.append_land_record(self.repo,{"schema":1,"branch":"main","before":"a"*40,
            "commit":"b"*40,"at":"2026-09-17T19:00:00Z","thread_id":"thread-b","entity_id":"depot",
            "session_id":"holder-session","pid":holder.pid})
        original=self.app.W.git
        release=[]
        def release_once_waiting(repo,*argv,**kw):
            # `land_lock` asks git for the repository's identity immediately
            # before it blocks, so this fires once, at the start of the wait —
            # which is what makes the measured wait below deterministic rather
            # than a race with a timer. That question moved to workspaces.py
            # with the lock's keying rule on 2026-09-17, so this watches W.git.
            result=original(repo,*argv,**kw)
            if argv[:2]==("rev-parse","--path-format=absolute") and not release:
                timer=threading.Timer(0.5,self.release_land_lock_holder,[holder])
                release.append(timer);timer.start()
            return result
        with patch.object(self.app.W,"git",side_effect=release_once_waiting):
            landed=self.call("integrate",args)
        # IT WAITED AND THEN LANDED. It did not refuse, and a refusal here would
        # have sent finished, reviewed work back for a fresh implementation.
        self.assertTrue(landed["work_integrated"])
        self.assertGreater(landed["land_lock"]["waited_seconds"],0.05)
        self.assertIn("thread-b",landed["land_lock"]["waited_for"])
        # AND IT CAN SAY WHAT THE HOLDER DID, read from the append-only history
        # beside the lock rather than from a field on the lock that the next
        # holder rewrites in place.
        self.assertEqual(landed["land_lock"]["waited_for_land"]["thread_id"],"thread-b")
        self.assertEqual(landed["land_lock"]["waited_for_land"]["commit"],"b"*40)
        self.assertEqual(holder.stdout.readline().strip(),"RELEASED")

    def test_a_holder_past_the_bound_is_refused_by_name_with_nothing_merged(self):
        args=self.reviewed_pair("bound")
        before=self.app.git(self.repo,"rev-parse","HEAD")
        holder=self.start_land_lock_holder(self.repo,"thread-stuck")
        with patch.dict(os.environ,{"RICHOS_LAND_LOCK_TIMEOUT":"0.4"}):
            with self.assertRaises(ValueError) as caught: self.call("integrate",args)
        refusal=str(caught.exception)
        self.assertIn("thread-stuck",refusal)            # the holder is NAMED
        self.assertIn("did not finish within 0 seconds",refusal)
        self.assertIn("nothing here was merged",refusal)
        self.assertEqual(self.app.git(self.repo,"rev-parse","HEAD"),before)
        # POSITIVE CONTROL: released, the very same land goes straight through.
        self.release_land_lock_holder(holder)
        self.assertTrue(self.call("integrate",args)["work_integrated"])

    def test_one_repository_reached_two_ways_is_one_lock_and_two_repositories_are_two(self):
        link=self.root/"linked project";link.symlink_to(self.repo,target_is_directory=True)
        self.assertEqual(self.app.land_lock_path(link),self.app.land_lock_path(self.repo))
        # A LINKED WORKTREE SHARES THE REF STORE, so it shares the lock: two
        # paths that can move one branch must never hold two locks.
        checkout=self.root/"linked worktree"
        self.app.git(self.repo,"worktree","add","-q","-b","landlock-probe",str(checkout),"HEAD")
        self.assertEqual(self.app.land_lock_path(checkout),self.app.land_lock_path(self.repo))
        # TWO REPOSITORIES DO NOT WAIT ON EACH OTHER — the case the CEO says he
        # will actually run. A machine-wide lock would make them, for no reason.
        second=self.root/"second project";second.mkdir()
        subprocess.run(["git","init","--template=","-q","-b","main",str(second)],check=True)
        self.assertNotEqual(self.app.land_lock_path(second),self.app.land_lock_path(self.repo))
        self.start_land_lock_holder(self.repo,"thread-b")
        self.assertFalse(self.land_lock_free(self.app.land_lock_path(self.repo)))   # POSITIVE CONTROL
        self.assertTrue(self.land_lock_free(self.app.land_lock_path(second)))
        with self.app.land_lock(self.scope,str(second)) as land:
            self.assertLess(land["waited_seconds"],1.0)
            self.assertNotIn("waited_for",land)

    def test_the_land_lock_refuses_to_live_inside_either_conversation_partition(self):
        for name in ("RICHOS_WORKSPACES_DIR","RICHOS_APP_STATE"):
            with patch.dict(os.environ,{"RICHOS_LAND_LOCKS_DIR":str(Path(os.environ[name])/"land-locks")}):
                with self.assertRaisesRegex(ValueError,"per-conversation partition"):
                    self.app.land_lock_path(self.repo)
        # POSITIVE CONTROL: outside both, the same call answers.
        self.assertTrue(str(self.app.land_lock_path(self.repo)).endswith(".lock"))
        # AND THE DEFAULT IS THE MACHINE-WIDE HOME, which is neither partition:
        # CLAUDE_CONFIG_DIR, the one variable the app neither sets nor strips for
        # the engine it launches (engine_profile.rs:156-210).
        home=self.root/"machine home"
        with patch.dict(os.environ,{"CLAUDE_CONFIG_DIR":str(home)}):
            del os.environ["RICHOS_LAND_LOCKS_DIR"]
            # A string, not a Path: this derivation moved into workspaces.py on
            # 2026-09-17 (one keying rule, in the layer the protected-ref check
            # can reach), and that module is imported by a hook on every tool
            # call of every agent — it uses os.path throughout and imports no
            # pathlib.
            self.assertEqual(self.app.land_locks_dir(),os.path.join(os.path.realpath(home),"state","land-locks"))

    def test_the_land_record_is_appended_beside_the_lock_and_names_the_conversation(self):
        """THE SECOND HALF OF THE LAND LOCK: two threads' lands take turns, and
        the one that WAITED moved the branch under the other's running agents.
        This is the record that lets those agents be told WHICH conversation
        did it (mega-lander/workspaces.py, `land_by_another_conversation`),
        rather than only that the branch moved.

        APPEND-ONLY, AND THAT IS THE PROPERTY UNDER TEST. Until 2026-09-17 the
        land was written as a `landed` field on the lock file — which the next
        lander rewrites in place, so of two lands in a row only the second
        survived, and an agent whose snapshot predated the first saw a move
        nothing could name."""
        record=self.app.W.land_record_path(self.repo)
        self.assertFalse(os.path.exists(record))          # POSITIVE CONTROL: nothing has landed yet
        # BESIDE THE LOCK, AND KEYED THE SAME WAY: one repository, one history.
        self.assertEqual(record,self.app.land_lock_path(self.repo)[:-len(".lock")]+".lands")
        second=self.root/"second project";second.mkdir()
        subprocess.run(["git","init","--template=","-q","-b","main",str(second)],check=True)
        self.assertNotEqual(self.app.W.land_record_path(second),record)
        first_args=self.reviewed_pair("rec1")
        # THE LAND IS RECORDED WHERE THE REF MOVES, EVEN WHEN THE CALL THEN FAILS:
        # this integrate crashes after the terminal's merge_and_land moved the
        # branch and before the receipt says it is integrated (the worktrees stay,
        # as in the interrupted-integrate case above).
        original=self.app.W.merge_and_land
        def crash_after_merge(*argv,**kw):
            original(*argv,**kw)
            raise RuntimeError("synthetic crash after the merge")
        with patch.object(self.app.W,"merge_and_land",side_effect=crash_after_merge), \
                patch.object(self.app.W,"remove_workspace",return_value=(False,"synthetic busy workspace")):
            with self.assertRaisesRegex(RuntimeError,"synthetic crash"):self.call("integrate",first_args)
        rows=self.app.W.land_records(self.repo)
        self.assertEqual(len(rows),1)
        # THE RECOVERY: integrate again. The receipt is not yet integrated, so this
        # call walks the whole land path, finds the branch already holds the reviewed
        # commit, merges nothing and records nothing. Recording here is the defect: the
        # history would answer for a move that never happened. (A repeat AFTER the
        # receipt is integrated, below, never reaches the land at all.)
        first=self.call("integrate",first_args)
        self.assertTrue(first["work_integrated"])
        self.assertEqual(self.app.W.land_records(self.repo),rows)
        self.assertEqual(rows[0]["thread_id"],"thread-a")            # the conversation that landed
        self.assertEqual(rows[0]["entity_id"],"depot")
        self.assertEqual(rows[0]["branch"],"main")
        self.assertEqual(rows[0]["reviewed_commit"],first["commit"])
        self.assertEqual(rows[0]["commit"],self.app.git(self.repo,"rev-parse","main"))     # the land's merge commit
        # A REPEATED integrate of integrated work merges nothing, so it records no land:
        # the record is written where the ref actually moves, not where the call ends.
        self.assertTrue(self.call("integrate",first_args)["work_integrated"])
        self.assertEqual(self.app.W.land_records(self.repo),rows)
        # A SECOND LAND APPENDS. The first row survives it byte for byte, and
        # the two chain: the second's `before` is the first's commit.
        second_result=self.call("integrate",self.reviewed_pair("rec2"))
        after=self.app.W.land_records(self.repo)
        self.assertEqual(len(after),2)
        self.assertEqual(after[0],rows[0])
        self.assertEqual(after[1]["before"],rows[0]["commit"])
        self.assertEqual(after[1]["reviewed_commit"],second_result["commit"])
        self.assertEqual(after[1]["commit"],self.app.git(self.repo,"rev-parse","main"))
        # THE WRITER AND THE READER, END TO END, IN ONE PROCESS. Everything
        # above is the writing half. This is the function the PostToolUse check
        # actually calls (workspaces.py, `land_by_another_conversation`), asked
        # from ANOTHER conversation thread about the land this one just made: it
        # derives the record's path independently, reads the fields by the names
        # the writer wrote, and names the thread. A rename on either side breaks
        # here rather than in silence six weeks from now.
        with patch.dict(os.environ,{"RICHOS_APP_THREAD":"thread-b"}):
            told=self.app.W.land_by_another_conversation(
                str(self.repo),"main",after[1]["before"],after[1]["commit"])
        self.assertIn("thread-a",told)
        self.assertIn(after[1]["at"],told)
        # ... and silent for the conversation that made it.
        with patch.dict(os.environ,{"RICHOS_APP_THREAD":"thread-a"}):
            self.assertIsNone(self.app.W.land_by_another_conversation(
                str(self.repo),"main",after[1]["before"],after[1]["commit"]))
        # AND THE LOCK FILE ITSELF CARRIES NO LAND, which is what made the first
        # of two lands unanswerable.
        self.assertNotIn("landed",self.app._read_land_lock(self.app.land_lock_path(self.repo)) or {})

    # ---- WITNESS (d), THE LAND (Output side panel PRD §4.1 (d), slice S2b) -----------------
    # integrate writes one ref-update marker per repository and one row per landed file into the
    # back-end session's writes.jsonl. Only file rows carry the retired worktree path and worker.

    def land_rows(self):
        path=self.root/"engine-state/evidence"/self.session/"writes.jsonl"
        return [json.loads(l) for l in path.read_text().splitlines()] if path.exists() else []

    def assert_land_marker(self,row,repo,before,reviewed):
        root=Path(repo).resolve()
        disk,administration=root.stat(),(root/".git").lstat()
        self.assertEqual({k:v for k,v in row.items() if k!="at"},{
            "schema":1,"source":"land-marker","session_id":self.session,"path":str(root),
            "commit":self.app.git(repo,"rev-parse","main"),
            "land_marker":{"branch":"main","before":before,"reviewed":reviewed,
                "device":disk.st_dev,"inode":disk.st_ino,
                "gitDevice":administration.st_dev,"gitInode":administration.st_ino},
        })
        self.assertIsInstance(row["at"],int)

    def reviewed_change(self,tag,edit):
        """reviewed_pair with any change: `edit(target)` edits the worker's worktree, and
        everything it changed is committed. Returns the args, the worker receipt and its
        worktree (whose real path the land row names)."""
        spec={**self.args,"request_id":"prepare-"+tag}
        worker=self.call("prepare",spec)
        target=self.start_fixture_worker(worker,tag+"-worker")
        edit(target)
        self.app.git(target,"add","-A")
        self.app.git(target,"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Fictional "+tag)
        commit=self.app.git(target,"rev-parse","HEAD")
        self.finish_fixture_worker(tag+"-worker")
        reviewer=self.call("prepare",{**spec,"request_id":"review-"+tag,"role":"reviewer","review_of":worker["id"],
            "title":"Review "+tag,"brief":"Review the exact change; do not modify any files."})
        self.start_fixture_worker(reviewer,tag+"-reviewer")
        self.finish_fixture_worker(tag+"-reviewer","RICHOS_REVIEW "+json.dumps(
            {"commit":commit,"verdict":"passed","checks":["synthetic reviewer observation"]}))
        return {"worker_id":worker["id"],"reviewer_id":reviewer["id"]},worker,os.path.realpath(target)

    def test_land_witness_records_each_landed_file_at_its_landed_path_from_its_worktree(self):
        def notes(target):
            (target/"notes.md").write_text("Notes for the walk test.\n")
            (target/"notes.pdf").write_bytes(b"%PDF-1.7 fictional")
        args,worker,worktree=self.reviewed_change("notes",notes)
        self.assertEqual(self.land_rows(),[])                  # POSITIVE CONTROL: nothing before the land
        before=self.app.git(self.repo,"rev-parse","main")
        reviewed=self.app.git(worktree,"rev-parse","HEAD")
        landed=self.call("integrate",args)
        self.assertTrue(landed["work_integrated"])
        head=self.app.git(self.repo,"rev-parse","main")
        rows=self.land_rows()
        marker,*files=rows
        self.assert_land_marker(marker,self.repo,before,reviewed)
        self.assertEqual(sorted((r["source"],r["path"],r["from"],r["commit"]) for r in files),
            [("land",str(self.repo/n),os.path.join(worktree,n),head) for n in ("notes.md","notes.pdf")])
        for r in files:
            self.assertEqual(r["worker"],{"name":worker["name"],"agent_id":"notes-worker"})   # the receipt's own
            self.assertEqual((r["session_id"],r["tool_use_id"],r["agent_id"]),(self.session,None,None))
            self.assertTrue((self.repo/Path(r["path"]).name).is_file())                  # the copy that opens
        self.assertFalse(Path(worktree).exists(),"cleanup deleted the worktree the rows retire")
        # A REPEATED integrate merges nothing and records nothing.
        self.assertTrue(self.call("integrate",args)["work_integrated"])
        self.assertEqual(self.land_rows(),rows)

    def test_land_witness_records_only_a_marker_for_a_land_that_only_deletes_a_file(self):
        self.call("integrate",self.reviewed_change("add",lambda t:(t/"gone.txt").write_text("soon gone"))[0])
        before=self.land_rows()
        self.assertEqual([(r["source"],Path(r["path"]).name) for r in before],
            [("land-marker",self.repo.name),("land","gone.txt")])
        old_tip=self.app.git(self.repo,"rev-parse","main")
        args,_,worktree=self.reviewed_change("remove",lambda t:(t/"gone.txt").unlink())
        reviewed=self.app.git(worktree,"rev-parse","HEAD")
        removed=self.call("integrate",args)
        self.assertTrue(removed["work_integrated"])
        self.assertFalse((self.repo/"gone.txt").exists())
        after=self.land_rows()
        self.assertEqual(after[:-1],before)
        self.assert_land_marker(after[-1],self.repo,old_tip,reviewed)

    def test_land_witness_that_raises_never_fails_the_land(self):
        args,_,_=self.reviewed_change("boom",lambda t:(t/"notes.md").write_text("n"))
        real=self.app.load
        def broken(name,path):
            module=real(name,path)
            if name=="richos_app_evidence":
                def refuse(*_a,**_k): raise OSError("synthetic: the evidence folder is unwritable")
                module.append_land_rows=refuse
                module.append_land_marker=refuse
            return module
        with patch.object(self.app,"load",side_effect=broken) as loaded:
            landed=self.call("integrate",args)
        self.assertIn("richos_app_evidence",[c.args[0] for c in loaded.call_args_list])   # the witness DID run
        self.assertTrue(landed["work_integrated"])
        self.assertEqual(landed["cleanup_pending"],[])
        self.assertTrue((self.repo/"notes.md").is_file())
        self.assertEqual(self.land_rows(),[])

    def test_integrate_retry_repairs_partial_output_without_duplicate_rows(self):
        def edit(target):
            (target / "first.txt").write_text("First result")
            (target / "second.txt").write_text("Second result")

        args, worker, worktree = self.reviewed_change("retry-output", edit)
        load = self.app.load

        def fail_second_row(name, path):
            module = load(name, path)
            if name == "richos_app_evidence":
                append = module.append

                def append_until_failure(path, row):
                    if row["source"] == "land" and row["path"] == str(self.repo / "second.txt"):
                        raise OSError("fixture Output journal write interrupted")
                    append(path, row)

                module.append = append_until_failure
            return module

        with patch.object(self.app, "load", side_effect=fail_second_row):
            first = self.call("integrate", args)
        self.assertTrue(first["work_integrated"])
        self.assertFalse(first["cleanup_pending"])
        self.assertFalse(Path(worktree).exists())
        partial = self.land_rows()
        self.assertEqual([(row["source"], Path(row["path"]).name) for row in partial],
                         [("land-marker", self.repo.name), ("land", "first.txt")])
        landed = self.app.git(self.repo, "rev-parse", "main")

        # The saved move, even after cleanup and after main advanced independently.
        (self.repo / "unrelated.txt").write_text("Later change")
        self.app.git(self.repo, "add", "unrelated.txt")
        self.app.git(self.repo, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                     "commit", "-qm", "Unrelated")
        self.assertTrue(self.call("integrate", args)["work_integrated"])
        rows = self.land_rows()
        self.assertEqual(rows[:2], partial)
        self.assertEqual(len(rows), 3)
        row = rows[-1]
        self.assertEqual((row["source"], row["path"], row["from"], row["commit"], row["worker"]),
                         ("land", str(self.repo / "second.txt"), str(Path(worktree) / "second.txt"), landed,
                          {"name": worker["name"], "agent_id": "retry-output-worker"}))
        self.assertTrue(self.call("integrate", args)["work_integrated"])
        self.assertEqual(self.land_rows(), rows)

    def test_integrate_retry_preserves_ignored_files_after_the_archive_returns(self):
        args = self.reviewed_pair("retry-archive")
        workspaces = [self.target_of(self.record_of({"id": args[key]})) for key in ("worker_id", "reviewer_id")]
        exclude_path = self.repo / ".git/info/exclude"
        exclude_path.parent.mkdir(exist_ok=True)
        with exclude_path.open("a") as exclude:
            exclude.write("\n.env\n")
        notes = ["worker fixture notes", "reviewer fixture notes"]
        for workspace, content in zip(workspaces, notes):
            (workspace / ".env").write_text(content)

        archive = Path(self.app.W.state_dir()) / "kept"
        archive.write_text("Fixture archive path temporarily unavailable")
        first = self.call("integrate", args)
        self.assertTrue(first["work_integrated"])
        self.assertTrue(first["cleanup_pending"])
        self.assertEqual([(workspace / ".env").read_text() for workspace in workspaces], notes)
        landed = self.app.git(self.repo, "rev-parse", "main")

        archive.unlink()
        retry = self.call("integrate", args)
        self.assertTrue(retry["work_integrated"])
        self.assertEqual(retry["cleanup_pending"], [])
        self.assertEqual(self.app.git(self.repo, "rev-parse", "main"), landed)
        self.assertTrue(all(not workspace.exists() for workspace in workspaces))
        self.assertCountEqual([path.read_text() for path in archive.rglob(".env")], notes)
        done = self.call("complete", {"obligation_id": "fixture-task", "worker_ids": [args["worker_id"]]})
        self.assertTrue(done["obligation_closed"])

    def test_land_witness_of_a_job_in_two_repositories_names_each_repositorys_own_paths(self):
        second=self.second_repository()
        spec={**self.args,"request_id":"multi-witness","repos":[str(second)]}
        worker=self.call("prepare",spec)
        self.start_fixture_worker(worker,"multi-witness")
        paths={r:os.path.realpath(p) for r,p in self.workspaces_of(worker).items()}
        commits=self.commit_in_each(paths,"result.txt","FICTIONAL")
        self.finish_fixture_worker("multi-witness")
        reviewer=self.call("prepare",{**spec,"request_id":"multi-witness-review","role":"reviewer","review_of":worker["id"],
            "title":"Review both","brief":"Review the change in both repositories; do not modify any files."})
        self.start_fixture_worker(reviewer,"multi-witness-reviewer")
        self.finish_fixture_worker("multi-witness-reviewer","RICHOS_REVIEW "+json.dumps(
            {"commit":commits[str(self.repo)],"commits":commits,"verdict":"passed","checks":["both repositories"]}))
        before={repo:self.app.git(repo,"rev-parse","main") for repo in commits}
        # Canonical workspace order determines which repository merges first.
        first,last=paths
        hook=self.repository_hook("pre-merge-commit",'echo "Fixture refused second merge" >&2\nexit 1\n',repo=last)
        args={"worker_id":worker["id"],"reviewer_id":reviewer["id"]}
        with self.assertRaisesRegex(ValueError,"Fixture refused second merge"):
            self.call("integrate",args)
        self.assertEqual(self.app.git(first,"rev-parse","main^2"),commits[first])
        self.assertEqual(self.app.git(last,"rev-parse","main"),before[last])
        partial=self.land_rows()
        marker,file=partial
        self.assert_land_marker(marker,first,before[first],commits[first])
        self.assertEqual((file["source"],file["path"],file["from"],file["commit"]),
            ("land",os.path.join(first,"result.txt"),os.path.join(paths[first],"result.txt"),
             self.app.git(first,"rev-parse","main")))

        hook.unlink()
        self.assertTrue(self.call("integrate",args)["work_integrated"])
        rows=self.land_rows()
        self.assertEqual(rows[:len(partial)],partial)
        self.assertCountEqual([r["source"] for r in rows],["land-marker","land"] * len(commits))
        markers={r["path"]:r for r in rows if r["source"]=="land-marker"}
        self.assertEqual(set(markers),set(commits))
        for repo in commits:
            self.assert_land_marker(markers[repo],repo,before[repo],commits[repo])
        # Each row names the commit its repository's branch now points at: that land's merge commit.
        self.assertEqual(sorted((r["path"],r["from"],r["commit"]) for r in rows if r["source"]=="land"),
            sorted((os.path.join(repo,"result.txt"),os.path.join(paths[repo],"result.txt"),
                    self.app.git(repo,"rev-parse","main")) for repo in commits))
        self.assertTrue(self.call("integrate",args)["work_integrated"])
        self.assertEqual(self.land_rows(),rows)


class RunBoundIsTheWholeOperations(unittest.TestCase):
    """Hunt part 4, finding 18 (richos-hq docs/audits/2026-09-29-hunt/
    part-4-codex.md): the app gave a whole preparation 120 s while the
    workspace creator alone allowed its setup 120 s, and subprocess.run's
    timeout stopped only the direct child. run() now tells the command when it
    stops waiting, and at the bound stops what the command started too."""

    def setUp(self):
        self.app=load()
        self.scratch=tempfile.TemporaryDirectory(prefix="app run bound ");self.addCleanup(self.scratch.cleanup)

    @staticmethod
    def alive(pid):
        try: os.kill(pid,0)
        except ProcessLookupError: return False
        stat=subprocess.run(["ps","-o","stat=","-p",str(pid)],capture_output=True,text=True).stdout
        return bool(stat.strip()) and "Z" not in stat

    def test_finding_18_the_command_is_told_when_the_caller_stops_waiting(self):
        import time
        t0=time.time()
        out=self.app.run([sys.executable,"-c","import os; print(os.environ.get('RICHOS_OPERATION_DEADLINE', ''))"])
        self.assertTrue(out.strip(),"no deadline was exported to the command")
        self.assertAlmostEqual(int(out.strip()),t0+getattr(self.app,"RUN_TIMEOUT",120),delta=5)

    def test_finding_18_at_the_bound_what_the_command_started_is_stopped_too(self):
        import time
        pidfile=Path(self.scratch.name)/"grandchild.pid"
        # the command starts a child of its own and both outlive the bound
        command=["sh","-c",'sh -c "sleep 30" & echo $! > "$0"; sleep 30',str(pidfile)]
        grandchild=[]
        def cleanup():
            # the test's own leftover, by the pid its own command recorded
            for pid in grandchild:
                if self.alive(pid): os.kill(pid,9)
        self.addCleanup(cleanup)
        t0=time.monotonic()
        with patch.object(self.app,"RUN_TIMEOUT",2,create=True):
            with self.assertRaises(subprocess.TimeoutExpired):
                self.app.run(command)
        self.assertLess(time.monotonic()-t0,20)
        grandchild.append(int(pidfile.read_text().strip()))
        deadline=time.monotonic()+10
        while self.alive(grandchild[0]) and time.monotonic()<deadline: time.sleep(0.1)
        self.assertFalse(self.alive(grandchild[0]),"the command's own child outlived the run() bound")


class _Result(unittest.TextTestResult):
    """Prints `  PASS  <test>` / `  FAIL  <test>` so the mutation harness
    (app.mutation.sh) can tell WHICH property went red, rather than only that
    something did. Same shape as workspaces.test.py's reporter."""

    def addSuccess(self,test):
        super().addSuccess(test);self.stream.write("  PASS  %s\n"%test._testMethodName)

    def addFailure(self,test,err):
        super().addFailure(test,err);self.stream.write("  FAIL  %s\n"%test._testMethodName)

    def addError(self,test,err):
        super().addError(test,err);self.stream.write("  FAIL  %s (error)\n"%test._testMethodName)


def _resolve_names(names,loader):
    """A class name or `Class.test` passes through. A bare method name, or the start of
    one, selects every test method it begins -- the same set whose `  FAIL  <name>` line
    the mutation harness's `grep "FAIL  <want>"` would match, so a mutant focused on its
    want runs exactly the cases that could prove it (mutation_focus want-as-argument).
    A name that selects nothing is passed through for the loader to refuse loudly.
    (Same rule as workspaces.test.py's; every case here builds its own fixture in setUp.)"""
    module=sys.modules[__name__]
    cases=[c for c in vars(module).values() if isinstance(c,type) and issubclass(c,unittest.TestCase)]
    out=[]
    for n in names:
        if "." in n or hasattr(module,n):
            out.append(n);continue
        hits=["%s.%s"%(c.__name__,m) for c in cases for m in loader.getTestCaseNames(c) if m.startswith(n)]
        out.extend(hits or [n])
    return out


def _part(suite,spec):
    """`--part K/N`: every Nth case of the whole suite, starting at the Kth, in the loader's order.
    app.test.sh and app-2.test.sh to app-8.test.sh each run one eighth (2026-11-12): the whole suite
    grew from about 30 cases to 132 and from 172 s to 500-1150 s (1700 s beside another run on a loaded
    Mac), past the 900 s deadline ci-shard gives a unit and the merge gate's 600 s cap, and
    ci-units.test.sh U14 holds every unit the gate starts under 300 s. A quarter measured 318-432 s on
    that Mac, so eighths, with room for the suite to keep growing. Taking every Nth case rather than a
    range spreads each family of slow land cases across the parts, and the N parts together are
    exactly the suite: no case is in two, none is in none."""
    k,n=(int(x) for x in spec.split("/"))
    if not 1<=k<=n:
        raise SystemExit("app.test.py: --part %s: K must be 1..N"%spec)
    cases=[]
    def flat(s):
        for t in s:
            flat(t) if isinstance(t,unittest.TestSuite) else cases.append(t)
    flat(suite)
    return unittest.TestSuite(cases[k-1::n])


if __name__=="__main__":
    runner=unittest.TextTestRunner(stream=sys.stdout,verbosity=0,resultclass=_Result)
    loader=unittest.defaultTestLoader
    args=[a for a in sys.argv[1:] if a]
    part=None
    if args[:1]==["--part"] and len(args)>1:
        part,args=args[1],args[2:]
    names=_resolve_names(args,loader)
    suite=(loader.loadTestsFromNames(names,sys.modules[__name__]) if names
           else loader.loadTestsFromModule(sys.modules[__name__]))
    # A named case (the mutation harness's focused run) is run wherever it falls, never filtered.
    if part and not names:
        suite=_part(suite,part)
    result=runner.run(suite)
    print("=== desktop dispatch tests%s: %d run, %d failed ==="%(
        " (part %s)"%part if part and not names else "",result.testsRun,len(result.failures)+len(result.errors)))
    sys.exit(0 if result.wasSuccessful() else 1)
