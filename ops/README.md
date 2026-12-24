# Ops — launchd (survie au reboot)

Source de vérité des agents launchd de Merlin. Les plists installés dans
`~/Library/LaunchAgents/` sont des **copies** de `ops/launchd/` — modifier ici,
puis réinstaller.

## Agents

- **`com.merlin.omlx`** — lance `/Applications/oMLX.app/Contents/MacOS/omlx-cli serve --headless`
  sur `127.0.0.1:8000` (`KeepAlive`, `ProcessType: Interactive`, cache RAM 4 Go +
  SSD paginé `~/.omlx/cache`). Précharge et épingle automatiquement
  `Qwen4-35B-A3B-oQ4e-mtp` (`is_pinned: true`, `qwen4_ple_ssd_offload: true`,
  `mtp_enabled: true`, LoRA `lm_head` multilingual-fix dans
  `~/.omlx/model_settings.json`, ~21,4 Go résidents). Redémarrage :
  `launchctl kickstart -k gui/$(id -u)/com.merlin.omlx`. Log : `/tmp/merlin-omlx.log`.
- **`com.merlin.bot`** — lance `venv/bin/python bot.py` au login, le relance
  s'il meurt (`KeepAlive`). Redémarrage :
  `launchctl kickstart -k gui/$(id -u)/com.merlin.bot`
  (remplace l'ancien kill-par-port ; un simple `kill` du process marche aussi,
  launchd le relance). Reprendre la main manuellement (dev) :
  `launchctl bootout gui/$(id -u)/com.merlin.bot`, puis `venv/bin/python bot.py`.
  stdout/stderr : `/tmp/merlin-bot.log` (les vrais logs restent `data/merlin.log`).
- **`com.merlin.monitor`** — `ops/check-ai-stack.sh` toutes les 5 min :
  oMLX :8000 (`/health`), modèle Qwen4 résident (`/api/status`), bot :7860,
  Home Assistant (si token), **workers de l'atelier** (agy + codex). Telegram
  (fallback iMessage) via `notify.py` sur transition ok↔fail uniquement. Log :
  `/tmp/merlin-monitor.log`.
  Le check workers est un vrai smoke (« Réponds OK » via les CLI, mêmes
  flags que `workshop.run_worker`, modèles de `workshop.AGY_MODELS` dans
  l'ordre) : une fois par 24 h tant que c'est ok, toutes les heures après
  un échec ; verdict persistant dans `/tmp/merlin-workers.state` (sortie
  brute du dernier CLI dans `.state.out`). Le script exporte lui-même le
  PATH (`~/.local/bin`, `/opt/homebrew/bin`), pas besoin de plist.
  Si le modèle n'est plus chargé dans `/api/status`, le monitor le **recharge**
  par un ping 1 token et ne signale un échec que si ça rate.
- `~/scripts/check-ai-stack.sh` est un wrapper vers `ops/check-ai-stack.sh`.

## (Ré)installation

```sh
cp ops/launchd/com.merlin.*.plist ~/Library/LaunchAgents/
launchctl bootout gui/$(id -u)/com.merlin.omlx 2>/dev/null
launchctl bootout gui/$(id -u)/com.merlin.bot 2>/dev/null
launchctl bootout gui/$(id -u)/com.merlin.monitor 2>/dev/null
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.merlin.omlx.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.merlin.bot.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.merlin.monitor.plist
```

## Historique

- 2026-08-18 : `com.merlin.warmup` supprimé (curl d'un router :8101 mort ;
  remplacé par `_preload_llm()` keep_alive:-1 dans bot.py). `com.merlin.monitor`
  réécrit (il surveillait Honcho/Router/Wyoming/docker — l'ancienne stack).
  `com.wyoming.whisper`/`com.wyoming.piper` laissés en place : possiblement
  utilisés par Home Assistant (protocole Wyoming) — à confirmer avant suppression.
- 2026-10-22 : `EnvironmentVariables.PATH` ajouté à `com.merlin.bot` (`~/.local/bin`, `/opt/homebrew/bin`) — sans lui l'atelier ne trouvait ni `agy` ni `codex` (casse du 26/09). Réinstaller le plist après modification.
- 2026-10-22 : smoke test des workers de l'atelier ajouté au monitor (dérive silencieuse des CLI : 16/08, 26/09). Rien à réinstaller — le script est relu à chaque run.
- 2026-12-15 : bascule LLM Ollama (`qwen3.6`) → **`oMLX` (`com.merlin.omlx` :8000, `Qwen4-35B-A3B-oQ4e-mtp` + MTP + `Multilingual-Fix-LoRA-MLX`, `is_pinned: true`)** ; `ops/check-ai-stack.sh` vérifie désormais `oMLX :8000` + `/api/status` (et recharge si absent). Ollama reste disponible en rollback via `LLM_BASE_URL=http://127.0.0.1:11434/v1`.
- 2026-12-23 : `oMLX 0.8.6rc2` → **`0.8.8`** (remplacement de `/Applications/oMLX.app`, plist inchangé). Ancienne app + sauvegardes de `settings.json` / `model_settings.json` dans `~/.omlx/rollback/` ; procédure de rollback dans `docs/DECISIONS.md` 2026-12-23.
