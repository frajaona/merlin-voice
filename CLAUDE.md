# Merlin Voice

Local French voice assistant: Pipecat pipeline (WebRTC ← phone browser) →
Silero VAD → Parakeet v3 MLX (`parakeet-tdt-0.6b-v3`, rollback Whisper fp16) → oMLX (`Qwen4-35B-A3B-oQ4e-mtp` + MTP +
`Multilingual-Fix-LoRA-MLX`, `reasoning_effort:"none"`) → Kokoro TTS. Public-use hardening in `voice_guard.py` (household speaker gate,
attention gate with activator binding, wake word "Olympia" (was "Merlin"
until 2026-09-06), stop phrase "Olympia chut/stop" → privacy
hold) and `wake_word.py` (raw-audio wake-word + stop-phrase engines). Tool
plugins auto-load from `plugins/*.py`. **Language per session** (since
2026-09-06): the dashboard FR/EN toggle sends `lang` in `/api/offer`;
`lang_profile.py` holds every language-bound value (Whisper lang + prompt,
gate word lists, LLM persona, Kokoro voice, VAD pause, wake engines, plugin
fillers). The `fr` profile is the historical calibrated configuration; `en`
keeps the French zipformer (hears "Olympia" said the French way) and adds
the English one. Plugins speak via `lang_profile.phrase(key, params.llm)`.

**Native client (since 2026-12-23):** `ios/` holds "Olympia", an iPhone/iPad
app that speaks the same SmallWebRTC + RTVI contract as `static/index.html`
(see `ios/README.md`), plus one message of its own: the `interrupt`
client-message handled in `bot.py` (touch the orb to cut her off). It also reads and
acts on the workshop through `/api/workshop` (same JSON as the dashboard, plus
`POST /api/workshop/build`, added for the app). The Mac app is one person's
device (since 2026-12-26): it sends `identity` in `/api/offer` (hardcoded
`fred` until the app can sign someone in) and the server opens a one-person
session (`GateCore(only=…)`: typed turns are theirs, another member's voice is
dropped); the iPad and the dashboard send none and stay shared. A change to the RTVI messages, the `gate-decision`
reason strings or `/api/offer` must be mirrored there (`ios/OlympiaCore`).

## Read these before making changes

- `ROADMAP.md` — improvement backlog: done / to-do / known ceilings.
- `docs/DECISIONS.md` — every key decision with rationale and the measured
  data behind it (thresholds, calibrations, incidents, dead ends). **Do not
  re-litigate or "helpfully" retune these without new data.**

## Working rules

- **Every session that changes behavior must update `ROADMAP.md` (done/to-do)
  and, for any decision/calibration/dead-end/lead, `docs/DECISIONS.md`.**
  Project context lives in these files, not in assistant memory.
- User preference (Fred): the voice gate must prefer NOT acting over acting
  wrongly (missed speaker switch beats wrong switch, dropped turn beats
  answering a bystander).
- Never delete or migrate `data/voices/*.npz` from test code — tests must pass
  explicit tmp paths (a module-level path once destroyed the real profile).
- **Device MCP on the iPad Mini: mirror on = microphone off.** While Device MCP
  mirrors the screen, iOS feeds the app digital silence (measured 25/12, see
  `docs/DECISIONS.md`). Device MCP's screenshots and taps need the mirror, so
  anything that involves sound goes through the app's own debug remote
  instead: launch with `OLYMPIA_TEST_REMOTE=1`, then `tools/olympia_remote.py`
  (`state`, `screenshot`, `levels`, `say`, `tap`… over Wi-Fi, mirror off,
  microphone alive; see `ios/README.md`). Keep the mirror for what only it can
  show (real touches, Metal orbs), with no audio verdict. A session that ran
  under the mirror stays deaf after it stops (measured 26/12); the app now
  reopens its session by itself when a capture ends, but after any mirror
  stop it, **check that the microphone hears again** (`levels`, or relaunch
  the app), and say so. Full rules:
  `/Users/fred/Developer/ai/personal-dex/AGENTS.md`, section "Device MCP".

## Ops

- Run: launchd owns the bot (`com.merlin.bot`, KeepAlive, démarre au login,
  relance sur crash) and the LLM server (`com.merlin.omlx` :8000,
  `/Applications/oMLX.app/Contents/MacOS/omlx-cli serve --headless`,
  `Qwen4-35B-A3B-oQ4e-mtp` épinglé via `~/.omlx/model_settings.json` ; voir
  `ops/README.md`). Manual dev run (`venv/bin/python bot.py`, HTTPS :7860,
  cert.pem/key.pem) requires `launchctl bootout gui/$(id -u)/com.merlin.bot`
  first, else the port is held.
- Monitor: `com.merlin.monitor` runs `ops/check-ai-stack.sh` every 5 min
  (oMLX :8000, modèle épinglé dans `/api/status`, bot :7860, HA, workers) and
  notifies via Telegram (fallback iMessage) on ok↔fail transitions. If the
  model is missing from `/api/status` it reloads it via a 1-token ping and
  only alerts when that fails. Rollback vers Ollama possible par env
  `LLM_BASE_URL=http://127.0.0.1:11434/v1` + `LLM_MODEL=qwen3.6:35b-a3b-q4_K_M-ctx32k`,
  mais **plus instantané depuis le 25/12** : Ollama.app est désinstallée et
  `qwen3.6` n'est plus sur disque. Il faut la réinstaller,
  `ollama pull qwen3.6:35b-a3b-q4_K_M` (~23 Go) et recréer le tag `-ctx32k`
  (Modelfile `PARAMETER num_ctx 32768`). Voir `docs/DECISIONS.md` 2026-12-25.
- Dashboard: `https://<host>:7860/` (vanilla JS, RTVI sur le data channel).
  Auth : Bearer token (`data/auth-token` ou `MERLIN_TOKEN`) exigé sur
  `/api/offer`, `/api/workshop*` et `/api/stop` (`dashboard_api.py`).
  `POST /api/stop {"speaker": "<nom>"}` = « Olympia chut » en HTTP, scopé :
  met en mode privé les sessions dont cette personne inscrite est
  l'activateur (bouton « 🤫 Chut » du dashboard → activateur courant).
  Sonde protocole : `tools/probe_rtvi.py` (bot lancé requis).
- Restart: `launchctl kickstart -k gui/$(id -u)/com.merlin.bot` (a plain
  `kill` of the port PID also works — launchd relaunches it). **Check
  `curl -sk https://localhost:7860/api/health` first: `connections` > 0 means
  a phone is live and the restart will drop it** (the dashboard does not
  auto-reconnect; happened 2026-09-06). Do NOT
  `pkill -f "python bot.py"` (macOS process name is capital-P `Python`; a
  half-dead process once kept serving stale code).
- Logs: `data/merlin.log` (rotating). Gate decisions: grep `VoiceGate`.
  Latence par tour (2026-10-28): grep `Latency` (silence → première parole,
  avec STT / TTFB LLM / TTS / outils ; `Turn N ended` = durée de l'échange).
  Wake engine: grep `wake word`; `MERLIN_WAKE_DEBUG=1` logs live partials
  (very verbose — never leave it on).
- Transcripts: `data/transcripts.db` (sqlite, table `turns`); rejected turns
  are stored with a `[filtré: reason]` prefix — downstream consumers must
  filter them; they double as the STT/gate tuning dataset. `speaker` column
  (2026-08-18): enrolled name the gate attributed the turn to, NULL when
  unknown (assistant rows, filtered turns, `[clavier]`, fail-open paths).
  Exception: turns rejected during the privacy hold ("Olympia chut") are NOT
  stored at all — by design, do not "fix" this. Table `latency` (2026-10-28):
  one row per user→bot cycle (`latency_metrics.py` documents the columns);
  read it with `tools/latency_report.py`.
- Voice profiles: `tools/voice_profile.py [status|enroll|cancel|reset]`
  (enroll on a complete profile opens a diversity top-up).
- Tests (offline, no bot needed): `venv/bin/python tools/test_voice_guard.py`,
  `tools/test_wake_word.py` (both cover the `en` profile too),
  `tools/test_workshop_workers.py`, `tools/test_workshop_queue.py`,
  `tools/test_latency_metrics.py`,
  `tools/test_tts_tuning.py` (loads Kokoro on CPU, a few seconds).
  End-to-end with the bot running: `tools/probe_rtvi.py` (`MERLIN_PROBE_LANG=en`
  for an English session).

## Env knobs

See the docstrings of `voice_guard.py` (MERLIN_SPEAKER_*, MERLIN_FAMILY_MODE,
MERLIN_REQUIRE_WAKE, MERLIN_FOLLOWUP/QUESTION_SECS, MERLIN_STT_ENGINE,
MERLIN_PARAKEET_MODEL, MERLIN_STT_*), `bot.py`
(MERLIN_RAW_WAKE, LLM_*) and `lang_profile.py` (MERLIN_STOP_WORDS[_EN],
MERLIN_VAD_STOP_SECS[_EN], MERLIN_TTS_VOICE_EN, MERLIN_TTS_SPEED[_EN],
MERLIN_RAW_WAKE_EN), `tts_tuning.py` (MERLIN_KOKORO_THREADS,
MERLIN_TTS_CLAUSE_*, MERLIN_TTS_SENTENCE_PAUSE_MS) and `tts_text.py`
(MERLIN_TTS_NORMALIZE, MERLIN_TTS_LEXICON). Defaults are the calibrated
values from `docs/DECISIONS.md`.

A word Olympia mispronounces: add a respelling to `tts_lexicon.json`
("Sonos": "Sonosse" — plain text, not IPA; re-read on change, no restart).
What is spoken is prepared in `tts_text.py` just before phonemization; the
text in the pipeline, the transcripts and the echo filter stays the original.
