"""build_skill — lance l'atelier de fabrication pour une demande enregistrée.

Séparé de request_feature pour que la fabrication (qui consomme du quota de
modèle cloud) ne démarre jamais sans confirmation explicite de l'utilisateur.
"""
import json
import subprocess
import sys
from pathlib import Path

from loguru import logger
from pipecat.adapters.schemas.function_schema import FunctionSchema
from pipecat.services.llm_service import FunctionCallParams

REPO = Path(__file__).resolve().parent.parent
REQUESTS_FILE = REPO / "data" / "feature-requests.jsonl"

SCHEMA = FunctionSchema(
    name="build_skill",
    description=(
        "Lance la fabrication d'un outil pour une demande déjà enregistrée par "
        "request_feature. N'appelle cet outil QUE si l'utilisateur a explicitement "
        "confirmé vouloir lancer la fabrication. La fabrication prend quelques "
        "minutes et tourne en arrière-plan."
    ),
    properties={
        "capability": {
            "type": "string",
            "description": (
                "Quelques mots de la capacité à fabriquer, pour retrouver la demande "
                "(ex : 'horaires de marée'). Vide = la demande dont on vient de parler."
            ),
        },
    },
    required=[],
)


def _pending() -> list:
    if not REQUESTS_FILE.exists():
        return []
    entries = [json.loads(l) for l in REQUESTS_FILE.read_text(encoding="utf-8").splitlines() if l.strip()]
    return [e for e in entries if e.get("status") == "pending"]


def _cap(entry: dict) -> str:
    return (entry.get("capability") or "").strip().lower()


def _pick(pending: list, capability: str, last_ts: str | None) -> dict | None:
    """The request to build, or None when it is not clear which one is meant.

    Order: the requests the words name, else all of them; among those, the
    one logged in this conversation (request_feature leaves its id on the
    LLM service); else the only one there is (the same capability asked
    several times counts as one: the oldest). Two different requests and no
    way to tell: nothing is built — an old request must never be built in
    place of the one just asked for (2026-12-23)."""
    pool = pending
    if capability:
        needle = capability.lower()
        named = [e for e in pending if _cap(e) and (needle in _cap(e) or _cap(e) in needle)]
        if named:
            pool = named
    if last_ts:
        mine = next((e for e in pool if e.get("ts") == last_ts), None)
        if mine is not None:
            return mine
    if pool and len({_cap(e) for e in pool}) == 1:
        return pool[0]
    return None


async def handler(params: FunctionCallParams):
    capability = (params.arguments.get("capability") or "").strip()
    pending = _pending()
    if not pending:
        await params.result_callback({
            "error": "aucune demande en attente",
            "instruction": "Dis qu'il n'y a aucune demande en attente de fabrication.",
        })
        return
    entry = _pick(pending, capability, getattr(params.llm, "merlin_last_request_ts", None))
    # The workshop is told which request to build by its id; without one it
    # takes the oldest, which is only right when that is the one picked.
    if entry is not None and not entry.get("ts") and entry is not pending[0]:
        entry = None
    if entry is None:
        logger.info(f"build_skill: {len(pending)} pending requests, none designated — not building")
        await params.result_callback({
            "error": "plusieurs demandes en attente, impossible de savoir laquelle fabriquer",
            "pending": [e.get("capability", "") for e in pending],
            "instruction": (
                "Ne lance rien. Cite les demandes en attente et demande à "
                "l'utilisateur laquelle fabriquer."
            ),
        })
        return

    logger.info(f"build_skill: starting workshop for [{entry.get('capability')}]")
    try:
        with open(REPO / "data" / "workshop.log", "a") as log_file:
            subprocess.Popen(
                [sys.executable, str(REPO / "workshop.py")] + ([entry["ts"]] if entry.get("ts") else []),
                cwd=REPO, stdout=log_file, stderr=subprocess.STDOUT,
                start_new_session=True,
            )
        await params.result_callback({
            "building": entry.get("capability"),
            "instruction": (
                "Dis que la fabrication est lancée, qu'elle prendra quelques minutes, "
                "et que l'utilisateur peut demander où en est la fabrication à tout moment."
            ),
        })
    except Exception as e:
        logger.warning(f"build_skill failed: {e}")
        await params.result_callback({"error": str(e)})
