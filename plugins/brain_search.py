"""brain_search — recherche rapide (FTS5) dans le cerveau familial partagé."""
import asyncio

from loguru import logger
from pipecat.adapters.schemas.function_schema import FunctionSchema
from pipecat.services.llm_service import FunctionCallParams

from plugins._brain_common import current_speaker, get_brain

SCHEMA = FunctionSchema(
    name="brain_search",
    description=(
        "Recherche dans le cerveau familial (mémoire partagée Olympia) : infos "
        "sur la maison, la famille, les recettes, les projets/vacances, les notes "
        "récentes et les souvenirs notés. Respecte automatiquement la confidentialité "
        "selon la personne qui parle."
    ),
    properties={
        "query": {
            "type": "string",
            "description": "Mots-clés ou sujet à chercher dans le cerveau familial.",
        },
        "scope": {
            "type": "string",
            "enum": ["all", "shared", "private"],
            "description": "'all' (par défaut), 'shared' (foyer uniquement), ou 'private' (espace personnel du locuteur).",
        },
    },
    required=["query"],
)


def _search(query: str, scope: str, speaker: str | None) -> dict:
    brain = get_brain()
    results = brain.search(query, actor=speaker, scope=scope, limit=5)
    top_excerpt = None
    if results:
        note = brain.read_note(results[0]["path"], actor=speaker, max_chars=900)
        if "content" in note:
            top_excerpt = note["content"]
    return {
        "speaker": speaker or "family",
        "count": len(results),
        "results": results,
        "top_excerpt": top_excerpt,
    }


async def handler(params: FunctionCallParams):
    query = params.arguments.get("query", "")
    scope = params.arguments.get("scope", "all")
    speaker = current_speaker(params.llm)
    logger.info(f"brain_search: query={query!r} scope={scope} speaker={speaker}")
    try:
        res = await asyncio.to_thread(_search, query, scope, speaker)
        await params.result_callback(res)
    except Exception as e:
        logger.warning(f"brain_search failed: {e}")
        await params.result_callback({"error": str(e)})
