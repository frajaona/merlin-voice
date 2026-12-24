"""Text preparation for the TTS (Merlin Voice): what is *spoken*, not what is logged.

Kokoro's French goes through espeak-ng, which reads written conventions
literally ("14h50" → « quatorze ache cinquante », "km/h" → « kilomètre ache »,
"3,5" → « trois, cinq », 🌞 → « soleil avec visage ») and mispronounces a few
household names (Sonos → « sono », Gaby → English « Gayby »). Measured on
`data/transcripts.db` and by phoneme dumps on 2026-12-24 — see
`docs/DECISIONS.md` of that date.

`prepare_for_speech(text, lang)` is applied by `FastKokoroTTSService` just
before phonemization, so transcripts, the dashboard and the echo filter keep
the original text. Three passes:

1. `strip_unspeakable` (every language): emoji, markdown residue, URLs.
2. `normalize_fr` (French only): clock times, units, decimals, currency,
   thousands separators, a few abbreviations.
3. `apply_lexicon`: respellings from `tts_lexicon.json` (per language, case
   insensitive, whole words/phrases). A respelling is plain text written the
   way the session language reads it ("Sonos" → "Sonosse"), not IPA, so
   anyone can add one. The file is re-read when it changes: no restart.

Env knobs:
    MERLIN_TTS_NORMALIZE  "0"/"off"/"false" to speak the text untouched (default: "1")
    MERLIN_TTS_LEXICON    path of the respelling file (default: tts_lexicon.json next to this module)
"""
from __future__ import annotations

import json
import os
import re
import threading
from pathlib import Path

from loguru import logger

TTS_NORMALIZE = os.getenv("MERLIN_TTS_NORMALIZE", "1").lower() not in ("0", "off", "false")
LEXICON_PATH = Path(
    os.getenv("MERLIN_TTS_LEXICON") or Path(__file__).with_name("tts_lexicon.json")
)

# --- 1. Unspeakable characters (every language) ------------------------------

_EMOJI = re.compile(
    "[\U0001F000-\U0001FAFF\u2600-\u27BF\u2B00-\u2BFF\uFE0F\u200D\U000E0020-\U000E007F]+"
)
_MD_LINK = re.compile(r"\[([^\]]+)\]\([^)]*\)")
_URL = re.compile(r"https?://\S+|www\.\S+")
_LINE_PREFIX = re.compile(r"^\s*(?:#{1,6}|[-•])\s+", re.M)
_MD_MARKS = re.compile(r"[*`]+")
_SPACES = re.compile(r"\s+")


def strip_unspeakable(text: str) -> str:
    """Drop what espeak-ng would read aloud or stumble on: emoji, markdown, URLs."""
    text = _MD_LINK.sub(r"\1", text)
    text = _URL.sub(" ", text)
    text = _LINE_PREFIX.sub("", text)
    text = _MD_MARKS.sub("", text)
    text = _EMOJI.sub(" ", text)
    return _SPACES.sub(" ", text.replace("’", "'")).strip()


# --- 2. French written conventions -------------------------------------------

_NOT_IN_NUMBER = r"(?<![\w:,.])"
_TIME_H = re.compile(_NOT_IN_NUMBER + r"(\d{1,2})\s?[hH]\s?(\d{2})?(?![\w:])")
_TIME_COLON = re.compile(_NOT_IN_NUMBER + r"(\d{1,2}):(\d{2})(?![\w:])")
# "1 500", "1 500" (nbsp) and the dotted French form "1.580" (measured in a
# real news reply); a dot followed by one or two digits is a decimal instead.
_THOUSANDS = re.compile(r"(?<![\d,.])(\d{1,3})((?:[ \u00A0\u202F]\d{3})+|(?:\.\d{3})+)(?![\d])")
_EURO_CENTS = re.compile(r"(\d+),(\d{1,2})\s?(?:€|euros?\b)")
_EURO = re.compile(r"(?<=\d)\s?€")
_DOLLAR = re.compile(r"(?<=\d)\s?\$")
_DECIMAL = re.compile(r"(?<![\d,.])(\d+)(?:,(\d+)|\.(\d{1,2}))(?!\d|[,.]\d)")
_PERCENT = re.compile(r"\s?%")
_DEGREES = re.compile(r"(?<=\d)\s?°(?:\s?C\b)?")
_ORDINAL = re.compile(r"\b(\d+)e\b")
_NUMERO = re.compile(r"\b[nN]°\s?(?=\d)")
_MONSIEUR = re.compile(r"\bM\.\s(?=[A-ZÀ-Ý])")
# Unit abbreviations espeak-ng spells out or misreads after a number
# ("10 min" → « dix main », "25 cl" → « cé-èl », "2 m" → « èm »). km, cm, mm
# and kg are already read correctly.
_UNITS = {
    "km/h": "kilomètres heure",
    "min": "minutes",
    "cl": "centilitres",
    "ml": "millilitres",
    "m": "mètres",
    "g": "grammes",
    "l": "litres",
    "L": "litres",
}
_UNIT = re.compile(r"(?<=\d)\s?(km\s?/\s?h|min|cl|ml|m|g|l|L)(?![\w/'-])")


def _hour(h: int) -> str:
    # espeak-ng does not agree the numeral: "1 heure" → « un heure ».
    if h == 1:
        return "une heure"
    if h == 21:
        return "vingt et une heures"
    return f"{h} heures" if h else "zéro heure"


def _clock(match: re.Match) -> str:
    h, m = int(match[1]), int(match[2] or 0)
    if h > 24 or m > 59:
        return match[0]
    if not m:
        return _hour(h)
    return f"{_hour(h)} {'une' if m == 1 else m}"


def _euros(match: re.Match) -> str:
    units, cents = int(match[1]), int(match[2].ljust(2, "0"))
    if not units:
        return f"{cents} centimes"
    return f"{units} euros {cents}" if cents else f"{units} euros"


def normalize_fr(text: str) -> str:
    """Rewrite French written conventions the way they are said aloud."""
    text = _TIME_H.sub(_clock, text)
    text = _TIME_COLON.sub(_clock, text)
    text = _THOUSANDS.sub(lambda m: m[1] + re.sub(r"\D", "", m[2]), text)
    text = _EURO_CENTS.sub(_euros, text)
    text = _EURO.sub(" euros", text)
    text = _DOLLAR.sub(" dollars", text)
    text = _UNIT.sub(lambda m: " " + _UNITS[re.sub(r"\s", "", m[1])], text)
    text = _DECIMAL.sub(lambda m: f"{m[1]} virgule {m[2] or m[3]}", text)
    text = _PERCENT.sub(" pour cent", text)
    text = _NUMERO.sub("numéro ", text)
    text = _DEGREES.sub(" degrés", text)
    text = _ORDINAL.sub(r"\1ème", text)
    text = _MONSIEUR.sub("Monsieur ", text)
    return _SPACES.sub(" ", text).strip()


# --- 3. Respelling lexicon ---------------------------------------------------


class Lexicon:
    """Per-language respellings loaded from a JSON file, reloaded on change.

    File shape: `{"fr": {"Sonos": "Sonosse", ...}, "en": {...}}` (keys starting
    with "_" are comments). A broken file keeps the last good version.
    """

    def __init__(self, path: Path):
        self._path = Path(path)
        self._lock = threading.Lock()
        self._mtime: float | None = None
        self._compiled: dict[str, tuple[re.Pattern, dict[str, str]]] = {}

    def _reload_if_changed(self) -> None:
        try:
            mtime = self._path.stat().st_mtime
        except OSError:
            mtime = None
        if mtime == self._mtime:
            return
        self._mtime = mtime
        if mtime is None:
            self._compiled = {}
            return
        try:
            raw = json.loads(self._path.read_text(encoding="utf-8"))
            compiled = {}
            for lang, entries in raw.items():
                if lang.startswith("_") or not isinstance(entries, dict):
                    continue
                table = {
                    k.replace("’", "'").lower(): str(v)
                    for k, v in entries.items()
                    if k.strip() and not k.startswith("_")
                }
                if not table:
                    continue
                keys = sorted(table, key=len, reverse=True)
                pattern = re.compile(
                    r"(?<!\w)(?:" + "|".join(map(re.escape, keys)) + r")(?!\w)", re.I
                )
                compiled[lang.lower()] = (pattern, table)
            self._compiled = compiled
            logger.info(
                f"TTS lexicon loaded from {self._path} "
                f"({ {lang: len(t) for lang, (_, t) in compiled.items()} })"
            )
        except Exception as e:
            logger.warning(f"TTS lexicon {self._path} unreadable, keeping previous entries: {e}")

    def apply(self, text: str, lang: str) -> str:
        with self._lock:
            self._reload_if_changed()
            entry = self._compiled.get(lang[:2].lower())
        if not entry:
            return text
        pattern, table = entry
        return pattern.sub(lambda m: table[m[0].lower()], text)


_lexicon = Lexicon(LEXICON_PATH)


def apply_lexicon(text: str, lang: str) -> str:
    return _lexicon.apply(text, lang)


def prepare_for_speech(text: str, lang: str) -> str:
    """Return the text to phonemize for `lang` (espeak code, e.g. "fr-fr").

    May return an empty string (emoji-only chunk): the caller must then skip
    synthesis rather than speak nothing.
    """
    if not TTS_NORMALIZE:
        return text
    text = strip_unspeakable(text)
    if lang[:2].lower() == "fr":
        text = normalize_fr(text)
    return apply_lexicon(text, lang)
