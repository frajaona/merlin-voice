"""donner_heure_date_actuelle — donne l'heure et la date actuelles (fuseau Europe/Paris par défaut)."""
import asyncio
from datetime import datetime
from zoneinfo import ZoneInfo

from loguru import logger
from pipecat.adapters.schemas.function_schema import FunctionSchema
from pipecat.services.llm_service import FunctionCallParams

DEFAULT_TZ = "Europe/Paris"

_JOURS = ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"]
_MOIS = [
    "janvier", "février", "mars", "avril", "mai", "juin",
    "juillet", "août", "septembre", "octobre", "novembre", "décembre",
]

SCHEMA = FunctionSchema(
    name="donner_heure_date_actuelle",
    description=(
        "Donne l'heure et la date actuelles (jour de la semaine, jour, mois, année). "
        "À utiliser quand l'utilisateur demande l'heure qu'il est, la date ou le jour d'aujourd'hui."
    ),
    properties={
        "fuseau_horaire": {
            "type": "string",
            "description": (
                "Fuseau horaire IANA optionnel, par exemple 'Europe/Paris' ou 'America/New_York'. "
                "Par défaut : Europe/Paris."
            ),
        },
    },
    required=[],
)


def _now_info(tz_name: str) -> dict:
    tz = ZoneInfo(tz_name)
    now = datetime.now(tz)
    heure = f"{now.hour} heures" + (f" {now.minute:02d}" if now.minute else "")
    date = f"{_JOURS[now.weekday()]} {now.day} {_MOIS[now.month - 1]} {now.year}"
    return {
        "fuseau_horaire": tz_name,
        "heure": now.strftime("%H:%M"),
        "heure_parlee": heure,
        "date": date,
        "jour_semaine": _JOURS[now.weekday()],
        "iso": now.isoformat(timespec="seconds"),
    }


async def handler(params: FunctionCallParams):
    try:
        args = params.arguments or {}
        tz_name = str(args.get("fuseau_horaire") or DEFAULT_TZ).strip() or DEFAULT_TZ
        logger.info(f"donner_heure_date_actuelle: fuseau=[{tz_name}]")
        try:
            # Le chargement des données de fuseau peut lire le disque : hors de l'event loop.
            info = await asyncio.to_thread(_now_info, tz_name)
        except Exception as e:
            logger.warning(f"donner_heure_date_actuelle: fuseau invalide [{tz_name}]: {e}")
            if tz_name == DEFAULT_TZ:
                raise
            info = await asyncio.to_thread(_now_info, DEFAULT_TZ)
            info["avertissement"] = f"fuseau horaire '{tz_name}' inconnu, Europe/Paris utilisé"
        await params.result_callback(info)
    except Exception as e:
        logger.warning(f"donner_heure_date_actuelle failed: {e}")
        await params.result_callback({"error": f"heure indisponible: {e}"})
