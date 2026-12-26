"""lister_playlists_sonos_disponibles — liste les playlists visibles par les Sonos.

Sources (via Home Assistant, plomberie partagée plugins/_sonos_common.py) :
1. favoris Sonos qui sont des playlists (dont les playlists Sonos « SQ:n ») ;
2. playlists de la bibliothèque NAS (index Sonos, cache disque quotidien).
Lecture seule : rien n'est lancé sur les enceintes.
"""
import asyncio

from loguru import logger
from pipecat.adapters.schemas.function_schema import FunctionSchema
from pipecat.frames.frames import TTSSpeakFrame
from pipecat.services.llm_service import FunctionCallParams

from plugins import _sonos_common as common

SCHEMA = FunctionSchema(
    name="lister_playlists_sonos_disponibles",
    description=(
        "Liste les playlists (listes de lecture) que les enceintes Sonos de la "
        "maison voient : playlists Sonos et favoris, playlists de la "
        "bibliothèque musicale. À utiliser quand on demande quelles playlists "
        "ou listes de lecture sont disponibles. Ne lance aucune musique."
    ),
    properties={
        "filtre": {
            "type": "string",
            "description": (
                "Mot ou fragment de nom pour ne garder que les playlists qui "
                "le contiennent (ex : 'jazz'). Optionnel."
            ),
        },
        "limite": {
            "type": "integer",
            "description": "Nombre maximum de playlists à renvoyer (défaut 30).",
        },
    },
    required=[],
)

_DEFAULT_LIMIT = 30
_MAX_LIMIT = 100


def _is_playlist(item: dict) -> bool:
    ctype = str(item.get("media_content_type") or "").lower()
    cid = str(item.get("media_content_id") or "")
    return "playlist" in ctype or cid.startswith("SQ:") or "A:PLAYLISTS" in cid


def _collect() -> dict:
    """Synchrone (urllib / websocket) — à appeler via asyncio.to_thread."""
    sts = common.states()
    if not sts:
        return {"error": "aucune enceinte Sonos vue par Home Assistant"}
    # Une enceinte débranchée reste dans HA en « unavailable » (chambre_loulou
    # le 26/12) : ce n'est pas elle qu'on interroge.
    joignables = sorted(e for e, s in sts.items() if (s or {}).get("state") != "unavailable")
    if not joignables:
        return {"error": "aucune enceinte Sonos joignable pour le moment"}
    eid = joignables[0]

    names: dict[str, str] = {}  # clé normalisée → nom affiché (dédoublonnage)
    sources: list[str] = []

    # 1. Favoris Sonos (dossiers → enfants), on garde les playlists.
    try:
        for folder in common.ws_browse(eid, "favorites", ""):
            if _is_playlist(folder) and folder.get("title"):
                names.setdefault(common.norm(folder["title"]), folder["title"])
                continue
            if not folder.get("media_content_type") or not folder.get("media_content_id"):
                continue
            # Tout ce qui est étoilé dans le dossier « Playlists » est une
            # playlist, quel que soit son identifiant : celles des services de
            # streaming sont en « FV:2/n » (vu sur les enceintes le 26/12 :
            # « Découverte » et « Loulou&Gaby » manquaient).
            in_playlists = "playlistcontainer" in str(folder["media_content_id"]).lower()
            for c in common.ws_browse(
                eid, folder["media_content_type"], folder["media_content_id"]
            ):
                if (in_playlists or _is_playlist(c)) and c.get("title"):
                    names.setdefault(common.norm(c["title"]), c["title"])
        sources.append("favoris Sonos")
    except Exception as e:
        logger.warning(f"lister_playlists_sonos_disponibles: favoris KO ({e})")

    # 2. Playlists de la bibliothèque NAS.
    try:
        ct, ci = common.NAS_CATEGORIES["playlist"]
        for c in common.nas_browse(eid, ct, ci):
            if c.get("title"):
                names.setdefault(common.norm(c["title"]), c["title"])
        sources.append("bibliothèque NAS")
    except Exception as e:
        logger.warning(f"lister_playlists_sonos_disponibles: NAS KO ({e})")

    if not sources:
        return {"error": "impossible de lire les playlists Sonos pour le moment"}
    return {"names": sorted(names.values(), key=str.casefold), "sources": sources}


async def handler(params: FunctionCallParams):
    try:
        args = params.arguments or {}
        filtre = str(args.get("filtre") or "").strip()
        try:
            limite = int(args.get("limite") or _DEFAULT_LIMIT)
        except (TypeError, ValueError):
            limite = _DEFAULT_LIMIT
        limite = max(1, min(limite, _MAX_LIMIT))
        logger.info(
            f"lister_playlists_sonos_disponibles: filtre={filtre!r} limite={limite}"
        )
        # Fill the dead air while Home Assistant is queried.
        await params.llm.push_frame(TTSSpeakFrame("Je regarde ça."))
        data = await asyncio.to_thread(_collect)
        if "error" in data:
            await params.result_callback(data)
            return
        names = data["names"]
        if filtre:
            want = common.norm(filtre)
            names = [n for n in names if want in common.norm(n)]
        if not names:
            await params.result_callback({
                "error": "aucune playlist trouvée"
                + (f" pour '{filtre}'" if filtre else ""),
                "sources": data["sources"],
            })
            return
        result = {
            "playlists": names[:limite],
            "total": len(names),
            "sources": data["sources"],
        }
        if len(names) > limite:
            # Sans ça, Olympia citait 30 noms sur 60 comme si c'était tout (26/12).
            result["instruction"] = (
                f"Dis qu'il y en a {len(names)} en tout et que tu n'en cites que "
                f"les {limite} premières par ordre alphabétique ; propose de "
                "chercher par nom pour les autres."
            )
        await params.result_callback(result)
    except Exception as e:
        logger.warning(f"lister_playlists_sonos_disponibles failed: {e}")
        await params.result_callback({"error": f"playlists indisponibles: {e}"})
