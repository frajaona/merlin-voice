"""Offline tests for tts_tuning (FirstClauseTextAggregator, shared Kokoro,
and FastKokoroTTSService).

Run: venv/bin/python tools/test_tts_tuning.py
"""
import asyncio
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import nltk  # noqa: E402
import pipecat.utils.text.simple_text_aggregator as _sta  # noqa: E402
from pipecat.clocks.system_clock import SystemClock  # noqa: E402
from pipecat.frames.frames import EndFrame, StartFrame, TTSAudioRawFrame  # noqa: E402
from pipecat.processors.frame_processor import FrameProcessorSetup  # noqa: E402
from pipecat.services.kokoro.tts import KokoroTTSService  # noqa: E402
from pipecat.transcriptions.language import Language  # noqa: E402
from pipecat.utils.asyncio.task_manager import TaskManager, TaskManagerParams  # noqa: E402

try:
    nltk.data.find("tokenizers/punkt_tab/english/")
except LookupError:
    # Sandboxed runs cannot read ~/nltk_data outside the workspace; mimic
    # sentence-end detection locally so offline tests stay runnable anywhere.
    def _offline_match_endofsentence(text: str) -> int:
        m = re.search(r"[.!?…;](?=\s+\S|$)", text.rstrip())
        return m.end() if m else 0

    _sta.match_endofsentence = _offline_match_endofsentence

import latency_metrics  # noqa: E402
from tts_tuning import (  # noqa: E402
    FastKokoroTTSService,
    FirstClauseTextAggregator,
    get_shared_kokoro,
    preload_kokoro,
)


async def _collect_tokens(agg: FirstClauseTextAggregator, tokens: list[str]) -> list[str]:
    out = []
    for tok in tokens:
        async for res in agg.aggregate(tok):
            out.append(res.text)
    rem = await agg.flush()
    if rem:
        out.append(rem.text)
    return out


async def test_first_clause_splitting():
    agg = FirstClauseTextAggregator(min_clause_chars=28)

    # Long opening clause with ":" splits at first clause, then buffers the
    # rest until sentence end (never chopping internal commas).
    tokens = [
        "Oui,", " voici", " la", " liste", " des", " enceintes",
        " que", " je", " peux", " contrôler", " :", " Bureau,",
        " Chambre,", " Cuisine.",
    ]
    got = await _collect_tokens(agg, tokens)
    assert got == [
        "Oui, voici la liste des enceintes que je peux contrôler :",
        "Bureau, Chambre, Cuisine.",
    ], got

    # Short prefix before comma (< 28 chars) must NOT split.
    got = await _collect_tokens(agg, ["Oui,", " je", " suis", " là."])
    assert got == ["Oui, je suis là."], got

    # Decimals and clock times (no whitespace after "," / ":") must NOT split.
    got = await _collect_tokens(
        agg, ["Il", " fait", " 12,5", " degrés", " et", " il", " est", " 14:30", " maintenant."]
    )
    assert got == ["Il fait 12,5 degrés et il est 14:30 maintenant."], got

    # Normal sentence ending on the first chunk sets _emitted_first too.
    got = await _collect_tokens(
        agg, ["Bonjour", " !", " Voici", " la", " suite,", " avec", " une", " virgule."]
    )
    assert got == ["Bonjour !", "Voici la suite, avec une virgule."], got

    # Interruption resets state cleanly for the next turn.
    async for _ in agg.aggregate("Voici le début,"):
        pass
    await agg.handle_interruption()
    got = await _collect_tokens(
        agg,
        ["Nouvelle", " phrase", " assez", " longue", " avant", " la", " virgule,", " et", " la", " fin."],
    )
    assert got == [
        "Nouvelle phrase assez longue avant la virgule,",
        "et la fin.",
    ], got
    print("ok: first-clause aggregator")


async def test_shared_kokoro_and_fast_service():
    preload_kokoro()
    k1 = get_shared_kokoro()
    k2 = get_shared_kokoro()
    assert k1 is k2, "expected singleton Kokoro instance"

    svc = FastKokoroTTSService(
        voice_id="ff_siwis",
        speed=1.1,
        sample_rate=24000,
        settings=KokoroTTSService.Settings(language="fr-fr"),
    )
    assert svc._kokoro is k1
    assert isinstance(svc, KokoroTTSService)
    assert isinstance(svc._text_aggregator, FirstClauseTextAggregator)
    assert latency_metrics._stage(str(svc)) == "tts"

    # Also verify Language enum conversion works through TTSService.__init__.
    svc_en = FastKokoroTTSService(
        voice_id="af_heart",
        settings=KokoroTTSService.Settings(language=Language.EN),
    )
    assert svc_en._settings.language == "en-us", svc_en._settings.language

    tm = TaskManager()
    tm.setup(TaskManagerParams(loop=asyncio.get_running_loop()))
    await svc.setup(FrameProcessorSetup(clock=SystemClock(), task_manager=tm, pipeline_worker=None))
    await svc.start(StartFrame(audio_out_sample_rate=24000))
    frames = []
    async for f in svc.run_tts("Bonjour.", "ctx-1"):
        frames.append(f)
    await svc.stop(EndFrame())
    await svc.cleanup()
    audio_frames = [f for f in frames if isinstance(f, TTSAudioRawFrame)]
    assert audio_frames, f"expected audio frames, got {frames}"
    assert audio_frames[0].sample_rate == 24000
    assert len(audio_frames[0].audio) > 0
    print(f"ok: FastKokoroTTSService ({len(audio_frames[0].audio)} bytes)")


if __name__ == "__main__":
    asyncio.run(test_first_clause_splitting())
    asyncio.run(test_shared_kokoro_and_fast_service())
    print("all tts_tuning tests passed")
