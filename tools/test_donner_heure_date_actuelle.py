"""Test autonome : venv/bin/python candidates/test_donner_heure_date_actuelle.py (depuis la racine)."""
import asyncio
import importlib.util
import inspect
import sys
from pathlib import Path
from unittest.mock import AsyncMock, MagicMock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from pipecat.adapters.schemas.function_schema import FunctionSchema  # noqa: E402

PLUGIN = ROOT / "candidates" / "donner_heure_date_actuelle.py"
spec = importlib.util.spec_from_file_location("donner_heure_date_actuelle", PLUGIN)
plugin = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plugin)


def _params(arguments):
    params = MagicMock()
    params.arguments = arguments
    params.result_callback = AsyncMock()
    params.llm = MagicMock()
    params.llm.push_frame = AsyncMock()
    return params


async def _call(arguments):
    params = _params(arguments)
    await plugin.handler(params)
    assert params.result_callback.await_count == 1, "result_callback doit être appelé exactement une fois"
    result = params.result_callback.await_args.args[0]
    assert isinstance(result, dict), "le résultat doit être un dict"
    return result


async def main():
    assert isinstance(plugin.SCHEMA, FunctionSchema)
    assert plugin.SCHEMA.name == "donner_heure_date_actuelle"
    assert inspect.iscoroutinefunction(plugin.handler)

    result = await _call({"fuseau_horaire": "Europe/Paris"})
    assert "error" not in result, result
    assert result["heure"] and result["date"], result

    result = await _call({})
    assert "error" not in result, result

    result = await _call({"fuseau_horaire": "Nulle/Part"})
    assert "error" not in result and "avertissement" in result, result

    print("OK")


if __name__ == "__main__":
    asyncio.run(main())
