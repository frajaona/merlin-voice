#!/bin/bash
# Merlin stack health check — current stack: oMLX (com.merlin.omlx :8000) + bot.py :7860.
# Run every 5 min by com.merlin.monitor (ops/launchd/); on ok<->fail transition
# notifies via notify.py — Telegram puis iMessage (best-effort, silent if data/notify.json absent).
# Manual run: bash ~/scripts/check-ai-stack.sh (wrapper to this file).
REPO="/Users/fred/Developer/ai/merlin-voice"
STATE="/tmp/merlin-monitor.state"
PASS=0; FAIL=0; DETAIL=""
# PAS de ((PASS++)) : statut 1 quand PASS vaut 0, ce qui déclencherait le || fail.
ok()   { echo "ok $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL $1"; DETAIL+="$1, "; FAIL=$((FAIL+1)); }

OMLX_URL="${MERLIN_OMLX_URL:-http://127.0.0.1:8000}"
PINNED_MODEL="${LLM_MODEL:-Qwen4-35B-A3B-oQ4e-mtp}"
curl -sf --max-time 5 "$OMLX_URL/health" >/dev/null \
  && ok "oMLX :8000" || fail "oMLX :8000"
# Le modèle doit rester résident en mémoire (is_pinned:true dans
# ~/.omlx/model_settings.json) : un /api/status sans le modèle = rechargement
# de ~5 s au premier tour. Auto-réparation par ping 1 token si absent.
pinned() { curl -sf --max-time 5 "$OMLX_URL/api/status" | grep -q "\"$PINNED_MODEL\""; }
if pinned; then
  ok "LLM épinglé ($PINNED_MODEL)"
elif curl -sf --max-time 120 "$OMLX_URL/v1/chat/completions" \
       -H "Content-Type: application/json" \
       -d "{\"model\":\"$PINNED_MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"ok\"}],\"max_tokens\":1,\"reasoning_effort\":\"none\"}" >/dev/null && pinned; then
  echo "$(date '+%F %T') LLM absent de /api/status -> rechargé"
  ok "LLM rechargé ($PINNED_MODEL)"
else
  fail "LLM épinglé ($PINNED_MODEL)"
fi
curl -skf --max-time 5 https://localhost:7860/ >/dev/null \
  && ok "Bot :7860" || fail "Bot :7860"
# Home Assistant (plan de contrôle Sonos — docs/SONOS.md). Vérifié seulement
# si le token existe : avant ça, HA ne fait pas partie du stack surveillé.
HA_TOKEN_FILE="$REPO/data/ha-token"
if [[ -f "$HA_TOKEN_FILE" ]]; then
  HA_URL="${MERLIN_HA_URL:-$(cat "$REPO/data/ha-url" 2>/dev/null)}"
  curl -sf --max-time 5 -H "Authorization: Bearer $(cat "$HA_TOKEN_FILE")" \
    "${HA_URL:-http://homeassistant.local:8123}/api/" >/dev/null \
    && ok "Home Assistant" || fail "Home Assistant"
fi

# Workers de l'atelier (agy puis codex, workshop.py). Leurs CLI dérivent en
# silence : `codex exec --full-auto` supprimé (16/08), agy/codex hors du PATH
# launchd et `gemini-3.1-pro-high` disparu du catalogue agy (26/09 → 22/10,
# atelier mort un mois sans alerte). Même PATH que com.merlin.bot : launchd ne
# donne que le PATH système. Smoke réel (appels cloud, ~30 s) : une fois par
# 24 h tant que c'est ok, toutes les heures après un échec ; entre deux, le
# dernier verdict persiste dans WORKERS_STATE pour ne pas faire battre l'alerte.
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
WORKERS_STATE="${MERLIN_WORKERS_STATE:-/tmp/merlin-workers.state}"   # "ok" | "fail <détail>", mtime = dernier smoke
with_timeout() { perl -e 'alarm shift; exec @ARGV' "$@"; }           # pas de coreutils timeout sur macOS
workers_due() {
  [[ -f "$WORKERS_STATE" ]] || return 0
  if [[ "$(head -c 2 "$WORKERS_STATE")" == ok ]]; then
    [[ -n "$(find "$WORKERS_STATE" -mmin +1440 2>/dev/null)" ]]
  else
    [[ -n "$(find "$WORKERS_STATE" -mmin +60 2>/dev/null)" ]]
  fi
}
# On appelle les CLI exactement comme workshop.run_worker (même modèle, mêmes
# flags), pas `agy models` : son catalogue change d'un appel à l'autre (liste
# vide ou modèles « argon » apparus/disparus en quelques secondes le 22/10) et
# un modèle inconnu fait de toute façon sortir `agy -p` en rc=1 en ~5 s.
OUT="${WORKERS_STATE}.out"   # sortie brute du dernier CLI appelé (diagnostic)
first_line() { grep -m1 -v '^[[:space:]]*$' "$OUT" 2>/dev/null | cut -c1-100; }
smoke_workers() {
  local models model detail="" agy_ok="" rejected=""
  models=$(cd "$REPO" && venv/bin/python -c "import workshop; print(' '.join(workshop.AGY_MODELS))" 2>/dev/null)
  if [[ -z "$models" ]]; then detail+="AGY_MODELS illisible, "
  elif ! command -v agy >/dev/null; then detail+="agy introuvable (PATH), "
  else
    # Même logique que workshop.run_worker : un modèle refusé par le catalogue
    # (« invalid model selection » / 404) → le suivant ; tout autre échec = KO.
    for model in $models; do
      if (cd "$REPO" && with_timeout 180 agy -p "Réponds uniquement OK." --model "$model" \
            --print-timeout 120s >"$OUT" 2>&1); then agy_ok="$model"; break
      elif grep -q -E "invalid model selection|NOT_FOUND \(code 404\)" "$OUT"; then rejected+="$model "
      else detail+="agy ($model) : $(first_line), "; break
      fi
    done
    [[ -n "$agy_ok" || -n "$detail" ]] || detail+="agy : aucun modèle accepté (${rejected% }), "
    [[ -n "$rejected" && -n "$agy_ok" ]] && echo "$(date '+%F %T') agy : ${rejected% } refusé(s) par le catalogue, $agy_ok répond"
  fi
  if ! command -v codex >/dev/null; then detail+="codex introuvable (PATH), "
  elif ! (cd "$REPO" && with_timeout 180 codex exec --sandbox read-only "Réponds uniquement OK." \
            >"$OUT" 2>&1); then detail+="codex : $(first_line), "
  fi
  if [[ -z "$detail" ]]; then echo ok > "$WORKERS_STATE"
  else echo "fail ${detail%, }" > "$WORKERS_STATE"; fi
  echo "$(date '+%F %T') smoke workers -> $(cat "$WORKERS_STATE")"
}
workers_due && smoke_workers
if [[ "$(head -c 2 "$WORKERS_STATE" 2>/dev/null)" == ok ]]; then ok "Workers atelier (agy, codex)"
else fail "atelier : $(cut -c6- "$WORKERS_STATE" 2>/dev/null)"; fi

# Google Workspace CLI (`gog` — utilisé par OpenClaw / olympia-radar).
# Vérifié seulement si `gog` et ses credentials existent. En mode Testing GCP,
# le refresh token expire après 7 jours : on alerte dès MERLIN_GOG_MAX_AGE_HOURS
# (défaut 144 h = 6 j, soit ~24 h avant coupure ; 0 pour désactiver l'alerte d'âge)
# ou immédiatement si `valid != true`. Cache 60 min tant que ok, 15 min si KO.
GOG_CREDS="$HOME/Library/Application Support/gogcli/credentials.json"
if command -v gog >/dev/null && [[ -f "$GOG_CREDS" ]]; then
  GOG_STATE="${MERLIN_GOG_STATE:-/tmp/merlin-gog.state}"
  GOG_MAX_AGE_HOURS="${MERLIN_GOG_MAX_AGE_HOURS:-144}"
  gog_due() {
    [[ -f "$GOG_STATE" ]] || return 0
    if [[ "$(head -c 2 "$GOG_STATE")" == ok ]]; then
      [[ -n "$(find "$GOG_STATE" -mmin +60 2>/dev/null)" ]]
    else
      [[ -n "$(find "$GOG_STATE" -mmin +15 2>/dev/null)" ]]
    fi
  }
  check_gog() {
    local raw verdict
    raw=$(with_timeout 20 gog auth list --check --json --no-input 2>&1) || true
    verdict=$(GOG_RAW="$raw" GOG_MAX_AGE_HOURS="$GOG_MAX_AGE_HOURS" "$REPO/venv/bin/python" - <<'PY'
import datetime, json, os, sys
raw = os.environ.get("GOG_RAW", "")
max_age_h = float(os.environ.get("GOG_MAX_AGE_HOURS", "144"))
try:
    data = json.loads(raw)
except Exception:
    first = next((l.strip() for l in raw.splitlines() if l.strip()), "sortie illisible")
    print(f"fail gog auth list invalide ({first[:80]})")
    sys.exit(0)
accounts = data.get("accounts") or []
if not accounts:
    print("fail aucun compte gog autorisé")
    sys.exit(0)
now = datetime.datetime.now(datetime.timezone.utc)
issues = []
for acc in accounts:
    email = acc.get("email") or "?"
    if not acc.get("valid"):
        issues.append(f"{email} expiré/invalide")
        continue
    if max_age_h > 0 and acc.get("created_at"):
        try:
            created = datetime.datetime.fromisoformat(acc["created_at"].replace("Z", "+00:00"))
            age_h = (now - created).total_seconds() / 3600.0
            if age_h >= max_age_h:
                rem_h = max(0.0, 168.0 - age_h)
                issues.append(f"{email} expire dans ~{rem_h:.0f}h (relancer gog auth add)")
        except Exception:
            pass
if issues:
    print("fail " + "; ".join(issues))
else:
    emails = ", ".join(a.get("email", "?") for a in accounts)
    print(f"ok {emails}")
PY
    )
    echo "${verdict:-fail vérification gog échouée}" > "$GOG_STATE"
  }
  gog_due && check_gog
  if [[ "$(head -c 2 "$GOG_STATE" 2>/dev/null)" == ok ]]; then
    ok "gog OAuth ($(cut -c4- "$GOG_STATE" 2>/dev/null))"
  else
    fail "gog OAuth : $(cut -c6- "$GOG_STATE" 2>/dev/null)"
  fi
fi

echo ""
echo "Result: $PASS ok, $FAIL failed"

# Notification uniquement sur transition d'état (jamais toutes les 5 min).
NOW=$([[ $FAIL -eq 0 ]] && echo ok || echo fail)
PREV=$(cat "$STATE" 2>/dev/null || echo ok)
echo "$NOW" > "$STATE"
if [[ "$NOW" != "$PREV" ]]; then
  if [[ "$NOW" == fail ]]; then MSG="⚠️ Merlin en panne : ${DETAIL%, }"
  else MSG="✅ Merlin rétabli ($PASS ok)"; fi
  (cd "$REPO" && venv/bin/python -c "import notify,sys; notify.send(sys.argv[1])" "$MSG") \
    >/dev/null 2>&1
fi
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
