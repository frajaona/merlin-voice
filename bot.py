"""
Merlin Voice — conversational voice AI pipeline
Pipecat + MLX Whisper + local LLM (oMLX direct, Ollama/other via env override) + Kokoro TTS

Public-use hardening lives in voice_guard.py: speaker verification (only the
owner's voice is answered), attention gating (wake word "Olympia" + follow-up
window, so side-conversation is ignored) and Whisper hallucination filtering.

Language: one per session, French by default. The dashboard sends
`lang: "fr"|"en"` in the /api/offer body; run_bot builds STT prompt, gate word
lists, LLM persona, TTS voice, VAD pause and wake engines from the matching
lang_profile.LangProfile (the `fr` profile is the historical configuration).
"""
import asyncio
import datetime
import os
import uuid
from pathlib import Path
from contextlib import asynccontextmanager
from typing import Dict

import uvicorn
from dotenv import load_dotenv
from fastapi import BackgroundTasks, Depends, FastAPI
from fastapi.staticfiles import StaticFiles
from loguru import logger

from dashboard_api import (
    get_token,
    register_session,
    require_token,
    router as workshop_router,
    session_identity,
    stop_router,
    unregister_session,
)

from pipecat.audio.vad.silero import SileroVADAnalyzer
from pipecat.audio.vad.vad_analyzer import VADParams
from pipecat.processors.audio.vad_processor import VADProcessor
from pipecat.pipeline.pipeline import Pipeline
from pipecat.pipeline.worker import PipelineParams, PipelineWorker
from pipecat.observers.user_bot_latency_observer import UserBotLatencyObserver
from pipecat.workers.runner import WorkerRunner
from pipecat.adapters.schemas.tools_schema import ToolsSchema
from pipecat.frames.frames import (
    Frame,
    FunctionCallCancelFrame,
    FunctionCallInProgressFrame,
    FunctionCallResultFrame,
    LLMConfigureOutputFrame,
    LLMContextFrame,
    LLMFullResponseEndFrame,
    LLMFullResponseStartFrame,
    LLMMessagesAppendFrame,
    LLMTextFrame,
    TranscriptionFrame,
    TTSSpeakFrame,
)
from pipecat.processors.frame_processor import FrameDirection, FrameProcessor
from pipecat.processors.aggregators.llm_context import LLMContext
from pipecat.processors.aggregators.llm_response_universal import (
    LLMContextAggregatorPair,
    LLMUserAggregatorParams,
)
from pipecat.processors.frameworks.rtvi import (
    RTVIFunctionCallReportLevel,
    RTVIObserverParams,
)
from pipecat.turns.types import ProcessFrameResult
from pipecat.turns.user_start import MinWordsUserTurnStartStrategy
from pipecat.turns.user_turn_strategies import UserTurnStrategies
from pipecat.services.kokoro.tts import KokoroTTSService
import pipecat.services.kokoro.tts as _kokoro_tts_module
from pipecat.services.openai.llm import OpenAILLMService
from pipecat.services.whisper.stt import WhisperSTTServiceMLX

from tts_tuning import FastKokoroTTSService, preload_kokoro

from voice_guard import (
    STT_MODEL,
    GateCore,
    GuardedParakeetSTT,
    GuardedWhisperSTT,
    HouseholdProfiles,
    LastBotUtterance,
    VoiceGate,
    create_stt,
    normalize_words as _normalize_words,
    preload_stt,
)
from wake_word import StopState, WakeState, WakeWordDetector, WakeWordListener
import lang_profile

# Raw-audio wake-word engine (zipformers, per language profile) — "off" falls
# back to transcript-only wake detection.
RAW_WAKE = os.getenv("MERLIN_RAW_WAKE", "on").lower() not in ("off", "0", "false")
from pipecat.transports.base_transport import TransportParams
from pipecat.transports.smallwebrtc.transport import SmallWebRTCTransport
from pipecat.transports.smallwebrtc.connection import SmallWebRTCConnection, IceServer

load_dotenv(override=True)

# Fix: bundled espeak-ng uses "fr-fr" not bare "fr" — patch the mapping function
_original_lang_fn = _kokoro_tts_module.language_to_kokoro_language
def _patched_lang_fn(language):
    code = _original_lang_fn(language)
    return "fr-fr" if code == "fr" else code
_kokoro_tts_module.language_to_kokoro_language = _patched_lang_fn

# Fix: RawAudioTrack paces against a clock anchored at track creation. When the
# event loop stalls (Kokoro ONNX synthesis blocks it per sentence), the track
# falls behind schedule and then "catches up" by sending queued speech faster
# than real time. The browser's jitter buffer overflows and drops the tail of
# the answer (heard as answers being cut off). Re-anchor the clock after a
# stall instead of bursting.
import fractions as _fractions
import time as _time
import numpy as _np
from av import AudioFrame as _AudioFrame
import pipecat.transports.smallwebrtc.transport as _webrtc_transport_module

async def _paced_recv(self):
    if self._timestamp > 0:
        wait = self._start + (self._timestamp / self._sample_rate) - _time.time()
        if wait > 0:
            await asyncio.sleep(wait)
        elif wait < -0.1:
            # Fell behind schedule — re-anchor so playout resumes at real time
            # rather than bursting the backlog.
            self._start = _time.time() - (self._timestamp / self._sample_rate)

    if not self._chunk_queue:
        if self._auto_silence:
            chunk, future = bytes(self._bytes_per_10ms), None
        else:
            while not self._chunk_queue:
                await asyncio.sleep(0.005)
            chunk, future = self._chunk_queue.popleft()
    else:
        chunk, future = self._chunk_queue.popleft()
    if future and not future.done():
        future.set_result(True)

    samples = _np.frombuffer(chunk, dtype=_np.int16)
    frame = _AudioFrame.from_ndarray(samples[None, :], layout="mono")
    frame.sample_rate = self._sample_rate
    frame.pts = self._timestamp
    frame.time_base = _fractions.Fraction(1, self._sample_rate)
    self._timestamp += self._samples_per_10ms
    return frame

_webrtc_transport_module.RawAudioTrack.recv = _paced_recv

# LLM backend — local oMLX (Apple Silicon MLX, paged prefix cache + Lightning
# MTP + PLE SSD offload + Multilingual-Fix lm_head LoRA; measured 2026-12-15,
# docs/DECISIONS.md). To fall back to Ollama instead, set:
#   LLM_BASE_URL=http://127.0.0.1:11434/v1  LLM_MODEL=qwen3.6:35b-a3b-q4_K_M-ctx32k  LLM_API_KEY=ollama
# Not instant any more (2026-12-25): Ollama.app is uninstalled, no model on disk.
# Reinstall it, `ollama pull qwen3.6:35b-a3b-q4_K_M` (~23 GB), then recreate the
# -ctx32k tag (Modelfile `PARAMETER num_ctx 32768`) before setting the env.
LLM_BASE_URL = os.getenv("LLM_BASE_URL", "http://127.0.0.1:8000/v1")
# Model settings (is_pinned, qwen4_ple_ssd_offload, mtp_enabled, lora_adapter,
# trust_remote_code) live in ~/.omlx/model_settings.json (~21.4 GB resident).
LLM_MODEL = os.getenv("LLM_MODEL", "Qwen4-35B-A3B-oQ4e-mtp")
LLM_API_KEY = os.getenv("LLM_API_KEY", "omlx")
# Qwen thinking mode adds 15-50s of silent reasoning before the first spoken
# token — must stay off in the voice hot path. Empty string = don't send.
LLM_REASONING_EFFORT = os.getenv("LLM_REASONING_EFFORT", "none")
# Low temperature is a tool-call reliability requirement, not a style choice:
# at the model-card default (1.0) web_search is skipped ~40% of the time on
# news-type questions; at 0.2 it fires 14/15 with zero spurious calls
# (measured 2026-08-14, docs/DECISIONS.md).
LLM_TEMPERATURE = float(os.getenv("LLM_TEMPERATURE", "0.2"))
# A connection's message list grows without bound (a phone left connected all
# day). Cap the history sent to the LLM: system prompt + at most this many
# messages (2 per plain turn, more when tools fire). 40 ≈ 20 recent turns.
MAX_HISTORY_MSGS = int(os.getenv("MERLIN_MAX_HISTORY_MSGS", "40"))
# TTS voice, system prompt and the other language-bound values live in
# lang_profile.py (TTS_VOICE env still selects the French voice).

def _household_brief_note() -> str:
    """Compact household snapshot from the shared Family Brain (static per session)."""
    try:
        from plugins._brain_common import household_brief
        brief = household_brief()
        return f"\n\n{brief}\n" if brief else ""
    except Exception:
        return ""


def _system_prompt(profile: lang_profile.LangProfile = lang_profile.FR, waiting=()) -> str:
    now = datetime.date.today()
    return (
        profile.system_prompt.format(current_date=profile.date_fn(now))
        + _household_brief_note()
        + _skill_ready_note(profile, waiting)
    )


def _waiting_skills() -> list:
    """Built candidates Olympia has not told anyone about yet (never raises)."""
    try:
        import skill_admin
        return skill_admin.unannounced()
    except Exception as e:
        logger.warning(f"skill-ready note skipped: {e}")
        return []


def _skill_ready_note(profile: lang_profile.LangProfile = lang_profile.FR, waiting=()) -> str:
    """Note about built skill candidates awaiting approval (`waiting`, from
    _waiting_skills). Reading it changes nothing: the session records the
    announcement once Olympia has answered someone (_mark_skills_announced).
    Until 2026-12-26 building the prompt recorded it, so a session nobody
    spoke to used the note up and the tool was never announced."""
    if not waiting:
        return ""
    capabilities = ", ".join(f"« {e['capability']} » (slug : {e['slug']})" for e in waiting)
    return profile.skill_ready_note.format(capabilities=capabilities)


def _mark_skills_announced(waiting) -> None:
    try:
        import skill_admin
        skill_admin.mark_announced([e["slug"] for e in waiting])
    except Exception as e:
        logger.warning(f"skill-ready announcement not recorded: {e}")

# Tool plugins: every plugins/*.py exporting SCHEMA + handler is auto-loaded.
# New capabilities are added there, never wired here (see plugins/README.md).
def load_plugins() -> dict:
    import importlib.util
    from pathlib import Path

    plugins = {}
    for path in sorted((Path(__file__).resolve().parent / "plugins").glob("*.py")):
        if path.name.startswith("_"):
            continue
        spec = importlib.util.spec_from_file_location(f"merlin_plugins.{path.stem}", path)
        module = importlib.util.module_from_spec(spec)
        try:
            spec.loader.exec_module(module)
            schema, handler = module.SCHEMA, module.handler
        except Exception as e:
            logger.error(f"plugin {path.name} failed to load, skipping: {e}")
            continue
        if schema.name in plugins:
            logger.error(f"plugin {path.name}: duplicate tool name '{schema.name}', skipping")
            continue
        plugins[schema.name] = module
        logger.info(f"plugin loaded: {schema.name} ({path.name})")
    return plugins


from transcript_store import TranscriptStore
import latency_metrics

TRANSCRIPTS = TranscriptStore()


class UserTranscriptLogger(FrameProcessor):
    """Passthrough processor that records every final user transcription.

    Logs raw STT output (even turns later discarded as echo or noise) — the
    misrecognitions are exactly what the STT test set needs. Typed dashboard
    messages (RTVI send-text -> LLMMessagesAppendFrame) are logged too, with
    a "[clavier]" prefix so STT tuning can filter them out.
    """

    def __init__(self, session_id: str, lang: str = "fr", llm=None):
        super().__init__()
        self._session_id = session_id
        self._lang = lang
        self._llm = llm

    async def process_frame(self, frame: Frame, direction: FrameDirection):
        await super().process_frame(frame, direction)
        if isinstance(frame, TranscriptionFrame):
            speaker = getattr(frame, "speaker_name", None)
            if self._llm is not None:
                self._llm.merlin_speaker = speaker
            await asyncio.to_thread(
                TRANSCRIPTS.append, self._session_id, "user", frame.text,
                speaker, self._lang,
            )
        elif isinstance(frame, LLMMessagesAppendFrame):
            for m in frame.messages:
                if m.get("role") == "user" and isinstance(m.get("content"), str):
                    await asyncio.to_thread(
                        TRANSCRIPTS.append, self._session_id, "user",
                        f"[clavier] {m['content']}", None, self._lang,
                    )
        await self.push_frame(frame, direction)


class AssistantResponseLogger(FrameProcessor):
    """Logs each LLM reply to the transcript store, spoken or not.

    Sits right after the LLM: catches text even when the dashboard asked for
    a silent reply (send-text with audio_response=false marks the frames
    skip_tts, so a TTS-side logger would miss them). Logs the full generated
    text — a barge-in may cut playback, so the tail of a logged answer may
    not have been heard. Tool-call rounds without text log nothing.
    """

    def __init__(self, session_id: str, lang: str = "fr", on_first_reply=None):
        super().__init__()
        self._session_id = session_id
        self._lang = lang
        self._parts: list | None = None
        # Called once, after the first reply with text (blocking: run in a thread).
        self._on_first_reply = on_first_reply

    async def process_frame(self, frame: Frame, direction: FrameDirection):
        await super().process_frame(frame, direction)
        if isinstance(frame, LLMFullResponseStartFrame):
            self._parts = []
        elif isinstance(frame, LLMTextFrame) and self._parts is not None:
            self._parts.append(frame.text)
        elif isinstance(frame, LLMFullResponseEndFrame) and self._parts is not None:
            text = "".join(self._parts).strip()
            self._parts = None
            if text:
                await asyncio.to_thread(
                    TRANSCRIPTS.append, self._session_id, "assistant", text, None, self._lang
                )
                if self._on_first_reply is not None:
                    callback, self._on_first_reply = self._on_first_reply, None
                    await asyncio.to_thread(callback)
        await self.push_frame(frame, direction)

class HistoryTrimmer(FrameProcessor):
    """Caps the context sent to the LLM at system prompt + MAX_HISTORY_MSGS.

    Trims the shared LLMContext in place just before each inference. The cut
    always lands on a plain user message so an assistant tool_calls message is
    never separated from its tool results (which would 400 the API). The full
    conversation stays in transcripts.db regardless — this only bounds what
    the model re-reads every turn.
    """

    async def process_frame(self, frame: Frame, direction: FrameDirection):
        await super().process_frame(frame, direction)
        if isinstance(frame, LLMContextFrame):
            msgs = frame.context.get_messages()
            head = [m for m in msgs[:1] if m.get("role") == "system"]
            tail = msgs[len(head):]
            if len(tail) > MAX_HISTORY_MSGS:
                tail = tail[-MAX_HISTORY_MSGS:]
                while tail and tail[0].get("role") != "user":
                    tail.pop(0)
                frame.context.set_messages(head + tail)
        await self.push_frame(frame, direction)


class SilentTurnTTSFilter(FrameProcessor):
    """Drops plugin filler speech ("Je regarde ça.") during silent chat turns.

    Plugins push TTSSpeakFrames that bypass the LLM's skip_tts stamping, so a
    silent dashboard turn still spoke its tool filler. This filter (between
    the LLM and the TTS) infers the mode from the frames themselves: the LLM
    stamps skip_tts on each LLMFullResponseStartFrame, and function-call
    frames mark a tool in flight. A TTSSpeakFrame is dropped only while a
    silent turn is active — asynchronous speech like the timer's alarm
    ("C'est l'heure !") arrives idle and always passes.
    """

    def __init__(self):
        super().__init__()
        self._silent = False
        self._response_active = False
        self._pending_calls = 0

    async def process_frame(self, frame: Frame, direction: FrameDirection):
        await super().process_frame(frame, direction)
        if isinstance(frame, LLMFullResponseStartFrame):
            self._response_active = True
            self._silent = bool(getattr(frame, "skip_tts", False))
        elif isinstance(frame, LLMFullResponseEndFrame):
            self._response_active = False
        elif isinstance(frame, FunctionCallInProgressFrame):
            self._pending_calls += 1
        elif isinstance(frame, (FunctionCallResultFrame, FunctionCallCancelFrame)):
            self._pending_calls = max(0, self._pending_calls - 1)
        elif isinstance(frame, TTSSpeakFrame):
            if self._silent and (self._response_active or self._pending_calls > 0):
                logger.info(f"SilentTurnTTSFilter: muting plugin speech [{frame.text}]")
                return
        await self.push_frame(frame, direction)


pcs_map: Dict[str, SmallWebRTCConnection] = {}

# No STUN needed for local LAN — host candidates only
ice_servers = []


class RecentTTSWords:
    """Words the bot spoke in the last `window_secs` — the echo reference."""

    def __init__(self, window_secs: float = 15.0):
        from collections import deque as _deque
        self._entries = _deque()
        self._window = window_secs

    def add(self, text: str):
        self._entries.append((_time.time(), set(_normalize_words(text))))

    def __contains__(self, word: str) -> bool:
        now = _time.time()
        while self._entries and now - self._entries[0][0] > self._window:
            self._entries.popleft()
        return any(word in words for _, words in self._entries)


class EchoAwareMinWordsStrategy(MinWordsUserTurnStartStrategy):
    """Min-words barge-in that ignores the bot's own voice echoing back.

    If the phone's echo cancellation fails, the mic hears the bot and Whisper
    transcribes the bot's own sentence as 'user speech', which would interrupt
    the answer. While the bot is speaking, an interrupting transcription whose
    words mostly appear in the bot's recent TTS output is treated as echo and
    dropped.
    """

    def __init__(self, *, recent_tts_words: "RecentTTSWords", echo_overlap: float = 0.7, **kwargs):
        super().__init__(**kwargs)
        self._recent_tts_words = recent_tts_words
        self._echo_overlap = echo_overlap

    async def _handle_transcription(self, frame):
        if self._bot_speaking:
            words = _normalize_words(frame.text)
            if words:
                overlap = sum(1 for w in words if w in self._recent_tts_words) / len(words)
                if overlap >= self._echo_overlap:
                    logger.info(
                        f"Ignoring echo of bot's own speech (overlap={overlap:.0%}): [{frame.text}]"
                    )
                    return ProcessFrameResult.CONTINUE
        return await super()._handle_transcription(frame)


async def run_bot(webrtc_connection: SmallWebRTCConnection, lang: str = "fr",
                  identity: str | None = None):
    # identity: the one enrolled person this session is opened for (the Mac
    # app); None = shared device, the gate tells the household's voices apart.
    profile = lang_profile.get(lang)
    transport = SmallWebRTCTransport(
        webrtc_connection=webrtc_connection,
        params=TransportParams(
            audio_in_enabled=True,
            audio_out_enabled=True,
        ),
    )

    # confidence 0.3 let breaths and background noise through to Whisper,
    # which hallucinated turns ("Merci.", "Sous-titrage ST' 501"). 0.6 still
    # catches soft speech through a phone mic but skips most noise.
    # stop_secs: 0.8 in French (calibrated); the English profile waits a
    # little longer because learners hesitate mid-sentence.
    vad = VADProcessor(
        vad_analyzer=SileroVADAnalyzer(
            params=VADParams(
                stop_secs=profile.vad_stop_secs,
                start_secs=0.2,
                confidence=0.6,
            )
        )
    )

    session_id = f"{datetime.datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:6]}"
    logger.info(f"session started: {session_id} (lang={profile.code}"
                + (f", identity={identity}" if identity else "") + ")")

    def _log_filtered(text: str):
        """Rejected utterances keep feeding the STT test set, marked as such."""
        asyncio.get_running_loop().run_in_executor(
            None, TRANSCRIPTS.append, session_id, "user", text, None, profile.code
        )

    # Local MLX STT: Parakeet v3 by default (~38 ms, lower WER FR+EN), rollback
    # to MLX Whisper fp16 via MERLIN_STT_ENGINE=whisper (docs/DECISIONS.md 2026-12-15).
    stt = create_stt(profile, log_fn=_log_filtered)

    llm = OpenAILLMService(
        api_key=LLM_API_KEY,
        base_url=LLM_BASE_URL,
        model=LLM_MODEL,
        settings=OpenAILLMService.Settings(
            extra={"temperature": LLM_TEMPERATURE}
            | ({"reasoning_effort": LLM_REASONING_EFFORT} if LLM_REASONING_EFFORT else {}),
        ),
    )

    tts = FastKokoroTTSService(
        voice_id=profile.tts_voice,
        speed=profile.tts_speed,
        settings=KokoroTTSService.Settings(language=profile.tts_language),
    )

    # Track what the bot says out loud: for barge-in echo detection and for
    # the question detection of the attention gate. (The transcript log of
    # replies lives in AssistantResponseLogger, LLM-side, so silent dashboard
    # replies are logged too.)
    recent_tts_words = RecentTTSWords()
    last_bot = LastBotUtterance()
    _orig_run_tts = tts.run_tts

    async def _run_tts_tracking(text: str, context_id: str):
        recent_tts_words.add(text)
        last_bot.text = text
        async for frame in _orig_run_tts(text, context_id):
            yield frame

    tts.run_tts = _run_tts_tracking

    # Plugins read the session language and verified speaker off the LLM service
    # (lang_profile.phrase, plugins/_brain_common.current_speaker).
    llm.merlin_lang = profile.code
    llm.merlin_speaker = None

    # Rescan plugins per conversation so freshly approved skills load without
    # a restart (mid-session activation is handled by the approve_skill tool).
    plugins = load_plugins()
    for tool_name, module in plugins.items():
        llm.register_function(tool_name, module.handler)

    # Candidates waiting for approval: in the prompt now, recorded as announced
    # only once Olympia has answered someone in this session.
    waiting_skills = _waiting_skills()
    messages = [{"role": "system", "content": _system_prompt(profile, waiting_skills)}]
    context = LLMContext(
        messages=messages,
        tools=ToolsSchema(standard_tools=[m.SCHEMA for m in plugins.values()]),
    )
    # Barge-in requires a real transcription of >= 3 words while the bot is
    # speaking — a bare VAD blip (breath, noise, speaker echo) no longer cuts
    # the answer — and transcriptions that are mostly the bot's own recent words
    # are treated as echo and ignored. When the bot is silent, a single
    # transcribed word starts the turn.
    aggregators = LLMContextAggregatorPair(
        context,
        user_params=LLMUserAggregatorParams(
            user_turn_strategies=UserTurnStrategies(
                start=[EchoAwareMinWordsStrategy(min_words=3, recent_tts_words=recent_tts_words)],
            ),
        ),
    )

    # Speaker + attention gate: drops non-household voices and
    # side-conversation before they can start a turn, and binds each exchange
    # to the person who woke Olympia (see voice_guard.py). The transcript
    # logger sits after it so accepted turns are logged clean; the gates log
    # their own rejections with a "[filtré: …]" prefix.
    wake_state = WakeState() if RAW_WAKE else None
    stop_state = StopState() if RAW_WAKE else None
    gate_core = GateCore(HouseholdProfiles(), last_bot, wake_state=wake_state, profile=profile,
                         only=identity)
    voice_gate = VoiceGate(core=gate_core, log_fn=_log_filtered)

    stages = [transport.input()]
    if wake_state is not None:
        # The stop phrase rides the same raw-audio decoder as the wake word;
        # on fire the listener cuts TTS immediately and puts the gate on hold.
        stages.append(WakeWordListener(
            WakeWordDetector(wake_state, stop_state, langs=profile.raw_wake_langs),
            stop_state=stop_state,
            on_stop=gate_core.raw_stop,
        ))

    pipeline = Pipeline(stages + [
        vad,
        stt,
        voice_gate,
        UserTranscriptLogger(session_id, profile.code, llm=llm),
        aggregators.user(),
        HistoryTrimmer(),
        llm,
        AssistantResponseLogger(
            session_id, profile.code,
            on_first_reply=(lambda: _mark_skills_announced(waiting_skills)) if waiting_skills else None,
        ),
        SilentTurnTTSFilter(),
        tts,
        transport.output(),
        aggregators.assistant(),
    ])

    # RTVI feeds the dashboard over the data channel: transcriptions, bot
    # text, speaking state, tool calls (FULL = args + results — LAN behind
    # the shared token, and the plugins are household tools, not secrets),
    # plus the custom gate-decision messages pushed by VoiceGate.
    # Per-turn latency (2026-10-28): enable_metrics turns on the TTFB /
    # processing metrics of Whisper, the LLM and Kokoro (off by default in
    # pipecat); UserBotLatencyObserver measures user silence → first bot
    # audio and collects those metrics per cycle. One INFO line per turn
    # (grep `Latency`), a row in transcripts.db (table `latency`) and a
    # `latency` server-message for the dashboard. The raw per-metric RTVI
    # messages are NOT forwarded (metrics_enabled=False): the summary is
    # what the dashboard shows, and the data channel stays quiet.
    latency_observer = UserBotLatencyObserver()
    worker = PipelineWorker(
        pipeline,
        params=PipelineParams(enable_metrics=True, send_initial_empty_metrics=False),
        observers=[latency_observer],
        rtvi_observer_params=RTVIObserverParams(
            function_call_report_level={"*": RTVIFunctionCallReportLevel.FULL},
            metrics_enabled=False,
        ),
    )

    # The observer fires on_latency_measured (total) and on_latency_breakdown
    # (per-stage detail) back to back from the same BotStartedSpeakingFrame;
    # the breakdown alone carries no total, so the total is held in between.
    pending_latency: dict = {"total": None, "first": None}

    @latency_observer.event_handler("on_first_bot_speech_latency")
    async def on_first_bot_speech_latency(observer, latency: float):
        pending_latency["first"] = latency

    @latency_observer.event_handler("on_latency_measured")
    async def on_latency_measured(observer, latency: float):
        pending_latency["total"] = latency

    @latency_observer.event_handler("on_latency_breakdown")
    async def on_latency_breakdown(observer, breakdown):
        first = pending_latency["first"]
        total = pending_latency["total"]
        pending_latency["first"] = pending_latency["total"] = None
        if total is None and first is None:
            return
        rec = latency_metrics.summarize(
            breakdown, total if total is not None else first, first_turn=total is None
        )
        if rec["llm"] is None and not rec["first_turn"]:
            # Bot speech with no LLM run in the cycle: asynchronous speech
            # (timer alarm, filler of a typed turn) after a rejected or
            # silent utterance — not a latency.
            logger.debug(f"Latency skipped (no LLM run): {latency_metrics.format_line(rec)}")
            return
        logger.info(latency_metrics.format_line(rec))
        await asyncio.to_thread(
            TRANSCRIPTS.append_latency, latency_metrics.to_row(rec, session_id, profile.code)
        )
        await worker.rtvi.send_server_message(latency_metrics.to_message(rec))

    if worker.turn_tracking_observer is not None:
        @worker.turn_tracking_observer.event_handler("on_turn_ended")
        async def on_turn_ended(observer, turn_count: int, duration: float, was_interrupted: bool):
            # Whole exchange (user speech start → bot speech end) — the felt
            # length of a multi-step tool turn, which the TTFB line above
            # stops measuring at the first spoken filler.
            logger.info(f"Turn {turn_count} ended: {duration:.1f}s"
                        + (" (interrupted)" if was_interrupted else ""))

    # Typed chat from the dashboard. Deliberately NOT RTVI's native send-text:
    # its transient skip_tts toggle only covers the first LLM run, so a silent
    # question answered via a tool call (= second run) was spoken out loud
    # (observed 2026-08-17, docs/DECISIONS.md). Here the spoken/silent mode is
    # sticky: set per typed turn, reset to spoken by the next accepted voice
    # turn (VoiceGate pushes the counterpart LLMConfigureOutputFrame).
    @worker.rtvi.event_handler("on_client_message")
    async def on_client_message(rtvi, message):
        # "Touch the orb to cut her off" (native app, 2026-12-23): stops the
        # answer in flight, like a spoken barge-in, without the privacy hold
        # that /api/stop adds. The data channel is behind the Bearer token.
        if message.type == "interrupt":
            logger.info("client interrupt (data channel)")
            await rtvi.interrupt_bot()
            return
        if message.type != "chat":
            return
        data = message.data if isinstance(message.data, dict) else {}
        text = str(data.get("text", "")).strip()
        if not text:
            return
        # Dashboard/app typed chat fails closed to "family" when no explicit
        # speaker or verified voice activator is present, so household members
        # typing in the app cannot inherit Fred's private OpenClaw/Brain scope.
        # A session opened for one person: what is typed there is theirs,
        # whatever name the message carries.
        llm.merlin_speaker = (
            identity
            or data.get("speaker")
            or gate_core.activator
            or os.getenv("MERLIN_DASHBOARD_SPEAKER", "family")
        )
        await rtvi.interrupt_bot()
        await rtvi.push_frame(LLMConfigureOutputFrame(skip_tts=not data.get("speak", True)))
        await rtvi.push_frame(
            LLMMessagesAppendFrame(messages=[{"role": "user", "content": text}], run_llm=True)
        )

    @transport.event_handler("on_client_connected")
    async def on_client_connected(transport, connection):
        logger.info("Client connected — pipeline active")

    @transport.event_handler("on_client_disconnected")
    async def on_client_disconnected(transport, connection):
        logger.info("Client disconnected — stopping pipeline")
        await worker.cancel()

    # Expose this session to POST /api/stop (dashboard button / HTTP).
    register_session(session_id, gate_core, worker.rtvi)
    try:
        runner = WorkerRunner()
        await runner.add_workers(worker)
        await runner.run()
    finally:
        unregister_session(session_id)


def _preload_llm():
    """Ensure the LLM is loaded and resident so the first voice turn never pays
    a cold weight load. Supports Ollama (:11434, native keep_alive:-1) and oMLX
    (default :8000 — normally preloaded at boot via is_pinned:true, checked via
    /api/status with a 1-token fallback ping if absent)."""
    import json as _json
    import urllib.request

    root = LLM_BASE_URL.rsplit("/v1", 1)[0]
    if ":11434" in LLM_BASE_URL:
        try:
            req = urllib.request.Request(
                root + "/api/generate",
                data=_json.dumps({"model": LLM_MODEL, "keep_alive": -1}).encode(),
                headers={"Content-Type": "application/json"},
            )
            urllib.request.urlopen(req, timeout=120).read()
            logger.info(f"LLM preloaded and pinned in Ollama: {LLM_MODEL}")
        except Exception as e:
            logger.warning(f"LLM preload failed (first turn will pay the load): {e}")
        return

    try:
        with urllib.request.urlopen(root + "/api/status", timeout=5) as resp:
            status = _json.loads(resp.read())
        loaded = status.get("loaded_models") or []
        if LLM_MODEL in loaded:
            logger.info(f"LLM already resident in oMLX: {LLM_MODEL}")
            return
    except Exception:
        pass

    try:
        payload = {
            "model": LLM_MODEL,
            "messages": [{"role": "user", "content": "ok"}],
            "max_tokens": 1,
        }
        if LLM_REASONING_EFFORT:
            payload["reasoning_effort"] = LLM_REASONING_EFFORT
        req = urllib.request.Request(
            LLM_BASE_URL.rstrip("/") + "/chat/completions",
            data=_json.dumps(payload).encode(),
            headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {LLM_API_KEY}",
            },
        )
        urllib.request.urlopen(req, timeout=120).read()
        logger.info(f"LLM preloaded in memory: {LLM_MODEL}")
    except Exception as e:
        logger.warning(f"LLM preload failed (first turn will pay the load): {e}")


app = FastAPI()

app.mount("/static", StaticFiles(directory="static"), name="static")


@app.get("/")
async def index():
    from fastapi.responses import FileResponse
    return FileResponse("static/index.html")


@app.post("/api/offer", dependencies=[Depends(require_token)])
async def offer(request: dict, background_tasks: BackgroundTasks):
    pc_id = request.get("pc_id")
    # A one-person session (Mac app): refused here, before any connection
    # exists, when the name is not an enrolled member of the household.
    identity = session_identity(request.get("identity"))

    if pc_id and pc_id in pcs_map:
        connection = pcs_map[pc_id]
        logger.info(f"Renegotiating connection {pc_id}")
        await connection.renegotiate(
            sdp=request["sdp"],
            type=request["type"],
            restart_pc=request.get("restart_pc", False),
        )
    else:
        connection = SmallWebRTCConnection(ice_servers)
        await connection.initialize(sdp=request["sdp"], type=request["type"])

        @connection.event_handler("closed")
        async def on_closed(conn: SmallWebRTCConnection):
            pcs_map.pop(conn.pc_id, None)
            logger.info(f"Connection {conn.pc_id} closed")

        # Session language from the dashboard toggle; anything unknown → French.
        lang = lang_profile.get(request.get("lang")).code
        background_tasks.add_task(run_bot, connection, lang, identity)

    answer = connection.get_answer()
    pcs_map[answer["pc_id"]] = connection
    return answer


@app.get("/api/health")
async def health():
    return {"status": "ok", "connections": len(pcs_map)}


app.include_router(workshop_router)
app.include_router(stop_router)


@asynccontextmanager
async def lifespan(app: FastAPI):
    get_token()  # generate data/auth-token at first startup
    logger.info("dashboard auth: Bearer token from MERLIN_TOKEN or data/auth-token")
    loop = asyncio.get_running_loop()
    loop.run_in_executor(None, _preload_llm)
    loop.run_in_executor(None, preload_stt)
    loop.run_in_executor(None, preload_kokoro)
    yield
    coros = [pc.disconnect() for pc in pcs_map.values()]
    await asyncio.gather(*coros)
    pcs_map.clear()


app.router.lifespan_context = lifespan

if __name__ == "__main__":
    import argparse
    from pathlib import Path

    # Persist logs (the terminal is ephemeral): data/merlin.log, rotated.
    logger.add("data/merlin.log", rotation="10 MB", retention=5, enqueue=True)

    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=7860)
    args = parser.parse_args()

    ssl_cert = Path("cert.pem")
    ssl_key  = Path("key.pem")

    if ssl_cert.exists() and ssl_key.exists():
        logger.info("Starting with HTTPS (cert.pem / key.pem)")
        uvicorn.run(app, host=args.host, port=args.port,
                    ssl_certfile=str(ssl_cert), ssl_keyfile=str(ssl_key))
    else:
        logger.warning("No cert.pem found — starting HTTP (mic blocked on remote devices)")
        uvicorn.run(app, host=args.host, port=args.port)
