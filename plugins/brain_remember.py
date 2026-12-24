"""brain_remember — mémorise un fait ou une note dans le cerveau familial."""
import asyncio

from loguru import logger
from pipecat.adapters.schemas.function_schema import FunctionSchema
from pipecat.services.llm_service import FunctionCallParams

from plugins._brain_common import current_speaker, get_brain

SCHEMA = FunctionSchema(
    name="brain_remember",
    description=(
        "Enregistre une note, un souvenir ou une information importante dans le "
        "cerveau familial (partagé avec OpenClaw). Utilise cet outil quand on te "
        "demande de retenir quelque chose, prendre une note, ou mémoriser une info "
        "sur la famille, la maison, une recette ou un projet."
    ),
    properties={
        "text": {
            "type": "string",
            "description": "L'information ou la note à enregistrer, formulée clairement.",
        },
        "scope": {
            "type": "string",
            "enum": ["shared", "private"],
            "description": "'shared' (foyer, par défaut) ou 'private' (espace personnel du locuteur vérifié).",
        },
        "category": {
            "type": "string",
            "enum": ["memory", "house", "plans", "recipes", "notes", "goals"],
            "description": "Catégorie : 'memory' (journal du jour, défaut), 'house', 'plans', 'recipes', 'notes' ou 'goals'.",
        },
    },
    required=["text"],
)


def _remember(text: str, scope: str, category: str, speaker: str | None) -> dict:
    brain = get_brain()
    return brain.remember(
        text,
        actor=speaker,
        scope=scope,
        category=category,
        source="voice",
        speaker=speaker,
    )


async def handler(params: FunctionCallParams):
    text = params.arguments.get("text", "")
    scope = params.arguments.get("scope", "shared")
    category = params.arguments.get("category", "memory")
    speaker = current_speaker(params.llm)
    logger.info(f"brain_remember: scope={scope} cat={category} speaker={speaker} text={text[:60]!r}")
    try:
        res = await asyncio.to_thread(_remember, text, scope, category, speaker)
        await params.result_callback(res)
    except Exception as e:
        logger.warning(f"brain_remember failed: {e}")
        await params.result_callback({"error": str(e)})
