"""Offline tests for tts_tuning (FirstClauseTextAggregator, shared Kokoro,
FastKokoroTTSService, flag-free phonemization, sentence pause) and tts_text
(spoken-text normalization, respelling lexicon).

Run: venv/bin/python tools/test_tts_tuning.py
"""
import asyncio
import os
import re
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import nltk  # noqa: E402
import pipecat.utils.text.simple_text_aggregator as _sta  # noqa: E402
from pipecat.clocks.system_clock import SystemClock  # noqa: E402
from pipecat.frames.frames import EndFrame, ErrorFrame, StartFrame, TTSAudioRawFrame  # noqa: E402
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
    phonemize,
    preload_kokoro,
)
from tts_text import (  # noqa: E402
    Lexicon,
    normalize_fr,
    prepare_for_speech,
    strip_unspeakable,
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


def test_spoken_text():
    # Emoji, markdown and URLs are never spoken, whatever the language.
    for raw, want in [
        ("🌞 Pense à vous hydrater.", "Pense à vous hydrater."),
        ("👋🌙", ""),
        ("C'est **très** `important`.", "C'est très important."),
        ("- Premier point", "Premier point"),
        ("Voici le lien : [Marées du jour](https://example.org/marees)", "Voici le lien : Marées du jour"),
        ("Regarde https://example.org/a?b=1 pour voir.", "Regarde pour voir."),
        ("l’île d’Yeu", "l'île d'Yeu"),
    ]:
        assert strip_unspeakable(raw) == want, (raw, strip_unspeakable(raw))

    # French written conventions → the way they are said.
    for raw, want in [
        ("Il est 14h50.", "Il est 14 heures 50."),
        ("Il est 9h05.", "Il est 9 heures 5."),
        ("Rendez-vous à 18:30.", "Rendez-vous à 18 heures 30."),
        ("Vers 14 h, ou 1h30 plus tard.", "Vers 14 heures, ou une heure 30 plus tard."),
        ("À 21h pile.", "À vingt et une heures pile."),
        ("Le vent souffle à 18 km/h.", "Le vent souffle à 18 kilomètres heure."),
        ("L'humidité est à 74% et 50 % demain.", "L'humidité est à 74 pour cent et 50 pour cent demain."),
        ("Il fera 21°C, puis 3° la nuit.", "Il fera 21 degrés, puis 3 degrés la nuit."),
        ("Il fait 21° Celsius.", "Il fait 21 degrés Celsius."),
        ("Il a plu 3,5 millimètres.", "Il a plu 3 virgule 5 millimètres."),
        ("Il a plu 3,5.", "Il a plu 3 virgule 5."),
        ("Ça coûte 12,50 € ou 0,5 €.", "Ça coûte 12 euros 50 ou 50 centimes."),
        ("Ça coûte 1 500 euros, soit 12 €.", "Ça coûte 1500 euros, soit 12 euros."),
        ("L'incendie couvre 1.580 hectares.", "L'incendie couvre 1580 hectares."),
        ("Il fait 3.5 degrés.", "Il fait 3 virgule 5 degrés."),
        ("Cuire 10 min avec 25 cl de lait.", "Cuire 10 minutes avec 25 centilitres de lait."),
        ("C'est au 2e étage, porte n° 5.", "C'est au 2ème étage, porte numéro 5."),
        ("M. Dupont arrive.", "Monsieur Dupont arrive."),
    ]:
        assert normalize_fr(raw) == want, (raw, normalize_fr(raw))

    # Must stay untouched: plain speech, lists, versions, years, elisions.
    for raw in [
        "Je lance ça.",
        "Il fait 12 degrés et il est midi.",
        "Un, deux, trois : 1, 2, 3.",
        "La version 0.8.8 est sortie le 23.12.2026.",
        "En 2026 l'année a été chaude.",
        "Il y a 5 hectares et 5 mm de pluie.",
        "Le 06 12 34 56 78.",
        "Le score est de 3 à 2.",
    ]:
        assert normalize_fr(raw) == raw, (raw, normalize_fr(raw))

    # English sessions only lose the unspeakable characters.
    assert prepare_for_speech("It is 14h50 🌞", "en-us") == "It is 14h50"
    assert prepare_for_speech("🦘", "fr-fr") == ""

    # Lexicon: explicit tmp file (never the real one), whole words, case
    # insensitive, longest entry first, per language, reloaded on change,
    # and a broken file keeps the last good entries.
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "lexicon.json"
        path.write_text(
            '{"_comment": "x", "fr": {"Sonos": "Sonosse", "Sonos Roam": "Sonosse Rôme", '
            '"à l’est": "à l\'èste"}, "en": {}}',
            encoding="utf-8",
        )
        lex = Lexicon(path)
        assert lex.apply("Je lance sonos et la Sonos Roam.", "fr-fr") == "Je lance Sonosse et la Sonosse Rôme."
        assert lex.apply("Il habite à l'est.", "fr-fr") == "Il habite à l'èste."
        assert lex.apply("Les Sonosphères.", "fr-fr") == "Les Sonosphères."
        assert lex.apply("Play Sonos.", "en-us") == "Play Sonos."

        path.write_text('{"fr": {"Gaby": "Gabi"}}', encoding="utf-8")
        os.utime(path, (1, 1))
        assert lex.apply("Sonos, chambre Gaby.", "fr-fr") == "Sonos, chambre Gabi."

        path.write_text("{not json", encoding="utf-8")
        os.utime(path, (2, 2))
        assert lex.apply("Chambre Gaby.", "fr-fr") == "Chambre Gabi."

        path.unlink()
        assert lex.apply("Chambre Gaby.", "fr-fr") == "Chambre Gaby."

    # The shipped lexicon parses and has French entries.
    assert "Sonosse" in prepare_for_speech("Je lance Sonos.", "fr-fr")
    print("ok: spoken text (strip, French normalization, lexicon)")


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

    # espeak-ng tags English words as "(en)…(fr)"; those flags must not reach
    # Kokoro, whose vocabulary would voice them.
    assert "(" in k1.tokenizer.phonemize("Je lance Ed Sheeran.", "fr-fr"), "upstream now strips flags?"
    for text in ("Je lance Ed Sheeran.", "Tu peux le lire sur ton iPad avec Spotify ou Google."):
        ph = phonemize(k1, text, "fr-fr")
        assert ph and "(" not in ph and ")" not in ph, ph
    # Respelling reaches the phonemes: the final "s" of Sonos is pronounced.
    ph = phonemize(k1, prepare_for_speech("Je lance Sonos ici.", "fr-fr"), "fr-fr")
    assert "sonˈɔs" in ph, ph

    # Sentence-final chunks get the pause, clause chunks and empty text do not.
    assert svc._sentence_pause_ms == 150
    voice, batches, pause = svc._prepare_batches("Il est 14h50 à Bordeaux.", "ff_siwis", "fr-fr")
    assert batches and pause == 150, (batches, pause)
    assert "ˈœʁ" in batches[0] and "ˈaʃ" not in batches[0], batches  # « heures », not « ache »
    _, clause_batches, clause_pause = svc._prepare_batches(
        "Oui, voici la liste des enceintes que je peux contrôler :", "ff_siwis", "fr-fr"
    )
    assert clause_batches and clause_pause == 0, clause_pause
    assert svc._prepare_batches("🌞💧", "ff_siwis", "fr-fr")[1:] == ([], 0)
    plain, sr = svc._synth_batch(batches[0], voice)
    padded, _ = svc._synth_batch(batches[0], voice, pause)
    assert len(padded) - len(plain) == 2 * int(sr * 0.150), (len(padded), len(plain))

    tm = TaskManager()
    tm.setup(TaskManagerParams(loop=asyncio.get_running_loop()))
    await svc.setup(FrameProcessorSetup(clock=SystemClock(), task_manager=tm, pipeline_worker=None))
    await svc.start(StartFrame(audio_out_sample_rate=24000))
    frames = []
    async for f in svc.run_tts("Bonjour.", "ctx-1"):
        frames.append(f)
    silent = [f async for f in svc.run_tts("🦘", "ctx-2")]
    await svc.stop(EndFrame())
    await svc.cleanup()
    assert not any(isinstance(f, (TTSAudioRawFrame, ErrorFrame)) for f in silent), silent
    audio_frames = [f for f in frames if isinstance(f, TTSAudioRawFrame)]
    assert audio_frames, f"expected audio frames, got {frames}"
    assert audio_frames[0].sample_rate == 24000
    assert len(audio_frames[0].audio) > 0
    print(f"ok: FastKokoroTTSService ({len(audio_frames[0].audio)} bytes)")


if __name__ == "__main__":
    test_spoken_text()
    asyncio.run(test_first_clause_splitting())
    asyncio.run(test_shared_kokoro_and_fast_service())
    print("all tts_tuning tests passed")
