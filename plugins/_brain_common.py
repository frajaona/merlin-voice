"""Shared Family Brain & OpenClaw bridge helpers for Merlin Voice plugins.

Loads the independent FamilyBrain library from ~/Developer/ai/family-brain/mcp
(configurable via FAMILY_BRAIN_PATH) with zero extra pip dependencies.
"""
from __future__ import annotations

import importlib.util
import json
import os
import sys
from pathlib import Path
from typing import Any

from loguru import logger

DEFAULT_BRAIN_PATH = Path.home() / "Developer" / "ai" / "family-brain"
OPENCLAW_CONFIG_PATH = Path.home() / ".openclaw" / "openclaw.json"

_brain_module = None


def brain_path() -> Path:
    return Path(os.getenv("FAMILY_BRAIN_PATH", str(DEFAULT_BRAIN_PATH))).expanduser().resolve()


def _load_brain_module():
    global _brain_module
    if _brain_module is not None:
        return _brain_module
    mod_file = brain_path() / "mcp" / "family_brain.py"
    if not mod_file.exists():
        raise FileNotFoundError(f"FamilyBrain introuvable : {mod_file}")
    spec = importlib.util.spec_from_file_location("family_brain_shared", mod_file)
    mod = importlib.util.module_from_spec(spec)
    sys.modules["family_brain_shared"] = mod
    spec.loader.exec_module(mod)
    _brain_module = mod
    return mod


def get_brain(vault_override: str | Path | None = None):
    """Return a FamilyBrain instance for the configured (or overridden) vault."""
    mod = _load_brain_module()
    return mod.FamilyBrain(vault_override or brain_path())


def current_speaker(llm: Any) -> str | None:
    """Verified speaker stamped on the LLM service by bot.py (None if unknown)."""
    return getattr(llm, "merlin_speaker", None)


def current_lang(llm: Any) -> str:
    return getattr(llm, "merlin_lang", "fr") or "fr"


def household_brief(max_chars: int = 2000) -> str:
    """Compact household context injected at session start (never raises)."""
    try:
        return get_brain().get_household_brief(max_chars=max_chars)
    except Exception as e:
        logger.warning(f"household_brief unavailable: {e}")
        return ""


def openclaw_endpoint() -> tuple[str, str]:
    """Return (base_url, bearer_token) for the local OpenClaw Gateway."""
    base_url = os.getenv("OPENCLAW_URL", "http://127.0.0.1:18789").rstrip("/")
    token = os.getenv("OPENCLAW_TOKEN", "").strip()
    if not token and OPENCLAW_CONFIG_PATH.exists():
        try:
            cfg = json.loads(OPENCLAW_CONFIG_PATH.read_text(encoding="utf-8"))
            token = str(cfg.get("gateway", {}).get("auth", {}).get("token", "")).strip()
        except Exception as e:
            logger.warning(f"Unable to read OpenClaw token: {e}")
    return base_url, token


def openclaw_agent_for_speaker(speaker: str | None) -> str | None:
    """Resolve which OpenClaw agent id a voice speaker may escalate to.

    Defaults to `fred:main` ONLY so non-Fred voices cannot invoke Fred's
    operator-level OpenClaw agent (Gmail, Calendar, Notion, HA admin).
    Extend via MERLIN_OPENCLAW_AGENT_MAP="fred:main,camille:camille" once
    isolated family OpenClaw agents exist.
    """
    if not speaker:
        return None
    raw_map = os.getenv("MERLIN_OPENCLAW_AGENT_MAP", "fred:main")
    mapping: dict[str, str] = {}
    for pair in raw_map.split(","):
        if ":" in pair:
            k, v = pair.split(":", 1)
            if k.strip() and v.strip():
                mapping[k.strip().lower()] = v.strip()
    return mapping.get(speaker.strip().lower())
