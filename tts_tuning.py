"""TTS latency tuning for Merlin Voice (Kokoro ONNX + Pipecat).

Three low-risk, CPU-only optimizations that cut Kokoro TTFB without touching
the GPU (reserved for the pinned LLM + MLX Whisper):

1. First-clause splitting (`FirstClauseTextAggregator`): Pipecat's default
   `SimpleTextAggregator` buffers until sentence-ending punctuation (`.`, `!`,
   `?`, `;`, `…`) + one lookahead character. On long single-sentence replies
   ("Oui, voici la liste des enceintes que je peux contrôler : ..."), Kokoro
   waits for the whole sentence from the LLM and then synthesizes all ~140
   chars in one blocking `sess.run()` (~0.88 s measured in transcripts.db).
   Splitting only the *first* clause of a turn at `,`, `:`, `—`, or `–` once
   at least `MERLIN_TTS_CLAUSE_MIN_CHARS` (default 28) are buffered lets Kokoro
   start synthesizing the short opening clause (~0.32 s) while the LLM streams
   the rest, then reverts to full-sentence aggregation for natural prosody.

2. Shared, thread-tuned, preloaded `Kokoro` session (`get_shared_kokoro`,
   `preload_kokoro`): `KokoroTTSService` normally loads `kokoro-v1.0.onnx`
   (325 MB) per WebRTC session with `intra_op_num_threads=0` (default). On this
   18-core Apple Silicon Mac, pinning `intra_op_num_threads=16`,
   `inter_op_num_threads=1` on `CPUExecutionProvider` cuts synthesis time by
   ~23% (679 ms vs 882 ms on a 140-char French sentence; CoreML EP is slower at
   923-948 ms due to 129 graph partitions). Sharing and warming one session at
   server startup eliminates per-session reloads and cold first-turn overhead.

3. Off-loop synthesis (`FastKokoroTTSService`): `kokoro_onnx.create_stream`
   runs `phonemize()` and `trim_audio()` on the asyncio event loop. Moving the
   entire phonemize + inference + trim + int16 conversion into `asyncio.to_thread`
   (with a lock around espeak-ng's global C state) keeps WebRTC audio pacing
   jitter-free and supports per-session `speed` without mutating the shared
   `Kokoro` instance.

Env knobs:
    MERLIN_KOKORO_THREADS       ONNX intra_op_num_threads (default: min(16, cpus-2), 0 = ORT default)
    MERLIN_TTS_CLAUSE_SPLIT     "0"/"off"/"false" to disable first-clause splitting (default: "1")
    MERLIN_TTS_CLAUSE_MIN_CHARS Minimum buffered chars before splitting on a clause (default: 28)
"""
from __future__ import annotations

import asyncio
import os
import threading
import time
from collections.abc import AsyncGenerator
from pathlib import Path

import numpy as np
import onnxruntime as rt
from kokoro_onnx import Kokoro
from kokoro_onnx.trim import trim as trim_audio
from loguru import logger

from pipecat.audio.utils import create_stream_resampler
from pipecat.frames.frames import ErrorFrame, Frame, TTSAudioRawFrame
from pipecat.services.kokoro.tts import (
    KOKORO_CACHE_DIR,
    KokoroTTSService,
    _ensure_model_files,
)
from pipecat.services.settings import assert_given
from pipecat.services.tts_service import TTSService
from pipecat.transcriptions.language import Language
from pipecat.utils.text.base_text_aggregator import Aggregation, AggregationType
from pipecat.utils.text.simple_text_aggregator import SimpleTextAggregator
from pipecat.utils.tracing.service_decorators import traced_tts


def _default_kokoro_threads() -> int:
    cpus = os.cpu_count() or 4
    return min(16, max(1, cpus - 2)) if cpus > 2 else cpus


KOKORO_THREADS = int(os.getenv("MERLIN_KOKORO_THREADS", str(_default_kokoro_threads())))
TTS_CLAUSE_SPLIT = os.getenv("MERLIN_TTS_CLAUSE_SPLIT", "1").lower() not in ("0", "off", "false")
TTS_CLAUSE_MIN_CHARS = int(os.getenv("MERLIN_TTS_CLAUSE_MIN_CHARS", "28"))

CLAUSE_PUNCTUATION = frozenset({",", ":", "—", "–"})

_kokoro_lock = threading.Lock()
_phonemize_lock = threading.Lock()
_shared_kokoro: Kokoro | None = None


class FirstClauseTextAggregator(SimpleTextAggregator):
    """Sentence aggregator that splits only the first sufficiently long clause.

    Once the first spoken chunk of a turn is emitted (either via normal
    end-of-sentence detection or at a clause boundary `,`, `:`, `—`, `–`
    followed by whitespace after `min_clause_chars`), subsequent text is
    aggregated strictly by sentence boundaries.
    """

    def __init__(self, *, min_clause_chars: int = TTS_CLAUSE_MIN_CHARS, **kwargs):
        super().__init__(**kwargs)
        self._min_clause_chars = max(1, min_clause_chars)
        self._emitted_first = False
        self._pending_clause_punct = False

    async def aggregate(self, text: str) -> AsyncGenerator[Aggregation, None]:
        if self._emitted_first or self._aggregation_type == AggregationType.TOKEN:
            async for agg in super().aggregate(text):
                self._emitted_first = True
                yield agg
            return

        for char in text:
            if self._pending_clause_punct:
                if char.isspace() and len(self._text.strip()) >= self._min_clause_chars:
                    chunk = self._text.strip(" ")
                    self._text = ""
                    self._needs_lookahead = False
                    self._pending_clause_punct = False
                    self._emitted_first = True
                    yield Aggregation(text=chunk, type=AggregationType.SENTENCE)
                    continue
                self._pending_clause_punct = False

            emitted = False
            async for agg in super().aggregate(char):
                emitted = True
                self._emitted_first = True
                self._pending_clause_punct = False
                yield agg

            if not emitted and not self._emitted_first and char in CLAUSE_PUNCTUATION:
                self._pending_clause_punct = True

    async def handle_interruption(self):
        await super().handle_interruption()
        self._emitted_first = False
        self._pending_clause_punct = False

    async def reset(self):
        await super().reset()
        self._emitted_first = False
        self._pending_clause_punct = False


def create_kokoro(
    model_path: str | Path | None = None,
    voices_path: str | Path | None = None,
    *,
    threads: int = KOKORO_THREADS,
) -> Kokoro:
    """Create a thread-tuned CPU Kokoro instance."""
    model_file = Path(model_path) if model_path else KOKORO_CACHE_DIR / "kokoro-v1.0.onnx"
    voices_file = Path(voices_path) if voices_path else KOKORO_CACHE_DIR / "voices-v1.0.bin"
    _ensure_model_files(model_file, voices_file)

    providers = [os.getenv("ONNX_PROVIDER")] if os.getenv("ONNX_PROVIDER") else ["CPUExecutionProvider"]
    opts = rt.SessionOptions()
    if threads > 0:
        opts.intra_op_num_threads = threads
        opts.inter_op_num_threads = 1

    sess = rt.InferenceSession(str(model_file), sess_options=opts, providers=providers)
    return Kokoro.from_session(sess, str(voices_file))


def get_shared_kokoro(
    model_path: str | Path | None = None,
    voices_path: str | Path | None = None,
    *,
    threads: int = KOKORO_THREADS,
) -> Kokoro:
    """Return the process-wide shared Kokoro instance, loading it once."""
    global _shared_kokoro
    if _shared_kokoro is not None and model_path is None and voices_path is None:
        return _shared_kokoro
    with _kokoro_lock:
        if model_path is not None or voices_path is not None:
            return create_kokoro(model_path, voices_path, threads=threads)
        if _shared_kokoro is None:
            t0 = time.perf_counter()
            _shared_kokoro = create_kokoro(threads=threads)
            logger.info(
                f"Kokoro ONNX loaded (threads={threads}, elapsed={time.perf_counter() - t0:.2f}s)"
            )
        return _shared_kokoro


def preload_kokoro() -> None:
    """Preload and warm up the shared Kokoro ONNX session at server startup."""
    try:
        t0 = time.perf_counter()
        kokoro = get_shared_kokoro()
        with _phonemize_lock:
            phonemes = kokoro.tokenizer.phonemize("Bonjour.", "fr-fr")
        kokoro.create(phonemes, voice="ff_siwis", is_phonemes=True, trim=False)
        logger.info(f"Kokoro TTS preloaded and warmed up in {time.perf_counter() - t0:.2f}s")
    except Exception as e:
        logger.warning(f"Kokoro TTS preload failed (first turn will pay the load): {e}")


class FastKokoroTTSService(KokoroTTSService):
    """Low-latency Kokoro TTS service sharing one preloaded ONNX session.

    Subclasses `KokoroTTSService` (preserving type identity and language
    conversion) while avoiding per-session model reloads, running phonemize /
    ONNX / trim off the asyncio event loop, and optionally splitting the first
    clause of each turn.
    """

    def __init__(
        self,
        *,
        voice_id: str | None = None,
        kokoro: Kokoro | None = None,
        speed: float = 1.0,
        clause_split: bool = TTS_CLAUSE_SPLIT,
        min_clause_chars: int = TTS_CLAUSE_MIN_CHARS,
        params: KokoroTTSService.InputParams | None = None,
        settings: KokoroTTSService.Settings | None = None,
        **kwargs,
    ):
        default_settings = self.Settings(model=None, voice=None, language=Language.EN)
        if voice_id is not None:
            default_settings.voice = voice_id
        if params is not None and not settings:
            default_settings.language = params.language
        if settings is not None:
            default_settings.apply_update(settings)

        # Call TTSService.__init__ directly so KokoroTTSService.__init__ does not
        # reload kokoro-v1.0.onnx per WebRTC session.
        TTSService.__init__(
            self,
            push_start_frame=True,
            push_stop_frames=True,
            settings=default_settings,
            **kwargs,
        )

        self._kokoro = kokoro if kokoro is not None else get_shared_kokoro()
        self._resampler = create_stream_resampler()
        self._speed = speed
        if clause_split:
            self._text_aggregator = FirstClauseTextAggregator(
                min_clause_chars=min_clause_chars,
                aggregation_type=self._text_aggregation_mode,
            )

    def _prepare_batches(self, text: str, voice_name: str, lang: str):
        voice = self._kokoro.get_voice_style(voice_name) if isinstance(voice_name, str) else voice_name
        with _phonemize_lock:
            phonemes = self._kokoro.tokenizer.phonemize(text, lang)
        batches = self._kokoro._split_phonemes(phonemes)
        return voice, batches

    def _synth_batch(self, phonemes: str, voice) -> tuple[bytes, int]:
        audio, sample_rate = self._kokoro._create_audio(phonemes, voice, self._speed)
        audio, _ = trim_audio(audio)
        audio_int16 = (np.clip(audio, -1.0, 1.0) * 32767).astype(np.int16).tobytes()
        return audio_int16, sample_rate

    @traced_tts
    async def run_tts(self, text: str, context_id: str) -> AsyncGenerator[Frame, None]:
        logger.debug(f"{self}: Generating TTS [{text}]")
        try:
            await self.start_tts_usage_metrics(text)
            voice_name = assert_given(self._settings.voice)
            if voice_name is None:
                raise ValueError("Kokoro TTS voice must be specified")
            lang = assert_given(self._settings.language)
            if lang is None:
                raise ValueError("Kokoro TTS language must be specified")

            voice, batches = await asyncio.to_thread(self._prepare_batches, text, voice_name, lang)
            for phonemes in batches:
                audio_int16, sample_rate = await asyncio.to_thread(self._synth_batch, phonemes, voice)
                await self.stop_ttfb_metrics()
                audio_data = await self._resampler.resample(
                    audio_int16, sample_rate, self.sample_rate
                )
                yield TTSAudioRawFrame(
                    audio=audio_data,
                    sample_rate=self.sample_rate,
                    num_channels=1,
                    context_id=context_id,
                )
        except Exception as e:
            yield ErrorFrame(error=f"Unknown error occurred: {e}")
        finally:
            await self.stop_ttfb_metrics()
