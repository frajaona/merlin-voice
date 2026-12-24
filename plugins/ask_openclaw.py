"""ask_openclaw — escalade vocale vers l'agent profond OpenClaw (Calendar, Gmail, Notion, HA avancé).

Appelé uniquement sur des tâches qui dépassent les plugins rapides locaux.
Strictement scopé par locuteur : par défaut seul `fred` peut escalader vers
`openclaw/main` (qui possède Upsy Gmail/Calendar/Drive/Notion et les droits
opérateur). Les futurs agents famille isolés s'activent via MERLIN_OPENCLAW_AGENT_MAP.
"""
import asyncio
import datetime
import json
import urllib.error
import urllib.request

from loguru import logger
from pipecat.adapters.schemas.function_schema import FunctionSchema
from pipecat.frames.frames import TTSSpeakFrame
from pipecat.services.llm_service import FunctionCallParams

from lang_profile import phrase
from plugins._brain_common import (
    current_lang,
    current_speaker,
    openclaw_agent_for_speaker,
    openclaw_endpoint,
)

SCHEMA = FunctionSchema(
    name="ask_openclaw",
    description=(
        "Interroge l'agent approfondi OpenClaw (Olympia) pour tout ce qui "
        "nécessite Google Calendar (agenda, rendez-vous), Gmail (e-mails), "
        "Notion, Google Drive, un rappel conditionnel (standing intent), "
        "un diagnostic domotique Home Assistant avancé, ou une réflexion complexe. "
        "Ne l'appelle pas pour les actions locales rapides (Sonos, lumières, minuteur, météo, listes)."
    ),
    properties={
        "request": {
            "type": "string",
            "description": "La question ou demande complète à transmettre à OpenClaw.",
        },
    },
    required=["request"],
)


def _call_openclaw(agent_id: str, speaker: str, lang: str, request_text: str) -> dict:
    base_url, token = openclaw_endpoint()
    if not token:
        return {"error": "OpenClaw non configuré (token absent)."}

    lang_hint = (
        "Réponds en français, sans markdown, en 2 ou 3 phrases courtes prêtes à être lues à voix haute."
        if lang == "fr"
        else "Reply in simple everyday English, plain text without markdown, in 2 or 3 short sentences ready to be spoken aloud."
    )
    today = datetime.date.today().isoformat()
    payload = {
        "model": f"openclaw/{agent_id}",
        "messages": [
            {"role": "system", "content": f"Requête vocale relayée par Merlin Voice (locuteur : {speaker}). {lang_hint}"},
            {"role": "user", "content": request_text},
        ],
    }
    req = urllib.request.Request(
        f"{base_url}/v1/chat/completions",
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "x-openclaw-session-key": f"merlin-voice:{speaker}:{today}",
            "x-openclaw-message-channel": "merlin-voice",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=45) as resp:
            data = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        return {"error": f"OpenClaw HTTP {e.code}"}
    except Exception as e:
        return {"error": f"OpenClaw indisponible : {e}"}

    choices = data.get("choices") or []
    if not choices:
        return {"error": "Réponse vide d'OpenClaw."}
    content = (choices[0].get("message", {}).get("content") or "").strip()
    return {"ok": True, "agent": agent_id, "answer": content}


async def handler(params: FunctionCallParams):
    request_text = (params.arguments.get("request") or "").strip()
    speaker = current_speaker(params.llm)
    lang = current_lang(params.llm)
    agent_id = openclaw_agent_for_speaker(speaker)
    logger.info(f"ask_openclaw: speaker={speaker} agent={agent_id} req={request_text[:80]!r}")

    if not request_text:
        await params.result_callback({"error": "Demande vide."})
        return
    if not agent_id:
        await params.result_callback({
            "error": (
                "L'accès à OpenClaw (agenda, mails, outils personnels) est réservé "
                "à Fred pour le moment."
            )
        })
        return

    await params.llm.push_frame(TTSSpeakFrame(phrase("looking", params.llm)))
    try:
        res = await asyncio.to_thread(_call_openclaw, agent_id, speaker, lang, request_text)
        await params.result_callback(res)
    except Exception as e:
        logger.warning(f"ask_openclaw failed: {e}")
        await params.result_callback({"error": f"escalade OpenClaw échouée : {e}"})
