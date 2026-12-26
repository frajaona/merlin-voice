"""Test autonome : venv/bin/python candidates/test_lister_playlists_sonos_disponibles.py"""
import asyncio
import importlib.util
import inspect
import sys
from pathlib import Path
from unittest.mock import AsyncMock, MagicMock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))  # plugins/, lang_profile… comme le fait le bot

from pipecat.adapters.schemas.function_schema import FunctionSchema  # noqa: E402

PLUGIN = ROOT / "candidates" / "lister_playlists_sonos_disponibles.py"
spec = importlib.util.spec_from_file_location("lister_playlists_sonos_disponibles", PLUGIN)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

assert isinstance(mod.SCHEMA, FunctionSchema), "SCHEMA doit être un FunctionSchema"
assert mod.SCHEMA.name == "lister_playlists_sonos_disponibles", mod.SCHEMA.name
assert inspect.iscoroutinefunction(mod.handler), "handler doit être une coroutine"


def make_params(arguments):
    params = MagicMock()
    params.arguments = arguments
    params.result_callback = AsyncMock()
    params.llm = MagicMock()
    params.llm.push_frame = AsyncMock()
    return params


def fake_browse(eid, ctype=None, cid=None):
    if ctype == "favorites":
        return [{"title": "Sonos", "media_content_type": "favorites_folder",
                 "media_content_id": "object.container"}]
    if ctype == "favorites_folder":
        return [
            {"title": "Jazz du dimanche", "media_content_type": "playlist",
             "media_content_id": "SQ:1"},
            {"title": "France Inter", "media_content_type": "music",
             "media_content_id": "R:0/0/1"},
        ]
    raise AssertionError(f"browse inattendu: {ctype} {cid}")


def check(arguments, patched=True):
    params = make_params(arguments)
    if patched:
        mod.common.states = lambda: {"media_player.salon": {"state": "idle"}}
        mod.common.ws_browse = fake_browse
        mod.common.nas_browse = lambda eid, ct, ci, force=False: [
            {"title": "Jogging", "media_content_type": "playlist",
             "media_content_id": "A:PLAYLISTS/Jogging"},
            {"title": "jazz du dimanche", "media_content_type": "playlist",
             "media_content_id": "A:PLAYLISTS/jazz"},
        ]
    asyncio.run(mod.handler(params))
    assert params.result_callback.await_count == 1, params.result_callback.await_count
    result = params.result_callback.await_args.args[0]
    assert isinstance(result, dict), type(result)
    return result


# Cas nominal : favoris + NAS, dédoublonnés.
res = check({"limite": 10})
assert res.get("playlists") == ["Jazz du dimanche", "Jogging"], res
assert res["total"] == 2, res

# Filtre.
res = check({"filtre": "jogging"})
assert res.get("playlists") == ["Jogging"], res

# Filtre sans résultat → erreur propre, callback une seule fois.
res = check({"filtre": "zzz"})
assert "error" in res, res

# Home Assistant injoignable → {"error": ...}, jamais d'exception.
def boom():
    raise RuntimeError("HA injoignable")

mod.common.states = boom
res = check({}, patched=False)
assert "error" in res, res

print("OK — lister_playlists_sonos_disponibles")
