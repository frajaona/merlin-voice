"""voir_listes_lecture_sonos — liste les listes de lecture (playlists) Sonos disponibles.

Sources, en lecture seule (rien n'est joué) :
- favoris Sonos rangés dans un dossier « playlist » (dont les playlists Sonos SQ:n),
- playlists de la bibliothèque NAS (index Sonos, cache disque quotidien),
- alias du foyer (data/sonos-aliases.json).

Réutilise la plomberie de plugins/_sonos_common.py (Home Assistant).
"""
import asyncio
import json
import sys
from pathlib import Path

# Les imports « plugins._sonos_common » / « lang_profile » doivent marcher depuis
# candidates/ comme depuis plugins/ : on garantit la racine du dépôt dans sys.path.
_REPO_ROOT = str(Path(__file__).resolve().parent.parent)
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

from loguru import logger
from pipecat.adapters.schemas.function_schema import FunctionSchema
from pipecat.frames.frames import TTSSpeakFrame
from pipecat.services.llm_service import FunctionCallParams

from lang_profile import phrase
from plugins import _sonos_common as common

SCHEMA = FunctionSchema(
    name="voir_listes_lecture_sonos",
    description=(
        "Donne la liste des listes de lecture (playlists) Sonos disponibles à la "
        "maison : playlists Sonos et favoris, playlists de la bibliothèque musicale "
        "et raccourcis du foyer. À utiliser quand l'utilisateur demande quelles "
        "playlists ou listes de lecture il peut écouter. Ne lance aucune musique."
    ),
    properties={
        "recherche": {
            "type": "string",
            "description": (
                "Mot-clé facultatif pour ne garder que les listes dont le nom le "
                "contient (ex : 'jazz', 'enfants'). Vide pour tout lister."
            ),
        },
    },
    required=[],
)

MAX_PER_SOURCE = 30  # résultat lu à voix haute : on reste compact


def _dedupe(names: list[str]) -> list[str]:
    seen, out = set(), []
    for n in names:
        k = common.norm(n)
        if n and k not in seen:
            seen.add(k)
            out.append(n)
    return sorted(out, key=common.norm)


def _favorite_playlists(eid: str) -> list[str]:
    """Favoris Sonos situés dans un dossier de type playlist."""
    names = []
    for folder in common.ws_browse(eid, "favorites", ""):
        label = common.norm(
            f"{folder.get('title', '')} {folder.get('media_content_type', '')} "
            f"{folder.get('media_content_id', '')}"
        )
        if "playlist" not in label:
            continue
        for c in common.ws_browse(
            eid, folder.get("media_content_type"), folder.get("media_content_id")
        ):
            names.append(c.get("title", ""))
    return names


def _nas_playlists(eid: str) -> list[str]:
    ct, ci = common.NAS_CATEGORIES["playlist"]
    return [c.get("title", "") for c in common.nas_browse(eid, ct, ci)]


def _alias_playlists() -> list[str]:
    path = common.REPO / "data" / "sonos-aliases.json"
    try:
        return list(json.loads(path.read_text()).keys())
    except (OSError, json.JSONDecodeError):
        return []


def _run(recherche: str) -> dict:
    sts = common.states()
    if not sts:
        return {"error": "aucune enceinte Sonos vue par Home Assistant"}
    eid = sorted(sts)[0]

    sources = {
        "favoris_sonos": lambda: _favorite_playlists(eid),
        "bibliotheque": lambda: _nas_playlists(eid),
        "raccourcis": _alias_playlists,
    }
    want = common.norm(recherche) if recherche else ""
    listes, problemes = {}, []
    for label, fetch in sources.items():
        try:
            names = _dedupe(fetch())
        except Exception as e:  # une source en panne ne casse pas les autres
            logger.warning(f"voir_listes_lecture_sonos: source {label} KO ({e})")
            problemes.append(label)
            continue
        if want:
            names = [n for n in names if want in common.norm(n)]
        if names:
            listes[label] = {"total": len(names), "noms": names[:MAX_PER_SOURCE]}

    if not listes:
        if problemes and len(problemes) == len(sources):
            return {"error": "impossible de lire les listes de lecture Sonos"}
        suffixe = f" correspondant à '{recherche}'" if recherche else ""
        return {"error": f"aucune liste de lecture Sonos trouvée{suffixe}"}
    result = {"listes_de_lecture": listes}
    if problemes:
        result["sources_indisponibles"] = problemes
    return result


async def handler(params: FunctionCallParams):
    try:
        recherche = str((params.arguments or {}).get("recherche") or "").strip()
        logger.info(f"voir_listes_lecture_sonos: recherche={recherche!r}")
        # La lecture passe par Home Assistant (websocket) : peut dépasser 1 s.
        await params.llm.push_frame(TTSSpeakFrame(phrase("looking", params.llm)))
        result = await asyncio.to_thread(_run, recherche)
    except Exception as e:
        logger.warning(f"voir_listes_lecture_sonos failed: {e}")
        result = {"error": f"listes de lecture indisponibles: {e}"}
    await params.result_callback(result)
