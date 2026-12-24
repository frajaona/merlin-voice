"""Offline tests for the Family Brain & OpenClaw Merlin Voice plugins.

Uses an isolated temporary vault (FAMILY_BRAIN_PATH) and mocked HTTP so the
real Family Brain, OpenClaw Gateway, and data/voices/*.npz are never touched.
"""
import asyncio
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO))


class FakeLLM:
    def __init__(self, speaker=None, lang="fr"):
        self.merlin_speaker = speaker
        self.merlin_lang = lang
        self.pushed = []

    async def push_frame(self, frame):
        self.pushed.append(frame)


def make_params(arguments: dict, *, speaker=None, lang="fr"):
    results = []

    async def result_callback(payload):
        results.append(payload)

    llm = FakeLLM(speaker=speaker, lang=lang)
    params = SimpleNamespace(arguments=arguments, llm=llm, result_callback=result_callback)
    return params, results, llm


class BrainPluginsTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.vault = Path(self._tmp.name)
        (self.vault / "shared" / "house").mkdir(parents=True)
        (self.vault / "shared" / "lists").mkdir(parents=True)
        (self.vault / "members" / "fred").mkdir(parents=True)
        (self.vault / "members" / "camille").mkdir(parents=True)
        (self.vault / "system").mkdir(parents=True)

        # Copy the real family_brain.py library path via env + shim? Better:
        # keep _brain_common pointing to the real library file, and point get_brain()
        # at our temp vault via FAMILY_BRAIN_PATH! Wait: _load_brain_module reads
        # brain_path() / "mcp" / "family_brain.py", so symlink mcp/ into tmp vault.
        real_mcp = Path.home() / "Developer" / "ai" / "family-brain" / "mcp"
        os.symlink(real_mcp, self.vault / "mcp")

        (self.vault / "shared" / "house" / "Home.md").write_text(
            "# Maison\nCode wifi invités : soleil42.\n", encoding="utf-8"
        )
        (self.vault / "members" / "fred" / "private.md").write_text(
            "# Privé Fred\nSurprise cadeau Camille : vélo électrique.\n", encoding="utf-8"
        )
        (self.vault / "system" / "household_brief.md").write_text(
            "Brief test foyer.\n", encoding="utf-8"
        )
        self._old_env = os.environ.get("FAMILY_BRAIN_PATH")
        os.environ["FAMILY_BRAIN_PATH"] = str(self.vault)

        import plugins._brain_common as bc
        bc._brain_module = None

    def tearDown(self):
        if self._old_env is None:
            os.environ.pop("FAMILY_BRAIN_PATH", None)
        else:
            os.environ["FAMILY_BRAIN_PATH"] = self._old_env
        self._tmp.cleanup()

    def test_family_lists_roundtrip(self):
        import plugins.family_lists as fl

        p, res, _ = make_params({"action": "add", "list_name": "courses", "item": "lait, pain"}, speaker="camille")
        asyncio.run(fl.handler(p))
        self.assertEqual(len(res), 1)
        self.assertEqual(res[0]["added"], ["lait", "pain"])

        p2, res2, _ = make_params({"action": "read", "list_name": "shopping"}, speaker="fred")
        asyncio.run(fl.handler(p2))
        self.assertEqual(res2[0]["items"], ["lait", "pain"])

        p3, res3, _ = make_params({"action": "remove", "list_name": "courses", "item": "lait"}, speaker="fred")
        asyncio.run(fl.handler(p3))
        self.assertTrue(res3[0]["ok"])
        self.assertEqual(res3[0]["removed"], "lait")

    def test_brain_search_enforces_speaker_acl(self):
        import plugins.brain_search as bs

        # Camille sees shared wifi, NOT Fred's surprise
        p, res, _ = make_params({"query": "wifi"}, speaker="camille")
        asyncio.run(bs.handler(p))
        self.assertEqual(res[0]["count"], 1)

        p2, res2, _ = make_params({"query": "velo"}, speaker="camille")
        asyncio.run(bs.handler(p2))
        self.assertEqual(res2[0]["count"], 0)

        # Fred sees his own private note
        p3, res3, _ = make_params({"query": "velo"}, speaker="fred")
        asyncio.run(bs.handler(p3))
        self.assertEqual(res3[0]["count"], 1)

    def test_brain_remember_shared_and_private(self):
        import plugins.brain_remember as br

        p, res, _ = make_params({"text": "Loulou a piscine mardi", "scope": "shared"}, speaker="camille")
        asyncio.run(br.handler(p))
        self.assertTrue(res[0]["ok"])
        self.assertIn("shared/memory/", res[0]["path"])

        # Unknown speaker cannot write private
        p2, res2, _ = make_params({"text": "secret", "scope": "private"}, speaker=None)
        asyncio.run(br.handler(p2))
        self.assertIn("error", res2[0])

    def test_ask_openclaw_speaker_gate_and_http(self):
        import plugins.ask_openclaw as ao

        # Non-Fred and default "family" speakers are blocked cleanly
        for blocked in ("camille", "family", None):
            p, res, llm = make_params({"request": "Vérifie mes mails"}, speaker=blocked)
            asyncio.run(ao.handler(p))
            self.assertIn("error", res[0])
            self.assertEqual(llm.pushed, [])

        # Fred succeeds with mocked HTTP
        fake_resp = mock.MagicMock()
        fake_resp.read.return_value = json.dumps({
            "choices": [{"message": {"content": "Tu as un rendez-vous dentiste demain à 14h."}}]
        }).encode("utf-8")
        fake_resp.__enter__.return_value = fake_resp

        with mock.patch.dict(os.environ, {"OPENCLAW_TOKEN": "test-tok"}), \
             mock.patch("urllib.request.urlopen", return_value=fake_resp) as m_open:
            p2, res2, llm2 = make_params({"request": "Quel est mon agenda demain ?"}, speaker="fred")
            asyncio.run(ao.handler(p2))
            self.assertTrue(res2[0]["ok"])
            self.assertIn("dentiste", res2[0]["answer"])
            self.assertEqual(len(llm2.pushed), 1)  # filler speech pushed
            req_obj = m_open.call_args[0][0]
            self.assertEqual(req_obj.headers.get("X-openclaw-message-channel"), "merlin-voice")

    def test_household_brief_injected(self):
        from plugins._brain_common import household_brief
        self.assertIn("Brief test foyer", household_brief())


if __name__ == "__main__":
    unittest.main()
