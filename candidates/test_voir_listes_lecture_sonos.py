"""Test autonome : venv/bin/python candidates/test_voir_listes_lecture_sonos.py (depuis la racine)."""
import asyncio
import importlib.util
import inspect
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock

REPO = Path(__file__).resolve().parent.parent
if str(REPO) not in sys.path:
    sys.path.insert(0, str(REPO))

from pipecat.adapters.schemas.function_schema import FunctionSchema

PLUGIN_PATH = REPO / "candidates" / "voir_listes_lecture_sonos.py"
spec = importlib.util.spec_from_file_location("voir_listes_lecture_sonos", PLUGIN_PATH)
plugin = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plugin)

# --- contrat ---
assert isinstance(plugin.SCHEMA, FunctionSchema), "SCHEMA doit être un FunctionSchema"
assert plugin.SCHEMA.name == "voir_listes_lecture_sonos", plugin.SCHEMA.name
assert inspect.iscoroutinefunction(plugin.handler), "handler doit être une coroutine"

# --- Home Assistant simulé : aucun accès réseau ---
common = plugin.common
common.states = lambda: {"media_player.salon": {"entity_id": "media_player.salon", "state": "idle"}}
common.nas_browse = lambda eid, ct, ci, force=False: [
    {"title": "Jazz du dimanche"}, {"title": "Soirée rock"}, {"title": "Jazz du dimanche"},
]


def fake_ws_browse(eid, ct=None, ci=None):
    if ct == "favorites":
        return [{"title": "Sonos Playlists", "media_content_type": "favorites_folder",
                 "media_content_id": "favorites/playlists"}]
    return [{"title": "Réveil doux"}]


common.ws_browse = fake_ws_browse


async def call(arguments):
    result_callback = AsyncMock()
    llm = SimpleNamespace(push_frame=AsyncMock())
    params = SimpleNamespace(
        function_name="voir_listes_lecture_sonos",
        tool_call_id="call_test_1",
        arguments=arguments,
        llm=llm,
        context=None,
        result_callback=result_callback,
    )
    await plugin.handler(params)
    assert result_callback.await_count == 1, f"result_callback appelé {result_callback.await_count} fois"
    result = result_callback.await_args.args[0]
    assert isinstance(result, dict), f"résultat non dict: {result!r}"
    return result


async def main():
    result = await call({})
    assert "listes_de_lecture" in result, result
    listes = result["listes_de_lecture"]
    assert listes["bibliotheque"]["noms"] == ["Jazz du dimanche", "Soirée rock"], listes
    assert listes["favoris_sonos"]["noms"] == ["Réveil doux"], listes

    result = await call({"recherche": "jazz"})
    assert result["listes_de_lecture"]["bibliotheque"]["noms"] == ["Jazz du dimanche"], result

    result = await call({"recherche": "zzz-inexistant"})
    assert "error" in result, result

    # Home Assistant injoignable : erreur propre, callback exactement une fois.
    def boom():
        raise RuntimeError("HA injoignable")

    common.states = boom
    result = await call({})
    assert "error" in result, result


asyncio.run(main())
print("OK — test_voir_listes_lecture_sonos")
