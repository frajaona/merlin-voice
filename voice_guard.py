"""Voice guard — keeps Olympia usable in public and in a full household.

Three defenses between the microphone and the LLM:

1. Hardened STT (GuardedWhisperSTT): better Whisper decoding (French initial
   prompt, no cross-segment conditioning) plus per-segment filtering of the
   classic French hallucinations ("Sous-titrage ST' 501", "Merci d'avoir
   regardé…", repeated-phrase loops, punctuation-only output).

2. Household speaker gate: one voice profile per enrolled person in
   data/voices/<name>.npz. Only enrolled voices can talk to Olympia.
   Enrollment: `tools/voice_profile.py enroll <name>`, then that person chats
   with Olympia alone until their profile completes (8 utterances).

3. Attention gate with activator binding: an exchange opens with the wake
   word ("Olympia") spoken by an enrolled voice — that person becomes the
   *activator* and only their voice is answered for the rest of the exchange,
   even if other household members chime in. Saying "Olympia…" again passes
   the mic. Attention stays open while the bot speaks and for a follow-up
   window after it stops (longer when the bot asked a question); outside
   attention everything is ignored.

Rejected utterances are still written to the transcript store with a
"[filtré: …]" prefix so the STT test set keeps its misrecognition examples
and thresholds can be tuned from real data.

Stop phrase / privacy hold: a stop word ("chut", "stop") in the same
utterance as the wake word ("Olympia chut", "Chut Olympia", "Olympia stop")
cuts the bot mid-sentence, closes the exchange and enters a privacy hold:
everything is rejected AND nothing is logged with content until an enrolled
voice re-activates with a full verified wake sentence ("Olympia, tu es là ?").
Any voice can stop — the failure asymmetry is the inverse of the wake word
(a false stop costs one re-wake; a missed stop is a privacy failure) — but
lifting the hold is stricter than a normal wake: no short-wake leniency, and
embedding failure fails CLOSED here (the one spot where it does).

Environment knobs (all optional):
    MERLIN_STOP_WORDS         comma list of stop words, each active when
                              paired with the wake word ("chut,chute,stop");
                              English mode: MERLIN_STOP_WORDS_EN (lang_profile.py)
    MERLIN_STOP_ACTIVATOR_ONLY "1": mid-exchange only the activator's voice
                              may stop (lenient bar — stop phrases are short;
                              embedding failure still stops; the raw-audio
                              channel then only cuts TTS, the hold waits for
                              the verified transcript). Default: any voice.
    MERLIN_STT_ENGINE         "parakeet" (default, parakeet-tdt-0.6b-v3 MLX) or
                              "whisper" (mlx-community/whisper-large-v3-turbo)
    MERLIN_PARAKEET_MODEL     HF repo of the MLX Parakeet model
    MERLIN_STT_MODEL          HF repo of the MLX Whisper model
    MERLIN_STT_PROMPT_EXTRA   extra vocabulary appended to the initial prompt
    MERLIN_SPEAKER_GATE       "off" to disable speaker verification
    MERLIN_SPEAKER_THRESHOLD  cosine similarity acceptance threshold (0.45,
                              espace TitaNet-L depuis 2026-08-24)
    MERLIN_FAMILY_MODE        "1": any enrolled voice accepted mid-exchange
                              (no activator binding — friendlier at home,
                              weaker in public)
    MERLIN_REQUIRE_WAKE       "0" to disable the attention gate
    MERLIN_FOLLOWUP_SECS      follow-up window after the bot stops (12)
    MERLIN_QUESTION_SECS      follow-up window after a bot question (15)
Polite closers: mid-exchange, an utterance that is nothing but thanks or
farewell ("Merci.", "Merci Olympia", "Au revoir") CLOSES the exchange instead
of being answered — but only when the voice looks like the ACTIVATOR
(lenient SHORT_WAKE_SIM bar, profile or live anchor). Any other or
unverifiable voice is ignored: no reply, no close, the window just expires.
"""
import asyncio
import io
import os
import threading
import time
import unicodedata
import wave
from pathlib import Path

import numpy as np
from loguru import logger

from pipecat.frames.frames import (
    BotStartedSpeakingFrame,
    BotStoppedSpeakingFrame,
    ErrorFrame,
    Frame,
    LLMConfigureOutputFrame,
    TranscriptionFrame,
)
from pipecat.processors.frame_processor import FrameDirection, FrameProcessor
from pipecat.processors.frameworks.rtvi.frames import RTVIServerMessageFrame
from pipecat.services.settings import STTSettings
from pipecat.services.stt_service import SegmentedSTTService
from pipecat.services.whisper.stt import WhisperSTTServiceMLX
from pipecat.utils.time import time_now_iso8601

import lang_profile

DATA_DIR = Path(__file__).resolve().parent / "data"
LEGACY_PROFILE_PATH = DATA_DIR / "voice_profile.npz"
VOICES_DIR = DATA_DIR / "voices"
# Capture du jeu d'éval locuteur (tools/eval_capture.py start <nom> / stop) :
# tant que ce fichier contient un nom, chaque énoncé accepté par le STT est
# archivé en wav+txt sous data/speaker-eval/<nom>/ — même canal que la prod.
EVAL_CAPTURE_PATH = DATA_DIR / "speaker-eval" / ".capture"
PENDING_PATH = VOICES_DIR / ".enrolling"
VOCAB_PATH = DATA_DIR / "stt_vocab.txt"
# TitaNet-L depuis le 2026-08-24 (banc sur nos voix : EER 6.8 % vs 31.8 %
# pour CAM++, 0 fausse acceptation au seuil 0.45, 26 ms/énoncé — voir
# tools/bench_speaker.py et docs/DECISIONS.md). Changer de modèle = changer
# d'espace : ré-inscrire les profils et recalibrer les seuils.
SPEAKER_MODEL_PATH = Path(__file__).resolve().parent / "models" / "nemo_en_titanet_large.onnx"

# Wake word "Olympia" (since 2026-09-06, was "Olympia" — see docs/DECISIONS.md).
# Whisper wrote it "Olympia" on every measured utterance; the i spelling is
# kept for safety. Prefix match to survive a glued suffix ("Olympiaaa").
WAKE_PREFIXES = ("olymp", "olimp")
# Real French words that start like the wake word — never wake on these.
# ("Olympe de Gouges" was once transcribed "Olympia de Gouges" under the
# prompt bias — accepted: rare, and the speaker gate still applies.)
# The lists live in lang_profile (one per language, `fr` = these values);
# the module-level names stay as the French defaults for callers and tests.
WAKE_EXCLUDE = lang_profile.FR.wake_exclude


def is_wake_word(word: str, exclude: frozenset = WAKE_EXCLUDE) -> bool:
    return word.startswith(WAKE_PREFIXES) and word not in exclude


# Exact-word match, not prefix: "stoppe la musique" or "parachute" must not
# stop the session. "Olympia stop-kill" works because normalize_words splits
# on the hyphen and "stop" matches. "chute" is in the default because Whisper
# transcribes the interjection "Chut !" as "chute." (measured) — the cost is
# a false stop on "Olympia … chute …" (rare, and a false stop is one re-wake).
STOP_WORDS = lang_profile.FR.stop_words  # env MERLIN_STOP_WORDS, read there

# Gate reasons for the stop flow — VoiceGate keys logging behavior on these
# (the stop command itself is logged, held-back turns are not).
STOP_REASON = "stop → mode privé"
HOLD_REASON = "privé"


def has_stop_word(words: list, stop_words: frozenset = STOP_WORDS) -> bool:
    return any(w in stop_words for w in words)


# Clôture polie : « merci » / « au revoir » pendant un échange = fin de
# l'échange, pas un tour à répondre. Motivé par l'incident du 2026-08-19 :
# les « Merci. » d'un tiers pendant la fenêtre de suivi étaient crédités à
# l'activateur (leniency tours courts) et chaque « De rien ! » ré-armait la
# fenêtre — l'échange ne mourait jamais. Cœurs volontairement limités aux
# remerciements/adieux : PAS « ok »/« d'accord »/« oui », qui sont des
# réponses légitimes aux questions du bot (ils restent de simples mots
# d'accompagnement ici).
CLOSER_CORE = lang_profile.FR.closer_core
CLOSER_FILLER = lang_profile.FR.closer_filler


def is_polite_closer(words: list, core: frozenset = CLOSER_CORE,
                     filler: frozenset = CLOSER_FILLER) -> bool:
    """True when the whole (normalized) utterance is a thanks/farewell."""
    return (
        0 < len(words) <= 6
        and any(w in core for w in words)
        and all(w in core or w in filler for w in words)
    )

STT_ENGINE = os.getenv("MERLIN_STT_ENGINE", "parakeet").strip().lower()
PARAKEET_MODEL = os.getenv("MERLIN_PARAKEET_MODEL", "mlx-community/parakeet-tdt-0.6b-v3")
STT_MODEL = os.getenv("MERLIN_STT_MODEL", "mlx-community/whisper-large-v3-turbo")
SPEAKER_GATE_ENABLED = os.getenv("MERLIN_SPEAKER_GATE", "on").lower() not in ("off", "0", "false")
# Calibrated 2026-08-24 on the recorded eval set (44 utterances, fred +
# camille, TitaNet-L space): legit clips ≥1.2s score 0.49-0.79 against their
# own profile (p10 0.54), the OTHER speaker never exceeds 0.37. At 0.45 :
# 0 fausse acceptation, 2 faux rejets (clips atypiques) sur 43. Historique
# CAM++ (échelle différente, seuil 0.60) : docs/DECISIONS.md 2026-08-13/24.
SPEAKER_THRESHOLD = float(os.getenv("MERLIN_SPEAKER_THRESHOLD", "0.45"))
FAMILY_MODE = os.getenv("MERLIN_FAMILY_MODE", "0").lower() in ("1", "on", "true")
STOP_ACTIVATOR_ONLY = os.getenv("MERLIN_STOP_ACTIVATOR_ONLY", "0").lower() in ("1", "on", "true")
REQUIRE_WAKE = os.getenv("MERLIN_REQUIRE_WAKE", "1").lower() not in ("off", "0", "false")
FOLLOWUP_SECS = float(os.getenv("MERLIN_FOLLOWUP_SECS", "12"))
# 30 → 15 le 2026-08-19 : le LLM finissait ses réponses par des questions de
# politesse, armant la fenêtre longue en continu pendant que la famille
# parlait (voir DECISIONS 2026-08-19) ; le prompt interdit désormais ces
# questions, la fenêtre longue ne sert plus qu'aux vraies clarifications.
QUESTION_SECS = float(os.getenv("MERLIN_QUESTION_SECS", "15"))

# Enrollment
ENROLL_TARGET = 8          # profile is complete after this many utterances
ENROLL_MIN_SECS = 1.2      # only enroll utterances at least this long
ENROLL_MIN_WORDS = 3
ENROLL_PENDING_TTL = 3600  # a stale .enrolling marker expires — while open it
                           # absorbs AND answers near-any voice (incident
                           # 2026-08-21 : marqueur resté ouvert, cf DECISIONS)
ADAPT_SIM = 0.60           # keep refining a profile on unmistakable matches —
                           # top ~40 % des scores self mesurés (médiane 0.67,
                           # max 0.79 en espace TitaNet ; était 0.75 en CAM++,
                           # où 0.55 avait laissé entrer un tiers)
ADAPT_MARGIN = 0.20        # ...and only if no OTHER enrolled profile scores
                           # almost as high — an ambiguous voice must never be
                           # absorbed (runaway du 2026-08-22 : profil pollué →
                           # absorbe la famille → encore plus poreux). Marges
                           # légitimes mesurées : p10 +0.29, médiane +0.43.
ATTRIB_MARGIN = 0.15       # naming a turn also requires a margin over the
                           # 2nd profile: below it the voice is ambiguous →
                           # unknown (mesuré 22/08 en CAM++ : une phrase de
                           # camille à marge −0.02 partait chez fred). Remonté
                           # 0.05 → 0.15 au passage TitaNet : p10 des marges
                           # légitimes +0.29, seul un clip atypique est dessous.
TOPK_SIMS = 3              # profile score = mean of the k closest stored
                           # embeddings, not the centroid — a multi-condition
                           # profile's centroid is mushy (mesuré 22/08 :
                           # équivalent au centroïde à 8 embeddings mono-
                           # session, l'écart vient avec la diversité)
PROFILE_MAX = 24           # rolling cap on stored embeddings per person
VERIFY_MIN_SECS = 1.0      # embeddings of shorter clips are too unstable to
                           # judge (a real "Olympia ?" scored 0.22 vs its owner)
VERIFY_MIN_WORDS = 3       # duration alone overstates content: it includes
                           # ~1s of VAD buffer, so a one-word "Non." measures
                           # >1s yet embedded at sim 0.08 vs its own speaker
SHORT_WAKE_SIM = 0.40      # lenient bar for identifying a short wake utterance.
                           # PAS un ratio du seuil plein : la barre doit rester
                           # AU-DESSUS des sims croisées mesurées (autre voix
                           # du foyer ≤ 0.37 en espace TitaNet, p90 0.33) —
                           # l'ancienne barre CAM++ 0.35 était sous le cross
                           # max (0.54) et laissait passer les « Merci » d'un
                           # tiers (incident documenté).
ANCHOR_MAX = 10            # embeddings kept from the activator's exchange

# Whisper hallucination filters
NO_SPEECH_MAX = 0.55       # drop segments Whisper itself doubts contain speech
LOGPROB_MIN = -1.1         # drop very low-confidence segments
_BLOCK_MARKERS = lang_profile.FR.hallucination_markers


def normalize_words(text: str) -> list:
    """Lowercase, strip accents and punctuation, split into words."""
    text = unicodedata.normalize("NFD", text.lower())
    text = "".join(c for c in text if unicodedata.category(c) != "Mn")
    return [w for w in "".join(c if c.isalnum() else " " for c in text).split() if w]


def looks_hallucinated(text: str, markers: tuple = _BLOCK_MARKERS) -> str | None:
    """Return a reason string if the transcription matches a known Whisper
    hallucination pattern, else None."""
    words = normalize_words(text)
    if not words:
        return "vide"
    joined = " ".join(words)
    for marker in markers:
        if marker in joined:
            return f"motif connu ({marker})"
    # Repetition loops: "t'es pas qu'on peut" ×4 etc.
    if len(words) >= 8 and len(set(words)) / len(words) < 0.4:
        return "boucle de repetition"
    # Same word 3+ times and nothing else: "Merci. Merci. Merci." — the
    # music-into-mic variant of the classic hallucination (measured
    # 2026-08-19, first day of Sonos playback: 33 ghost "Merci" in one
    # afternoon, one closed the activator's exchange). A doubled word
    # ("oui oui", "merci merci") stays valid — people do that; a tripled
    # one is Whisper transcribing the speakers.
    if len(words) >= 3 and len(set(words)) == 1:
        return "boucle de repetition"
    return None


class LastBotUtterance:
    """Most recent sentence the bot synthesized (to detect questions)."""

    def __init__(self):
        self.text = ""

    @property
    def is_question(self) -> bool:
        return self.text.rstrip().endswith("?")


# ---------------------------------------------------------------------------
# Speaker embeddings
# ---------------------------------------------------------------------------

_extractor = None

SPEAKER_MODEL_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
    "speaker-recongition-models/nemo_en_titanet_large.onnx"
)


def _get_extractor():
    """Lazy module-level singleton — shared across sessions."""
    global _extractor
    if _extractor is None:
        import sherpa_onnx

        if not SPEAKER_MODEL_PATH.exists():
            import urllib.request

            logger.info(f"downloading speaker model (~97 MB) to {SPEAKER_MODEL_PATH}")
            SPEAKER_MODEL_PATH.parent.mkdir(exist_ok=True)
            urllib.request.urlretrieve(SPEAKER_MODEL_URL, SPEAKER_MODEL_PATH)

        config = sherpa_onnx.SpeakerEmbeddingExtractorConfig(
            model=str(SPEAKER_MODEL_PATH), num_threads=2
        )
        _extractor = sherpa_onnx.SpeakerEmbeddingExtractor(config)
        logger.info(f"speaker embedding model loaded (dim={_extractor.dim})")
    return _extractor


def compute_embedding(audio_f32: np.ndarray, sample_rate: int = 16000) -> np.ndarray:
    """Speaker embedding of one utterance, L2-normalized. Blocking (~10ms)."""
    extractor = _get_extractor()
    stream = extractor.create_stream()
    stream.accept_waveform(sample_rate, audio_f32)
    stream.input_finished()
    embedding = np.asarray(extractor.compute(stream), dtype=np.float32)
    norm = np.linalg.norm(embedding)
    return embedding / norm if norm > 0 else embedding


def _normed_mean(embeddings: list) -> np.ndarray:
    mean = np.mean(embeddings, axis=0)
    norm = np.linalg.norm(mean)
    return mean / norm if norm > 0 else mean


# ---------------------------------------------------------------------------
# Household profiles
# ---------------------------------------------------------------------------

class PersonProfile:
    """Rolling set of one person's voice embeddings, persisted to disk."""

    def __init__(self, name: str, path: Path):
        self.name = name
        self._path = path
        self._embeddings: list = []
        if path.exists():
            try:
                data = np.load(path)
                self._embeddings = [e for e in data["embeddings"]]
            except Exception as e:
                logger.warning(f"voice profile '{name}' unreadable, starting fresh: {e}")

    @property
    def count(self) -> int:
        return len(self._embeddings)

    @property
    def complete(self) -> bool:
        return self.count >= ENROLL_TARGET

    def similarity(self, embedding: np.ndarray) -> float:
        sims = np.sort(np.stack(self._embeddings) @ embedding)
        return float(sims[-TOPK_SIMS:].mean())

    def enroll(self, embedding: np.ndarray):
        self._embeddings.append(embedding)
        if len(self._embeddings) > PROFILE_MAX:
            self._embeddings.pop(0)
        self._path.parent.mkdir(parents=True, exist_ok=True)
        np.savez(self._path, embeddings=np.stack(self._embeddings))


class HouseholdProfiles:
    """All enrolled voices (data/voices/*.npz) plus the pending enrollment.

    Enrollment is opened with `tools/voice_profile.py enroll <name>` (writes
    the name to voices/.enrolling). While pending, utterances that don't match
    an existing member are enrolled into that person's profile; the marker is
    cleared when the profile completes.
    """

    def __init__(self, root: Path = VOICES_DIR, pending_path: Path = PENDING_PATH):
        self._root = root
        self._pending_path = pending_path
        root.mkdir(parents=True, exist_ok=True)

        # Migrate the single-owner profile from before household support.
        # Only for the real voices dir — never when a test passes a temp root.
        if root == VOICES_DIR and LEGACY_PROFILE_PATH.exists() and not any(root.glob("*.npz")):
            LEGACY_PROFILE_PATH.rename(root / "fred.npz")
            logger.info("migrated legacy voice profile to voices/fred.npz")

        self.people = {p.stem: PersonProfile(p.stem, p) for p in sorted(root.glob("*.npz"))}

        # Fresh install: first person to talk enrolls as the owner.
        if not self.people and self.pending_name() is None:
            self.start_enrollment("proprietaire")

        summary = ", ".join(
            f"{p.name} ({p.count}/{ENROLL_TARGET})" for p in self.people.values()
        ) or "aucun"
        pending = self.pending_name()
        logger.info(
            f"voice profiles: {summary}"
            + (f" — enrollment open for '{pending}'" if pending else "")
        )

    def pending_name(self) -> str | None:
        # Re-read each time: `tools/voice_profile.py enroll` can run mid-session.
        if self._pending_path.exists():
            # Expire a stale marker: while open it enrolls (and answers) any
            # voice that isn't grossly different. Each enrolled utterance
            # rewrites the marker, so an active script never expires.
            if time.time() - self._pending_path.stat().st_mtime > ENROLL_PENDING_TTL:
                self._pending_path.unlink(missing_ok=True)
                logger.warning("enrollment marker expired (stale) — cleared")
                return None
            name = self._pending_path.read_text(encoding="utf-8").split()
            return name[0] if name else None
        return None

    def pending_target(self) -> int:
        # Optional second token: enrollment target ("fred 17" = top-up to 17).
        if self._pending_path.exists():
            parts = self._pending_path.read_text(encoding="utf-8").split()
            if len(parts) > 1 and parts[1].isdigit():
                return int(parts[1])
        return ENROLL_TARGET

    def bump_pending_enrolled(self) -> int:
        """Increments the enrolled-count (3rd marker token) and returns it.

        Persisted in the marker (not in memory) so a bot restart mid top-up
        doesn't restart the count — with the rolling PROFILE_MAX cap, the
        profile count alone can't measure top-up progress (it sticks at the
        cap and the absolute target is never reached — incident 2026-08-21).
        """
        parts = self._pending_path.read_text(encoding="utf-8").split()
        done = (int(parts[2]) if len(parts) > 2 and parts[2].isdigit() else 0) + 1
        self._pending_path.write_text(
            " ".join(parts[:2] + [str(done)]), encoding="utf-8"
        )
        return done

    def start_enrollment(self, name: str, target: int | None = None):
        self._pending_path.parent.mkdir(parents=True, exist_ok=True)
        self._pending_path.write_text(
            f"{name} {target}" if target else name, encoding="utf-8"
        )
        logger.info(f"enrollment open for '{name}'" + (f" (target {target})" if target else ""))

    def finish_enrollment(self):
        self._pending_path.unlink(missing_ok=True)

    def get_or_create(self, name: str) -> PersonProfile:
        if name not in self.people:
            self.people[name] = PersonProfile(name, self._root / f"{name}.npz")
        return self.people[name]

    def best_match(self, embedding) -> tuple:
        """(name, similarity) of the closest enrolled profile, or (None, None)."""
        if embedding is None:
            return None, None
        candidates = [p for p in self.people.values() if p.count > 0]
        if not candidates:
            return None, None
        best = max(candidates, key=lambda p: p.similarity(embedding))
        return best.name, best.similarity(embedding)

    def second_best(self, exclude: str, embedding) -> float | None:
        """Best similarity among the OTHER enrolled profiles (None if alone)."""
        others = [p for n, p in self.people.items() if n != exclude and p.count > 0]
        if not others or embedding is None:
            return None
        return max(p.similarity(embedding) for p in others)


# ---------------------------------------------------------------------------
# Gate logic (pure — no pipecat dependency, directly unit-testable)
# ---------------------------------------------------------------------------

class GateCore:
    """Decides which utterances Olympia answers.

    Rules (speaker gate on, wake required — the defaults):
    - Outside attention, only the wake word opens an exchange, and only if the
      voice matches an enrolled profile. That person becomes the activator.
    - Inside an exchange, only the activator's voice is accepted (compared to
      both their profile and the live anchor built from this exchange's
      utterances, which shares mic/room conditions). The wake word re-binds
      the exchange to whoever says it. MERLIN_FAMILY_MODE=1 accepts any
      enrolled member mid-exchange instead.
    - Utterances < VERIFY_MIN_SECS can't be reliably verified: they pass
      inside an exchange, and at activation they get a lenient identity bar.
    - Embedding extraction failure fails open — never lock the household out.
    - `only` (a session opened for one person: the Mac app, 2026-12-26): the
      voices are still told apart against every profile, but only that
      person's opens an exchange, lifts the hold or is enrolled. Another
      member's voice is dropped — never answered under the session's name.
      Stops stay open to any voice, and an unverifiable voice still passes
      unattributed, as everywhere else.
    """

    def __init__(
        self,
        household: HouseholdProfiles,
        last_bot: LastBotUtterance,
        *,
        speaker_gate: bool = SPEAKER_GATE_ENABLED,
        threshold: float = SPEAKER_THRESHOLD,
        family_mode: bool = FAMILY_MODE,
        stop_activator_only: bool = STOP_ACTIVATOR_ONLY,
        require_wake: bool = REQUIRE_WAKE,
        followup_secs: float = FOLLOWUP_SECS,
        question_secs: float = QUESTION_SECS,
        wake_state=None,  # wake_word.WakeState — raw-audio wake channel
        profile: lang_profile.LangProfile = lang_profile.FR,
        only: str | None = None,
        now=time.monotonic,
    ):
        self.household = household
        self.only = only
        self._last_bot = last_bot
        self._wake_state = wake_state
        # Word lists of the session's language (wake exclusions, stop words,
        # polite closers). The decision logic itself is language-free.
        self._profile = profile
        self._speaker_gate = speaker_gate
        self._threshold = threshold
        self._family_mode = family_mode
        self._stop_activator_only = stop_activator_only
        self._require_wake = require_wake
        self._followup_secs = followup_secs
        self._question_secs = question_secs
        self._now = now
        self._bot_speaking = False
        self._attentive_until = 0.0
        self.activator: str | None = None
        self._anchor: list = []
        # Who the last accepted utterance was attributed to (enrolled profile
        # name), None when identity wasn't established (gate off, embedding
        # failure). Consumed by the transcript logger and the dashboard.
        self.last_speaker: str | None = None
        # Privacy hold: set by the stop phrase (transcript or raw channel).
        # While set, everything is rejected and content is never logged.
        self._hold_since: float | None = None

    # -- attention bookkeeping ------------------------------------------------

    def on_bot_started(self):
        self._bot_speaking = True

    def on_bot_stopped(self):
        self._bot_speaking = False
        window = self._question_secs if self._last_bot.is_question else self._followup_secs
        self._attentive_until = self._now() + window

    def _attentive(self) -> bool:
        return self._bot_speaking or self._now() < self._attentive_until

    def _touch_attention(self):
        self._attentive_until = max(self._attentive_until, self._now() + self._followup_secs)

    # -- helpers ----------------------------------------------------------------

    def _anchor_sim(self, embedding) -> float | None:
        if not self._anchor or embedding is None:
            return None
        return float(np.dot(_normed_mean(self._anchor), embedding))

    def _identify(self, embedding):
        """(name, sim, note) — un nom n'est attribué qu'avec ATTRIB_MARGIN
        d'avance sur le 2e profil inscrit. En dessous, la voix est ambiguë :
        name=None et `note` porte les deux scores pour le motif de drop.
        Mesuré 2026-08-22 : sans marge, une phrase légitime de camille
        partait chez fred (marge −0.02) — nommer est un acte, on préfère
        l'inconnu au mauvais nom. L'ancre d'échange, elle, reste utilisable
        (même voix, même micro : elle DÉSAMBIGUÏSE)."""
        name, sim = self.household.best_match(embedding)
        if name is None:
            return None, sim, None
        second = self.household.second_best(name, embedding)
        if second is not None and sim - second < ATTRIB_MARGIN:
            return None, sim, (
                f"voix ambiguë ({name} {sim:.2f} / autre profil {second:.2f})"
            )
        return name, sim, None

    def _foreign(self, name: str | None, sim) -> bool:
        """In a one-person session: is this voice another member's? From the
        short-wake bar up, the lowest score at which a name is ever bound.
        Below it the voice is nobody's, and the usual rules drop it."""
        return (
            self.only is not None and name is not None and name != self.only
            and sim is not None and sim >= min(self._threshold, SHORT_WAKE_SIM)
        )

    def _is_activator_lenient(self, embedding) -> bool:
        """Short-utterance identity check against the activator, at the
        lenient SHORT_WAKE_SIM bar (profile or live anchor) — closers are
        short, the full bar would miss real ones. Unlike stops, an
        unverifiable voice does NOT pass: closing is an action, and the
        gate prefers not acting."""
        if embedding is None or self.activator is None:
            return False
        name, sim, _ = self._identify(embedding)
        if name == self.activator and sim is not None and sim >= SHORT_WAKE_SIM:
            return True
        anchor_sim = self._anchor_sim(embedding)
        return anchor_sim is not None and anchor_sim >= SHORT_WAKE_SIM

    def _is_closer(self, words: list) -> bool:
        return is_polite_closer(words, self._profile.closer_core, self._profile.closer_filler)

    def _bind(self, name: str | None, embedding=None):
        self.activator = name
        self._anchor = [embedding] if embedding is not None else []

    def _close_exchange(self):
        self._bind(None)
        self._attentive_until = 0.0

    def _extend_anchor(self, embedding):
        self._anchor.append(embedding)
        if len(self._anchor) > ANCHOR_MAX:
            self._anchor.pop(0)

    def _adapt(self, name: str | None, sim, embedding, floor: float = ADAPT_SIM):
        """Auto-enrichissement du profil — uniquement sans équivoque.

        Trois gardes (incident 2026-08-22, boucle d'emballement : profil
        pollué → absorbe une voix étrangère ≥ ADAPT_SIM → plus poreux) :
        pas d'adaptation pendant une inscription ouverte (les voix s'y
        mélangent par construction), pas d'adaptation si un AUTRE profil
        score presque autant (voix ambiguë), et chaque adaptation est
        journalisée pour rester visible dans le log.
        """
        if not (name and sim is not None and sim >= floor):
            return
        if self.household.pending_name() is not None:
            return
        second = self.household.second_best(name, embedding)
        if second is not None and sim - second < ADAPT_MARGIN:
            logger.info(
                f"adaptation refusée ({name}): voix ambiguë "
                f"(sim={sim:.2f}, autre profil à {second:.2f})"
            )
            return
        self.household.people[name].enroll(embedding)
        logger.info(
            f"profil {name} adapté (sim={sim:.2f}, "
            f"{self.household.people[name].count} embeddings)"
        )

    # -- privacy hold -------------------------------------------------------

    @property
    def on_hold(self) -> bool:
        return self._hold_since is not None

    def _stop_allowed(self, embedding) -> bool:
        """Anyone may stop unless MERLIN_STOP_ACTIVATOR_ONLY: then, mid-
        exchange, the stopping voice must look like the activator — at the
        lenient SHORT_WAKE_SIM bar against their profile or the live anchor,
        because stop phrases are short and a strict bar would miss real
        stops. No activator bound -> nothing to hijack, anyone stops.
        Embedding failure -> stop anyway (missing a stop is the privacy
        failure; a false stop costs one re-wake)."""
        if not self._stop_activator_only or self.activator is None:
            return True
        if embedding is None:
            return True
        name, sim = self.household.best_match(embedding)
        if name == self.activator and sim is not None and sim >= SHORT_WAKE_SIM:
            return True
        anchor_sim = self._anchor_sim(embedding)
        return anchor_sim is not None and anchor_sim >= SHORT_WAKE_SIM

    def raw_stop(self):
        """Raw-audio stop fire — no voice identity available on that channel.
        Anyone-mode: hold immediately. Activator-only: leave the hold to the
        transcript pass, which can check the voice (the raw channel already
        interrupted the TTS either way, same authority as barge-in)."""
        if not self._stop_activator_only:
            self.enter_hold()

    def enter_hold(self):
        """Stop everything: close the exchange, reject and don't log content
        until an enrolled voice lifts the hold with a verified wake sentence.
        Called from evaluate (transcript stop phrase) and from the raw-audio
        stop channel (WakeWordListener callback)."""
        if self._hold_since is None:
            logger.info("VoiceGate: privacy hold ON (stop phrase)")
        self._close_exchange()
        self._hold_since = self._now()

    def lift_hold(self):
        """Sortie du mode privé sans éveil vocal — bouton « 🔔 » du
        dashboard (POST /api/resume). Le token Bearer est l'autorité du
        foyer, même logique que le bouton 🤫 (DECISIONS 18/08). Ne rouvre
        PAS l'attention : l'éveil vocal normal redevient simplement
        possible (avec sa leniency courte et le canal brut)."""
        if self._hold_since is not None:
            self._hold_since = None
            logger.info("VoiceGate: privacy hold lifted (HTTP)")

    def _evaluate_on_hold(self, transcript_wake: bool, embedding, duration: float, words: list) -> tuple:
        """Only a verified activation lifts the hold: wake word (transcript,
        or raw channel fired AFTER the hold started), enrolled voice at the
        full bar. No short-wake leniency, and no embedding = no lift (the
        fail-open bias inverts under the hold: staying muted is the safe
        failure). Enrollment is suspended too — never absorb a guest."""
        wake = transcript_wake
        if not wake and self._wake_state is not None:
            wake = getattr(self._wake_state, "last", 0.0) > self._hold_since
        if not wake:
            return False, HOLD_REASON
        if not self._speaker_gate:
            # No identity available at all: the wake word alone lifts.
            self._hold_since = None
            self._touch_attention()
            logger.info("VoiceGate: privacy hold lifted (speaker gate off)")
            return True, "fin du mode privé (gate locuteur désactivé)"
        # À partir d'ici c'est une TENTATIVE d'éveil sous privé : on journalise
        # la cause du refus (jamais le contenu — le motif seulement), sinon un
        # hold « impossible à lever » est indiagnosticable (vécu le 19/08 :
        # 2 min 30 de tentatives sans aucune trace exploitable).
        if embedding is None or duration < VERIFY_MIN_SECS or len(words) < VERIFY_MIN_WORDS:
            logger.info(
                "VoiceGate: éveil sous privé refusé — énoncé trop court ou "
                f"embedding indisponible ({duration:.1f}s, {len(words)} mots) ; "
                "il faut une phrase complète (« Olympia, tu es là ? »)"
            )
            return False, HOLD_REASON
        name, sim, ambiguous = self._identify(embedding)
        if self._foreign(name, sim):
            logger.info(
                f"VoiceGate: éveil sous privé refusé — voix de {name}, "
                f"session de {self.only}"
            )
            return False, HOLD_REASON
        if name is None or sim is None or sim < self._threshold:
            logger.info(
                "VoiceGate: éveil sous privé refusé — "
                + (ambiguous or f"meilleur profil {name or 'aucun'}, "
                                f"sim={0.0 if sim is None else sim:.2f} "
                                f"< {self._threshold}")
                + " (barre pleine, pas de leniency sous privé)"
            )
            return False, HOLD_REASON
        self._hold_since = None
        self._bind(name, embedding)
        self._adapt(name, sim, embedding)
        self._touch_attention()
        self.last_speaker = name
        logger.info(f"VoiceGate: privacy hold lifted by {name}")
        return True, f"éveil par {name}, fin du mode privé (sim={sim:.2f})"

    # -- decision -----------------------------------------------------------------

    def evaluate(self, text: str, embedding, duration: float) -> tuple:
        """(accept, reason) for one transcribed utterance.

        Also sets self.last_speaker to the attributed profile name — NULL
        over a guessed name: paths without a verified identity leave None.
        """
        self.last_speaker = None
        words = normalize_words(text)
        transcript_wake = any(is_wake_word(w, self._profile.wake_exclude) for w in words)
        wake = transcript_wake
        # Raw-audio channel: the wake-word engine may have caught "Olympia"
        # even when Whisper mangled it. The fire must fall inside this
        # utterance's window (its duration plus a little slack).
        if not wake and self._wake_state is not None:
            wake = self._wake_state.fired_within(duration + 3.0)

        # Stop phrase, before everything else — by default any voice may
        # stop, no verification (a false stop costs one re-wake; a missed
        # stop is the privacy failure). Requires the wake word in (or
        # raw-heard around) the same utterance so a lone "chut"/"stop" in
        # conversation passes. MERLIN_STOP_ACTIVATOR_ONLY narrows it.
        if has_stop_word(words, self._profile.stop_words) and wake:
            if self._stop_allowed(embedding):
                self.enter_hold()
                return False, STOP_REASON
            return False, "stop refusé (pas l'activateur)"
        if self._hold_since is not None:
            return self._evaluate_on_hold(transcript_wake, embedding, duration, words)

        attentive = not self._require_wake or self._attentive()
        if not attentive:
            self._bind(None)  # previous exchange is over
            if not wake:
                return False, "hors attention (pas de mot d'éveil)"

        if not self._speaker_gate:
            self._touch_attention()
            return True, "gate locuteur désactivé"

        if embedding is None:  # extraction failed — fail open, keep binding as-is
            # Sauf pour une clôture pure : y répondre (« De rien ! ») relance
            # l'échange, et sans voix on ne peut pas savoir si c'est
            # l'activateur — on l'ignore (clore est une action).
            if self.activator is not None and attentive and self._is_closer(words):
                return False, "clôture polie ignorée (voix non vérifiée)"
            self._touch_attention()
            return True, "vérification indisponible"

        verified = duration >= VERIFY_MIN_SECS and len(words) >= VERIFY_MIN_WORDS
        name, sim, ambiguous = self._identify(embedding)
        known = name is not None and sim is not None and sim >= self._threshold

        # Enrollment session: unmatched voices are the enrollee — and so is a
        # voice whose best match is the half-built pending profile itself.
        pending = self.household.pending_name()
        if self.only is not None and pending != self.only:
            pending = None  # someone else's enrollment: not in this session
        if pending and (name == pending or not (known and verified)):
            return self._handle_enrollment(pending, words, embedding, duration)

        # One-person session: another member's voice is never answered here,
        # with or without the wake word, inside an exchange or not.
        if self._foreign(name, sim):
            return False, f"session de {self.only} — voix de {name} (sim={sim:.2f})"

        # Mid-exchange: is this the activator continuing?
        if self.activator is not None and attentive:
            # « Merci. » / « Au revoir » = clôture, pas un tour à répondre.
            # Vérifié AVANT la leniency courte (c'est elle qui créditait les
            # remerciements d'un tiers à l'activateur). Seul l'ACTIVATEUR
            # peut clore (demande Fred, 19/08) — barre indulgente car les
            # clôtures sont courtes ; une autre voix (ou une voix
            # invérifiable) est ignorée : ni « De rien ! », ni fermeture,
            # la fenêtre expirera d'elle-même.
            if self._is_closer(words):
                if self._is_activator_lenient(embedding):
                    self._close_exchange()
                    return False, "clôture polie (échange fermé)"
                return False, "clôture polie ignorée (pas l'activateur)"
            if not verified:
                self._touch_attention()
                self.last_speaker = self.activator
                return True, f"{self.activator} (court, non vérifié)"
            anchor_sim = self._anchor_sim(embedding)
            # Mid-exchange continuation: the activator already passed the wake
            # bar to open this exchange, so brief 3-word replies (~1.9s with
            # ~1s of VAD padding) that score between SHORT_WAKE_SIM (0.40) and
            # SPEAKER_THRESHOLD (0.45) are accepted when unambiguously matching
            # the activator (or disambiguated by the live anchor) — without
            # extending the anchor or adapting the stored profile.
            cont_bar = min(self._threshold, SHORT_WAKE_SIM)
            strict_activator = (known and name == self.activator) or (
                anchor_sim is not None and anchor_sim >= self._threshold
            )
            lenient_activator = (
                (name == self.activator and sim is not None and sim >= cont_bar)
                or (
                    (name is None or name == self.activator)
                    and anchor_sim is not None
                    and anchor_sim >= cont_bar
                )
            )
            is_activator = strict_activator or lenient_activator
            if is_activator or (self._family_mode and known):
                who = name if (self._family_mode and known) else self.activator
                if strict_activator:
                    self._extend_anchor(embedding)
                    # Adapt on unmistakable matches — vs the stored profile,
                    # or vs this exchange's live anchor (same mic and room,
                    # and the activator already passed the wake bar). This is
                    # how the profile learns far-from-phone and soft speech.
                    strong_anchor = anchor_sim is not None and anchor_sim >= 0.65
                    if name == self.activator:
                        self._adapt(name, sim, embedding,
                                    floor=0.35 if strong_anchor else ADAPT_SIM)
                elif known:
                    self._adapt(name, sim, embedding)
                self._touch_attention()
                self.last_speaker = who
                extra = f", ancre={anchor_sim:.2f}" if anchor_sim is not None else ""
                return True, f"{who} (sim={0.0 if sim is None else sim:.2f}{extra})"
            if wake and known:  # someone else takes the mic
                self._bind(name, embedding)
                self._adapt(name, sim, embedding)
                self._touch_attention()
                self.last_speaker = name
                return True, f"éveil, nouvel activateur {name} (sim={sim:.2f})"
            return False, (
                f"pas l'activateur ({self.activator}) — "
                + (ambiguous or f"meilleur profil {name or 'aucun'} "
                                f"(sim={0.0 if sim is None else sim:.2f})")
            )

        # Activation: opening (or re-opening) an exchange.
        if verified:
            if known:
                self._bind(name, embedding)
                self._adapt(name, sim, embedding)
                self._touch_attention()
                self.last_speaker = name
                return True, f"éveil par {name} (sim={sim:.2f})"
            return False, ambiguous or f"voix inconnue (sim={0.0 if sim is None else sim:.2f})"
        # Short wake ("Olympia ?"): embeddings too unstable for the full bar.
        if name is not None and sim is not None and sim >= SHORT_WAKE_SIM:
            self._bind(name)  # anchor starts on the first verified utterance
            self._touch_attention()
            self.last_speaker = name
            return True, f"éveil par {name} (court, sim={sim:.2f})"
        if ambiguous:
            return False, ambiguous + " (court)"
        return False, f"voix inconnue (court, sim={0.0 if sim is None else sim:.2f})"

    def _handle_enrollment(self, pending: str, words, embedding, duration) -> tuple:
        profile = self.household.get_or_create(pending)
        target = self.household.pending_target()
        note = ""
        if duration >= ENROLL_MIN_SECS and len(words) >= ENROLL_MIN_WORDS:
            # Don't absorb a clearly different voice into a half-built profile.
            # 0.35 : au-dessus du cross médian/p90 mesuré (0.25/0.33 TitaNet)
            # pour bloquer une voix étrangère, sous les sims self typiques.
            suspicious = profile.count >= 2 and profile.similarity(embedding) < 0.35
            if not suspicious:
                profile.enroll(embedding)
                # Top-up beyond the rolling cap: profile.count sticks at
                # PROFILE_MAX, so progress = utterances enrolled since open
                # (3rd marker token), not the absolute count.
                extra = max(0, target - PROFILE_MAX)
                if extra:
                    done_n = self.household.bump_pending_enrolled()
                    note = f", top-up {min(done_n, extra)}/{extra}"
                    done = done_n >= extra
                else:
                    note = f", {profile.count}/{target}"
                    done = profile.count >= target
                if done:
                    self.household.finish_enrollment()
                    logger.info(f"enrollment of '{pending}' complete — voice ACTIVE")
        self._bind(pending, embedding if duration >= VERIFY_MIN_SECS else None)
        self._touch_attention()
        self.last_speaker = pending
        return True, f"inscription {pending}{note}"


# ---------------------------------------------------------------------------
# Pipecat wrappers
# ---------------------------------------------------------------------------

def _initial_prompt(profile: lang_profile.LangProfile = lang_profile.FR) -> str:
    prompt = profile.stt_prompt
    if VOCAB_PATH.exists():
        vocab = [l.strip() for l in VOCAB_PATH.read_text(encoding="utf-8").splitlines() if l.strip()]
        if vocab:
            prompt += " " + ", ".join(vocab) + "."
    extra = os.getenv("MERLIN_STT_PROMPT_EXTRA", "").strip()
    if extra:
        prompt += " " + extra
    return prompt


def _pcm_to_float_16k(audio: bytes, sample_rate: int | None) -> np.ndarray:
    """Decode raw PCM16 or WAV bytes to 16 kHz mono float32 in [-1, 1]."""
    if audio[:4] == b"RIFF":
        with wave.open(io.BytesIO(audio)) as w:
            audio = w.readframes(w.getnframes())
    audio_f32 = np.frombuffer(audio, dtype=np.int16).astype(np.float32) / 32768.0
    rate = sample_rate or 16000
    if rate != 16000:  # Whisper, Parakeet and TitaNet-L all want 16 kHz
        target_len = int(len(audio_f32) * 16000 / rate)
        audio_f32 = np.interp(
            np.linspace(0, len(audio_f32) - 1, target_len),
            np.arange(len(audio_f32)),
            audio_f32,
        ).astype(np.float32)
    return audio_f32


def _capture_eval_clip(audio_f32: np.ndarray, text: str):
    """Archive l'audio EXACT vu par l'embedder (jeu d'éval locuteur).

    Actif seulement quand data/speaker-eval/.capture contient un nom
    (tools/eval_capture.py) — hors capture, aucun audio n'est stocké.
    Best-effort : ne casse jamais le chemin chaud."""
    try:
        if not EVAL_CAPTURE_PATH.exists():
            return
        label = EVAL_CAPTURE_PATH.read_text(encoding="utf-8").strip()
        if not label:
            return
        out_dir = EVAL_CAPTURE_PATH.parent / label
        out_dir.mkdir(parents=True, exist_ok=True)
        path = out_dir / f"utt-{int(time.time() * 1000)}.wav"
        pcm = (np.clip(audio_f32, -1.0, 1.0) * 32767).astype(np.int16)
        with wave.open(str(path), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(16000)
            w.writeframes(pcm.tobytes())
        path.with_suffix(".txt").write_text(text, encoding="utf-8")
        logger.info(f"eval capture: {label}/{path.name} [{text}]")
    except Exception as e:
        logger.warning(f"eval capture échouée: {e}")


_parakeet_model = None
_parakeet_model_id: str | None = None
_parakeet_lock = threading.Lock()


def get_shared_parakeet(model_id: str = PARAKEET_MODEL):
    """Load and warm up the shared Parakeet MLX model once across sessions."""
    global _parakeet_model, _parakeet_model_id
    with _parakeet_lock:
        if _parakeet_model is not None and _parakeet_model_id == model_id:
            return _parakeet_model, _parakeet_lock
        import mlx.core as mx
        from parakeet_mlx import from_pretrained
        from parakeet_mlx.audio import get_logmel

        t0 = time.monotonic()
        model = from_pretrained(model_id)
        # Warm up Metal kernels with 0.4s of silence so Turn 1 pays ~40ms, not ~2.5s.
        warm = mx.zeros(6400, dtype=mx.float32)
        _ = model.generate(get_logmel(warm, model.preprocessor_config))
        mx.eval()
        _parakeet_model = model
        _parakeet_model_id = model_id
        logger.info(f"Parakeet MLX loaded and warmed in {time.monotonic() - t0:.2f}s ({model_id})")
        return _parakeet_model, _parakeet_lock


def preload_stt():
    """Preload the active STT engine at bot startup (mirrors preload_kokoro)."""
    if STT_ENGINE != "parakeet":
        return
    try:
        get_shared_parakeet()
    except Exception as e:
        logger.warning(f"Parakeet STT preload failed (first turn will pay the load): {e}")


class GuardedParakeetSTT(SegmentedSTTService):
    """MLX Parakeet v3 STT (multilingual FR+EN) with Merlin Voice guardrails.

    2.5x faster (~38 ms vs ~97 ms) and lower WER than MLX Whisper fp16 across
    all household FR+EN eval splits (measured 2026-12-15, docs/DECISIONS.md).
    Sets ttfs_p99_latency=0.15 so TurnAnalyzerUserTurnStopStrategy never adds
    the default 200 ms fallback wait after a finalized batch transcript.
    """

    def __init__(self, *, model_id: str = PARAKEET_MODEL,
                 compute_speaker_embedding: bool = True, log_fn=None,
                 profile: lang_profile.LangProfile = lang_profile.FR, **kwargs):
        kwargs.setdefault("ttfs_p99_latency", 0.15)
        kwargs.setdefault(
            "settings",
            STTSettings(model=model_id, language=profile.pipecat_language),
        )
        super().__init__(**kwargs)
        self._model_id = model_id
        self._compute_speaker_embedding = compute_speaker_embedding
        self._log_fn = log_fn
        self._profile = profile

    def _transcribe_sync(self, audio_f32: np.ndarray) -> str:
        import mlx.core as mx
        from parakeet_mlx.audio import get_logmel

        model, lock = get_shared_parakeet(self._model_id)
        with lock:
            mel = get_logmel(mx.array(audio_f32, dtype=mx.float32), model.preprocessor_config)
            res = model.generate(mel)[0]
        return (res.text or "").strip()

    async def run_stt(self, audio: bytes):
        try:
            await self.start_processing_metrics()
            audio_f32 = _pcm_to_float_16k(audio, self.sample_rate)
            duration = len(audio_f32) / 16000.0

            rms = float(np.sqrt(np.mean(audio_f32**2))) if len(audio_f32) else 0.0
            if rms < 0.0035:
                logger.debug(f"STT: skipping near-silent segment (rms={rms:.4f}, {duration:.1f}s)")
                await self.stop_processing_metrics()
                return

            text = await asyncio.to_thread(self._transcribe_sync, audio_f32)
            await self.stop_processing_metrics()

            if not text:
                return
            reason = looks_hallucinated(text, self._profile.hallucination_markers)
            if reason:
                logger.info(f"STT: dropping hallucination ({reason}): [{text}]")
                if self._log_fn:
                    self._log_fn(f"[filtré: hallucination {reason}] {text}")
                return

            _capture_eval_clip(audio_f32, text)

            frame = TranscriptionFrame(
                text, self._user_id, time_now_iso8601(), self._profile.pipecat_language
            )
            frame.speech_secs = duration
            frame.speaker_embedding = None
            if self._compute_speaker_embedding:
                try:
                    frame.speaker_embedding = await asyncio.to_thread(compute_embedding, audio_f32)
                except Exception as e:
                    logger.warning(f"speaker embedding failed (gate will fail open): {e}")
            logger.debug(f"Transcription ({duration:.1f}s): [{text}]")
            yield frame

        except Exception as e:
            yield ErrorFrame(error=f"STT error: {e}")


class GuardedWhisperSTT(WhisperSTTServiceMLX):
    """MLX Whisper with better decoding and hallucination filtering.

    Also computes the utterance's speaker embedding and attaches it (plus the
    speech duration) to the TranscriptionFrame for the VoiceGate downstream.
    """

    def __init__(self, *, compute_speaker_embedding: bool = True, log_fn=None,
                 profile: lang_profile.LangProfile = lang_profile.FR, **kwargs):
        kwargs.setdefault("ttfs_p99_latency", 0.20)
        super().__init__(**kwargs)
        self._compute_speaker_embedding = compute_speaker_embedding
        self._log_fn = log_fn  # log_fn(text) — records filtered utterances
        self._profile = profile
        self._prompt = _initial_prompt(profile)

    def _pcm_to_float(self, audio: bytes) -> np.ndarray:
        return _pcm_to_float_16k(audio, self.sample_rate)

    def _maybe_capture_eval(self, audio_f32: np.ndarray, text: str):
        _capture_eval_clip(audio_f32, text)

    async def run_stt(self, audio: bytes):
        try:
            import mlx_whisper

            await self.start_processing_metrics()
            audio_f32 = self._pcm_to_float(audio)
            duration = len(audio_f32) / 16000.0

            # Near-silent segments (breath, rustle that slipped past VAD) make
            # Whisper hallucinate confident interjections ("Merci.") — skip
            # them before spending a transcription on it.
            rms = float(np.sqrt(np.mean(audio_f32**2))) if len(audio_f32) else 0.0
            if rms < 0.0035:
                logger.debug(f"STT: skipping near-silent segment (rms={rms:.4f}, {duration:.1f}s)")
                await self.stop_processing_metrics()
                return

            result = await asyncio.to_thread(
                mlx_whisper.transcribe,
                audio_f32,
                path_or_hf_repo=self._settings.model,
                language=self._profile.whisper_lang,
                temperature=0.0,
                condition_on_previous_text=False,
                initial_prompt=self._prompt,
                no_speech_threshold=0.6,
                logprob_threshold=-1.0,
            )

            parts = []
            for segment in result.get("segments", []):
                if segment.get("compression_ratio") == 0.5555555555555556:
                    continue  # known hallucination fingerprint
                if segment.get("no_speech_prob", 0.0) > NO_SPEECH_MAX:
                    continue
                if segment.get("avg_logprob", 0.0) < LOGPROB_MIN:
                    logger.info(f"STT: dropping low-confidence segment [{segment.get('text', '').strip()}]")
                    continue
                parts.append(segment.get("text", ""))
            text = " ".join(p.strip() for p in parts if p.strip()).strip()

            await self.stop_processing_metrics()

            if not text:
                return
            reason = looks_hallucinated(text, self._profile.hallucination_markers)
            if reason:
                logger.info(f"STT: dropping hallucination ({reason}): [{text}]")
                if self._log_fn:
                    self._log_fn(f"[filtré: hallucination {reason}] {text}")
                return

            self._maybe_capture_eval(audio_f32, text)

            frame = TranscriptionFrame(
                text, self._user_id, time_now_iso8601(), self._profile.pipecat_language
            )
            frame.speech_secs = duration
            frame.speaker_embedding = None
            if self._compute_speaker_embedding:
                try:
                    frame.speaker_embedding = await asyncio.to_thread(compute_embedding, audio_f32)
                except Exception as e:
                    logger.warning(f"speaker embedding failed (gate will fail open): {e}")
            logger.debug(f"Transcription ({duration:.1f}s): [{text}]")
            yield frame

        except Exception as e:
            yield ErrorFrame(error=f"STT error: {e}")


def create_stt(
    profile: lang_profile.LangProfile = lang_profile.FR,
    *,
    log_fn=None,
    compute_speaker_embedding: bool = True,
):
    """Instantiate the configured STT backend (MERLIN_STT_ENGINE=parakeet|whisper)."""
    if STT_ENGINE == "whisper":
        return GuardedWhisperSTT(
            settings=WhisperSTTServiceMLX.Settings(
                model=STT_MODEL, language=profile.pipecat_language
            ),
            log_fn=log_fn,
            compute_speaker_embedding=compute_speaker_embedding,
            profile=profile,
        )
    return GuardedParakeetSTT(
        model_id=PARAKEET_MODEL,
        log_fn=log_fn,
        compute_speaker_embedding=compute_speaker_embedding,
        profile=profile,
    )


class VoiceGate(FrameProcessor):
    """Pipecat processor wrapping GateCore.

    Placement: directly after the STT service, before the transcript logger
    and the user context aggregator — a dropped frame never starts a turn.
    """

    def __init__(self, *, core: GateCore, log_fn=None):
        super().__init__()
        self._core = core
        self._log_fn = log_fn

    async def process_frame(self, frame: Frame, direction: FrameDirection):
        await super().process_frame(frame, direction)

        if isinstance(frame, BotStartedSpeakingFrame):
            self._core.on_bot_started()
        elif isinstance(frame, BotStoppedSpeakingFrame):
            self._core.on_bot_stopped()
        elif isinstance(frame, TranscriptionFrame) and direction == FrameDirection.DOWNSTREAM:
            accept, reason = self._core.evaluate(
                frame.text,
                getattr(frame, "speaker_embedding", None),
                getattr(frame, "speech_secs", 0.0),
            )
            if reason == STOP_REASON:
                # Cut any in-flight answer right now (someone walked in).
                await self.broadcast_interruption()
            # Live feed for the dashboard: the RTVI observer converts this
            # frame into a "server-message" on the data channel. No-op when
            # RTVI is disabled (the frame just reaches the transport and dies).
            # Under the hold the utterance content stays out of the feed too.
            await self.push_frame(RTVIServerMessageFrame(data={
                "event": "gate-decision",
                "accepted": accept,
                "reason": reason,
                "speaker": self._core.last_speaker if accept else None,
                "text": "(privé)" if reason == HOLD_REASON else frame.text,
                "ts": frame.timestamp,
            }))
            if not accept:
                if reason == HOLD_REASON:
                    # Privacy hold: no content anywhere — not the log, not
                    # the transcript store (the whole point of the hold).
                    logger.info("VoiceGate: dropped (mode privé)")
                    return
                logger.info(f"VoiceGate: dropped [{frame.text}] — {reason}")
                if self._log_fn:
                    self._log_fn(f"[filtré: {reason}] {frame.text}")
                return
            # Attribution for the transcript logger downstream (family mode:
            # this is who actually spoke, not necessarily the activator).
            frame.speaker_name = self._core.last_speaker
            logger.info(f"VoiceGate: accepted [{frame.text}] ({reason})")
            # A silent typed exchange (dashboard chat, sticky skip_tts) must
            # never mute a voice turn: spoken questions get spoken answers.
            await self.push_frame(LLMConfigureOutputFrame(skip_tts=False))

        await self.push_frame(frame, direction)
