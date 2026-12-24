"""family_lists — gestion des listes partagées du foyer (courses, tâches, cadeaux, envies)."""
import asyncio

from loguru import logger
from pipecat.adapters.schemas.function_schema import FunctionSchema
from pipecat.services.llm_service import FunctionCallParams

from plugins._brain_common import current_speaker, get_brain

SCHEMA = FunctionSchema(
    name="family_lists",
    description=(
        "Lit ou modifie les listes partagées du foyer dans le cerveau familial "
        "(courses, tâches, cadeaux, envies, ou toute autre liste). Utilise cet "
        "outil pour ajouter/retirer un article de la liste de courses, lire ce "
        "qu'il faut acheter, gérer les tâches de la maison ou noter une idée cadeau."
    ),
    properties={
        "action": {
            "type": "string",
            "enum": ["read", "add", "remove", "list_all"],
            "description": (
                "'read' pour lire une liste, 'add' pour ajouter un ou plusieurs éléments, "
                "'remove' pour cocher/retirer un élément, 'list_all' pour voir toutes les listes."
            ),
        },
        "list_name": {
            "type": "string",
            "description": "Nom de la liste : 'courses' (par défaut), 'taches', 'cadeaux', 'envies', etc.",
        },
        "item": {
            "type": "string",
            "description": "Élément(s) à ajouter ou retirer (requis pour 'add' et 'remove').",
        },
    },
    required=["action"],
)


def _run_list_op(action: str, list_name: str, item: str | None, speaker: str | None) -> dict:
    brain = get_brain()
    return brain.list_op(list_name=list_name, action=action, item=item, actor=speaker)


async def handler(params: FunctionCallParams):
    action = params.arguments.get("action", "read")
    list_name = params.arguments.get("list_name", "courses")
    item = params.arguments.get("item")
    speaker = current_speaker(params.llm)
    logger.info(f"family_lists: action={action} list={list_name} item={item!r} speaker={speaker}")
    try:
        res = await asyncio.to_thread(_run_list_op, action, list_name, item, speaker)
        await params.result_callback(res)
    except Exception as e:
        logger.warning(f"family_lists failed: {e}")
        await params.result_callback({"error": f"impossible d'accéder à la liste : {e}"})
