"""Offline tests for the workshop queue: which request a voice build takes,
what an approval and a dismissal leave behind, and concurrent writes to the
request file.

    venv/bin/python tools/test_workshop_queue.py

Everything runs on temp dirs: a temp request file, a temp git repo standing in
for this one, a temp Family Brain vault (FAMILY_BRAIN_PATH). No worker CLI is
called, data/ and the real vault are never touched.
"""
import asyncio
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO))

import skill_admin  # noqa: E402
import workshop  # noqa: E402
import plugins._brain_common as bc  # noqa: E402
import plugins.build_skill as build_skill  # noqa: E402
import plugins.request_feature as request_feature  # noqa: E402

SONOS = {"ts": "2026-09-26T11:59:48", "capability": "voir les listes de lecture Sonos disponibles",
         "status": "pending"}
HEURE = {"ts": "2026-12-23T23:13:20", "capability": "Donner l'heure et la date actuelle",
         "status": "pending"}


def make_params(arguments: dict, llm=None):
    results = []

    async def result_callback(payload):
        results.append(payload)

    llm = llm or SimpleNamespace()
    return SimpleNamespace(arguments=arguments, llm=llm, result_callback=result_callback), results


def git(repo: Path, *args) -> str:
    return subprocess.run(["git", *args], cwd=repo, check=True, capture_output=True, text=True).stdout


class WorkshopQueueTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)

        # A temp Family Brain vault running the real library.
        self.vault = self.tmp / "brain"
        (self.vault / "system").mkdir(parents=True)
        os.symlink(Path.home() / "Developer" / "ai" / "family-brain" / "mcp", self.vault / "mcp")
        self.backlog = self.vault / "system" / "backlog.md"

        # A temp git repo standing in for merlin-voice.
        self.repo = self.tmp / "repo"
        for d in ("candidates", "plugins", "tools", "data"):
            (self.repo / d).mkdir(parents=True)
        git(self.repo, "init", "-q")
        git(self.repo, "config", "user.email", "test@example.invalid")
        git(self.repo, "config", "user.name", "test")
        (self.repo / ".gitignore").write_text("data/\n")
        git(self.repo, "add", ".gitignore")
        git(self.repo, "commit", "-q", "-m", "init")

        self._patches = [
            mock.patch.dict(os.environ, {"FAMILY_BRAIN_PATH": str(self.vault)}),
            mock.patch.object(bc, "_brain_module", None),
            mock.patch.object(skill_admin, "REPO", self.repo),
            mock.patch.object(skill_admin, "READY_FILE", self.repo / "data" / "skill-ready.jsonl"),
            mock.patch.object(workshop, "REQUESTS_FILE", self.repo / "data" / "feature-requests.jsonl"),
            mock.patch.object(workshop, "READY_FILE", self.repo / "data" / "skill-ready.jsonl"),
            mock.patch.object(workshop, "LOG_FILE", self.repo / "data" / "workshop.log"),
            mock.patch.object(workshop, "CANDIDATES", self.repo / "candidates"),
            mock.patch.object(build_skill, "REQUESTS_FILE", self.repo / "data" / "feature-requests.jsonl"),
            mock.patch.object(build_skill, "REPO", self.repo),
            mock.patch.object(request_feature, "REQUESTS_FILE", self.repo / "data" / "feature-requests.jsonl"),
        ]
        for p in self._patches:
            p.start()

    def tearDown(self):
        for p in reversed(self._patches):
            p.stop()
        self._tmp.cleanup()

    def add_candidate(self, slug: str):
        (self.repo / "candidates" / f"{slug}.py").write_text("SCHEMA = 1\n")
        (self.repo / "candidates" / f"test_{slug}.py").write_text("print('ok')\n")
        git(self.repo, "add", "candidates")
        git(self.repo, "commit", "-q", "-m", f"workshop: candidate skill '{slug}'")

    # -- which request a voice build takes ------------------------------------

    def test_pick(self):
        pick = build_skill._pick
        both = [SONOS, HEURE]
        # 2026-12-23: « Vas-y » right after asking for the time, an old request still queued.
        self.assertIs(pick(both, "", HEURE["ts"]), HEURE)
        # Words that name a request win over the conversation's.
        self.assertIs(pick(both, "listes de lecture Sonos", HEURE["ts"]), SONOS)
        # Words that name nothing: back to the conversation's request.
        self.assertIs(pick(both, "horaires de marée", HEURE["ts"]), HEURE)
        # Two different requests and nothing to tell them apart: nothing.
        self.assertIsNone(pick(both, "", None))
        self.assertIsNone(pick(both, "horaires de marée", None))
        self.assertIsNone(pick(both, "", "2020-01-01T00:00:00"))
        # One request, or the same one asked twice: the oldest.
        self.assertIs(pick([HEURE], "", None), HEURE)
        twice = [dict(SONOS, ts="2026-09-26T11:30:45"), SONOS]
        self.assertIs(pick(twice, "", None), twice[0])
        # A request with no capability never matches every word.
        self.assertIs(pick([{"ts": "T0", "capability": "", "status": "pending"}, HEURE], "heure", None), HEURE)

    def test_voice_build_names_the_request(self):
        workshop.save_requests([dict(SONOS), {"ts": "T9", "capability": "x", "status": "dismissed"}])
        llm = SimpleNamespace()

        # request_feature logs the request and leaves its id on the LLM service.
        params, results = make_params(
            {"capability": HEURE["capability"], "user_request": "quelle heure est-il"}, llm)
        asyncio.run(request_feature.handler(params))
        self.assertTrue(results[0]["logged"])
        logged = workshop.load_requests()[-1]
        self.assertEqual(logged["capability"], HEURE["capability"])
        self.assertEqual(llm.merlin_last_request_ts, logged["ts"])
        self.assertIn(f"[cible: merlin] {HEURE['capability']}", self.backlog.read_text(encoding="utf-8"))

        # « Vas-y » → the workshop is launched for THAT request, by its id.
        with mock.patch.object(build_skill.subprocess, "Popen") as popen:
            params, results = make_params({}, llm)
            asyncio.run(build_skill.handler(params))
        self.assertEqual(results[0]["building"], HEURE["capability"])
        cmd = popen.call_args.args[0]
        self.assertEqual(cmd[1:], [str(self.repo / "workshop.py"), logged["ts"]])

        # Another conversation, two different requests waiting: nothing is launched.
        with mock.patch.object(build_skill.subprocess, "Popen") as popen:
            params, results = make_params({}, SimpleNamespace())
            asyncio.run(build_skill.handler(params))
        popen.assert_not_called()
        self.assertIn("error", results[0])
        self.assertEqual(results[0]["pending"], [SONOS["capability"], HEURE["capability"]])

        # Nothing pending at all.
        workshop.save_requests([])
        with mock.patch.object(build_skill.subprocess, "Popen") as popen:
            params, results = make_params({}, llm)
            asyncio.run(build_skill.handler(params))
        popen.assert_not_called()
        self.assertEqual(results[0]["error"], "aucune demande en attente")

    # -- approval ---------------------------------------------------------------

    def test_approval_closes_the_request(self):
        slug = "donner_heure_date_actuelle"
        bc.get_brain().log_improvement(HEURE["capability"], "Demande vocale : « … »",
                                       target="merlin", source="voice", actor="fred")
        bc.get_brain().log_improvement("Autre idée", target="merlin", source="voice", actor="fred")
        workshop.save_requests([dict(SONOS), dict(HEURE, status="built", slug=slug)])
        self.add_candidate(slug)

        target = skill_admin.promote(slug)
        self.assertTrue(target.exists())
        self.assertEqual(git(self.repo, "status", "--porcelain"), "")

        entry = workshop.load_requests()[1]
        self.assertEqual(entry["status"], "built")  # the clients' contract is unchanged
        self.assertIn("approved_ts", entry)
        text = self.backlog.read_text(encoding="utf-8")
        head, done = text.split("## Terminées")
        self.assertNotIn(HEURE["capability"], head)
        self.assertIn("Autre idée", head)
        self.assertIn(f"- [x] ", done)
        self.assertIn(f"(outil {slug})", done)

        # A second approval changes nothing (already promoted, already recorded).
        stamp = entry["approved_ts"]
        skill_admin.promote(slug)
        self.assertEqual(workshop.load_requests()[1]["approved_ts"], stamp)
        self.assertEqual(self.backlog.read_text(encoding="utf-8"), text)

    def test_promoted_test_finds_the_plugin(self):
        # Every spelling a worker has used for the plugin's location (the last
        # two were missed: voir_la_meteo_d in August, donner_heure in December).
        r = skill_admin.retarget_test
        self.assertEqual(r('P = "candidates/x_y.py"', "x_y"), 'P = "plugins/x_y.py"')
        self.assertEqual(r('P = Path(__file__).parent / "x_y.py"', "x_y"),
                         'P = Path(__file__).parent.parent / "plugins" / "x_y.py"')
        self.assertEqual(r('P = ROOT / "candidates" / "x_y.py"', "x_y"), 'P = ROOT / "plugins" / "x_y.py"')
        self.assertEqual(r("P = ROOT/'candidates'/'x_y.py'", "x_y"), "P = ROOT/\"plugins\"/'x_y.py'")
        self.assertEqual(r('importlib.import_module("candidates.x_y")', "x_y"),
                         'importlib.import_module("plugins.x_y")')
        self.assertEqual(r('"""Run: venv/bin/python candidates/test_x_y.py"""', "x_y"),
                         '"""Run: venv/bin/python tools/test_x_y.py"""')
        # Another tool's path is not ours to rewrite.
        self.assertEqual(r('Q = ROOT / "candidates" / "other.py"', "x_y"), 'Q = ROOT / "candidates" / "other.py"')

        # End to end: the promoted test runs and loads the promoted plugin.
        slug = "x_y"
        (self.repo / "candidates" / f"{slug}.py").write_text("SCHEMA = 1\n")
        (self.repo / "candidates" / f"test_{slug}.py").write_text(
            "from pathlib import Path\n"
            "ROOT = Path(__file__).resolve().parent.parent\n"
            f'PLUGIN = ROOT / "candidates" / "{slug}.py"\n'
            "assert 'SCHEMA' in PLUGIN.read_text()\n")
        git(self.repo, "add", "candidates")
        git(self.repo, "commit", "-q", "-m", "candidate")
        skill_admin.promote(slug)
        done = subprocess.run([sys.executable, str(self.repo / "tools" / f"test_{slug}.py")],
                              capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_approval_survives_an_unreachable_brain(self):
        slug = "sans_cerveau"
        workshop.save_requests([{"ts": "T1", "capability": "x", "status": "built", "slug": slug}])
        self.add_candidate(slug)
        with mock.patch.dict(os.environ, {"FAMILY_BRAIN_PATH": str(self.tmp / "nowhere")}), \
                mock.patch.object(bc, "_brain_module", None):
            self.assertTrue(skill_admin.promote(slug).exists())
            self.assertFalse(skill_admin.close_backlog("x", "done"))
        self.assertIn("approved_ts", workshop.load_requests()[0])

    # -- dismissal ----------------------------------------------------------------

    def test_discard_candidate(self):
        slug = "voir_listes_lecture_sonos"
        self.add_candidate(slug)
        (self.repo / "plugins" / "unrelated.py").write_text("# work in progress\n")

        done = skill_admin.discard_candidate(slug)
        self.assertEqual(done, {"removed": [f"candidates/{slug}.py", f"candidates/test_{slug}.py"],
                                "committed": True})
        self.assertEqual(list((self.repo / "candidates").iterdir()), [])
        # Only the candidate went into the commit; unrelated work is left alone.
        self.assertEqual(git(self.repo, "status", "--porcelain", "-uall").strip(), "?? plugins/unrelated.py")
        self.assertIn("dismiss skill", git(self.repo, "log", "-1", "--format=%s"))
        # Still in history.
        self.assertIn("SCHEMA", git(self.repo, "show", f"HEAD~1:candidates/{slug}.py"))

        # Nothing left, bad slug, never-committed candidate: no error.
        self.assertEqual(skill_admin.discard_candidate(slug), {"removed": [], "committed": False})
        self.assertEqual(skill_admin.discard_candidate("../plugins/unrelated"),
                         {"removed": [], "committed": False})
        (self.repo / "candidates" / "brouillon.py").write_text("x\n")
        self.assertEqual(skill_admin.discard_candidate("brouillon"),
                         {"removed": ["candidates/brouillon.py"], "committed": False})
        self.assertTrue((self.repo / "plugins" / "unrelated.py").exists())

    # -- concurrent writes to the request file -----------------------------------

    def test_build_does_not_undo_a_dismissal(self):
        workshop.save_requests([dict(SONOS), dict(HEURE)])
        slug = workshop.slugify(HEURE["capability"])

        def fake_worker(worker, prompt):
            # While the worker runs (minutes, in real life), the other request is dismissed.
            workshop.update_request(SONOS["ts"], status="dismissed", dismissed_ts="2026-12-23T23:46:49")
            (workshop.CANDIDATES / f"{slug}.py").write_text("SCHEMA = 1\nasync def handler(p):\n    pass\n")
            (workshop.CANDIDATES / f"test_{slug}.py").write_text("print('ok')\n")
            return True

        with mock.patch.object(workshop, "run_worker", fake_worker), \
                mock.patch.object(workshop, "gate_test", lambda p: None), \
                mock.patch.object(workshop, "commit_candidate", lambda s: True), \
                mock.patch.object(workshop, "notify_user", lambda m: None), \
                mock.patch("builtins.print"):
            self.assertTrue(workshop.process_one(HEURE["ts"]))

        sonos, heure = workshop.load_requests()
        self.assertEqual(sonos["status"], "dismissed")
        self.assertEqual((heure["status"], heure["slug"]), ("built", slug))
        self.assertIsNone(workshop.update_request("nope", status="x"))
        ready = [json.loads(l) for l in workshop.READY_FILE.read_text().splitlines()]
        self.assertEqual([r["slug"] for r in ready], [slug])

    # -- telling someone a tool is ready -----------------------------------------

    def test_ready_note_waits_for_a_reply(self):
        """2026-12-26: the tool was built at 15:45, a session nobody spoke to
        started at 15:46 and used the announcement up. Reading the waiting
        candidates must change nothing; only mark_announced does."""
        ready = skill_admin.READY_FILE
        ready.write_text("".join(json.dumps(e) + "\n" for e in [
            {"slug": "old_tool", "capability": "old", "announced": True},
            {"slug": "sonos_tool", "capability": "lister les playlists", "announced": False},
            {"slug": "live_tool", "capability": "already active", "announced": False},
            {"slug": "gone_tool", "capability": "candidate removed", "announced": False},
        ]))
        for slug in ("old_tool", "sonos_tool"):
            self.add_candidate(slug)
        (self.repo / "plugins" / "live_tool.py").write_text("SCHEMA = 1\n")
        before = ready.read_text()

        # Any number of sessions may start: the note stays, the file is untouched.
        for _ in range(3):
            self.assertEqual([e["slug"] for e in skill_admin.unannounced()], ["sonos_tool"])
        self.assertEqual(ready.read_text(), before)

        # A candidate built while the session was open is not marked with the others.
        with open(ready, "a") as f:
            f.write(json.dumps({"slug": "new_tool", "capability": "new", "announced": False}) + "\n")
        self.add_candidate("new_tool")
        skill_admin.mark_announced(["sonos_tool"])
        self.assertEqual([e["slug"] for e in skill_admin.unannounced()], ["new_tool"])
        skill_admin.mark_announced([])
        self.assertEqual([e["slug"] for e in skill_admin.unannounced()], ["new_tool"])

    def test_log_lines_are_written_once(self):
        """build_skill and the dashboard start workshop.py with stdout on the
        log file: each line used to be written twice."""
        workshop.LOG_FILE.parent.mkdir(exist_ok=True)
        code = ("import sys; sys.path.insert(0, sys.argv[1]); import workshop; "
                "from pathlib import Path; workshop.LOG_FILE = Path(sys.argv[2]); "
                "workshop.log('one line')")
        with open(workshop.LOG_FILE, "a") as log_file:
            subprocess.run([sys.executable, "-c", code, str(REPO), str(workshop.LOG_FILE)],
                           check=True, stdout=log_file, stderr=subprocess.STDOUT)
        self.assertEqual(workshop.LOG_FILE.read_text().count("one line"), 1)
        # Run by hand (stdout elsewhere), the line is still printed.
        out = subprocess.run([sys.executable, "-c", code, str(REPO), str(workshop.LOG_FILE)],
                             check=True, capture_output=True, text=True).stdout
        self.assertIn("one line", out)
        self.assertEqual(workshop.LOG_FILE.read_text().count("one line"), 2)


if __name__ == "__main__":
    unittest.main()
