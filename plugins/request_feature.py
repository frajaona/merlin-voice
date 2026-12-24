"""request_feature — enregistre les capacités manquantes demandées par l'utilisateur.

Les demandes s'accumulent dans data/feature-requests.jsonl ; c'est la file
d'attente du futur atelier nocturne (génération d'un nouveau plugin par un
modèle cloud, revue humaine, activation).
"""
import datetime
import json
from pathlib import Path

from loguru import logger
from pipecat.adapters.schemas.function_schema import FunctionSchema
from pipecat.services.llm_service import FunctionCallParams

REQUESTS_FILE = Path(__file__).resolve().parent.parent / "data" / "feature-requests.jsonl"

SCHEMA = FunctionSchema(
    name="request_feature",
    description=(
        "À appeler UNIQUEMENT quand l'utilisateur demande une action qu'aucun outil "
        "existant ne permet encore de faire (ex : horaires de train SNCF, menu de la "
        "cantine, horaires de marée, piloter un appareil non géré...). Ne l'appelle "
        "jamais si un outil disponible couvre déjà la demande (listes, mémoire, "
        "OpenClaw, Sonos, lumières, météo, minuteur). Enregistre la demande pour "
        "qu'un nouvel outil soit développé. N'annonce jamais une action comme effectuée "
        "sans outil pour la faire réellement."
    ),
    properties={
        "capability": {
            "type": "string",
            "description": "La capacité manquante, en une phrase (ex : 'consulter les horaires de marée').",
        },
        "user_request": {
            "type": "string",
            "description": "La demande originale de l'utilisateur, reformulée fidèlement.",
        },
    },
    required=["capability"],
)


def _mirror_to_family_brain(entry: dict):
    """Best-effort mirror into the shared Family Brain backlog (never blocks/raises)."""
    try:
        from plugins._brain_common import get_brain
        get_brain().log_improvement(
            title=entry.get("capability", ""),
            detail=f"Demande vocale : « {entry.get('user_request', '')} »",
            target="merlin",
            source="voice",
            actor="fred",
        )
    except Exception as e:
        logger.debug(f"request_feature brain mirror skipped: {e}")


async def handler(params: FunctionCallParams):
    entry = {
        "ts": datetime.datetime.now().isoformat(timespec="seconds"),
        "capability": params.arguments.get("capability", ""),
        "user_request": params.arguments.get("user_request", ""),
        "status": "pending",
    }
    logger.info(f"request_feature: [{entry['capability']}]")
    try:
        REQUESTS_FILE.parent.mkdir(exist_ok=True)
        with open(REQUESTS_FILE, "a", encoding="utf-8") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")
        # « Vas-y » right after this means this request: build_skill reads it.
        params.llm.merlin_last_request_ts = entry["ts"]
        _mirror_to_family_brain(entry)

        await params.result_callback({
            "logged": True,
            "instruction": (
                "Dis honnêtement que tu ne sais pas encore faire ça, que la demande "
                "est notée, et propose de fabriquer cet outil maintenant (quelques "
                "minutes). N'appelle build_skill que si l'utilisateur accepte."
            ),
        })
    except Exception as e:
        logger.warning(f"request_feature failed: {e}")
        await params.result_callback({"error": str(e)})
