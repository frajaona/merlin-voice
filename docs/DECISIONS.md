# Journal des décisions

Chaque décision clé, avec sa justification et les données mesurées derrière.
Ne pas modifier une valeur calibrée sans nouvelles données — les logs et
`data/transcripts.db` sont la source pour re-calibrer.

## 2026-08-12/13 — Bring-up (décisions d'architecture initiales)

- **Ollama direct dans le chemin chaud, pas Hermes.** Mesuré : Hermes ~1,7 s
  TTFT contre ~0,25 s en direct. Hermes (localhost:8642, OpenAI-compat, clé
  requise) reste joignable via `LLM_BASE_URL` ; rôle futur = worker de fond
  (`delegate()`), jamais le chemin chaud.
- **`reasoning_effort: "none"` obligatoire.** Le mode thinking de Qwen3 est
  actif par défaut et brûle 15–50 s de tokens avant le premier mot parlé.
  `think:false` et `/no_think` sont IGNORÉS par l'endpoint OpenAI d'Ollama —
  seul `reasoning_effort` marche. Avec ça, le 35B-A3B (MoE, ~3,3 B actifs)
  répond aussi vite que le 9B → un seul modèle, pas de routage à deux étages.
- **Routage par auto-score de confiance : rejeté.** Signal non calibré, et
  l'enveloppe JSON requise casse le streaming TTS. L'escalade se fait par
  appel d'outil (web_search, futur delegate/home_assistant).
- **Bugs Pipecat/WebRTC du bring-up** (tous corrigés, sondes dans `tools/`) :
  `muted="false"` (attribut booléen HTML = muet quoi qu'il arrive) ; pacing en
  rafale après un stall de l'event loop (monkeypatch re-ancrage de
  `RawAudioTrack`) ; auto-interruption par écho (barge-in exige ≥3 mots
  transcrits + filtre des mots récents du TTS) ; keep-alive : Pipecat coupe
  l'audio sortant en silence si >3 s sans message datachannel — le client
  ping à 1 s (`static/index.html`). Les deux derniers méritent des issues
  upstream (non déposées).
- **web_search** via `ddgs` (DuckDuckGo, sans clé API, region fr-fr) ;
  « Je regarde ça » pendant la recherche en thread.
- **Revue d'architecture complète du 13/08** (artifact « The Merlin Review »,
  lien dans la mémoire assistant / historique claude.ai) : verdicts intégrés
  ici et dans `ROADMAP.md` ; le P0 (prompt promettant domotique et mémoire
  inexistantes → actions hallucinées) est corrigé, le prompt interdit
  désormais d'annoncer une action sans outil.

## 2026-08-13 — Garde vocale

- **VAD confidence 0.3 → 0.6** (`bot.py`). 0.3 laissait passer souffles et
  bruits vers Whisper, qui hallucinait des tours entiers (« Merci. »,
  « Sous-titrage ST' 501 »). Mesuré : Whisper transcrit du bruit gaussien pur
  en « Merci. » avec no_speech_prob=0.00 — les filtres de probabilité ne
  peuvent PAS l'attraper ; il faut empêcher le bruit d'atteindre Whisper.
  Plancher RMS 0.0035 en seconde ligne.
- **Whisper turbo Q4 → fp16**. Mesuré : même latence (~0,1 s par énoncé sur
  M-series), meilleure précision. Le passage à fp16 est gratuit.
- **Décodage Whisper** : `condition_on_previous_text=False` (boucles),
  `initial_prompt` avec vocabulaire du domaine (+ `data/stt_vocab.txt`),
  filtre par segment (no_speech > 0.55, avg_logprob < −1.1), liste noire des
  hallucinations françaises connues, détection de boucles de répétition.
- **Empreinte locuteur : CAM++ VoxCeleb via sherpa-onnx** (~10 ms/énoncé,
  ONNX, pas de torch au runtime). Embeddings cosinus, profil = moyenne.
- **Seuil locuteur 0.60** (`MERLIN_SPEAKER_THRESHOLD`). Calibré sur données
  réelles du 13/08 : Fred 0.72–0.89 contre son profil ; sa femme sur le même
  téléphone 0.08–0.54. Le seuil initial 0.45 a laissé passer une question à
  0.54. 0.60 coupe la marge en deux.
- **ADAPT_SIM 0.75** (auto-enrichissement du profil). À 0.55, une session
  mixte a contaminé le profil avec 7 embeddings potentiellement de la femme
  (profil restauré en tronquant aux 9 premiers). L'adaptation doit rester
  nettement au-dessus du seuil d'acceptation.
- **Énoncés courts** : `VERIFY_MIN_SECS=1.0` ET `VERIFY_MIN_WORDS=3`. La durée
  seule ne suffit pas : le segment inclut ~1 s de tampon VAD, un « Non. » réel
  mesurait 1,9 s et scorait 0.08 contre le propre profil du locuteur. Les
  énoncés courts passent sans vérification (les confirmations oui/non doivent
  marcher) — la fenêtre d'attention les couvre.

## 2026-08-13 — Attention et activateur

- **Mot d'éveil « Merlin » requis pour ouvrir un échange** ; fenêtre de suivi
  12 s après la réponse (30 s si le bot a posé une question). Motivé par les
  transcriptions réelles : conversations parallèles répondues par le bot.
- **Profils par personne** (`data/voices/<nom>.npz`), inscription passive en
  8 énoncés, top-up de diversité sur profil complet (`enroll` sur un profil
  complet vise count+8). Garde anti-contamination : pas d'inscription si
  sim < 0.30 contre le profil partiel (dès 2 embeddings).
- **Liaison à l'activateur** : la voix qui éveille possède l'échange ; les
  autres voix (même inscrites) sont rejetées jusqu'à un nouveau « Merlin… ».
  Ancre = embeddings de l'échange en cours (même micro/pièce, plus fiable que
  le profil stocké) ; continuation acceptée si profil OU ancre ≥ seuil.
- **Préférence utilisateur (ferme)** : rater un passage de micro vaut mieux
  qu'un passage erroné. Pas de re-liaison indulgente sur énoncé court : la
  barre 0.35 (SHORT_WAKE_SIM) ne vaut que pour OUVRIR un échange, jamais pour
  voler le micro. Récupération : répéter avec une phrase complète.
- **Adaptation confirmée par l'ancre** (14/08) : ancre ≥ 0.80 et profil ≥ 0.45
  → enrichit le profil. C'est ainsi que le profil apprend la voix lointaine et
  douce (un vrai énoncé « marées » à 4 s a scoré 0.37 → rejeté à tort, cause :
  profil mono-session).

## 2026-08-14 — Moteur d'éveil audio brut

- **Impasse : modèles KWS anglais** (zipformer gigaspeech 3.3M). Mesuré : ils
  entendent « Merlin » prononcé à la française comme une soupe de tokens
  différente à chaque fois (MELA/SELEN/MITTLEN/MALLA) — aucun motif stable.
  Ne pas réessayer sans modèle entraîné sur du français.
- **Solution : ASR streaming français** (sherpa-onnx zipformer CommonVoice,
  int8, ~130 Mo, ~30× temps réel sur un cœur) décode tout l'audio micro sur
  un thread dédié ; regex floue `m[ae]{1,2}rl[iy]` sur le texte sans espaces.
  Décodages réels observés : MERLIN, SALUMEERLIN (« Salut Merlin » collé),
  MERLINGUE (« Merlin ? »), variantes en a. merlan/merlot/merle continuent
  par a/o/e après le l → silencieux. « Berlin » : pas de m → silencieux.
- **Dernier mot d'un partiel jugé seulement à l'endpoint** : un « MERL » coupé
  peut encore devenir « merlan » (faux éveil mesuré avant cette règle).
- **« Merlin ? » nu délégué au canal Whisper** : le décodage streaming en est
  instable (SMERLAND…) ; Whisper le transcrit bien. Les deux canaux sont en OU.
- Un faux éveil est peu coûteux : il n'ouvre que la fenêtre — la voix doit
  encore correspondre à un profil inscrit pour être répondue.

## 2026-08-14 — Bench NVFP4 (moteur MLX) vs q4_K_M, et température

Contexte : le blog Ollama (06/26) annonce le moteur MLX + quant NVFP4
(« moitié de la perte de qualité du q4_K_M, ~20 % plus rapide, snapshots
multi-tours »). Testé `qwen3.6:35b-a3b-nvfp4` (24 Go, comme q4_K_M) en
simulant le chemin chaud exact (streaming, `reasoning_effort:"none"`,
prompt Merlin, outil web_search). Scripts : jobs Claude `bench_nvfp4.py`,
`bench_toolrepeat.py`, `bench_temp.py`.

- **Latence : nvfp4 gagne nettement.** TTFT médian 0,09 s contre 0,33 s
  (q4_K_M), décodage équivalent (~100–105 tok/s). Le gain vient du moteur
  MLX et de ses snapshots.
- **Découverte principale — la température, pas le quant.** bot.py ne
  fixait aucune température → défaut de la fiche modèle = 1.0. À temp 1,
  les DEUX quants sautent web_search ~40 % du temps sur les questions
  d'actualité (« Je n'ai pas accès aux résultats… » sans chercher — le
  comportement interdit par le prompt). À **température 0,2** : q4_K_M
  14/15 appels corrects, 0 appel parasite sur les pièges.
- **Régression tool-call de nvfp4 mise à nue par la basse température** :
  9/15, dont un échec déterministe 0/5 (« Qui a gagné le match de foot
  hier soir ? » → refus systématique sans outil ; q4_K_M : 4/5). Le quant
  change le comportement, pas seulement la « qualité ».
- **Décision : rester sur q4_K_M** — 0,24 s de TTFT gagnés sont
  imperceptibles dans ~1,5 s de latence bout-en-bout, une régression
  d'outil ne l'est pas (préférence ferme : ne pas agir à tort). Fixer la
  température basse dans bot.py est LE vrai gain de fiabilité. nvfp4
  reste sur disque ; re-tester à la prochaine release Ollama et dans le
  harnais A/B français (ton à basse température à vérifier à l'oreille).

## 2026-08-15 — Bench des challengers LLM

Protocole identique au bench NVFP4 (chemin chaud simulé, temp 0,2, prompt
Merlin, 6 questions de latence + 18 cas web_search). TTFT médian / décodage /
score outils :

- **qwen3.6:35b-a3b-q4_K_M (titulaire)** : 0,30 s / 110 tok/s / **18/18** —
  confirme qu'à temp 0,2 le tool-calling est fiable à 100 % sur ce jeu.
- **mistral-small3.2** : 0,27 s / 36 tok/s / **18/18** — seul challenger
  qualifié. Français naturel et concis, tutoiement stable. Les 36 tok/s du
  dense dépassent largement la vitesse de parole du TTS (~3 mots/s) : pas un
  problème en voix.
- **nemotron-3.5-lightning** : 0,29 s / 112 tok/s / 16/18 — **éliminé du
  chemin chaud pour cause** : INVENTE la météo de demain au lieu de chercher
  (2/2, « ensoleillé avec des températures… » fabriqué), vouvoie dès le
  premier tour, ignore la règle des deux phrases. À reconsidérer comme worker
  de fond (contexte 1M, décodage rapide, taillé agent).
- **muse-glimmer** : TTFT 2,4–5,0 s / 27 tok/s / 16/18 — **éliminé pour la
  voix** (latence, probablement l'encodeur multimodal). Français correct, ses
  « échecs » outils étaient des demandes de précision raisonnables. Piste
  future : caméra / tâches de fond multimodales.
- **gemma4:26b** : **éliminé** — le thinking n'est pas désactivable via
  l'endpoint OpenAI d'Ollama (`reasoning_effort` rejeté) → 300–600 chunks de
  raisonnement par réponse, TTFT 5,7–9,7 s ; outils 10/18 (oublie
  `type:"news"`, demande la ville au lieu de chercher).

**Décision : finale qwen vs mistral-small3.2, à trancher à l'oreille** (A/B
en usage réel, swap `LLM_MODEL=mistral-small3.2` — vérifier au passage son
comportement en contexte long, 32 K seulement sur le tag de base). Les
réponses françaises complètes des cinq modèles sont dans l'artifact de
session et le tmp du job Claude (`challenger_report.md`).

## 2026-08-15 — Seconde vague : variantes MLX et nouveaux tags

Même protocole. Questions posées : MLX sauve-t-il muse-glimmer ? qwen3.8:27b
(nouvelle génération, dense+vision) ? gemma4:12b plus raisonnable que le 26b ?

- **muse-glimmer:30b-nvfp4-dflash** (sa variante la plus rapide possible) :
  TTFT médian 2,29 s contre 2,94 s en GGUF. Même le meilleur cas reste ~8×
  trop lent pour la voix → **élimination définitive**, inutile de tester les
  variantes intermédiaires.
- **qwen3.8:27b** : GGUF 0,95 s / 23 tok/s / 14/18 ; **MLX 0,51 s / 23 tok/s
  / 16/18**. `reasoning_effort` fonctionne (même famille). Dominé par les
  deux finalistes sur tous les axes ; interroge (« quelle ville ? », « quel
  match ? ») au lieu de chercher. Notable : le quant MLX n'a PAS régressé en
  outils ici — la leçon nvfp4 du 14/08 est propre au couple modèle/quant,
  pas au moteur MLX.
- **gemma4:12b-mlx** : surprise, `reasoning_effort:"none"` est ACCEPTÉ sur ce
  build (contrairement au 26b) → TTFT 0,23 s, 45 tok/s, zéro fuite de
  raisonnement — le plus rapide des challengers. Mais **outils 10/18**, même
  pattern que le 26b (oublie `type:"news"`, demande la ville/le match au
  lieu de chercher). Rapide mais indiscipliné : éliminé.
- **La finale reste qwen3.6:35b-a3b vs mistral-small3.2.** À surveiller : un
  éventuel MoE de la génération qwen3.8 (seul le 27b dense existe à ce jour).

## 2026-08-15 — Verdict A/B en production : qwen confirmé, mistral recalé

- **Mesuré sur usage réel** (log, LLM → première phrase TTS) : qwen médiane
  0,49 s sur 51 tours ; mistral-small3.2 médiane 1,54 s, p90 1,94 s sur 18
  tours, et ça croît avec le contexte (1,3 s à 5,5 k chars d'historique,
  2,0 s à 12 k). Ressenti utilisateur confirmé après quelques minutes.
- **Cause structurelle, pas réglable** : prefill dense 24B payé sur TOUT le
  contexte à chaque tour + décodage 3× plus lent jusqu'à la fin de la
  première phrase. Le bench mono-tour à contexte court (TTFT 0,27 s) ne
  pouvait pas le voir. **Leçon de protocole : tout futur bench LLM vocal
  doit inclure un tour à contexte long (~10 k chars).** Le MoE à 3,3 B
  actifs est structurellement le bon profil pour ce chemin chaud.
- **Éviction Ollama corrigée** : les p90 6–7 s de qwen étaient tous des
  premiers tours de session (rechargement après ~5 min d'idle). Fix :
  `_preload_llm()` au démarrage du bot épingle le modèle en mémoire
  (`keep_alive:-1` via l'endpoint NATIF `/api/generate` — l'endpoint
  OpenAI-compat traduit mal -1 en TTL 2 h ; vérifié).
- **Ménage disque** (~94 Go) : supprimés mistral-small3.2, gemma4:26b,
  gemma4:12b-mlx, qwen3.8:27b et 27b-mlx, muse-glimmer GGUF. Gardés, rôle
  documenté : qwen3.6-nvfp4 (retest prochaine release Ollama), nemotron
  (candidat worker delegate), muse-glimmer:30b-nvfp4-dflash (piste caméra).

## 2026-08-15 — KV cache 32 K, historique borné, dépendances épinglées

- **KV cache : 262 144 → 32 768 tokens** via un tag dérivé
  `qwen3.6:35b-a3b-q4_K_M-ctx32k` (Modelfile `PARAMETER num_ctx 32768`,
  mêmes blobs, zéro disque en plus). Mesuré (`tools/bench_longctx.py`,
  protocole avec tour long ~10 k chars) : TTFT identique au tag de base
  (médian 0,18 s court, 0,18–0,19 s long, prefill froid ~1,3 s dans les
  deux cas), résident **28 → 23 Go (−5 Go)**. Le paramètre du Modelfile
  gagne sur le défaut de l'app Ollama — vérifié via `ollama ps`
  (CONTEXT 32768). Pourquoi un tag dérivé et pas une option par requête :
  l'endpoint OpenAI-compat ne transmet pas `num_ctx`, et un num_ctx
  divergent entre requêtes ferait recharger le modèle.
- **Piège de bench découvert au passage** : sans `reasoning_effort:"none"`
  le TTFT « mesuré » est de 7–17 s (le modèle pense en silence). Tout bench
  doit envoyer les mêmes réglages que bot.py (temp 0,2, reasoning none) —
  `tools/bench_longctx.py` le fait maintenant et remplace le protocole de
  `bench_ttft.py` pour les comparaisons futures.
- **Historique de session borné** (`HistoryTrimmer` dans bot.py) : le
  contexte envoyé au LLM est coupé à système + `MERLIN_MAX_HISTORY_MSGS`
  (défaut 40 ≈ 20 tours). La coupe tombe toujours sur un message user pour
  ne jamais orphaner un résultat d'outil (400 API sinon). La conversation
  complète reste dans transcripts.db — on ne borne que ce que le modèle
  relit à chaque tour. 40 messages ≪ 32 K tokens : les deux plafonds sont
  cohérents.
- **requirements.txt épinglé** aux versions du venv (pipecat-ai 1.3.0 en
  tête) : bot.py monkeypatche des internals Pipecat, un `pip install -U`
  aveugle pouvait casser la voix en silence. Procédure de montée de version
  dans le commentaire du fichier.

## 2026-08-16 — Canal texte : iMessage sortant uniquement (WhatsApp écarté)

Besoin : être prévenu hors de portée du micro (cycle de vie de l'atelier de
skills), et à terme approuver à distance.

- **iMessage retenu pour le sortant** (`notify.py`) : envoi 100 % local via
  AppleScript (`osascript`, texte passé en argv du handler `on run` — aucun
  échappement), la famille l'utilise déjà, zéro dépendance. Best-effort par
  contrat : retourne "sent"/"disabled"/"failed", ne lève jamais, timeout 15 s
  — une notification ne doit jamais casser un build de l'atelier.
- **Destinataire dans `data/notify.json`** (git-ignoré : le numéro ne part
  jamais dans un commit), override env `MERLIN_NOTIFY_IMESSAGE`. Fichier
  plutôt qu'env seul : l'atelier tourne aussi via cron/spawn où l'env du
  shell n'existe pas. Non configuré = canal coupé, silencieux.
- **Piège macOS** : le premier envoi déclenche la demande d'autorisation
  Automation (contrôler « Messages ») pour le binaire APPELANT — à accorder
  une fois par contexte (Terminal, process du bot). Test :
  `venv/bin/python notify.py "coucou"`.
- **Contexte du bot validé (16/08)** : bot.py tourne orphelin sous launchd
  (ppid 1, binaire Python.framework) — identité TCC distincte du terminal.
  Test dans un contexte identique (python du venv orphelin launchd →
  `notify.py`) : « sent ». La chaîne réelle bot → workshop → notify →
  osascript a la même ascendance ; les notifications de l'atelier passeront
  depuis le bot tel qu'il est lancé aujourd'hui.
- **Piège écran verrouillé (vécu 16/08)** : écran verrouillé, la boîte de
  consentement Automation ne peut pas s'afficher et l'Apple Event pend
  jusqu'au timeout (-1712) — même un simple `get accounts` pend. Symptôme :
  `notify.py` renvoie "failed" alors que tout est bien configuré. Diagnostic :
  `ioreg -n Root -d1 -a | grep CGSSessionScreenIsLocked` (présent = verrouillé).
  Une fois l'autorisation accordée (validé 16/08, envoi OK), les envois
  suivants passent ; seule la PREMIÈRE demande d'un nouveau binaire exige un
  écran déverrouillé. Le timeout 15 s de notify.py borne le coût du cas
  verrouillé-sans-autorisation.
- **WhatsApp écarté** : l'API officielle (Cloud API) exige un compte Meta
  Business, un numéro dédié et un webhook public — contraire au local-first ;
  les ponts non officiels (Baileys, whatsapp-web.js) violent les ToS et font
  bannir le compte. Ne pas re-explorer sans changement chez Meta.
- **Entrant (approbation par réponse) différé, volontairement** : lire
  `~/Library/Messages/chat.db` demande Full Disk Access et le schéma bouge
  avec macOS ; surtout, approuver = promouvoir du code généré par IA en
  plugin vif — cohérent avec « préférer ne pas agir », l'approbation reste
  vocale/CLI tant que l'usage réel ne prouve pas le besoin. Si on le fait :
  vérifier le handle expéditeur ET exiger le slug dans la réponse (jamais un
  « oui » nu). Alternative robuste documentée : bot Telegram (long-polling,
  pas de port ouvert, boutons inline, allowlist chat-id) — au prix d'un
  serveur tiers.

## 2026-08-16 — Atelier : fallback codex réparé (dérive de CLI)

- **Casse constatée en production** (build « jouer de la musique dans le
  salon ») : `codex exec --full-auto` n'existe plus — codex-cli 0.147.0 a
  supprimé le flag sur `exec`. Le fallback échouait donc instantanément après
  chaque échec d'agy. Correction dans `run_worker` :
  `codex exec --sandbox workspace-write <prompt>` (exec est non interactif ;
  workspace-write suffit pour écrire les candidats et lancer le smoke test).
  Vérifié en vrai : `run_worker('codex', …)` → rc=0 en ~4 s, dépôt intact.
- **agy hors de cause** : modèle `gemini-3.1-pro-high` toujours listé, flags
  inchangés (1.1.13), réponse en 8 s sur prompt trivial. Le timeout de 900 s
  du 16/08 était transitoire (session de build bloquée côté serveur,
  probablement) — pas de correctif, le timeout + fallback est exactement le
  mécanisme prévu pour ce cas.
- **Leçon** : les CLI des workers dérivent silencieusement (mise à jour
  homebrew/npm) et l'atelier ne s'en aperçoit qu'au prochain build. Si ça se
  reproduit, envisager un smoke test des workers (prompt « OK ») en tête de
  `process_one`, ou après chaque upgrade des CLI.

## 2026-08-17 — Dashboard : vanilla sans build (Voice UI Kit écarté), token partagé

- **Contexte** : item roadmap « Dashboard web (Pipecat Voice UI Kit) » +
  prérequis auth de `/api/offer`. Fred a tranché : **vanilla maintenant**,
  une app plus riche vivra **à côté** à mi-terme.
- **Client : vanilla JS sans build, pas le Voice UI Kit React.** Raisons :
  (1) les quatre panneaux voulus (gate, transcript attribué, atelier, cartes
  d'outils) sont des composants custom dans les deux cas — le kit n'apporte
  que le bouton connect et un visualiseur ; (2) le protocole RTVI côté client
  est un `switch` sur du JSON du data channel (vérifié contre
  `pipecat/processors/frameworks/rtvi/` 1.3.0, protocole 1.4.0) ; (3) zéro
  toolchain Node dans un dépôt jusque-là sans build ; (4) pas de dérive de
  version entre `@pipecat-ai/client-js` et pipecat épinglé 1.3.0. **Le choix
  ne ferme rien** : le contrat (token Bearer, REST `/api/workshop*`, messages
  RTVI) est le même pour une future app avec build.
- **Auth : token partagé** (`MERLIN_TOKEN` ou `data/auth-token` auto-généré
  chmod 600, comparaison `secrets.compare_digest`), en header
  `Authorization: Bearer` uniquement — jamais en query string (les URLs
  finissent dans les logs d'accès). La page statique reste publique ; le
  token ne protège que les actions (offer = GPU, approve = activation de code
  généré). Tailscale écarté comme *mécanisme* d'auth (dépendance infra,
  exclut un invité du LAN) mais compatible par-dessus.
- **Câblage serveur** : RTVI activé sur `PipelineWorker` (l'ex
  `enable_rtvi=False` datait d'avant le besoin) ; `function_call_report_level`
  FULL (args + résultats des outils sur le data channel : LAN + token, outils
  domestiques). Décisions du gate : `VoiceGate` pousse un
  `RTVIServerMessageFrame` (`{event: "gate-decision", accepted, reason,
  speaker, text, ts}`) que l'observer RTVI convertit en `server-message` —
  aucun couplage bot.py↔gate, no-op si RTVI éteint. Le keep-alive `ping` brut
  du client est court-circuité par la couche connexion SmallWebRTC avant le
  parseur RTVI (vérifié dans le source) — il reste tel quel.
- **Approbation dashboard** : `POST /api/workshop/approve` exige la même
  preuve que la voix/CLI (entrée `skill-ready.jsonl`, donc gates AST + smoke
  test passés) + slug validé `^[a-z0-9_]{1,40}$`. Confirmation à deux taps
  côté client (pas de `confirm()` bloquant).
- **Vérifié bout-en-bout** avec `tools/probe_rtvi.py` (client WebRTC headless
  aiortc, voix de synthèse macOS `say`) : handshake client-ready→bot-ready,
  transcription Whisper parfaite, gate-decision reçu sur le data channel
  (« voix inconnue (sim=0.14) » — rejet attendu d'une voix non inscrite).
  Tests offline : `tools/test_dashboard_api.py`. Non vérifié : rendu visuel
  (écran verrouillé pendant la session) — à contrôler à la première ouverture.
- **Setup d'un appareil** : ouvrir `https://<host>:7860/#token=<token>` une
  fois (stocké en localStorage, retiré de l'URL). Token : `cat data/auth-token`.

## 2026-08-17 — Chat texte : send-text RTVI, gate contourné à dessein, log LLM-side

- **Mécanisme** : le RTVIProcessor de pipecat 1.3.0 gère nativement
  `send-text` → `LLMMessagesAppendFrame` (+ `LLMConfigureOutputFrame` si
  `audio_response=false`) — aucun code serveur pour l'envoi. Même session,
  même contexte, mêmes outils que la voix ; nécessite une connexion WebRTC
  active (pas de canal REST séparé : ça forkerait l'état de conversation).
- **Le clavier contourne le VoiceGate, et c'est voulu** : le gate protège le
  micro (canal ouvert à quiconque est dans la pièce) ; la saisie exige le
  token Bearer, l'expéditeur est donc déjà authentifié. Pas de mot d'éveil,
  pas de vérif locuteur sur le texte tapé.
- **Réponse silencieuse** : `audio_response=false` marque les TextFrames du
  LLM `skip_tts` — le TTS les saute mais elles continuent de descendre le
  pipeline (vérifié dans llm_service/tts_service). Conséquences exploitées :
  (1) le client rend les réponses depuis `bot-llm-text` (streaming token par
  token, remplace `bot-tts-text` — un seul chemin de rendu voix/texte) ;
  (2) le log des réponses a été déplacé du wrapper `run_tts` vers
  `AssistantResponseLogger` (processor après le llm) — sinon les réponses
  silencieuses n'étaient jamais journalisées. `run_tts` ne garde que
  recent_tts_words/last_bot (écho + détection de question, purement oraux).
- **Journal** : tours tapés préfixés `[clavier]` dans transcripts.db (à
  filtrer du jeu de tuning STT, comme `[filtré: …]`). Le texte assistant
  loggé est désormais la réponse LLM complète (une ligne par run LLM), plus
  du par-phrase synthétisé ; un barge-in peut toujours couper la lecture
  après le log.
- **Vérifié** : `tools/probe_rtvi.py "Réponds juste avec le mot bonjour."` →
  réponse `bonjour` en bot-llm-text, aucun bot-tts-started, et les deux
  lignes attendues dans transcripts.db (`[clavier] …` + `assistant`).

### Correctif du 17/08 : send-text abandonné (bug upstream sur les tours à outils)

- **Bug constaté par Fred en prod** : 1er message tapé silencieux OK, le 2e
  parlait — le 2e était une question météo, donc un tour à outil = **deux
  runs LLM**. Le `send-text` natif pousse configure(skip)→append→configure
  (restore) : le restore tombe entre le run 1 (tool call) et le run 2 (la
  vraie réponse), qui repart donc en TTS. Défaut de conception upstream —
  ajouté à la liste des issues Pipecat à déposer (ROADMAP Ops).
- **Correctif** : le client envoie un `client-message` custom
  `{t:"chat", d:{text, speak}}` ; bot.py (handler `on_client_message`) pousse
  interrupt + `LLMConfigureOutputFrame(skip_tts)` **sans restore** (mode
  collant) + append. Le retour au parlé est fait par le prochain tour vocal
  accepté : VoiceGate pousse `LLMConfigureOutputFrame(skip_tts=False)`
  (une question orale a toujours une réponse orale).
- **Deuxième fuite trouvée dans la foulée** : les plugins poussent des
  `TTSSpeakFrame` (« Je regarde ça. ») qui contournent le marquage skip_tts
  du LLM — le filler parlait pendant un tour silencieux.
  `SilentTurnTTSFilter` (entre llm et tts) les coupe **seulement pendant un
  tour silencieux actif** (skip_tts lu sur le LLMFullResponseStartFrame
  marqué + compteur d'appels d'outils en vol) : l'alarme différée du
  minuteur (« C'est l'heure ! »), qui arrive à vide, passe toujours. Limite
  connue : une alarme tombant exactement pendant un tour silencieux actif
  serait coupée (rarissime, accepté).
- **Re-vérifié sur le scénario exact du bug** (météo tapée en silencieux) :
  zéro événement TTS, filler coupé (log `SilentTurnTTSFilter`), réponse
  complète en bot-llm-text ; et en mode parlé la même question déclenche
  bien le TTS.

## Incidents (à ne pas reproduire)

- **13/08 : profil vocal réel détruit par un test.** La migration du profil
  historique utilisait un chemin module-level ; un test passant un répertoire
  temporaire l'a déclenchée et le fichier réel a été déplacé puis supprimé
  avec le tmpdir. Garde ajoutée (`root == VOICES_DIR`) ; règle : les tests ne
  touchent jamais les chemins réels, et re-vérifier ce point à chaque nouveau
  chemin module-level.
- **13/08 : redémarrage fantôme.** `pkill -f "python bot.py"` ne matche pas le
  binaire macOS `Python` (majuscule) ; l'ancien process a continué à servir le
  vieux code pendant qu'on déboguait le neuf. Toujours tuer par PID du port.

## 2026-08-18 — Attribution du locuteur + launchd

- **Attribution : NULL plutôt qu'un nom deviné.** Colonne `speaker` dans
  `turns` (migration `ALTER TABLE` au démarrage, testée sur l'ancien schéma).
  `GateCore.last_speaker` est posé uniquement sur les chemins où l'identité
  est établie : les fail-open (« vérification indisponible », gate désactivé)
  passent le tour mais restent NULL — même philosophie que le gate (ne pas
  agir > agir à tort). Les tours courts non vérifiés sont crédités à
  l'activateur (cohérent avec la décision d'acceptation, qui les traite déjà
  comme lui). Les tours rejetés et `[clavier]` restent NULL.
- **Bug latent corrigé au passage** : le champ `speaker` du message RTVI
  `gate-decision` utilisait `core.activator` — faux en mode famille (un
  membre non-activateur accepté était affiché comme l'activateur). Il
  utilise désormais `last_speaker` (la personne qui a réellement parlé).
- **launchd : le bot passe sous `com.merlin.bot` (KeepAlive).** Motivation :
  survie au reboot (reliquat revue 13/08) + relance auto sur crash. Le
  redémarrage documenté devient `launchctl kickstart -k` ; un `kill` simple
  relance aussi (KeepAlive) — le piège `pkill` du 13/08 devient sans objet
  mais la règle reste. Pour un run manuel (dev), bootout d'abord, sinon le
  port est tenu. `ollama serve` : pas d'agent à nous, Ollama.app gère son
  propre démarrage (vérifié : tourne sans login item classique).
- **`com.merlin.warmup` supprimé** : il curl-ait le health d'un router :8101
  mort ; son rôle (garder le modèle chaud) est couvert depuis le 15/08 par
  `_preload_llm()` (`keep_alive:-1`). **Monitor réécrit** (`ops/check-ai-stack.sh`,
  source de vérité dans le repo, `~/scripts/check-ai-stack.sh` = wrapper) :
  Ollama, modèle épinglé via `/api/ps` (un ps vide = retour du cold start
  6–7 s), bot :7860 ; iMessage via `notify.py` sur transition ok↔fail
  seulement (état dans `/tmp/merlin-monitor.state`) — avant, il loggait
  « 5 failed » toutes les 5 min depuis des semaines (403 Ko de log) sans que
  personne ne le voie : un monitor qui ne notifie pas ne surveille rien.
- **`com.wyoming.whisper`/`com.wyoming.piper` laissés en place** (chargés,
  ports :10300/:10200 actifs). Wyoming est le protocole voix de Home
  Assistant et le HA Yellow pourrait les consommer — à confirmer avant
  suppression (piège classique : « périmé pour Merlin » ≠ « périmé »).
- **Piège bash dans le monitor** : `((PASS++))` renvoie le statut 1 quand
  PASS vaut 0, ce qui déclenchait le `|| fail` (« ok » ET « FAIL » sur la
  même ligne de check). Remplacé par `PASS=$((PASS+1))`.

## 2026-08-18 — Phrase d'arrêt et mode privé

- **Cas d'usage** : quelqu'un entre dans la pièce pendant qu'on parle à
  Merlin — il faut pouvoir couper la reconnaissance d'une phrase. Trois
  expositions traitées : la fenêtre d'attention ouverte (12–30 s), la réponse
  TTS en cours, et surtout la journalisation : Whisper transcrit tout et tout
  finit dans transcripts.db (même `[filtré:]`) — la conversation de l'invité
  y serait. Le mode privé n'enregistre RIEN avec contenu.
- **Asymétrie inversée, décision centrale.** Le gate préfère ne pas agir ;
  pour un STOP c'est l'inverse : un faux stop coûte un ré-éveil, un stop raté
  est l'échec de vie privée. Donc : n'importe quelle voix peut arrêter, sans
  vérification, même en phrase courte. Et symétriquement, **lever** le mode
  privé est plus strict qu'un éveil normal : phrase complète vérifiée par une
  voix inscrite, pas de barre courte (« Merlin ? » à sim 0,77 par une voix de
  synthèse a été observé — la leniency courte ne doit jamais lever le privé),
  échec d'embedding = fermé (seul endroit où le fail-open s'inverse),
  inscription suspendue (ne jamais absorber un invité).
- **Écarté : outil LLM** (« Merlin arrête d'écouter ») — lent, probabiliste,
  et dépend de la chaîne qu'on veut justement court-circuiter. Un stop est un
  réflexe, pas un raisonnement.
- **Mots choisis** : « chut » et « stop », appariés au mot d'éveil dans le
  même énoncé (les deux ordres). « pause » écarté (collision future : «
  Merlin, mets le minuteur en pause »). « stop-kill » (idée Fred) marche via
  le token « stop » après normalisation. Un « chut » seul ne coupe rien
  (chuchoter à un enfant en plein échange ne doit pas tuer la session).
- **Double canal, comme l'éveil.** Brut (zipformer) : coupe le TTS en ~20 ms
  via `broadcast_interruption()` depuis le WakeWordListener et pose le hold
  par callback (`GateCore.enter_hold`), sans attendre VAD+Whisper.
  Transcription : filet de sécurité dans `GateCore.evaluate`, avant toute
  autre logique.
- **Calibration mesurée (synthèse Kokoro + say)** : le zipformer décode
  l'interjection « chut » en CHU / CHUS / SUT / CHUTE / **SHUT** (la
  fricative sort en S ou SH, la consonne finale est instable) — regex de
  variantes par mot exact, « su » nu exclu (« j'ai su… »), « parachute » et
  « stoppe » restent des mots différents. **Whisper transcrit « Chut ! » en
  « chute. »** → « chute » ajouté au défaut `MERLIN_STOP_WORDS` (faux stop
  possible sur « Merlin … chute … », accepté : coût = un ré-éveil).
- **Bug trouvé au passage dans le moteur d'éveil** : le reset du stream au
  moment du fire de l'éveil avalait le mot suivant en cours de décodage
  (« Merlin, stop. » resetté à [MERLIN S] ne laissait que [TOP]). Le fire ne
  reset plus ; un flag par segment empêche le re-fire, le reset se fait à
  l'endpoint. Le gate lisant l'éveil avec 3 s de marge, rien ne dépendait du
  fire-et-reset.
- **Piège de test** : l'endpoint du zipformer peut demander >2 s de silence
  de fin — les tests streaming paddent à 3,5 s (en prod l'audio ne s'arrête
  jamais).

## 2026-08-18 — Compléments du stop : restriction, HTTP, bouton

- **`MERLIN_STOP_ACTIVATOR_ONLY` (défaut 0)** : demande de Fred (« seul
  celui qui a lancé l'échange peut l'arrêter »). Implémenté en option, pas en
  défaut, car il affaiblit la garantie de vie privée : les phrases d'arrêt
  sont courtes (~1 s) et leur embedding est instable (un vrai « Merlin ? » a
  déjà scoré 0,22 contre son propre profil) — toute vérification stricte
  raterait de vrais stops. Compromis retenu : barre indulgente
  (SHORT_WAKE_SIM 0,35, profil de l'activateur OU ancre de l'échange), échec
  d'embedding = stop quand même, pas d'activateur lié = tout le monde peut
  arrêter (rien à détourner). Le canal audio brut n'a aucune identité de
  voix : dans ce mode il ne fait que couper le TTS (même autorité que le
  barge-in, ouvert à tous) et laisse la décision de hold à la passe
  transcription. Un stop refusé répond « stop refusé (pas l'activateur) »
  sans traiter l'énoncé (surtout ne pas re-binder l'échange sur le refusé).
- **`POST /api/stop`** (Bearer) : le token = autorité du foyer, comme le
  clavier du dashboard qui contourne le VoiceGate — la restriction
  activator-only ne s'y applique pas. Coupe et met en hold TOUTES les
  sessions actives (registre `dashboard_api.register_session`, rempli par
  bot.py à chaque pipeline, nettoyé en finally). Pousse un événement
  `gate-decision` (même forme que ceux du VoiceGate) sur le data channel —
  le dashboard l'affiche sans logique cliente nouvelle. Endpoint dans
  dashboard_api.py (pas bot.py) pour rester testable hors-ligne avec des
  fakes duck-typés (`tools/test_dashboard_api.py`).
- **Bouton « 🤫 Chut »** (dashboard) : HTTP volontairement, pas RTVI —
  marche depuis un navigateur qui n'a PAS la session WebRTC (cas réel : le
  téléphone porte la session, on coupe depuis le laptop), et arrête tout.
  Toujours visible, contrairement à « Déconnecter ».
- Vérifié en vrai : probe connectée + `curl /api/stop` → `{"stopped":1}`,
  hold posé, la probe reçoit le `gate-decision` « (stop manuel) ».
- **Scope par personne (demande Fred, même jour)** : `POST /api/stop` exige
  `{"speaker": "<nom>"}` — nom validé contre les profils inscrits
  (`data/voices/*.npz`, glob direct pour rester importable sans pipecat dans
  les tests hors-ligne ; 404 sinon, 400 sans nom) et n'arrête que les
  sessions dont cette personne est l'**activateur** (les échanges des autres
  membres continuent). Le bouton du dashboard envoie l'activateur courant
  appris des événements `gate-decision` acceptés ; sans échange connu il ne
  fait rien (« Aucun échange en cours à arrêter »). Un activateur périmé
  côté client reste inoffensif : au pire un hold en trop, un ré-éveil.

## 2026-08-18 — Sonos : architecture arrêtée (HA + lecture native), plan en 4 phases

Étude comparative (session Claude du 18/08) ; le plan détaillé vit dans
`docs/SONOS.md`. Contexte décisif : un HA Yellow tourne déjà au foyer ;
service principal = **Apple Music**, Spotify surtout pour les enfants,
bibliothèque perso sur NAS ; Music.app connectée sur le Mac de Merlin.

- **Plan de contrôle = Home Assistant (Yellow), API REST + token.** Battait
  SoCo-direct uniquement parce que HA existe déjà (sinon SoCo gagnait :
  zéro service en plus). Transport/volume/groupes = services `media_player.*`
  standard ; l'intégration Sonos de HA est elle-même bâtie sur SoCo.
- **Lecture toujours native Sonos** (comptes liés dans l'app Sonos) : les
  enceintes streament seules, rien ne dépend du Mac. Merlin résout la demande
  en lien de partage (mécanisme ShareLink : Spotify/Apple Music/Tidal/Deezer)
  et le donne à l'enceinte.
- **Apple-Music-first a inversé un choix** : Music Assistant était d'abord
  recommandé pour la recherche multi-services, mais son provider Apple Music
  est du reverse-engineering communautaire (auth cassable) — inacceptable
  pour le service PRINCIPAL. Remplacé par : iTunes Search API (catalogue,
  gratuite sans auth) + **bibliothèque Music.app via AppleScript** (playlists
  et albums perso, iCloud Music Library = copie locale complète, zéro
  credential — rend MusicKit et son abonnement développeur inutiles).
- **Music.app → AirPlay 2 = chemin secondaire assumé** (playlists perso sans
  lien public ; AppleScript sait choisir les appareils AirPlay). Implique un
  routage par source pour pause/suivant (phase 3 du plan).
- **Écartés** : Music Assistant (différé — se rouvre si limite 65 k pistes
  NAS, besoin de transfer_queue, ou métadonnées riches), node-sonos-http-api
  (démon Node redondant), API cloud Sonos (anti local-first), MusicKit
  (redondant avec Music.app).
- **Plafond documenté** : Apple Music n'a AUCUN transfert de session
  vers/depuis des enceintes tierces (handoff = approximations : AirPlay
  manuel, lien iMessage `music.apple.com`). Spotify Connect, lui, fait le
  vrai transfert iPhone↔Sonos (`PUT /me/player`) — phase 4.
- **À vérifier en phase 0** (peut déplacer une frontière du plan) :
  `media_player.play_media` de HA relaie-t-il les liens de partage sur
  Sonos ? Sinon fallback confiné SoCo ShareLink dans le plugin.
- Contraintes projet : plugins écrits main (réseau/subprocess = bannis du
  scan AST de l'atelier) ; principe du gate appliqué à la musique (ambiguïté
  → demander, pas jouer au hasard) ; politique voix enfants à trancher en
  phase 4.

## 2026-08-18 — Sonos phase 1 : choix d'implémentation de `sonos_controle`

- **Découverte des entités par template HA** (`integration_entities('sonos')`
  via POST `/api/template`, cache 10 min) plutôt qu'un filtre heuristique sur
  les attributs : c'est le seul moyen REST propre d'isoler les media_player
  Sonos des autres (TV, casts). Fallback assumé si le template échoue : tous
  les `media_player.*` (documenté dans le test).
- **Pas d'action « stop »** dans le schéma, seulement « pause » : « Merlin
  stop » est la phrase d'arrêt/mode privé (2026-08-18) — un outil « stop »
  entrerait en collision avec elle dans les transcriptions. À garder en tête
  pour `sonos_musique` (phase 2).
- **Ambiguïté = refus d'agir** (principe du gate appliqué aux outils) :
  pièce inconnue/ambiguë → erreur listant les enceintes ; aucune pièce
  précisée → on n'agit que si UNE seule joue (ou une seule en pause pour
  « lecture », ou `MERLIN_SONOS_DEFAULT_ROOM`) ; plusieurs jouent → on
  demande. Aucun appel de service ne part dans ces cas (testé).
- **Volume relatif calculé** (état lu puis `volume_set` absolu, pas
  `volume_up/down`) : pas de course sur les steps de 5 % de HA, et « +10 »
  ou « moins » deviennent déterministes. Échelle parlée 0–100, HA en 0–1.
- **Pas de filler parlé** dans ce plugin : deux appels REST LAN (~100 ms),
  sous la barre de ~1 s du contrat plugins.
- **`grouper` : `piece` = la pièce ajoutée, `valeur` = celle dont la musique
  continue (master du `media_player.join`)** ; master implicite = la seule
  pièce en lecture. Correspond au français « groupe la cuisine avec le
  salon ».
- **Monitor** : le check HA de `check-ai-stack.sh` n'est actif que si
  `data/ha-token` existe — HA ne devient une dépendance surveillée qu'au
  moment où le foyer s'en sert vraiment.
- Vérifié le 18/08 : HA joignable (`http://homeassistant.local:8123`,
  192.168.240.143, 401 propre sans token) ; Music.app scriptable depuis le
  terminal (TCC ok, version 1.6.6) — l'autorisation pour le contexte
  launchd du bot reste à valider en phase 3.

## 2026-08-19 — Sonos phase 0 close : verdicts mesurés

- **Verdict liens de partage (décisif phase 2) : HA `play_media` relaie
  nativement les liens Apple Music ET Spotify vers Sonos.** Testé en vrai
  sur la Roam (volume 5 %, remis à 45 %) : `media_content_type: "music"` +
  URL `music.apple.com/fr/album/...` → lecture (Daft Punk, Discovery) ;
  idem `open.spotify.com/album/...`. **Pas de fallback SoCo — un seul
  chemin de lecture, comme espéré dans `docs/SONOS.md`.**
- **Inventaire (7 enceintes)** : Séjour, Cuisine, Bureau, Chambre, Chambre
  Loulou, Chambre Gaby, Sonos Roam. **Piège : friendly name ≠ entity_id**
  (`media_player.bureau` s'appelle « Chambre », `media_player.unnamed_room`
  s'appelle « Bureau ») — toujours matcher les friendly names, jamais les
  entity_ids. Chambre Loulou joue en continu à 6 % (bruit de sommeil
  probable) : à garder en tête pour la logique « seule pièce en lecture »
  et la future politique enfants.
- **mDNS `.local` inutilisable depuis le process launchd du bot** : getaddrinfo
  pend ~35 s puis Errno 8, alors que curl/shell résolvent — d'où
  `data/ha-url` (IP épinglée, prioritaire sur le défaut
  `homeassistant.local`). Penser à une réservation DHCP pour le Yellow
  (192.168.240.143).
- **Permission macOS « Réseau local » requise pour « Python »** : premier
  accès LAN du bot → prompt TCC (vu à l'écran via Peekaboo), signature de
  refus = `Errno 65 No route to host` vers une IP LAN pendant que curl
  passe (curl = identité du terminal, déjà autorisée). Le prompt a expiré
  sans réponse et n'est plus cliquable (UserNotificationCenter sans
  fenêtre) ; l'automatisation Réglages Système a échoué (écran
  verrouillé) → toggle manuel : Réglages Système → Confidentialité et
  sécurité → Réseau local → Python ON. S'applique à TOUT python du Mac
  (le venv du shell est logé à la même enseigne, seul curl passait).
- **Wyoming : conserver `com.wyoming.*`** — `integration_entities('wyoming')`
  sur le Yellow liste `stt.faster_whisper`, `stt.mlx_whisper`, `tts.piper`,
  `tts.piper_2` : le Yellow consomme bien les services Wyoming de ce Mac.
- **Music.app opérationnelle pour la phase 2** : après ouverture + session
  (Fred, 19/08), 248 playlists lisibles en AppleScript, enceintes Sonos
  visibles comme appareils AirPlay. Les timeouts AppleEvent -1712 du 18/08
  = app jamais ouverte, pas un problème TCC.

## 2026-08-19 — Permission « Réseau local » : résolution, et phase 1 validée

- **Le panneau Réseau local contient PLUSIEURS entrées Python** (constaté
  dans `/Library/Preferences/com.apple.networkextension.plist` :
  `/usr/bin/python3`, un cpython uv 3.11, et `org.python.python`). Celle du
  bot (et du venv) est **« Python » = `org.python.python`** (le framework
  Homebrew python@3.12). Diagnostic différentiel : `/usr/bin/python3`
  passait, `venv/bin/python` recevait Errno 65 → mauvaise entrée activée
  au premier essai.
- **Le grant ne s'applique qu'aux processus démarrés après** : après
  activation du bon toggle, il a fallu `launchctl kickstart -k` du bot
  (un bot déjà lancé garde Errno 65).
- Aide-mémoire : `Errno 65 No route to host` vers une IP LAN pendant que
  curl passe = permission Réseau local, pas un problème réseau.
- **Phase 1 validée en vrai** (probe RTVI tapée, même LLM/outils que la
  voix) : « Remets la musique dans la cuisine » → lecture réelle vérifiée
  côté HA ; « volume à 15 » → 0.15 vérifié ; « qu'est-ce qui joue ? » →
  titre réel restitué ; « pause » → paused vérifié. Volume Cuisine remis
  à 10 % après les tests. Une réponse chat vide observée sur un tour à
  outil (l'action a bien eu lieu) — probablement le timing de la sonde,
  à surveiller en usage vocal réel.

## 2026-08-19 — Incident gate du petit-déjeuner (données de calibration)

Contexte : tests Sonos de Fred, cuisine, musique en cours, famille présente.
Deux ratés rapportés par Fred, tous deux conformes au design actuel — mais
le coût réel est maintenant mesuré (tout est dans transcripts.db) :

- **Faux rejet** : phrase d'éveil claire de Fred à **sim=0.45** (loin
  champ + musique dans la pièce ; sa plage propre : 0.72–0.89 ; répétée de
  plus près : 0.90). 0.45 est DANS la plage mesurée de sa femme
  (0.08–0.54) → ne PAS baisser le seuil 0.60 ; la réponse est un top-up de
  profil en conditions cuisine (`voice_profile.py enroll fred`).
- **Fausse acceptation** : « Merci. » de sa femme accepté 3× via la
  **leniency tours courts** (`fred (court, non vérifié)`) pendant la
  fenêtre question de 30 s — ouverte parce que le LLM finit ses réponses
  par « Tu veux que je change quelque chose ? », et ré-ouverte à chaque
  « De rien ! ». Ses phrases longues étaient correctement rejetées
  (sim 0.06–0.16). L'échange est resté ouvert > 1 min (épisode « lapin »).
- **Pistes retenues (non implémentées)** : (a) mots de clôture
  (« merci », « d'accord ») → fermer l'échange au lieu de répondre, en
  gardant oui/non ; (b) fenêtre question moins généreuse (prompt LLM sans
  question de politesse, ou MERLIN_QUESTION_SECS 30→15, ou fenêtre armée
  seulement sur vraie clarification d'outil) ; (c) inscrire la femme et
  les enfants (ROADMAP item 1) — préalable à toute leniency plus fine.

## 2026-08-19 — Clôture polie et fenêtre question (suite de l'incident)

Fred a validé les deux pistes (a) et (b) de l'incident du matin :

- **Clôture polie** (`is_polite_closer`, voice_guard.py) : pendant un
  échange, un énoncé qui n'est QUE remerciement/adieu (≤ 6 mots, au moins
  un cœur `merci/revoir/bientot/adieu`, le reste dans une liste fermée de
  mots d'accompagnement) **ferme l'échange** (`_close_exchange`) et n'est
  pas répondu — motif `[filtré: clôture polie (échange fermé)]`. Choix
  clés : (1) les cœurs excluent « ok/d'accord/oui/non » — ce sont des
  réponses légitimes aux questions du bot, ils restent couverts par la
  leniency courte ; (2) la vérification passe AVANT la leniency courte
  (c'est elle qui créditait les « Merci. » d'un tiers à l'activateur) ;
  (3) **seul l'activateur peut clore** (demande Fred, même jour — la
  première version acceptait toute voix) : barre indulgente
  `_is_activator_lenient` (SHORT_WAKE_SIM contre profil OU ancre vive,
  comme le stop activator-only), mais contrairement au stop une voix
  invérifiable (embedding manquant ou sous la barre) NE clôt PAS — clore
  est une action, le gate préfère ne pas agir. Une clôture non-activateur
  est **ignorée** : ni « De rien ! », ni fermeture, la fenêtre expire
  d'elle-même (`[filtré: clôture polie ignorée …]`). Le chemin fail-open
  (embedding indisponible) ignore aussi les clôtures pures au lieu de les
  accepter. Coût assumé : un « Merci. » trop court de l'activateur peut
  être ignoré (les embeddings 1 mot peuvent scorer bas même pour leur
  locuteur) — l'échange ne ferme pas mais ne répond rien, la fenêtre
  meurt en 12–15 s. « Merci, merci, Daniel. » ne clôt PAS (mot hors
  liste) — il repasse par la leniency, comme dans l'incident : la clôture
  ne traite que les tours purs.
- **Fenêtre question 30 → 15 s** (`MERLIN_QUESTION_SECS`) + prompt système :
  interdiction de terminer par une question de politesse (« Tu veux autre
  chose ? ») — c'était le mécanisme qui armait la fenêtre longue en continu
  pendant que la famille parlait. La fenêtre longue ne sert plus qu'aux
  vraies clarifications (il manque une info pour agir).
- Tests : `test_polite_closer` (classification + fermeture réelle +
  leniency oui/non préservée + clôture par l'activateur vérifié).
  Suites voice_guard et wake_word vertes, bot redémarré.

## 2026-08-19 — Sonos phase 2 : choix d'implémentation de `sonos_musique`

- **Périmètre ajusté vs le plan** : (1) **NAS reporté en 2b** — l'API REST
  de HA ne sait ni parcourir ni chercher la bibliothèque Sonos (media
  browse = websocket uniquement) ; le faire proprement passera par le WS
  de HA ou SoCo, pas par un bricolage. (2) **Résolveur Music.app déplacé
  en phase 3** avec sa lecture AirPlay : les playlists perso Apple Music
  n'ont pas de lien de partage public (injouables avant la phase 3), et
  reconnaître sans savoir jouer coûterait un second consentement TCC
  (Automation launchd → Music.app) pour un simple « je ne peux pas ».
- **Playlists = alias uniquement** (`data/sonos-aliases.json`,
  `{"nom parlé": "url"}`, match flou ≥ 0.75) : iTunes Search n'a PAS
  d'entité playlist, et chercher « ma playlist jogging » dans les
  playlists publiques Spotify jouerait n'importe quoi — refus assumé avec
  conseil (alias/favori), sauf Spotify demandé explicitement. Principe du
  gate appliqué au contenu.
- **« Joue <artiste> »** : un artiste n'a pas de lien jouable → on prend
  son album le plus en vue (iTunes `attribute=artistTerm`, 1er résultat ;
  Spotify : 1er album de l'artiste) et **on l'annonce** dans la réponse.
  Raffinement possible plus tard : top-titres en file d'attente
  (`enqueue: add` multiple).
- **Seuil de correspondance 0.60** (difflib sur chaînes normalisées,
  bonus sous-chaîne 0.85) : en dessous, on renvoie les candidats au lieu
  de jouer. Vérifié en vrai : « Discovery Daft Punk », « Aldebert »
  (→ Enfantillages), « libérée délivrée » (accents) résolvent au premier
  coup sur le store FR.
- **Apple Music d'abord, Spotify explicite ou secours** : credentials
  client-credentials requis (app à créer sur developer.spotify.com →
  `data/spotify-app.json` `{"client_id": …, "client_secret": …}` ou env
  `MERLIN_SPOTIFY_ID/SECRET`) ; sans eux le résolveur Spotify se
  désactive proprement (Apple Music et alias continuent de marcher).
- **Plomberie partagée `plugins/_sonos_common.py`** (préfixe `_` = jamais
  chargé comme plugin) : ha_request/états/matching de pièces extraits de
  sonos_controle, importés par les deux plugins (`from plugins import
  _sonos_common`) — une seule implémentation à maintenir.
- Vérifié bout-en-bout (probe RTVI) : lecture réelle de Discovery dans la
  Cuisine, refus de playlist inconnue, pause. Nuance observée : sur le
  refus, le LLM propose l'atelier au lieu de relayer le conseil alias —
  acceptable (le refus est le comportement critique), à surveiller.

## 2026-08-19 — Sonos phase 2b : NAS + favoris via le websocket HA

- **Websocket HA plutôt que SoCo** pour parcourir l'index Sonos : garde le
  plan de contrôle unique (décision du 18/08 : pas deux chemins vers les
  mêmes enceintes). `ws_browse` dans `_sonos_common.py` (aiohttp, déjà une
  dépendance pipecat ; connexion éphémère, `asyncio.run` sûr car appelé
  depuis le thread `to_thread`). La lecture reste `play_media` REST — les
  ids du browse (`A:ALBUMARTIST/...`, `A:ALBUM/...`, `S://...`, `SQ:n`)
  passent tels quels, vérifié en vrai.
- **Mesuré sur le vrai NAS** : 229 artistes, 419 albums, 55 playlists
  iTunes (doublons `iTunes Library.xml`/`iTunes Music Library.xml` —
  dédupliqués par titre normalisé), très loin de la limite Sonos de 65 k.
  **Le listing des pistes plafonne à 1000 éléments** → recherche par titre
  NAS = best effort, chargée seulement sur demande explicite (type titre).
- **Conteneurs jouables** : artistes et albums du NAS ont `can_play=True` —
  « joue Adele depuis le NAS » joue TOUT l'artiste (mieux que le compromis
  « meilleur album » des catalogues). Favoris Sonos = `favorite_item_id`
  (`SQ:n` pour les playlists Sonos) — le « filet de sécurité » du plan est
  livré, et couvre les playlists perso en attendant la phase 3.
- **Ordre playlists** : alias → favoris Sonos → playlists NAS → Spotify
  explicite → refus. Ordre catalogue (album/artiste/titre) : Apple Music →
  Spotify (explicite/configuré) → NAS → favoris. `service=nas` (« depuis
  le NAS », « la bibliothèque ») court-circuite tout sauf les alias.
- **Leçon de rechargement** : les plugins sont rescannés à chaque
  conversation, MAIS `plugins/_sonos_common.py` est un import régulier
  gardé dans `sys.modules` du process bot — **toute modification d'un
  module partagé `_*.py` exige un redémarrage du bot** (constaté en vrai :
  `no attribute 'ws_browse'` après édition sans restart).
- Cache browse 10 min (`_browse_cache`) : la bibliothèque bouge rarement ;
  premier appel ~1–3 s (couvert par le filler « Je lance ça »), suivants
  instantanés. Vérifié bout-en-bout par la voix : artiste NAS, playlist
  favorite ; suites test_sonos_musique (11 groupes) et test_sonos_controle
  vertes.

## 2026-08-19 — Cache bibliothèque NAS : quotidien, sur disque (demande Fred)

- Le cache mémoire 10 min de la 2b devient **un cache disque quotidien**
  (`data/sonos-library.json`, TTL `MERLIN_SONOS_LIBRARY_TTL` = 86400) : la
  bibliothèque ne bouge presque jamais, et le disque survit aux
  redémarrages du bot (le premier « depuis le NAS » du jour est le seul à
  payer le scan ; catégories chargées à la demande).
- **Filet anti-péremption** : une recherche NAS infructueuse avec un cache
  de plus d'UNE heure déclenche un re-scan unique puis un re-essai — un
  album rippé dans la journée reste trouvable sans attendre demain ; les
  requêtes fantaisistes ne re-scannent pas en boucle (rate limit 1 h).
- Les **favoris** gardent le cache mémoire court (10 min) : on étoile
  souvent des nouveautés dans l'app Sonos.
- Testé : persistance à travers un redémarrage simulé (websocket mort,
  résolution depuis le disque), re-scan sur cache périmé, rate limit.
  Vérifié en vrai (« Joue Patty Griffin depuis le NAS », cache écrit :
  229 artistes).

## 2026-08-19 — Re-scan NAS : manuel uniquement (bouton dashboard)

Fred a retiré le filet « re-scan sur échec » du cache quotidien : **aucun
re-scan automatique** — comportement plus prévisible, pas de latence
surprise sur une demande ratée. À la place : **bouton « 🔄 NAS »** dans
l'en-tête du panneau Outils du dashboard → `POST /api/sonos/refresh`
(Bearer, comme le reste) → `refresh_library()` re-scanne les 4 catégories
et réécrit `data/sonos-library.json`, réponse = comptes par catégorie
(affichés dans la barre de statut). Le cache et `refresh_library` ont
déménagé de sonos_musique vers `plugins/_sonos_common.py` pour être
joignables depuis `dashboard_api` sans passer par le chargeur de plugins.
Conséquence assumée : un album rippé aujourd'hui n'est trouvable qu'après
un clic sur le bouton (ou l'expiration du TTL 24 h). Tests :
`test_sonos_musique` (pas de re-scan sur échec, le bouton transforme un
échec en succès) + `test_dashboard_api` (`/api/sonos/refresh` : 401 sans
token, comptes, 502 propre). Vérifié en vrai : endpoint → re-scan complet
(229/419/1000/55).

## 2026-08-19 — Playlists : Apple Music avant Spotify (MusicKit)

Demande Fred : les playlists doivent passer par Apple Music avant Spotify.
Contrainte technique : **l'iTunes Search API n'a pas d'entité playlist**
(vérifié : `entity=playlist` → erreur, `entity=mix` → 0 résultat), et le
token anonyme du web player n'est plus extractable des bundles JS (vérifié
— et de toute façon reverse-engineered, contraire au principe du 18/08).
→ **API MusicKit officielle** : recherche catalogue avec un simple token
développeur (JWT ES256 signé avec une clé MusicKit du portail Apple
Developer — pas de login utilisateur pour le catalogue). Signature faite
avec `cryptography` (déjà une dépendance aiortc), token en cache 12 h.

- Chaîne playlists désormais : alias → favoris Sonos → playlists NAS →
  **catalogue Apple Music (MusicKit)** → Spotify explicite → refus.
  « sur Spotify » explicite saute l'étape Apple. Sans
  `data/musickit.json`, l'étape se désactive proprement (comme Spotify
  sans credentials).
- Config attendue (action Fred) : portail développeur → Certificates,
  Identifiers & Profiles → Keys → nouvelle clé **MusicKit** → télécharger
  le `.p8`, puis `data/musickit.json` :
  `{"team_id": "…", "key_id": "…", "private_key": "-----BEGIN PRIVATE KEY-----…"}`.
- Portée : playlists ÉDITORIALES du catalogue (« Disney Hits ») — les
  playlists perso Apple Music restent phase 3 (favoris Sonos en attendant).
- Tests : ordre complet favoris > NAS > Apple > Spotify ; génération du
  JWT vérifiée cryptographiquement (clé P-256 réelle, signature validée).

## 2026-08-19 — Playlists perso Apple Music : scrape Music.app + cache

Demande Fred : scraper ses playlists via AppleScript et les mettre en cache.

- `musicapp_playlists()` dans `_sonos_common.py` : `osascript` → Music.app
  (`name of user playlists whose special kind is none`, délimiteur
  linefeed — les noms peuvent contenir des virgules), **227 playlists**
  scannées en vrai. Cache disque quotidien `data/musicapp-playlists.json`
  (même TTL que le NAS), rafraîchi par le même bouton « 🔄 NAS » (le scan
  Music.app y est best-effort : son échec ne casse pas le re-scan NAS).
- Rôle : **résolution seulement** — pas de lien de partage public pour une
  playlist perso, la lecture reste phase 3 (AirPlay). Placée AVANT le
  catalogue MusicKit dans la chaîne playlists : « ma playlist jogging »
  reconnue → réponse honnête + conseil favori Sonos, et le catalogue ne
  peut pas la détourner avec une playlist éditoriale au nom proche.
  Chaîne finale : alias → favoris → NAS → perso Music.app (réponse) →
  catalogue MusicKit → Spotify explicite → refus.
- **TCC en attente (action Fred, à l'écran du Mac)** : le scrape depuis le
  PROCESS DU BOT échoue en AppleEvent timeout -1712 — le consentement
  Automation (« Python » → Musique) ne peut pas s'afficher écran
  éteint/verrouillé (même mécanique que Réseau local le 19/08, mais en
  timeout au lieu d'Errno 65). En attendant : le cache disque (scanné
  depuis un shell autorisé) sert le résolveur ; seul le volet Music.app du
  bouton 🔄 est inopérant. Re-déclencher le prompt : cliquer 🔄 NAS avec
  l'écran déverrouillé, puis Autoriser.
- Vérifié bout-en-bout à la voix : « Mets ma playlist Autumn Break 25 » →
  reconnue, réponse honnête, rien joué. Nota : la première conversation
  après un restart du bot a ~35 s de latence LLM (la sonde a fermé avant
  la réponse — tour « dangling », pas un bug du plugin).

## 2026-08-19 — SMAPI/AppLink (sonos.svrooij.io) : évalué et écarté (lead parqué)

Seule voie vers la recherche Apple Music via le compte lié aux enceintes
(playlists perso incluses, résultats jouables nativement) : le protocole
SMAPI + auth AppLink documenté par svrooij (implémentable en Python, pas
de démon Node). Écarté malgré tout : (1) API partenaire
reverse-engineered — c'est la rotation DeviceLink→AppLink qui a cassé le
support Apple/Spotify de SoCo, interdit sur le service principal
(DECISIONS 18/08, réaffirmé 2×) ; (2) la lecture des résultats SMAPI
exige URI+DIDL en UPnP direct → second chemin de contrôle (contraire au
plan de contrôle unique) ; (3) le manque est déjà couvert (favoris Sonos
+ scrape Music.app + phase 3 AirPlay + MusicKit catalogue).
**Déclencheur de réouverture** : le flux « étoiler en favori » s'avère
pénible au quotidien ET l'AirPlay de la phase 3 trop dépendant du Mac —
alors SMAPI, cantonné à la recherche de playlists perso, favoris en
secours permanent.

## 2026-08-19 — Analyse de la session de l'après-midi (invités, démos Sonos)

Trois retours de Fred, analysés sur logs + transcripts (16:05–16:13) :

- **Latences.** Les outils étaient rapides (sonos_musique 1,2–1,8 s,
  sonos_controle 0,04–0,7 s). Deux mécanismes réels : (1) « Joue le
  dernier album d'Ed Sheeran » = 12 s ressenties — 3 passes LLM
  (web_search « dernier album » 3 s → question de pièce → lecture),
  inhérent au tour multi-étapes ; (2) **une génération LLM de 24 s**
  (« Séjour » → grouper, 16:08:52→16:09:16, une seule passe, pas de
  restart) pendant un brouhaha continu : VAD/Whisper/zipformer/embeddings
  tournaient toutes les 1–3 s sur le même GPU que le décodage qwen, plus
  une interruption d'agrégation juste avant. Hypothèse dominante :
  contention GPU en conversation chargée (+ re-prefill après
  interruption). **Lead** : instrumenter le TTFT par tour (métriques
  pipecat) pour confirmer avant tout tuning. Rappel : ~35 s sur le tout
  premier tour après un restart du bot (vu 2×).
- **Mode privé impossible à quitter** (16:09:57→16:12:26, sorti par
  reconnexion). Causes empilées : la levée vocale exige la barre PLEINE
  0.60 sans leniency (design) alors que ses éveils du jour scoraient
  0.38–0.88 selon l'acoustique ; les refus de levée n'étaient PAS
  journalisés (indiagnosticable) ; le bouton 🤫 (/api/stop) matchait « 0
  session » car enter_hold délie l'activateur ; et il n'existait AUCUNE
  sortie HTTP. **Corrigé** : (1) refus de levée journalisés (motif
  seulement, jamais le contenu — sim/durée) ; (2) **POST /api/resume** +
  bouton « 🔔 Réveiller » (toujours visible) : lève le hold de toutes les
  sessions retenues — non scopé (plus d'activateur à qui scoper), token =
  autorité du foyer comme le 🤫. La barre vocale pleine reste inchangée
  (le durcir moins = affaiblir le hold ; l'issue garantie est le bouton).
- **Données de calibration au passage** : le canal d'éveil brut a ouvert
  deux échanges sans « Merlin » dans la transcription (« Merci. » accepté
  comme éveil sim=0.88, puis « Bonjour, Baptiste. » répondu) — faux
  éveils en environnement bruyant, grain à moudre pour l'item ROADMAP
  « vrai modèle d'éveil ». Les clôtures polies ont fonctionné en vrai
  (2 « Merci. » tiers ignorés, « Merci ×4 » de l'activateur a fermé).
- **UI** : fil de conversation inversé (demande Fred) — dernier message
  EN HAUT (insertion en tête + accroche au sommet ; la bulle bot en
  streaming se place au-dessus de sa bulle utilisateur), les boutons
  restent visibles sans scroller.

## 2026-08-19 — Retour du « Merci. » fantôme : la musique dans le micro

Fred voit « beaucoup de Merci que je n'ai pas dits ». Mesuré dans
transcripts.db (tours « merci nu » / tours utilisateur par jour) :
22/162 le 13/08 (jour du diagnostic originel, avant le fix VAD 0.3→0.6),
0–1/jour du 14 au 18, **33/161 le 19/08 — premier jour de lecture Sonos**.
Mécanisme : les voix chantées des enceintes passent légitimement le VAD
0.6, et Whisper transcrit la musique en « Merci. » (l'artefact
sous-titres français documenté le 13/08 — no_speech_prob=0.00, les
filtres de probabilité ne peuvent pas l'attraper). Nouveau régime
acoustique : l'assistant CRÉE désormais le bruit de fond qu'il doit
ignorer. Impact réel : 23 drops hors attention (inoffensifs, dataset
STT), 7 « Merci. » acceptés en cours d'échange, et un « Merci. ×4 »
fantôme qui a FERMÉ l'échange de Fred (passé la barre indulgente 0.35
contre l'ancre — coloration même pièce/micro).

- **Fix appliqué : mot identique ×3+ = hallucination** (extension de la
  boucle de répétition, qui exigeait ≥8 mots) : « Merci. Merci. Merci. »
  filtré ; un mot doublé (« oui oui », « merci merci ») reste valide —
  ça se dit ; triplé, c'est Whisper qui transcrit les enceintes. Coût
  assumé : un « oui oui oui » enthousiaste serait filtré (tour perdu >
  action fausse).
- **NE PAS toucher** : VAD 0.6 (le monter contre la musique coûterait la
  vraie voix lointaine), barre des clôtures (le ×3+ couvre le footgun).
- **Lead parqué : gating conscient de la musique** — Merlin sait qu'il a
  lancé la lecture ; pendant qu'une enceinte joue, exiger une
  vérification plus stricte (ou le mot d'éveil) pour les tours courts.
  À rouvrir si les fantômes persistent malgré le fix ×3.

## 2026-08-21 — MusicKit : parqué (pas d'abonnement développeur pour l'instant)

Fred ne souhaite pas (encore) payer le programme développeur Apple — la
clé MusicKit l'exige, et il n'existe AUCUNE alternative viable pour la
recherche de playlists catalogue (iTunes Search : pas d'entité playlist ;
token web anonyme : plus extractable ; SMAPI : rejeté par principe —
tout vérifié le 19/08). Le résolveur reste en place, dormant sans
`data/musickit.json` (il se réveille tout seul si une clé arrive).
Manque résiduel : les playlists ÉDITORIALES Apple à la voix — palliatif
gratuit : les étoiler une fois dans l'app Sonos (favoris). Réouverture :
Fred prend un compte développeur, ou l'usage réclame souvent des
playlists catalogue à la voix.

## 2026-08-21 — Notifications : Telegram prioritaire (iMessage vers soi-même = silencieux)

Incident : les alertes du monitor et de l'atelier arrivaient bien dans
Messages mais SANS notification sur l'iPhone. Cause : iOS supprime la
bannière pour les messages envoyés depuis son propre Apple ID vers
soi-même (traités comme des messages synchronisés depuis un autre
appareil) — comportement système, pas un bug de `notify.py`. C'est un
angle mort de la validation du 16/08 : on avait vérifié « sent » côté
envoi, jamais la bannière côté réception.

- **Telegram Bot API retenu comme canal prioritaire** (déjà documentée le
  16/08 comme alternative robuste) : long-polling côté entrant futur, pas
  de port ouvert, notifications normales. Coût assumé : un serveur tiers
  (Telegram) voit le contenu des alertes — acceptable, ce sont des états
  de santé du stack et des cycles d'atelier, jamais de transcription.
- **iMessage conservé en fallback** dans `notify.send()` : si Telegram
  est absent de la config OU échoue (réseau), on retente iMessage. Même
  contrat best-effort ("sent"/"disabled"/"failed", ne lève jamais,
  timeout 15 s par canal). Implémentation stdlib (`urllib`), zéro
  dépendance ajoutée.
- **Config** : `data/notify.json` `{"telegram": {"token", "chat_id"}}`
  (git-ignoré comme le reste de `data/`), env
  `MERLIN_NOTIFY_TELEGRAM_TOKEN`/`MERLIN_NOTIFY_TELEGRAM_CHAT` priment.
  Helper one-shot `venv/bin/python notify.py chat-id` (getUpdates) pour
  découvrir le chat_id après avoir écrit au bot.
- **Lead réouvert à moindre coût** : l'approbation entrante (item 7 du
  backlog) devient plus simple — le bot Telegram existe désormais côté
  sortant, il ne manque que le long-polling + allowlist chat_id + slug
  explicite dans la réponse.

## 2026-08-21 — Inscription guidée : script de conditions, pas de phrases « magiques »

Préparation à l'inscription d'un second profil (femme de Fred). Question
posée : faut-il un jeu de phrases prédéfinies ?

- **Constat** : le gate est indépendant du texte (embeddings moyennés,
  similarité cosinus) — le contenu des phrases n'apporte rien. Ce qui manque
  à un profil neuf, c'est la diversité ACOUSTIQUE : distance, volume,
  prosodie, pièce. Un script lu assis face au téléphone reproduirait le
  profil mono-session qui a causé le faux rejet « marées » du 14/08
  (énoncé réel 4 s scoré 0.37).
- **Décision** : `voice_profile.py enroll` (neuf ET top-up) imprime
  `ENROLL_SCRIPT` — 8 phrases françaises, chacune associée à une condition
  (1 m voix normale, phrase longue, 2–3 m, voix douce, question montante,
  ton d'ordre, pièce d'usage, en mouvement dos au téléphone). Rôle réel des
  phrases : garantir que chaque énoncé passe les filtres d'inscription
  (≥ 1,2 s, ≥ 3 mots — le bavardage libre produit des « Oui. » qui ne
  comptent pas) et lever le « je dis quoi ? » d'un non-initié.
- **Contraintes respectées par les phrases** : aucune ne contient
  « chut »/« stop » (phrase d'arrêt) ; aucune ne déclenche d'action réelle
  (pas de Sonos/musique) ; « Merlin » en tête des six premières, les deux
  dernières comptent sur la fenêtre de suivi (note dans le script : redire
  « Merlin » après ~10 s).
- **Rappels opérationnels dans le script** : seul(e) dans la pièce (garde
  anti-contamination sim < 0.30) ; ne pas viser la session parfaite —
  l'adaptation par l'ancre et le top-up complètent en usage réel ; en cas
  de faux rejets la première semaine : top-up, PAS de baisse de seuils
  (préférence ferme : rater vaut mieux que se tromper).
- **Script poussé sur le téléphone** (demande Fred, même jour) : à
  l'ouverture de l'inscription (neuf et top-up), `voice_profile.py` envoie
  le script via `notify.send()` — plus pratique à lire en se déplaçant
  (conditions 3, 7, 8) qu'un terminal. Best-effort comme tout `notify` :
  l'inscription s'ouvre même si l'envoi échoue, le statut est imprimé.
  Message ~1,1 k chars, sous le plafond Telegram (4 096). Testé réel :
  « sent », reçu sur le téléphone.

## 2026-08-21 — Incident alertes Telegram : éviction du modèle épinglé par Hermes → Hermes retiré

Symptôme : rafales de « ⚠️ Merlin en panne : LLM épinglé » / « ✅ rétabli »
en Telegram (le monitor flappait). Chaîne causale mesurée :

1. Home Assistant poussait CHAQUE changement d'état d'entité (Sonos Roam en
   charge, interrupteurs…) vers le gateway Hermes (`~/.hermes`, :8642),
   qui appelait Ollama avec le tag de BASE `qwen3.6:35b-a3b-q4_K_M`
   (ctx 262 k, 28,5 Go) — pas le tag `-ctx32k` épinglé.
2. Charger ce gros modèle évincait le modèle épinglé de Merlin (les deux ne
   tiennent pas ensemble en RAM). Les appels Hermes ne passaient pas de
   `keep_alive` → déchargement après 5 min → plus AUCUN qwen chargé.
3. Le check monitor `api/ps | grep qwen` passait alors à FAIL → alerte ;
   l'événement HA suivant rechargeait le modèle → « rétabli ». Flapping.
   Effet de bord : Merlin repartait en cold start 6–7 s (le pin ne se
   refait qu'au démarrage du bot).

**Décision (demande Fred : « je n'utilise plus Hermes ») : Hermes retiré.**
- Services arrêtés + LaunchAgents supprimés (`ai.hermes.gateway`,
  `com.hermes.router`, `com.hermes.webui`) ; plists archivés dans
  `~/hermes-retired-20260821/`. Ports 8642/8101 libres, vérifié.
- Répertoires SUPPRIMÉS (choix Fred, « delete everything ») : `~/.hermes`
  (2,7 Go — mémoires agent, kanban, sessions), `~/hermes-router`,
  `~/Developer/hermes-tools`. Seuls les plists archivés subsistent.
- Bot relancé (`kickstart`) : modèle `-ctx32k` ré-épinglé (expires 2318 =
  keep_alive -1), stack 4/4 ok. Aucune dépendance côté merlin-voice :
  la seule référence à :8642 dans `bot.py` est un exemple commenté.
- Caduque : le « rôle futur = worker de fond » d'Hermes (décision du
  12-13/08). Toute délégation future partira sur autre chose.
- Côté HA (vérifié le même jour via l'API REST + websocket) : AUCUNE
  automatisation ni rest_command ne poussait vers :8642 — le trafic
  d'événements était un abonnement websocket ouvert PAR Hermes (sens
  inverse de l'hypothèse initiale), mort avec lui. Seule trace restante :
  le token longue durée « hermes », révoqué (`auth/delete_refresh_token`).
  Tokens restants : « Merlin » (celui de `data/ha-token`) + sessions
  navigateur/mobile non nommées, intactes. Stack 4/4 ok après révocation.

**Monitor corrigé (même jour)** : le check « LLM épinglé » greppait `qwen`
— il répondait « ok » quand seul le MAUVAIS modèle (tag de base) était
chargé. Resserré sur le tag exact `"qwen3.6:35b-a3b-q4_K_M-ctx32k"`
(= défaut `LLM_MODEL` de bot.py ; à changer en même temps si le modèle
change). Vérifié : 4/4 ok avec le tag épinglé.

## 2026-08-21 — « Merlin plus puissant » : escalade cloud opt-in, pile Kyutai triée (analyse, rien d'implémenté)

Besoin exprimé (Fred) : le modèle local ne suffit pas toujours —
conversations plus « challengeantes », et construire des workflows en
parlant à Merlin plutôt qu'en session Claude Code. Session d'analyse
uniquement (aucun code) ; verdicts à ne pas re-dériver :

**Architecture retenue : deux étages, cloud opt-in par tour.** qwen reste
le cerveau vocal (calibré latence/outils, hors ligne, privé) ; la
profondeur s'obtient par un outil d'escalade explicite, pas en remplaçant
la boucle principale.

- **Plugin `demande_a_claude` (à faire, priorité de ce fil)** : outil
  appelé sur demande explicite (« demande à Claude », « réfléchis
  vraiment ») → appel d'un modèle cloud en streaming, réponse parlée
  phrase par phrase derrière une phrase-pont (comme les fillers plugins).
  Seuls les tours explicitement escaladés quittent la machine (cohérent
  avec la philosophie du gate) ; inactif hors activateur Fred / en mode
  famille. Backend en env (`MERLIN_ESCALATE_*`) pour A/B sur usage réel :
  Claude Opus 5 (meilleur partenaire de débat, ~5/25 $ par MTok — un
  échange vocal = quelques centimes) ou Gemini 3.1 Pro (réutilisation
  possible des credentials agy). Fallback zéro-credential : `agy -p` /
  `codex exec` headless (perd le streaming, +qq s de démarrage CLI —
  acceptable pour « réfléchis bien », mauvais pour le débat).
- **Atelier : pas de worker `claude` ajouté** (décision Fred) — agy/codex
  suffisent. Le levier qualité de l'atelier reste la spec (dialogue de
  raffinement vocal avant dispatch = lead, pas décidé).
- **Modèles speech-to-speech temps réel (GPT-Realtime-2 05/2026, Gemini
  3.1 Flash Live 03/2026) : écartés comme boucle principale.** Ils
  exigent un flux audio CONTINU vers le cloud : rupture frontale avec
  voice_guard (famille et tiers streamés chez OpenAI/Google, gate et mode
  privé décoratifs) + tarification à la minute. Lead parqué : « mode
  débat » opt-in en pipeline parallèle — pipecat 1.3.0 embarque déjà
  `services/openai/realtime` et `services/google/gemini_live` ; le gate
  local authentifie et ouvre la session, le canal brut « Merlin stop »
  (qui reste local) la tue. Exige sa propre décision privacy AVANT tout
  code.

**Pile Kyutai (creusée le même jour) — trois verdicts distincts :**

- **Unmute : écarté.** C'est la couche d'orchestration (STT → LLM
  OpenAI-compat → TTS en websockets) — rôle déjà tenu par Pipecat — et le
  déploiement est CUDA/x86_64 uniquement, macOS explicitement non
  supporté. Rien à adopter au-delà des idées. Ce sont les MODÈLES
  dessous qui comptent (backends MLX dispo, code MIT/Apache, poids STT
  CC-BY 4.0).
- **Pocket TTS (01/2026, 100 M params) : candidat n°1 de l'audition
  TTS**, passe devant Chatterbox dans le banc. Temps réel sur CPU (donc
  SOULAGE la contention GPU au lieu de l'aggraver), français, clonage de
  voix (une voix propre à Merlin). Test cheap : RTF CPU + oreille sur le
  français vs Kokoro ; Kokoro reste le fallback derrière une env var.
- **Kyutai STT (`stt-1b-en_fr`, delayed streams modeling) : stratégique
  mais BLOQUÉ derrière l'instrumentation TTFT.** Gains : transcription en
  continu avec 0,5 s de délai (le LLM part ~0,5 s après le dernier mot,
  contre silence-Silero puis Whisper batch aujourd'hui), VAD sémantique
  (fin de tour prédite, pas devinée à l'énergie — moins de coupures sur
  pause mi-phrase), timestamps mot à mot (utile au dataset de tuning).
  Risques : un 1B qui transcrit EN CONTINU sur le même GPU que le qwen
  épinglé = le scénario exact de la génération à 24 s du 19/08 (jamais
  instrumenté) ; tension avec l'item « gating de Whisper hors attention »
  (privacy/compute vs always-on — le VAD sémantique peut réconcilier, à
  trancher) ; intégration = service Pipecat custom à écrire, miroir de
  `WhisperSTTServiceMLX` (pas de service Kyutai local dans pipecat
  1.3.0 ; `gradium` = le cloud commercial de Kyutai, écarté : l'audio
  quitterait la machine). Les profils voix (CAM++) sont indépendants du
  STT, non touchés.
- **Unification du moteur d'éveil : lead séparé, PAS dans la migration
  STT.** Un STT streaming pourrait absorber éveil + stop + transcription
  (le zipformer n'existe que parce que Whisper ne streame pas), mais le
  canal brut est calibré et porteur (stop ~20 ms) — une seule bascule à
  la fois.

**Séquence décidée** : `demande_a_claude` → audition Pocket TTS →
instrumentation TTFT + jeu de test transcripts.db (~20 énoncés) → banc
Kyutai STT. Chaque étape shippable et abandonnable indépendamment.

## 2026-08-21 — Outil `home_assistant` : lumières + scènes, périmètre calé sur les entités réelles

Item de la revue du 13/08 (« l'upgrade quotidien le plus visible »).
Plugin `plugins/home_assistant.py`, même plan de contrôle que Sonos : REST
du HA Yellow, jamais d'accès direct aux ampoules.

- **Périmètre = inventaire réel de HA, pas la promesse « lumières/volets ».**
  Relevé du 21/08 : 22 entités `light` (Hue, dont les groupes de pièce
  Cuisine/Chambre/Dressing/Entrée), 17 `scene`, **zéro `cover`, zéro
  `climate`**. Les 38 `switch` sont quasi tous du bruit Sonos
  (crossfade/loudness/TV autoplay) → domaine exclu volontairement. Volets et
  thermostat : à ajouter le jour où les entités existeront, pas avant.
- **Client HA générique extrait dans `plugins/_ha_common.py`** (URL/token,
  `ha_request`, `norm`, `friendly`) — c'était le « client réutilisable »
  promis par la phase 1 de `docs/SONOS.md`. `_sonos_common.py` les
  ré-importe et ré-exporte : appelants et tests (`common.ha_request`
  monkeypatché) inchangés, suites sonos_controle/sonos_musique vertes.
- **Même gate que Sonos (préférence Fred : ne pas agir > agir de travers)** :
  match franc = nom exact, mêmes mots dans un autre ordre (« lecture
  dressing » → scène « Dressing Lecture »), sous-chaîne unique, ou unique
  voisin difflib (cutoff 0.75). Plusieurs candidats → aucune action, on
  renvoie la liste. Vérifié en réel que le gate dépend de l'inventaire
  joignable : « suspension » est ambigu dans les tests (2 candidates) mais
  franc dans la maison actuelle (les autres suspensions sont
  `unavailable`) — comportement voulu.
- **Exclusions du pool** : entités `unavailable` (interrupteur mural coupé)
  et les LED d'appareil (`light.home_assistant_voice_*`) — on ne propose
  jamais à la voix une lumière injoignable ou technique.
- **« Tout »** (`tout/toutes les lumières/partout…`) accepté pour
  allumer/éteindre uniquement — un seul appel de service avec la liste
  d'entités. Pas de « tout » pour la luminosité ni les scènes.
- **Luminosité** : échelle parlée 0–100 (`brightness_pct` côté HA,
  `brightness` 0–255 lu en retour) ; « plus »/« moins » = ±20 déterministe
  (pendant du ±10 volume Sonos) ; cible 0 → `turn_off`. Les lumières
  on/off simples n'exposent pas `brightness` → champ omis du statut (pas de
  faux « 0 % » lu à voix haute).
- **Un seul `GET /api/states` par invocation** (pools lumières + scènes +
  états) — pas de cache : l'appel LAN est court et l'état des lumières
  change tout le temps, contrairement aux entités Sonos (cache 10 min).
- **Prompt système inchangé** : comme pour Sonos, la description du schéma
  suffit au routage de l'outil.
- Tests offline : `tools/test_home_assistant.py` (fake HA enregistreur,
  7 cas). Vérifié en réel : statut (7 lumières allumées, luminosités
  cohérentes), allumer/éteindre « Suspension Dressing », remise à l'état
  initial.

## 2026-08-21 — Incident soirée : rafale de faux rejets de Fred (musique + loin champ), le seuil 0.60 tient

Session vocale 19:15–19:28, musique Sonos en cours dans la cuisine (volume
12–22) pendant quasiment tout l'échange. ~15 tours de Fred rejetés à tort,
tous mesurés dans `data/merlin.log` (grep `VoiceGate`) et `transcripts.db` :

- **Sims des tours rejetés** (meilleur profil = fred ou « voix inconnue ») :
  0.10, 0.17, 0.18, 0.19, 0.25, 0.30, 0.31, 0.31, 0.34, 0.36, 0.39, 0.40,
  0.45, 0.56, 0.57. Plage propre de Fred : 0.72–0.89. La quasi-totalité
  tombe DANS la plage mesurée de sa femme sur le même téléphone (0.08–0.54)
  → **ne PAS baisser le seuil 0.60**, il n'existe aucun seuil qui accepte
  ces tours sans accepter aussi un tiers. Confirme la décision du faux
  rejet à 0.45 (même cause : loin champ + musique).
- **Motif UX le plus coûteux** : l'éveil court « Salut Merlin ! » passe
  (0.65–0.75, leniency tours courts) puis la COMMANDE complète qui suit est
  rejetée (« pas l'activateur (fred) ») — Merlin salue puis ignore l'ordre,
  Fred répète 2–3 fois. L'embedding du tour long est plus contaminé par la
  musique que celui du tour court prononcé plus fort/plus près.
- **Réponse (inchangée, maintenant urgente)** : top-up de diversité du
  profil (`tools/voice_profile.py enroll fred`, 24 embeddings actuels,
  consistency mean 0.85) **exécuté dans les conditions qui échouent :
  cuisine, distance d'usage, MUSIQUE EN COURS à volume normal**. Lead :
  l'`ENROLL_SCRIPT` (8 conditions) ne comporte pas de condition « musique en
  fond » — la donnée de ce soir dit que c'est LA condition dominante
  d'échec ; à ajouter au script si le top-up manuel ne suffit pas.

## 2026-08-21 — Top-up de Fred fait (musique + cuisine) ; bug : un top-up au cap ne se fermait jamais

Suite de l'incident du soir. Fred a exécuté le top-up dans la cuisine,
musique en cours — 10 énoncés inscrits entre 19:33 et 19:36.

- **Le top-up a bien atterri** : `fred.npz` réécrit, consistency
  min 0.72→0.52, mean 0.85→0.75 — la queue basse (0.52–0.67) EST la
  diversité musique/loin champ recherchée ; distribution saine, pas
  d'aberrant (item « prune » non nécessaire ici).
- **Bug découvert** : `voice_profile.py` ouvre un top-up avec une cible
  ABSOLUE (`count+8` = 32) alors que le profil est plafonné en anneau à
  `PROFILE_MAX` = 24 (`enroll()` évince le plus ancien). `profile.count`
  reste à 24, la cible 32 est inatteignable → **le marqueur `.enrolling` ne
  se ferme jamais**. Conséquence grave : marqueur ouvert = toute voix pas
  franchement différente (sim ≥ 0.30 — la femme de Fred mesure jusqu'à
  0.54) est inscrite dans le profil ET répondue comme l'inscrit. Le
  marqueur est resté ouvert ~40 min (le mode privé « Merlin chut » de
  19:36 a limité l'exposition). Fermé à la main (`cancel`).
- **Correctifs (`voice_guard.py`)** :
  1. **Progression de top-up = énoncés inscrits depuis l'ouverture**,
     compteur persisté en 3ᵉ token du marqueur (`fred 32 3`) — survit à un
     restart du bot, format rétro-compatible (les lecteurs prennent
     token[0]/[1]). Complet quand compteur ≥ cible − PROFILE_MAX.
     L'inscription fraîche (cible 8 ≤ cap) reste au comptage absolu.
  2. **TTL du marqueur** (`ENROLL_PENDING_TTL` = 1 h) : un marqueur
     abandonné expire au lieu de rester une porte ouverte. Chaque énoncé
     inscrit réécrit le marqueur (mtime rafraîchi) — une session active
     n'expire jamais.
- Tests : `test_topup_rolling_cap_and_stale_marker` (complet en 8, reprise
  après restart, expiration) dans `tools/test_voice_guard.py` — 10/10 ok.
- Reste à vérifier à l'usage : le gain réel en conditions musique (les sims
  des prochaines sessions cuisine, via grep VoiceGate).

## 2026-08-22 — Incident majeur : le top-up « musique » a rendu le profil poreux → emballement de l'adaptation → profil de Fred réinitialisé

**Le verdict d'hier est inversé : un top-up en conditions bruyantes est un
poison, pas un remède.** Chronologie mesurée (`data/merlin.log`) :

1. Top-up du 21/08 au soir (10 embeddings musique/loin champ) → le profil
   de Fred devient poreux : la séparation mesurée le 13/08 (femme :
   0.08–0.54 sur le même téléphone) s'effondre.
2. Matinée du 22/08 : la famille est acceptée comme « fred » toute la
   matinée (sims 0.61–0.86 ; confirmé par Fred : au moins sa femme et son
   fils). **Mauvaises acceptations = l'échec que le gate doit préférer
   éviter.** Chaque accept ≥ ADAPT_SIM (0.75) a ADAPTÉ l'embedding
   étranger dans le profil (~une dizaine dans la journée), le cap anneau
   (PROFILE_MAX 24) évinçant à chaque fois un embedding d'origine →
   boucle d'emballement (plus poreux → absorbe plus).
3. Inscription de Camille bloquée à 3/8 : le profil pollué de Fred volait
   ses phrases du script à 0.79–0.82 (Fred n'a pas parlé du tout).
4. Leçon de méthode : la vérification « les 2 derniers embeddings sont
   fred-like » du 22/08 13h49 était CIRCULAIRE (comparée à une base déjà
   polluée) — le témoignage de Fred a corrigé le diagnostic.

**Décisions :**
- **Les profils s'inscrivent en conditions calmes uniquement.** La réponse
  aux faux rejets musique n'est PAS la diversité de profil en bruit : c'est
  le tour perdu assumé (préférence Fred) ou un micro dédié (lead roadmap).
  Ne plus jamais recommander un top-up « musique en cours ».
- **Gardes d'adaptation** (`voice_guard.py`, testées) : (1) marge
  inter-profils `ADAPT_MARGIN` 0.10 — pas d'absorption si un autre profil
  inscrit score presque autant ; (2) gel total de l'adaptation pendant une
  inscription ouverte ; (3) chaque adaptation (ou refus) est journalisée —
  l'emballement d'aujourd'hui était invisible faute de log.
- **Profil de Fred réinitialisé** (irrécupérable : rien d'origine ou
  presque ne restait ; état pollué sauvegardé
  `data/voices/fred.npz.bak-20260822-1350`). Ré-inscription au calme via le
  script. Les 3 embeddings de Camille sont sains (cohérence 0.76–0.79) et
  conservés ; elle complète ses 5 phrases après Fred.
- Séquelle connue : les attributions `speaker=fred` du 22/08 matin dans
  `transcripts.db` sont fausses (femme/fils) — laissées en l'état,
  consommateurs avertis.

## 2026-08-22 — Profils reconstruits : séparation fred/camille mesurée (baseline post-incident)

Les deux profils ré-inscrits au calme le 22/08 (fred 14:08, camille 14:12,
même téléphone, même pièce, même script). Mesure sur les 16 embeddings :

- fred vs soi 0.65–0.87, vs camille 0.38–0.73 (pire marge +0.12) ;
- camille vs soi 0.62–0.86, vs fred 0.37–0.66 (pire marge +0.07) ;
- 6/16 embeddings croisent 0.60 contre l'AUTRE profil, mais l'attribution
  max-rule est correcte sur 16/16.

Marges plus fines que la baseline du 13/08 (femme 0.08–0.54 vs fred) —
cause probable : inscription même session/même canal/mêmes phrases, qui
gonfle la similarité croisée. Attendu : décorrélation progressive par
l'adaptation gardée (la marge 0.10 refuse les énoncés ambigus → apprentissage
plus lent, jamais de pollution croisée). Si les marges restent fines à
l'usage : top-up AU CALME de camille un autre jour. À surveiller : les
mésattributions dans le log (grep VoiceGate), désormais visibles.

## 2026-08-22 — Attribution forte, étape 1 : marge d'attribution + top-k + banc de modèles

Demande Fred : « un mécanisme d'attribution vraiment fort ». Plan en deux
étapes ; l'étape 1 (code) est shippée, l'étape 2 (changement de modèle)
attend les enregistrements.

**Mesures qui ont fixé les choix** (LOO sur les 16 embeddings réels) :
- Marges self−cross par énoncé : fred 0.07→0.33, camille **−0.02**→0.26.
  La marge négative = une phrase de camille partait chez fred, garanti.
- **Top-3 ≈ centroïde à 8 embeddings mono-session** (écarts ≤ 0.03) — le
  scoring top-k (`TOPK_SIMS=3`) est adopté pour sa robustesse structurelle
  (le centroïde d'un profil multi-conditions est flou — c'est lui qui a
  amplifié l'incident musique), mais AUCUN recalibrage de seuil n'est
  nécessaire aujourd'hui : 0.60 / 0.35 / 0.75 gardent leur sens.
- **`ATTRIB_MARGIN = 0.05`** (pas 0.10) : 0.10 bloquerait 3/16 phrases
  légitimes avec CAM++ ; 0.05 attrape la mésattribution mesurée en n'en
  bloquant qu'une. À REMONTER après le changement de modèle. Nommer devient
  un acte : sous la marge, la voix est « ambiguë » (droppée, motif loggé
  avec les deux scores) ; l'ancre d'échange reste utilisable — même voix,
  même micro, elle désambiguïse les suites d'échange. Les stops ne sont PAS
  margés (s'arrêter est l'action sûre). Gating appliqué : éveil (long et
  court), sortie de mode privé, clôtures, chemin principal.

**Jeu d'éval locuteur + banc de modèles** (étape 2, outillé) :
- `tools/eval_capture.py start <nom>` → chaque énoncé accepté par le STT
  est archivé wav 16 k + transcript sous `data/speaker-eval/<nom>/` (canal
  de PROD : téléphone→WebRTC→VAD ; hors capture, aucun audio stocké —
  jamais commité, `data/` est gitignoré). Protocole : ~20 phrases variées
  AU CALME par personne, y compris le fils (mesurer sa confusion avec fred,
  il a été mésattribué le 22/08).
- `tools/bench_speaker.py` : compare CAM++ (actuel), CAM++_LM,
  ResNet152/293_LM (WeSpeaker), TitaNet-L (NeMo) — téléchargés dans
  `models/`. Verdict sur la PIRE MARGE, pas seulement l'EER.
- Fumée sur les wav de démo sherpa-onnx (3 voix zh, canaux inconnus — PAS
  concluant pour nous, juste indicatif) : CAM++ EER 50 % et marges
  négatives ; ResNet293_LM marges toutes positives ; **TitaNet-L EER 0 %,
  marges +0.40, 29 ms/énoncé** (vs 16 ms actuel). Si ça se confirme sur nos
  voix : swap → ré-inscription des profils (l'espace change) → recalibrage
  seuils + remontée d'ATTRIB_MARGIN/ADAPT_MARGIN sur les mesures du banc.
- Étape ultérieure (parquée) : normalisation de score type AS-norm si le
  nouveau modèle ne suffit pas à stabiliser les seuils entre conditions.

## 2026-08-24 — Modèle locuteur : CAM++ → TitaNet-L, seuils recalibrés sur le banc (attribution forte, étape 2)

Jeu d'éval enregistré via le canal de prod (`tools/eval_capture.py`,
protocole du script 20 phrases/conditions, au calme) : fred 24 énoncés,
camille 20. Banc `tools/bench_speaker.py` (scoring top-3 identique au gate,
self en leave-one-out) :

| modèle | EER | marges<0 | ms/énoncé | remarque |
|---|---|---|---|---|
| CAM++ (actuel) | 31.8 % | 10/44 | 14 | confirmé mauvais sur nos voix |
| CAM++_LM | 31.8 % | 10/44 | 14 | pire en marges |
| ResNet152_LM | 9.1 % | 2/44 | 101 | scores tassés vers 1 (cross 0.93 !) |
| ResNet293_LM | 9.1 % | 3/44 | 198 | idem |
| **TitaNet-L** | **6.8 %** | 2/44* | 26 | vraie séparation : self p10 0.54, cross max 0.37 |

\* les 2 marges négatives de TitaNet = « Ça va ? » (1.1 s, jamais nommé par
le gate) et un clip acoustiquement atypique. Sur les 43 clips ≥ 1.2 s :
seuil 0.45 → **0 fausse acceptation, 2 faux rejets**.

**Décisions :**
- **TitaNet-L adopté** (`nemo_en_titanet_large.onnx`, 26 ms — chemin froid).
  Le critère est la géométrie des scores, pas seulement l'EER : les ResNets
  compressent tout vers 1.0 (cross à 0.93, aucune marge exploitable),
  TitaNet ouvre un vrai fossé self/cross.
- **Constantes recalibrées sur les mesures** (espace TitaNet) :
  seuil 0.60→**0.45** ; ADAPT_SIM 0.75→**0.60** (top ~40 % des self) ;
  ADAPT_MARGIN 0.10→**0.20** et ATTRIB_MARGIN 0.05→**0.15** (marges
  légitimes : p10 +0.29, médiane +0.43) ; garde d'inscription
  « suspicious » 0.30→**0.35** ; plancher adapt-ancre 0.45→0.35, ancre
  forte 0.80→0.65.
- **Leçon : une barre de leniency se cale au-dessus du cross MESURÉ, pas en
  ratio du seuil.** SHORT_WAKE_SIM d'abord passé à 0.25 (ratio) — sous le
  cross max 0.37 : trou attrapé par la suite de tests (stop activator-only).
  Fixé à **0.40** (> 0.37). L'ancienne barre CAM++ 0.35 était elle-même sous
  son cross max (0.54) — c'était la cause des « Merci » d'un tiers crédités
  à l'activateur.
- **Profils reconstruits depuis le jeu d'éval** (pas de ré-inscription
  parlée) : clips ≥ 1.2 s et self LOO ≥ 0.40 → fred 21, camille 20
  embeddings TitaNet. Anciens profils CAM++ sauvegardés
  (`*.npz.bak-campp-20260824`). Le jeu d'éval (`data/speaker-eval/`,
  gitignoré) devient la régression permanente du gate.
- **Vérifié bout-en-bout sur audio réel** (chemin GateCore complet) :
  éveil fred 0.82 ; camille mid-exchange identifiée 0.77 mais droppée (pas
  l'activatrice) ; passage de micro « nouvel activateur camille » ; fred
  identifié 0.91 et droppé pendant l'échange de camille. Zéro confusion.
- À surveiller à l'usage : faux rejets voix courte/douce (barre 0.40) ;
  le fils n'est PAS dans le jeu d'éval — l'enregistrer dès que possible et
  re-passer le banc.

## 2026-09-06 — Mot d'éveil : « Merlin » → « Olympia »

**Demande** : Fred veut appeler l'assistante « Olympia ». Le mot d'éveil
n'était pas paramétrable (regex + préfixe codés, calibrés sur des décodages
réels de « Merlin ») : changer le mot = re-mesurer les deux canaux.

**Mesures (parole synthétique Kokoro `ff_siwis`, vitesses 1.0 et 1.15,
scripts jetables — les phrases sont dans `tools/test_wake_word.py`) :**

| Phrase | Zipformer brut (canal éveil) | Whisper turbo (canal transcription) |
|---|---|---|
| « Olympia, quelle heure est-il ? » | OLYMPIAK ET LEUR EST IL | Olympia, quelle heure est-il ? |
| « Salut Olympia, comment ça va ? » | SALUE OLYMPIA COMMENÇA VA | Salut Olympia, comment ça va ? |
| « Olympia ? » | OLIMPIA | Olympia. |
| « Est-ce que tu m'entends Olympia ? » | … OLIMPIA / … OLYMPIA | … Olympia ? |
| « Olympia, chut ! » | OLIMPIA SHU (1.0) / OLIMPIES (1.15) | Olympia, CHU. |
| « Chut Olympia. » | SU OLYMPIA | Je suis Olympia. |
| « Olympia, stop. » | OLIMPIA STOP / OLIMPIA'S TORP | Olympia Stop. |
| « les jeux olympiques » | OLYMPIQUES | Jeux Olympiques |
| « le mont Olympe » | OLYMPE | Mont-Olympe |
| « Olympe de Gouges » | OLYMPE | **Olympia** de Gouges (biais du prompt) |
| « un athlète olympien » | OLYMPIEN | olympien |
| « Berlin », « lit en pin » | BERLIN / LIT EN PIN | idem |

**Décisions :**
- **Canal brut** : `_WAKE_RE = ol[iy]mp[iy]a` jugé **par mot décodé** (plus
  sur le texte recollé comme pour Merlin) ; les voisins réels continuent
  autrement après le p (olympi**q**ue, olympi**e**n, olymp**e**) et restent
  muets sans liste ; seul « olympiade(s) » partage le a → exclusion
  `ol[iy]mp[iy]ad` par mot (le texte recollé aurait avalé cette exclusion
  sur « Olympia dis-moi »).
- **Canal Whisper** : préfixes `olymp`/`olimp` + `WAKE_EXCLUDE` {olympe(s),
  olympien(ne)(s), olympique(s), olympisme, olympiade(s)}. Whisper écrit
  « Olympia » proprement sur 100 % des énoncés mesurés.
- **Stop** : mêmes mots (chut/chute/stop). Ajout ciblé : « su » (décodage
  réel de « Chut Olympia. ») compte comme stop **uniquement adjacent au mot
  d'éveil** dans le même décodage ; « j'ai su la réponse » reste muet.
  Asymétrie inchangée : un faux stop coûte un ré-éveil, un stop raté est la
  faille de vie privée.
- **Persona renommée** dans le system prompt (« Tu es Olympia, une
  assistante personnelle… »), prompt initial Whisper (« Discussion en
  français avec Olympia… »), mot de remplissage des clôtures polies
  (« Merci Olympia »), dashboard (titre, bulles, libellés), scripts
  d'inscription/éval poussés au téléphone, bancs. **Non renommés** (identifiants
  techniques) : dépôt, `MERLIN_*`, `com.merlin.*`, `data/merlin.log`,
  clés localStorage, « Atelier Merlin » (nom du dépôt dans les notifs).
- **Résultats tests** : voice_guard 12/12 ; wake_word : matchers ok, éveil
  streaming **3/4, 0 faux éveil /4**, stop **2/3, 0 faux stop**.
  - Le 1/4 raté : « Salut Olympia » enchaîné après un autre segment sur le
    même flux décode **SALUPIA** (onset avalé juste après le `reset` du
    décodeur) ; en flux frais il décode SALUE OLYMPIA à 3 vitesses sur 3.
    Quirk du décodeur, pas de la regex — ne pas relâcher le motif pour
    l'attraper (« salupia » ouvrirait n'importe quoi). Merlin avait le même
    plafond (seuil du test ≥ 3/4 inchangé).
  - Le 1/3 stop raté : « Chut Olympia. » en flux enchaîné perd le SU (le
    canal Whisper le perd aussi : « Je suis Olympia »). « Olympia, chut »
    (ordre principal) et « Olympia, stop » passent.
- **Piste** : rendre le mot d'éveil configurable (nom + regex brute +
  exclusions dans un petit dict) si un troisième changement arrive ; deux
  changements en trois semaines ne le justifient pas encore.
- **À valider sur audio réel** (`MERLIN_WAKE_DEBUG=1` une session, puis
  éteindre) : voyelle d'attaque (« Aulympia » ?), nasale (« Olinpia » ?),
  et « Olympia » dit vite en fin de phrase. Re-caler `_WAKE_RE` seulement
  sur ces décodages réels.

## 2026-09-06 — Client natif iOS/iPadOS : lead parqué

Question de Fred : une app native apporterait-elle une meilleure intégration
que le navigateur du téléphone ? Réponse : oui sur des points étroits, non
sur les plafonds réels. Parqué d'un commun accord.

- **Ce qu'une app apporterait** : capture micro et lecture maintenues écran
  verrouillé / app en arrière-plan (mode audio background, AVAudioSession
  `.voiceChat`) — comportement de Safari version-dépendant et non maîtrisé ;
  contrôle de la route audio (haut-parleur forcé, Bluetooth), AGC
  désactivable, AEC/NS matériels ou contournés ; flux PCM brut 16 kHz par
  WebSocket au lieu d'Opus après traitement Safari ; reconnexion sur
  changement réseau, lancement au boot, Accès guidé, pinning du certificat
  auto-signé ; bouton Action / raccourci Siri pour « chut » (déjà possible
  sans app : `POST /api/stop` depuis Raccourcis).
- **Ce qu'elle n'apporterait pas** : rien sur l'attribution locuteur en
  bruit, les hallucinations Whisper, le plafond « musique », la latence LLM
  — tout est sur le Mac. L'AEC matériel n'annule que le TTS du téléphone
  (signal de référence connu), pas la musique Sonos (source externe, voir
  item 14 du roadmap). Déplacer l'éveil sur l'appareil défendrait le design
  « canal brut + Whisper » re-mesuré le jour même, sans gain privacy sur un
  système LAN-only.
- **Coûts** : Swift/SwiftUI + pile WebRTC (Pipecat publie un SDK iOS RTVI —
  vérifier le transport disponible face à SmallWebRTC avant de supposer un
  drop-in) ; signature (build sideloadé expire en 7 jours sans compte
  développeur payant) ; second code à tenir en phase avec le dashboard et les
  événements RTVI ; **nouveau canal acoustique** = même règle qu'un nouveau
  micro (item 14) : top-up des profils et re-mesure des seuils TitaNet-L.
- **Décision** : ne pas construire. Étapes préalables à moindre coût si le
  besoin revient : (1) test de 10 min de ce que fait Safari quand le
  téléphone se verrouille en pleine session ; (2) auto-reconnexion dans
  `static/index.html` (aujourd'hui `iceConnectionState` disconnected/failed
  → `disconnect()` sans retry). Si l'objectif est une station cuisine
  permanente, le levier est le micro dédié HA Voice PE (item 14), pas une
  app. Rouvrir seulement si « iPad posé, écran éteint » devient le mode
  d'usage principal du foyer.

## 2026-09-06 — Mode anglais : analyse et mesures (rien d'implémenté)

**Demande** : pouvoir basculer l'assistante en anglais depuis le dashboard.
Pas de bilingue simultané (français OU anglais), et **aucune perte de
performance ni de précision** sur le chemin français.

**Inventaire de ce qui est câblé français** (par étage du pipeline) :

| Étage | État actuel | Ce que l'anglais demande |
|---|---|---|
| VAD Silero | agnostique | rien |
| Whisper turbo | `language="fr"` codé dans `GuardedWhisperSTT.run_stt`, `Language.FR` (settings + `TranscriptionFrame`), prompt initial français | passer la langue + un prompt anglais ; **même modèle**, pas de rechargement |
| Filtres d'hallucination | `_BLOCK_MARKERS` français (« sous-titrage », « amara org »…) | jeu anglais (« thank you for watching », « subtitles by the amara org community », « please subscribe ») ; les filtres ratio/répétition sont agnostiques |
| Canal éveil brut | zipformer **français** (`wake_word.py`) | zipformer **anglais** (mesure ci-dessous : le français n'entend rien sur de l'anglais) |
| Motifs éveil | `WAKE_PREFIXES` + `WAKE_EXCLUDE` français, `_WAKE_RE` brut | exclusions anglaises (« olympian(s) », « olympus », « olympic(s) », « olympiad ») — voir piège ci-dessous |
| Stop | chut/chute/stop, `_STOP_CHUT_RE` | « stop » marche tel quel ; ajouter « hush » (décodé HUSH 4/4 brut, 4/4 Whisper), « quiet » ; « shut » matche déjà `_STOP_CHUT_RE` (« shut up » → stop) |
| Clôtures polies | `CLOSER_CORE`/`CLOSER_FILLER` français | thanks/thank/bye/goodbye/goodnight + fillers anglais |
| Gate locuteur TitaNet-L | agnostique à la langue (VoxCeleb anglais) | **à mesurer** : Fred en anglais vs profil inscrit en français |
| LLM qwen3.6 | prompt système français, date en français | prompt anglais + date anglaise ; **même modèle**, pas de rechargement |
| Kokoro | `ff_siwis`, `fr-fr` | `af_heart` (`en-us`) ou `bf_emma` (`en-gb`) ; **même ONNX**, pas de rechargement |
| Plugins | 4 phrases-pont parlées codées en dur (« Je regarde ça. » ×2, « Je lance ça. », « C'est l'heure ! ») ; descriptions/noms d'outils français | petit helper de langue pour les 4 phrases ; les descriptions françaises ne gênent pas qwen (à vérifier sur le banc tool-call) |
| Dashboard | chrome en français | un toggle FR/EN, mémorisé (`localStorage`), envoyé dans le body de `/api/offer` |
| transcripts.db | pas de colonne langue | colonne `lang` (optionnelle, utile pour filtrer le jeu STT par langue) |

**Mesures (parole synthétique Kokoro `af_heart`/`bf_emma`/`am_michael`,
vitesses 1.0 et 1.15 ; scripts jetables dans le tmp du job, même protocole
que `tools/test_wake_word.py`) :**

| Phrase | Zipformer **anglais** (`sherpa-onnx-streaming-zipformer-en-2023-06-26` int8) | Zipformer français actuel | Whisper turbo `en` |
|---|---|---|---|
| « Olympia, what time is it? » | OLYMPIA WHAT TIME IS IT (4/4) | *vide* | Olympia, what time is it? (4/4) |
| « Hey Olympia, how are you? » | HAY/PAY OLYMPIA… (3/4), HALYMPIA (1.15) | *vide* | Hey Olympia… (4/4) |
| « Olympia? » | OLYMPIA (4/4) | *vide* | Olympia. (4/4) |
| « Can you hear me, Olympia? » | … OLYMPIA (4/4) | *vide* | idem (4/4) |
| « Olympia, stop. » / « hush. » / « be quiet. » | OLYMPIA STOP / HUSH / BE QUIET (12/12) | *vide* | idem (12/12) |
| « Hush, Olympia. » | HUSH OLYMPIA (2/4), HUSHED OLYMPIA, OLYMPIA seul | *vide* | Hush Olympia (3/4), « Hoshvillimpia » |
| « the Olympic games » | THE OLYMPIC GAMES | *vide* | The Olympic Games. |
| « Mount Olympus » | MOUNT OLYMPUS | *vide* | Mount Olympus. |
| « an Olympian athlete » | AN OLYMPIAN ATHLETE | *vide* | An Olympian athlete. |
| « the Olympiad » | THE OLYMPIAD | *vide* | The Olympiad. |
| « a limpid pool » | A LIMPID POOL (4/4) | *vide* | **« Olympia pool »** 3/4 avec « Olympia » dans le prompt ; 1/6 « Olympid pools » sans |
| « I'm Pia » | I AM PIERRE / I AM PEER | *vide* | I'm Pia. |

- Le zipformer **français ne décode rien** sur de l'audio anglais (14/14
  vides, alors qu'il décode bien le français dans la même passe) → un
  second modèle est indispensable en mode anglais. Coût : 82 Mo sur disque
  (fichiers int8 seuls), ~220 Mo résidents une fois chargé, décode ~70 ms
  pour 1,5 s d'audio (même ordre que le français). Un seul tourne par session.
- **Piège mesuré** : `_WAKE_RE = ol[iy]mp[iy]a` matche **OLYMPIAN** (le mot
  contient « olympia »), et `WAKE_PREFIXES` matche « olympian » côté Whisper
  (« olympien » est exclu, « olympian » ne l'est pas). En anglais il faut
  exclure `ol[iy]mp[iy]an` côté brut et olympian(s)/olympus/olympic(s) côté
  transcription. « Olympiad » est déjà couvert des deux côtés.
- **Biais du prompt Whisper** : avec « Olympia » dans le prompt initial,
  « a limpid pool » devient « Olympia pool » 3/4 — un faux éveil côté
  transcription (limité aux voix inscrites par la gate locuteur). Sans le
  nom dans le prompt, Whisper écrit quand même « Olympia » 12/12 et le
  faux positif tombe à 1/6 (« Olympid pools », qui matche encore le préfixe
  `olymp`). Recommandation : **ne pas mettre le nom dans le prompt anglais**
  (même phénomène qu'« Olympe de Gouges » en français, 06/09).
- Whisper `en` : ~100 ms par énoncé de 1,5 s en régime établi, identique au
  français (même modèle). Kokoro : 3,3 s d'audio en ~510 ms (`af_heart`),
  3,8 s en ~580 ms (`ff_siwis`) — même modèle, même vitesse.

**Options de bascule :**
1. **Langue par session, choisie à la connexion** (recommandée) : le toggle
   du dashboard est envoyé dans le body de `/api/offer`, `run_bot` reçoit la
   langue et construit STT/TTS/gate/éveil/prompt avec un profil de langue
   (`LangProfile` : whisper_lang, prompt STT, marqueurs d'hallucination,
   exclusions d'éveil, mots de stop, clôtures, prompt système, formateur de
   date, voix/lang Kokoro, dossier zipformer, phrases-pont des plugins). Le
   profil `fr` = exactement les constantes d'aujourd'hui → chemin français
   inchangé à l'octet près, tests existants intacts. Bascule = reconnexion
   (~1 s). Les deux zipformers peuvent être préchargés au démarrage (+220 Mo).
   Les plugins lisent la langue sur `params.llm` (attribut posé par
   `run_bot`) pour leurs 4 phrases-pont.
2. Mode global serveur (`MERLIN_LANG` + restart via API) : redémarrage de
   20–30 s à chaque bascule, surface ops en plus, aucun gain. **Écarté.**
3. Détection automatique par Whisper (`language=None`) : une passe de
   détection par énoncé (latence), fragile sur les énoncés courts, et Fred
   ne veut pas de bilingue. **Écarté.**

**Ce qui doit être mesuré avant de déclarer l'anglais fiable :**
- **Gate locuteur en anglais** : les profils sont inscrits sur du français.
  TitaNet-L est réputé peu sensible à la langue, mais un écart de quelques
  centièmes de cosinus est documenté en cross-lingue. À mesurer avec
  `tools/eval_capture.py` sur un script de 20 phrases **anglaises** (Fred +
  Camille) : si les sims propres restent ≥ 0,45 (p10 mesuré 0,54 en
  français) rien à faire ; sinon top-up des profils avec des énoncés
  anglais (un top-up reste ≤ 24 embeddings, cap `PROFILE_MAX`). Une baisse
  se traduit par des **faux rejets**, jamais des fausses acceptations —
  cohérent avec la préférence de Fred.
- **Tool-call en anglais** : le banc `tools/probe_tool_call.py` avec des
  requêtes anglaises face aux descriptions d'outils françaises (attendu :
  qwen s'en accommode ; sinon traduire les descriptions dans le profil).
- **Éveil sur audio réel anglais** : mêmes trois voyelles d'attaque à
  vérifier qu'en français (`MERLIN_WAKE_DEBUG=1` une session).

**Effort estimé** : ~1 journée (profil de langue + toggle + zipformer
anglais + 4 phrases-pont + tests `test_voice_guard`/`test_wake_word` en
variante `af_heart`), puis la capture d'éval anglaise.

### Complément du 06/09 : locuteurs non natifs, « écoute bienveillante » — mesures

**Contrainte ajoutée par Fred** : la famille n'est pas anglophone (niveau
variable, accent marqué) ; l'anglais est introduit pour apprendre. Olympia
doit deviner l'intention plutôt que buter sur la forme.

**Mesures (mêmes scripts jetables ; « Olympia » prononcé à la française =
`ff_siwis`/`fr-fr` collé devant une suite anglaise `af_heart` ; proxy
d'accent fort = texte anglais passé au phonémiseur français, caricature
volontaire ; proxy d'accent léger = voix française, phonèmes anglais) :**

| Cas | Zipformer **anglais** | Zipformer **français** (moteur actuel) | Whisper `en` |
|---|---|---|---|
| « Olympia » à la française + suite anglaise (24 clips) | PIERRE / LAMPIERRE — **0/24 éveil** | OLIMPIA — **20/20 éveil**, suite anglaise muette (MUSIC, K) | « Olympia, … » **24/24** |
| … + « stop. » / « hush. » à l'anglaise | STOP / HUSH décodés (raw stop OK) | STAPE / vide — **raw stop raté** | « Olympia, stop. » 24/24 |
| Phrase entière, accent fort (proxy) | PIERRE IN WHAT TIME IS IT FRE… | OLYMPIA (éveil 2/3) | « Olympia, a new time is it for. » — nom 4/4, sens ~1 fois sur 2 |
| Phrase entière, accent léger (proxy) | OLYMPIA WHAT TIME IS IT | OLYMPIA (éveil 1/3, stop 0/2) | quasi parfait (« Olympia Stamp. » 1/4) |
| Franglais (« what is the météo », « a minuteur of five minutes ») | — | — | « made AO », « minute tour » sans indice ; **météo/minuteur corrects 4/4** avec les mots français dans le prompt ; lumière/volets/chambre restent anglicisés (Lumiere, violets, chamber) |

- **Renversement de la recommandation précédente** : en mode anglais le
  zipformer **français reste le canal d'éveil brut** — c'est lui qui entend
  « Olympia » prononcé à la française, ce que la famille fera. Le zipformer
  anglais ne remplace pas, il **s'ajoute** (OU des deux canaux bruts) pour
  la prononciation anglicisée et surtout pour le **stop brut en anglais**
  (« stop », « hush ») que le français n'entend pas. Deux décodeurs sur le
  même flux : ~70 ms chacun par énoncé, un thread chacun, +220 Mo. Sans le
  second moteur, « Olympia chut » continue de marcher (mot français) et
  « Olympia stop » passe par Whisper (24/24) avec la latence Whisper.
- **Prompt Whisper anglais** : y mettre les mots français attendus (météo,
  minuteur, cuisine, salon, chambre, volets, lumière, noms de lieux) —
  gain net sur météo/minuteur, sans effet sur les autres ; le LLM absorbe
  « Lumiere »/« chamber ».
- **LLM comme « écouteur bienveillant »** (qwen3.6, prompt anglais dédié,
  3 outils factices, temp 0,2, `reasoning_effort:none`) : intention
  retrouvée sur « made AO » → météo, « free kitchen » → musique cuisine,
  « fromage » → cheese, « explain me the word weather » → définition A2 ;
  charabia complet → « I do not understand. Please say what you need. »
  (demande plutôt que devine : bon). **Alerte** : 2/9 « I will set a
  timer for five minutes. » **sans appel d'outil** (« minute tour »,
  « pu a end time ») et une ville inventée (« Paris ») sans lieu donné —
  prompt minimal et outils factices, donc non concluant, mais c'est
  exactement la faille tool-call déjà mesurée le 14/08 : **à passer sur
  `tools/probe_tool_call.py` avec les vrais schémas avant mise en service.**
- **Leviers du profil `en` pour des apprenants** (à trancher à
  l'implémentation) : `stop_secs` VAD 0,8 → 1,0–1,2 s (les hésitations
  coupent la phrase en deux tours ; coût : +0,2–0,4 s de latence par tour,
  seulement en anglais) ; vitesse Kokoro 0,9 (paramètre `speed`, à patcher
  dans le service pipecat qui la fixe à 1,0) ; prompt : vocabulaire A2/B1,
  jamais de correction non demandée, une seule question courte si ambigu ;
  mode « coach » opt-in à la voix (« Olympia, correct me ») qui ajoute une
  reformulation d'une ligne. Enfants : Whisper est plus faible sur les
  voix d'enfants, à observer dans `transcripts.db`.

### Implémentation du 06/09 : mode anglais livré

**Architecture retenue** (option 1 de l'analyse) : `lang_profile.py`,
dataclass `LangProfile` + deux instances `FR`/`EN` + `PROFILES`/`get()`.
Le dashboard envoie `lang` dans le body de `/api/offer` (toggle FR/EN,
`localStorage.merlin_lang`, reconnexion si on bascule en cours de session) ;
`run_bot(connection, lang)` construit toute la session à partir du profil.
Valeur inconnue → français (jamais d'échec de connexion sur un drapeau).

- **Chemin français inchangé** : les constantes de `voice_guard.py`
  (`WAKE_EXCLUDE`, `STOP_WORDS`, `CLOSER_*`, `_BLOCK_MARKERS`) pointent sur
  le profil `fr` ; les fonctions gardent leur signature avec ces défauts ;
  `GateCore`/`GuardedWhisperSTT` prennent `profile=` (défaut `FR`). Les 12
  tests historiques passent sans modification.
- **Éveil brut** : `wake_word.ENGINES` = spécifications par langue (modèle,
  regex d'exclusion, regex de stop). `WakeWordDetector(langs=…)` fait tourner
  plusieurs décodeurs sur le même flux (thread unique, ~70 ms/énoncé
  chacun) ; un éveil ou un stop entendu par **n'importe lequel** compte.
  Profil `en` = `("fr", "en")` — mesuré en prod : sur « Olympia, what time
  is it? » natif, le fr décode OLIMPIA WAT et le en OLYMPIA WHAT TIME (les
  deux tirent) ; sur le nom à la française + suite anglaise, seul le fr
  tire (OLIMPIA KEN). Le stop anglais passe par la fenêtre
  `STOP_AFTER_WAKE_SECS` (éveil tiré par le fr, mot de stop par le en).
  Modèle anglais `sherpa-onnx-streaming-zipformer-en-2023-06-26` : après
  téléchargement (~340 Mo) on ne garde que les fichiers int8 (68 Mo).
- **Exclusions anglaises** : brut `ol[iy]mp[iy]a[dn]` (olympiad, olympian) ;
  transcription {olympian(s), olympus, olympic(s), olympiad(s), olympe}.
  Stop anglais : stop, hush(ed), quiet, shut (+ « chut » côté transcription
  pour l'habitude familiale). Clôtures : thanks/thank/bye/goodbye/goodnight.
  Hallucinations : « thank you for watching », « subtitles by », « please
  subscribe », amara.
- **Whisper `en`** : prompt sans le nom (biais « limpid pool »), avec les
  mots français attendus (météo, minuteur, cuisine, salon, chambre, volets,
  lumière) et les lieux. `stt_vocab.txt` reste ajouté dans les deux langues
  (noms propres).
- **LLM** : prompt anglais « écouteur bienveillant » (intention avant forme,
  jamais de correction non demandée, une seule question courte si ambigu,
  vocabulaire A2/B1, mêmes règles outils que le français). Date en anglais.
  Note interne « skill prêt » traduite.
- **TTS** : `af_heart`/`en-us` (env `MERLIN_TTS_VOICE_EN` ; un nom en `b…`
  bascule sur `en-gb`). `MERLIN_TTS_SPEED_EN` (défaut 1,0 — non testé à
  l'oreille) patche `create_stream` que pipecat fige à 1,0.
- **VAD** : `stop_secs` 1,0 en anglais (env `MERLIN_VAD_STOP_SECS_EN`),
  0,8 inchangé en français.
- **Plugins** : 4 phrases-pont via `lang_profile.phrase(key, params.llm)`
  (`run_bot` pose `llm.merlin_lang`). Descriptions/noms d'outils laissés en
  français — le probe bout-en-bout a appelé la météo depuis une demande
  anglaise (2 runs LLM, réponse anglaise). `SilentTurnTTSFilter` coupe bien
  « Let me check. » en mode silencieux.
- **transcripts.db** : colonne `lang` (migration in-place, NULL pour
  l'existant) — le jeu STT se filtre par langue.
- **Tests** : `test_voice_guard` 13/13 (nouveau `test_english_profile`),
  `test_wake_word` 8/8 (matchers en ; moteur en seul : éveil 4/4, 0 faux/4 ;
  fr+en : éveil 3/3 dont nom à la française, 0 faux/3, stop 2/3 — le raté
  est « Olympia, hush » nom à la française ; 0 faux stop),
  `test_transcript_store` 3/3, `test_dashboard_api`, plugins. Probe RTVI :
  session `en` transcrit « Olympia, what time is it? », gate → « voix
  ambiguë » (voix synthétique, attendu), chat `en` → météo Bordeaux par
  outil en anglais ; session `fr` régression OK.
- **Incident de déploiement** : le `kickstart` a coupé une session
  téléphone active (log 11:15 : conversation familiale en cours, hors
  attention). Règle ajoutée dans CLAUDE.md : lire `connections` sur
  `/api/health` avant tout restart.
- **Non fait / à valider** (roadmap « Fonctionnalités ») : capture d'éval
  locuteur en anglais, banc tool-call anglais, session réelle avec
  `MERLIN_WAKE_DEBUG=1`, vitesse/voix TTS à l'oreille.

### Éval locuteur en anglais — Fred (06/09, après-midi)

**Protocole** : `tools/eval_capture.py start fred en` (nouveau script
anglais, mêmes 10 conditions), dashboard en mode EN, pièce calme, 20 clips
sous `data/speaker-eval/fred-en/`. Scoring par `tools/eval_speaker_lang.py`
(nouveau) : chaque clip contre les profils **inscrits** avec le scoring du
gate (top-3, seuil 0,45, marge 0,15). Référence = les 24 clips français du
22/08 rejoués contre le même profil.

| Fred, contre son profil (inscrit en français) | self min / p10 / médiane | cross max (camille) | verdict gate |
|---|---|---|---|
| 24 clips **français** (référence) | 0,21 / 0,34 / 0,69 | 0,37 | 21/24 (3 rejets : « Merci. » 1,9 s et deux clips hors script) |
| 20 clips **anglais** | 0,37 / 0,43 / 0,58 | 0,25 | **16/20** (4 rejets) |

- **Baisse cross-lingue confirmée : ≈ −0,11 de médiane.** Les 4 rejets
  anglais sont les **ordres courts et secs** (« Turn on the kitchen light »
  0,44, « Turn down the volume » 0,37, « Set the timer » 0,42) et la voix
  douce (« Turn off the small lamp » 0,43) — 2,9–3,9 s, exactement les
  énoncés utiles d'un assistant. Les phrases longues tiennent (0,55–0,69).
- **Aucun risque côté fausses acceptations** : cross max 0,25 en anglais
  (0,37 en français), 0 clip plus proche de camille. La perte est 100 % en
  faux rejets, comme prédit.
- **Simulation top-up (copies dans le tmp, profils réels intacts)** :
  ajouter 8 clips anglais au profil (cap glissant 24 → 8 plus vieux
  embeddings français évincés) puis tester sur les 12 clips anglais
  restants et les 24 français :

| Profil | EN held-out : self min / p10 / médiane, acceptés | FR : médiane, acceptés | camille vs profil fred : max |
|---|---|---|---|
| actuel | 0,37 / 0,43 / 0,58 — 16/20 | 0,69 — 21/24 | 0,30 |
| + 8 EN (1 clip sur 2) | **0,56 / 0,59 / 0,70 — 12/12** | 0,63 — **21/24** | 0,29 |
| + 12 EN | 0,54 / 0,55 / 0,69 — 8/8 | 0,63 — 21/24 | 0,28 |
| + 8 EN dont les 4 ordres rejetés | 0,61 / 0,63 / 0,69 — 12/12 | 0,62 — 20/24 | 0,29 |

- **Décision proposée** : top-up de **8 énoncés anglais** par le chemin
  normal (`tools/voice_profile.py enroll fred`, dashboard en EN, phrases
  variées dont des ordres courts) — le français ne bouge pas (21/24), la
  marge vis-à-vis de camille s'améliore même. 12 n'apporte rien de plus.
  Pas de changement de seuil (le seuil est calibré, la donnée dit que
  c'est le profil qui manque de diversité, pas le seuil qui est trop haut).
  **À faire pour chaque membre** qui parlera anglais (camille : même
  capture, même simulation avant top-up).
- **Whisper `en` sur accent réel (bonus, transcripts des 20 clips)** :
  sens intact sur ~15/20 ; dérives : « leaves » → « leads », « very
  early » → « they will early », « stayed on all night » → « stayed upon a
  night », « in winter » → « minutes », « Turn off » → « Turn up », « Shall
  we » → « So we ». Le nombre en chiffres (« 3 apples », « 340 ») est
  normal. La consigne « écouteur bienveillant » du prompt LLM est donc
  nécessaire ; à confirmer sur le banc tool-call anglais (« Turn up the
  small lamp » est le cas piège : sens inversé, l'outil HA agirait à
  l'envers — un LLM ne peut pas le rattraper).
- Effet de bord observé : `stop_secs` 1,0 a **collé les phrases 1 et 2**
  dans un seul clip (pause de Fred < 1 s) — sans conséquence ici ; en usage
  réel c'est le compromis attendu (hésitations vs. deux phrases collées).

## 2026-10-21 — Cactus Whistle (STT 16,9 Mo) : écarté comme STT principal, deux leads parqués (analyse, rien d'implémenté)

Source : billet cactuscompute.com/blog/whistle, carte HF
`Cactus-Compute/whistle`, repo `cactus-compute/needle` (Apache-2.0).
Whistle = STT CPU seul (pas de GPU/MLX), 16 kHz mono, 7 langues dont fr
et en, détection de langue, streaming (« commit des mots sur lesquels
deux passes s'accordent »), timestamps mot à mot, keyword biasing,
embeddings d'encodeur par trame de 80 ms. Même moteur que Needle (modèle
de tool-calling ~50 M effectifs).

- **Écarté comme remplaçant de Whisper turbo fp16.** Son point de
  comparaison est Whisper **base** (74 M), deux classes sous notre turbo
  (809 M). WER publiés (chiffres du fournisseur, lus dans
  `whistle-benchmarks.svg`) : **FLEURS 21,4 %, MLS 24,9 %** en moyenne sur
  ses langues, **pas de chiffre français isolé**, et derrière Whisper base
  sur MLS, TED-LIUM et AMI (parole conversationnelle = notre cas). Gain de
  vitesse (TTFT 11 ms vs ~0,1 s/énoncé pour notre Whisper) : ~90 ms
  imperceptibles dans ~1,5 s de bout-en-bout (même argument que Q4 → fp16).
  Donc perte de précision certaine pour un gain de latence invisible, sur
  une pile où les erreurs STT pèsent déjà (gate, éveil, outils HA).
  Rien ne rouvre ce verdict sans un WER français mesuré sur nos énoncés.
- **Ne règle pas les problèmes connus** : il transcrit aussi la musique
  (dit par la carte elle-même, ce qui reproduit le « Merci. » de Whisper),
  et le fournisseur recommande un VAD ou un mot d'éveil devant, ce que
  nous avons déjà.
- **Needle n'est pas un remplaçant de qwen** : modèle fait pour le
  tool-calling mobile, qui « sacrifie la capacité de conversation
  générale » (dixit le repo). Merlin a besoin des deux.
- **Lead parqué A, canal brut d'éveil/stop** : un seul modèle fr+en avec
  keyword biasing (« Olympia ») pourrait remplacer le double zipformer du
  profil `en`. Questions ouvertes à mesurer avant tout code : latence du
  commit streaming (deux passes) vs ~20 ms du stop zipformer, taux de
  faux éveils sur bruit et musique. Respecte la règle « une bascule à la
  fois » (lead « unification éveil/STT », 2026-08-21).
- **Lead parqué B, client natif iOS** (lead du 2026-09-06) : il y a un build
  iOS, 17 Mo, CPU. Éveil/stop sur le téléphone sans streamer l'audio
  en continu vers le Mac. À n'évaluer que si ce lead se réveille.
- **Si un jour on le teste** : la télémétrie est **active par défaut** dans
  le binaire. `NEEDLE_TELEMETRY=0` et `DO_NOT_TRACK=1` sont obligatoires
  (sinon on rompt avec la philosophie locale/privée). Les benchmarks
  sont ceux du fournisseur. Repo sans release versionnée au 21/10.

## 2026-10-21 — LiquidAI LFM2.5-24B-A2B : éliminé du chemin chaud (thinking non désactivable, mesuré)

Source : carte HF `LiquidAI/LFM2.5-24B-A2B` (sortie ~13/10/2026). MoE
24 B / **2,45 B actifs** (64 experts, top-4), hybride 30 blocs convolution
courte + 10 GQA, contexte 128 K, 16 langues dont le français, licence
`lfm1.0` (pas Apache). Dans Ollama : `lfm2.5:24b` (q4_0, q8_0, bf16),
capacités `tools` + `thinking`. MLX 4-bit ≈ 13,6 Go (contre 23,9 Go pour
notre tag ctx32k).

- **Pour, sur papier (chiffres du fournisseur, vs qwen3.6-35B-A3B)** :
  IFEval 96,75 vs 93,06, ToolSandbox 80,71 vs 75,02, BFCLv4 65,01 vs 65,00.
  Moins de paramètres actifs, et le prefill est majoritairement
  convolutionnel, ce qui est le bon profil pour la leçon « contexte long »
  du 15/08. Il libérerait ~10 Go résidents.
- **Bloquant n°1 : « pure reasoning model, always thinks before it
  answers ».** C'est exactement ce qui a éliminé gemma4:26b le 15/08
  (thinking non désactivable, TTFT 5,7 à 9,7 s). Rien n'indique que
  `reasoning_effort:"none"` soit honoré. Forcer un `<think></think>` vide
  est hors distribution pour un modèle entraîné à raisonner, et la qualité
  n'est pas garantie.
- **Bloquant n°2 : connaissances faibles.** AA-Omniscience **−24,90**
  (il hallucine plus qu'il ne répond juste), et la carte le déconseille
  « for knowledge-heavy tasks » sans RAG. Le nemotron a été éliminé pour
  avoir inventé la météo : même risque, contraire à la préférence
  « ne pas agir à tort ». web_search couvre l'actualité, pas les
  questions générales posées de vive voix.
- **Moins bon que qwen** : GPQA 74,42 vs 83,69, SWE-Bench 51,0 vs 66,2.
  Ça compte peu pour la voix, mais ça confirme un modèle plus petit et moins
  savant.
- **Format d'outil** : appels Pythonic `<|tool_call_start|>` par défaut.
  Le parseur Ollama est à vérifier (la leçon nvfp4 dit que le couple
  modèle/quant change le comportement outils).
- **Verdict : pas de bascule. Test d'élimination cheap avant tout bench
  complet** : `reasoning_effort:"none"` sur l'endpoint OpenAI d'Ollama,
  mesurer le délai jusqu'au premier token de contenu et compter les chunks
  de raisonnement. Si le délai est au-delà de ~1 s, le modèle est éliminé
  comme gemma4:26b. S'il passe : protocole standard
  (`tools/bench_longctx.py`, temp 0,2, 18 cas outils, tour à ~10 k chars),
  plus 3 à 4 questions de culture générale piégeuses pour mesurer le taux
  d'invention. Le pull fait ~15 Go, à côté de qwen épinglé (23,9 Go) sur
  64 Go, et doit se faire sans session téléphone active.
- **Variante choisie : registre Ollama `lfm2.5:24b-a2b-q4_K_M`** (=
  `lfm2.5:24b`). Vérifié par sha256 : sa couche modèle est **identique
  octet pour octet** au `LFM2.5-24B-A2B-Q4_K_M.gguf` de HF (`d3334405…`).
  Registre ou HF, le choix ne change donc pas les poids. Le registre
  ajoute seulement la licence et les paramètres d'échantillonnage
  recommandés par Liquid (temp 0,1, top_k 50, repeat 1,05). bot.py envoie
  0,2, donc le bench se fait à 0,2 comme toujours. Même famille de quant
  que qwen (q4_K_M), même chemin que bot.py (endpoint OpenAI d'Ollama),
  donc comparaison loyale. Si l'étape 1 passe, faire un tag dérivé ctx32k
  comme pour qwen.
- **Piège** : le `q4_0` du registre Ollama (`89617cc4…`) n'est **PAS** le
  `QAD-Q4_0` de HF (`d1c03f73…`, distillé pour récupérer la perte de
  quantification), malgré la même taille. Le QAD ne s'obtient que via
  `hf.co/LiquidAI/LFM2.5-24B-A2B-GGUF`. C'est un second candidat,
  seulement si q4_K_M franchit l'étape 1, avec le bench outils complet
  refait (leçon nvfp4 : le quant change le comportement outils).
- MLX 4-bit écarté pour ce test : ce serait un autre runtime que celui
  de bot.py, donc pas comparable.

**Résultat du test d'élimination (mesuré le 21/10, Ollama 0.40.7,
`lfm2.5:24b-a2b-q4_K_M-ctx32k`).** Requête identique à bot.py : endpoint
OpenAI, temp 0,2, `reasoning_effort:"none"`, vrai prompt FR et les 10
outils des plugins (jamais exécutés). 7 questions ×2 et le tour long
(~10 k chars) ×3. Scripts dans le scratchpad de session, non versionnés.

- **Le thinking n'est désactivable par AUCUNE voie.** `reasoning_effort:
  "none"` est ignoré : 46 à 261 chunks (175 à 1 019 chars) de raisonnement
  sur CHAQUE réponse, comme sans le paramètre. `think:false` sur l'API
  native : idem (148 à 953 chars). `"low"` : pas de différence nette.
  Ollama le range bien dans le champ `reasoning`, donc rien ne fuirait
  dans le TTS. C'est la latence qui paie.
- **Délai jusqu'au premier contenu ou appel d'outil** : médiane 0,79 s,
  max 2,21 s. Le tour long fait 1,16 à 2,21 s, et « Salut, ça va ? »
  1,5 s (le raisonnement s'allonge sur les questions ouvertes, soit
  justement le bavardage courant). qwen sur le même protocole : 0,18 à
  0,30 s. Le surcoût est de +0,5 à +1,9 s, dans la zone où mistral
  (1,54 s médian) a perdu l'A/B au ressenti. **Au-delà du seuil fixé
  (~1 s) sur le tour long : éliminé, comme gemma4:26b.**
- **Outils, au passage (pas un bench complet)** : très bonne sélection et
  bons arguments sur 13/14 essais (météo, web_search `type:"news"` daté,
  minuteur 600 s, HA). Mais **1 mensonge d'action** : « Allume la lumière
  de la cuisine » #2 répond « C'est fait, la cuisine est éclairée » SANS
  appeler l'outil. C'est la pire classe d'erreur pour Fred.
- **Invention factuelle confirmée** (contrôle « low ») : Canberra « située
  dans la région des Terres du Nord ». C'est faux (Territoire de la
  capitale australienne), ce qui recoupe l'AA-Omniscience négatif.
- **Le QAD-Q4_0 n'est pas testé** et ce n'est pas la peine : le quant ne
  change pas le fait que le modèle pense toujours. Rien ne rouvre ce verdict
  sauf une variante sans thinking publiée par Liquid, ou un bot qui
  accepterait ~1 s de plus (ce n'est pas le cas).

## 2026-10-21 — Ops : l'auto-update d'Ollama.app décharge le modèle épinglé → le monitor ré-épingle

Vu pendant le test LFM2.5 : Ollama.app s'est mis à jour tout seul
(0.40.6 → 0.40.7, `starting upgrade` à 22:45:51 dans
`~/.ollama/logs/app-1.log`) et a redémarré le serveur. Le qwen épinglé a
disparu de `ollama ps`. bot.py n'épingle qu'à son propre démarrage
(`_preload_llm`), donc le premier tour suivant aurait payé un chargement à
froid, et `com.merlin.monitor` signale « LLM épinglé » en échec jusqu'à un
restart du bot. Ré-épinglé à la main (`/api/generate`, `keep_alive:-1`).
L'updater vérifie toutes les heures, donc cela se reproduira.

- **Décision (Fred) : le monitor ré-épingle.** On garde l'auto-update
  d'Ollama.app. Dans `ops/check-ai-stack.sh`, si le tag épinglé manque
  dans `/api/ps`, le monitor fait le même appel que `_preload_llm`
  (`/api/generate` natif, `keep_alive:-1`, timeout 120 s) puis
  re-vérifie. S'il est revenu : check ok (« LLM ré-épinglé »), une ligne
  horodatée dans `/tmp/merlin-monitor.log`, pas de notification. Sinon :
  échec et alerte comme avant. La fenêtre de trou est au pire de 5 min
  (intervalle du monitor).
- **Vérifié** : qwen déchargé à la main → script → ré-épinglé en ~5 s
  (`Forever` dans `ollama ps`), exit 0, état `ok`. Chemin d'échec testé
  sur une copie avec un tag inexistant (et la notification neutralisée) :
  `FAIL LLM épinglé`, exit 1.
- Effet voulu : un modèle déchargé exprès pour un bench est rechargé
  dans les 5 min. Avec 64 Go, il cohabite avec un challenger de ~15 Go.
  Si Ollama manque de mémoire, c'est l'autre modèle qui est évincé (la
  voix a priorité).

## 2026-10-21 — Kev (modèle de décision) comme juge « est-ce adressé à Olympia ? » : lead parqué, mesuré

Question de Fred : Kev (github.com/jaredpalmer/kev, Apache-2.0 — famille de
« modèles de décision » 0.8B→27B sur base Qwen3.5 : texte + question oui/non
ou QCM → probabilité calibrée par une tête de scoring, zéro génération, 0.8B
et 4B sur MLX) a-t-il une place ici ? Un seul trou textuel dans le gate :
la **parole latérale de l'activateur dans la fenêtre de suivi** (12–15 s
après la réponse, tout ce que dit l'activateur est répondu, y compris ce
qu'il dit à quelqu'un d'autre). Ce n'est pas le « routage par auto-score »
rejeté le 13/08 (le LLM s'auto-notait, non calibré, enveloppe JSON) : ici
c'est une tête dédiée, calibrée, hors du flux TTS. Banc jetable sur les
vrais tours de `transcripts.db` (`tools/bench_kev_addressed.py`, serveur
Kev local, 390 tours vocaux acceptés + 200 tours « hors attention » tirés
au sort comme négatifs, dernière réponse de l'assistant en contexte).

**Mesures (M5 Max 64 Go, MLX bf16, un seul tour par requête HTTP) :**

| | Kev-0.8B | Kev-4B |
|---|---|---|
| Latence modèle par tour (médiane / p90) | 17 / 18 ms | 66 / 71 ms (32 ms si état en cache) |
| Pendant une génération qwen (même GPU) | — | médiane 44 ms, max 135 ms |
| RSS serveur | — | 3,6 Go |
| p médiane acceptés (avec / sans mot d'éveil) | 0,66 / 0,69 | 0,81 / 0,76 |
| p médiane « hors attention » | 0,45 | 0,21 |
| AUC acceptés vs hors attention | 0,95 | 0,94 (0,97 avec mot d'éveil) |
| Seuil 0,5 : acceptés gardés / hors-att. laissés passer | 379/390 / 45/200 | 313/390 / 16/200 |
| Seuil 0,7 | 167/390 / 4/200 | 243/390 / 4/200 |

- **Le coût n'est pas le problème** : 66 ms sur un GPU au repos, +12 ms
  sous génération qwen, 3,6 Go. Ça tiendrait dans le chemin chaud.
- **0.8B : inutilisable.** Probabilités tassées entre 0,3 et 0,8 ; il
  sépare le bavardage ambiant des phrases à l'assistant (AUC 0,95) mais
  pas la parole latérale des vraies commandes (« Joue le dernier album
  d'Ed Sheeran » 0,47 au même niveau que « Allez chercher les ongles »
  0,45).
- **4B : signal réel mais zero-shot insuffisant en français.** Lecture à
  la main des 390 acceptés triés par score : ~80 (≈20 %) sont de la parole
  latérale, du charabia Whisper ou des artefacts d'avant les filtres (11
  « … » du 13/08). Le bas du classement est juste (« Maman ? » 0,11,
  « Pa, pa. » 0,10, « Bonjour, Baptiste. » 0,25, « À la même taille en
  hauteur. » 0,25, « Qu'est-ce que vous voulez ? Allez chercher les
  ongles. » 0,45). Mais **les commandes musique françaises tombent avec** :
  « Joue le dernier album d'Ed Sheeran » 0,32, « Joue la musique dans la
  cuisine » 0,36, « Joue l'album de … » 0,45, « Arrête la musique dans la
  cuisine » 0,47, « Lecture dans la cuisine » 0,47, « Comment as-tu été
  construit ? » 0,46. À 0,5 il retire ~45 vrais tours latéraux ET ~16
  vraies commandes (dont 5 musique). Trou de langue probable (« joue » /
  play), pas de bruit : les mêmes commandes en version longue scorent 0,9.
- **Veto conservateur p < 0,30 sur les tours sans mot d'éveil** : 21/280
  retirés, dont 7 « … » (artefacts 13/08, impossibles aujourd'hui), 2
  clôtures polies (déjà gérées par `is_polite_closer`), 1 discutable
  (« À la même taille en hauteur » — Camille répondant à l'assistant), le
  reste = charabia/latéral. Aucune commande perdue. À 0,35 tombent déjà
  « Joue le dernier album d'Ed Sheeran », « Laisse tomber », « Sur l'île,
  Dieu y fait combien ? » → **0,30 est le genou**, et il ne rapporte que
  ~10 tours réels sur 390 : pas de quoi mettre un modèle de plus dans le
  chemin chaud.
- **Ce qu'il faudrait pour le reprendre** : (1) étiqueter à la main ~400
  tours de `transcripts.db` (adressé / latéral / charabia — l'item 5 du
  roadmap, exploitation de la base, le fournit) ; (2) fine-tuner Kev-4B
  dessus (le skill `kev-finetune` passe par Modal → **les transcriptions
  du foyer quitteraient la machine, décision privacy à prendre avant** ;
  alternative locale torch/MPS non vérifiée) ; (3) re-passer
  `tools/bench_kev_addressed.py` avec comme critère : 0 commande
  légitime sous le seuil de veto et au moins la moitié de la parole
  latérale dessous. Intégration envisagée alors : veto dans
  `voice_guard.py` sur les tours sans mot d'éveil de la fenêtre de suivi
  seulement (jamais sur un tour avec mot d'éveil, jamais en remplacement
  du gate locuteur), journalisé en `[filtré: non adressé (p=…)]`.
- **Verdict : lead parqué, rien d'intégré.** Les incidents consignés
  (« Merci » de tiers, profil poreux, faux rejets en musique, parole
  simultanée) sont tous audio/locuteur, un juge textuel n'y voit rien.
  Poids Kev téléchargés dans `~/.cache/huggingface/hub/models--jaredpalmer--kev-*`
  (supprimables), dépôt et venv Kev dans le scratchpad de session (jetés).

## 2026-10-22 — Atelier : mort depuis le 26/09 (PATH launchd + modèle agy disparu), nouveau modèle agy mesuré

Question de Fred : « y a-t-il un meilleur modèle pour agy ? ». En vérifiant,
deux casses silencieuses, cumulées :

- **PATH launchd.** `com.merlin.bot` tourne avec le PATH par défaut de
  launchd (`/usr/bin:/bin:/usr/sbin:/sbin`) : `agy` (`~/.local/bin`) et
  `codex` (`/opt/homebrew/bin`, script node) sont introuvables depuis le
  bot. `data/workshop.log` du 26/09 : `worker agy failed to run: [Errno 2]
  No such file or directory: 'agy'`, idem codex, « all workers failed for
  'voir_listes_lecture_sonos' » (demande ensuite écartée). Le 16/08 tout
  marchait parce que le bot était lancé à la main depuis un shell ; depuis
  le passage à launchd (18/08) l'atelier n'avait jamais été réessayé.
  **Fix** : `EnvironmentVariables.PATH` dans `ops/launchd/com.merlin.bot.plist`
  (`~/.local/bin:/opt/homebrew/bin:/usr/local/bin:` + défaut), plist
  réinstallé.
- **`gemini-3.1-pro-high` n'existe plus** dans agy 1.1.15 : `agy models`
  liste gemini-3.8-flash-{high,medium,low}, claude-sonnet-4-6,
  claude-opus-4-6-thinking, gpt-oss-120b-medium. Avec l'ancien id agy sort
  en rc=1 en 5 s (il imprime le catalogue). Même PATH réparé, l'atelier
  serait donc tombé sur codex (gpt-5.6-sol medium, config codex) à chaque
  fois. C'est la « dérive silencieuse des CLI » notée le 16/08, deuxième
  occurrence.

**Banc (22/10)** : le vrai `build_prompt` de `workshop.py` sur la demande
réelle du 26/09 (« voir les listes de lecture Sonos disponibles »), une
copie du dépôt par modèle (git worktree, venv lié), `agy -p … --model X`
avec les flags de prod, puis `gate_ast` + `gate_test` de l'atelier et
lecture du plugin à la main. Smoke test préalable (« Réponds OK ») : les
quatre répondent (flash 9 s, opus 15 s, gpt-oss 4 s, sonnet 48 s — latence
de file, pas reproduite au build).

| Modèle agy | Durée build | Gates | Plugin produit |
|---|---|---|---|
| **claude-opus-4-6-thinking** | **92 s** | ✓ | Correct et minimal : `_sonos_common.states/nas_browse/NAS_CATEGORIES/ws_browse`, filler via `lang_profile.phrase("looking")`, `to_thread`, un seul `result_callback`. 2,3 Ko. |
| claude-sonnet-4-6 | 117 s | ✓ | Correct, plus riche : favoris + NAS + playlists Apple Music (`musicapp_playlists`), argument `source`. 4,6 Ko, test de 10 Ko. |
| gemini-3.8-flash-high | **583 s** | ✓ | Fonctionnel mais boursouflé (hacks `sys.path`, heuristiques sur les types de favoris, env `MERLIN_SONOS_DEFAULT_ROOM` inventée, `result_callback` possiblement appelé deux fois si le premier lève). 6,5 Ko. À 10 min il frôle le timeout de 900 s. |
| gpt-oss-120b-medium | 114 s | ✓ | **Données factices** (« Playlist 1…10 », `time.sleep`) avec un docstring qui l'assume. Passe les gates : elles ne testent pas le fond. |

- **Décision : `AGY_MODEL` par défaut = `claude-opus-4-6-thinking`**
  (`workshop.py`). Le plus rapide ET le plus propre sur ce cas ; sonnet
  est l'alternative valable (plus complet, un peu plus lent). Flash est
  6× plus lent pour un code pire ; gpt-oss est disqualifié (il fabrique).
  Override possible sans code : `AGY_MODEL` dans l'environnement du bot.
- **Leçon confirmée** : les gates de l'atelier (AST + test auto-généré)
  valident la forme, jamais le fond — un plugin à données factices passe.
  La revue humaine avant `approve_skill` reste indispensable (c'est déjà
  le flux). Un smoke test des workers (« OK » + `agy models` contient
  `AGY_MODEL`) en tête de `process_one` ou dans `ops/check-ai-stack.sh`
  éviterait la prochaine dérive silencieuse : lead, pas fait.
- Candidats des quatre modèles conservés hors dépôt (scratchpad de
  session) ; rien de l'atelier n'a été commité ni déplacé dans `plugins/`.

## 2026-10-22 — Monitor : smoke test des workers de l'atelier ; le catalogue agy bascule d'un appel à l'autre

Demande de Fred (suite de l'entrée précédente) : mettre le smoke test des
workers dans le monitor.

- **Ce que fait le check** (`ops/check-ai-stack.sh`, toutes les 5 min avec
  le reste) : il appelle les CLI exactement comme `workshop.run_worker`
  (`agy -p "Réponds uniquement OK." --model X --print-timeout 120s`, puis
  `codex exec --sandbox read-only`), avec les modèles de
  `workshop.AGY_MODELS` dans l'ordre. Appels cloud réels (~10–30 s), donc
  **une fois par 24 h tant que c'est ok, toutes les heures après un
  échec** ; le verdict persiste dans `/tmp/merlin-workers.state` (mtime =
  dernier smoke) et compte comme un check à chaque run, pour que l'alerte
  suive la mécanique ok↔fail existante sans battre. Sortie brute du dernier
  CLI dans `.state.out` pour le diagnostic. Le script exporte lui-même le
  PATH du bot (`~/.local/bin`, `/opt/homebrew/bin`) : launchd ne le donne
  pas au monitor non plus. Pas de `coreutils timeout` sur macOS →
  `perl -e 'alarm'`. Vérifié sur une copie à notification neutralisée :
  succès (5 ok, 9 s), run suivant sans nouveau smoke, échec
  (`AGY_MODEL=modele-bidon,…` → « FAIL atelier : agy : aucun modèle
  accepté », message de notification formé), run suivant toujours en échec
  sans re-smoke.
- **Écarté : gater sur `agy models`.** Première version du check — elle
  échouait une fois sur deux alors que le modèle était bien là. Cause
  trouvée en traçant : **le catalogue agy n'est pas stable d'un appel à
  l'autre**. Trois `agy models` en 10 s le 22/10 ~21:50 : deux fois
  {gemini-3.8-flash-*, claude-sonnet-4-6, claude-opus-4-6-thinking,
  gpt-oss-120b-medium}, une fois {gemini-4-argon-*, gemini-3.8-flash-*,
  claude-opus-5-5-*, claude-sonnet-5-5-*, gpt-oss-120b-medium}. Un
  `agy -p … --model claude-opus-4-6-thinking` tombe donc aléatoirement sur
  « invalid model selection » (rc=1, 2–5 s) — vu en vrai à 21:53 sur le
  modèle qui avait réussi le build de 17:00. Déploiement progressif côté
  Google, vraisemblablement (deux backends derrière la même CLI).
- **Les nouveaux modèles ne sont pas utilisables aujourd'hui** :
  `claude-opus-5-5-{high,medium}` → `NOT_FOUND (code 404)` 5/5 quand la
  requête atteint le nouveau catalogue ; `gemini-4-argon-high` répond
  « OK » 2 fois sur 8 au smoke, mais 404 au premier build qui a atteint le
  nouveau catalogue (rc=3 en 8 s, après 8 essais tombés sur l'ancien).
  Non benché sur un build. **À re-tester quand ils répondent de façon
  stable** (`agy -p "Réponds OK" --model claude-opus-5-5-high` ×5) — un
  Opus 5.5 remplacerait naturellement le 4.6 en tête de liste.
- **Décision : `AGY_MODEL` = liste ordonnée, défaut
  `claude-opus-4-6-thinking,gemini-3.8-flash-high`.** `run_worker` passe
  au modèle suivant **seulement** sur un refus de catalogue (regex
  `invalid model selection|NOT_FOUND (code 404)`, sortie en quelques
  secondes, rien d'écrit) ; un vrai échec de build (autre rc≠0, timeout)
  ne relance pas le même build sur un autre modèle (coût, candidat partiel
  à jeter) et laisse la main à codex comme avant. flash-3.8-high est dans
  les deux catalogues : lent (583 s au banc) mais sous le timeout, et son
  code passe les gates. Tests hors-ligne : `tools/test_workshop_workers.py`
  (faux `agy` en tête d'un PATH réduit : acceptation, bascule, tous
  refusés, vrai échec sans bascule, CLI absente).
- **Coût accepté** : au pire ~5 s de refus avant flash ; en régime normal
  le smoke quotidien fait 2 à 3 appels cloud triviaux par jour.

### Complément (22/10, 22:00–22:15) : le catalogue s'est stabilisé, re-banc Claude 5.5

Une heure après l'entrée ci-dessus, quatre `agy models` consécutifs ne
renvoient plus que le nouveau catalogue (gemini-4-argon-*, gemini-3.8-flash-*,
claude-opus-5-5-*, claude-sonnet-5-5-*, gpt-oss-120b-medium) et les
nouveaux modèles répondent (plus de 404) : smoke « OK » sonnet-5-5-high
3/3, opus-5-5-high 2/3, argon-high 2/3 (les ratés = « invalid model
selection », l'ancien backend qui sert encore quelques requêtes) ;
**claude-opus-4-6-thinking refusé 3/3** — la tête de liste choisie à 17 h
était morte, chaque build serait tombé sur flash (10 min).

Même banc que l'après-midi (vrai `build_prompt`, demande « listes de
lecture Sonos », gates + lecture), relance automatique sur refus de
catalogue :

| Modèle agy | Durée build | Gates | Plugin produit |
|---|---|---|---|
| **claude-sonnet-5-5-high** | **59 s** | ✓ | Correct et complet : 4 sources isolées (favoris, NAS, alias du foyer, Apple Music), dédoublonnage via `common.norm`, plafond 25 par source « lu à voix haute », note exacte sur les playlists Apple Music non jouables (phase 3 de `docs/SONOS.md`). Imports propres. 5,4 Ko. |
| claude-opus-5-5-high | 136 s | ✓ | Correct : favoris + NAS, arguments `filtre` et `source`, saute les enceintes `unavailable`, compte le débordement. Un hack `sys.path` inutile en tête. 6,3 Ko. |

- **Décision : `AGY_MODEL` par défaut =
  `claude-sonnet-5-5-high,claude-opus-5-5-high,gemini-3.8-flash-high`.**
  Sonnet 5.5 est le plus rapide de toute la série (59 s contre 92 s pour
  l'Opus 4.6 de l'après-midi) et son code est le plus propre ; Opus 5.5 en
  second (même catalogue, légèrement plus lent, aussi juste) ; flash en
  dernier recours. gpt-oss reste disqualifié, Argon non benché sur un
  build (2/3 au smoke seulement).
- **Leçon** : un modèle de CLI cloud est une donnée périssable à l'heure
  près pendant un déploiement. La liste ordonnée + le smoke quotidien du
  monitor sont la réponse ; ne pas re-figer un id unique.

### Complément (22/10, 22:20) : Gemini 4 Argon benché

Question de Fred. Même banc, catalogue stabilisé, premier essai accepté :

| Modèle agy | Durée build | Gates | Plugin produit |
|---|---|---|---|
| gemini-4-argon-high | 253 s | ✓ | Correct : 4 sources (favoris, NAS, alias, Apple Music), filtre `recherche`, dédoublonnage `common.norm`, erreurs isolées par source, filler `lang_profile.phrase`. Pas de plafond « lu à voix haute » (Sonnet et Opus 5.5 en mettent un). 5,5 Ko. |

- **Décision : Argon en troisième position**, avant flash-3.8-high —
  `claude-sonnet-5-5-high,claude-opus-5-5-high,gemini-4-argon-high,gemini-3.8-flash-high`.
  4× plus lent que Sonnet 5.5 pour un code équivalent, mais 2× plus
  rapide que Flash pour un code meilleur. Flash reste en dernier recours
  (il était dans les deux catalogues pendant la bascule ; ne coûte rien).

## 2026-10-26 — Modèle Apple on-device (AFM 3 « Core Advanced », CLI `fm`) : écarté, aucun rôle actuel (analyse, rien de mesuré)

Question de Fred : l'article airealist.ai « Exploring Apple's on-device
model » (Julien Simon, 25/10, dépôt `juliensimon/apple-fm-mac`) est-il
utile ici ? Ce qu'il établit : le modèle Apple Intelligence de macOS 27
(« AFM 3 Core Advanced », MoE ~20 B stockés / 1–4 B actifs, ~2 bits par
poids, experts lus depuis le flash, tokenizer Gemma 3, co-construit avec
Google) est accessible hors app Swift par `/usr/bin/fm` (`respond`,
`chat`, `serve`, `schema`, `count-tokens`). Mesuré par l'auteur sur M3 Max
48 Go : ~2 Gio de RAM (3,4 au pic), décodage 33–58 tok/s, **TTFT 0,47 s à
20 tokens, 1,6 s à ~2 k tokens, 9,5 s à ~7 k (croissance quadratique)**,
calcul sur le **Neural Engine, GPU au repos** (~4 W). Fenêtre 8 k mesurée
(4 k documentée). Qualité : forces annoncées par Apple = résumé,
extraction, classification, réécriture, dictée/voix ; faiblesses = maths,
code, raisonnement ; 15 langues dont le français (test de l'auteur
correct en fr). **Pas de pinning de version** (11/227 verdicts changés
entre macOS 26.5 et 27.0.1), **plus d'adaptateurs développeur en OS 27**,
licence `fm` restreignant l'accès programmatique « sauf permission
Apple ». L'article ne couvre ni le tool-calling ni la génération guidée
via `fm`, ni la compatibilité OpenAI de `fm serve`.

Vérification locale : `/usr/bin/fm` présent (macOS 27.0.1, M5 Max 64 Go)
mais refuse tout tant que `sudo fm license` n'a pas été accepté — ça
engage tous les comptes de la machine, donc décision de Fred, **rien
lancé, rien mesuré**.

Trois rôles examinés :

- **LLM principal (remplacer qwen3.6:35b-a3b)** : non. Le critère
  éliminatoire des bancs du 14–15/08 est l'appel d'outil (18/18 pour
  qwen) et rien n'indique qu'il soit exposé par `fm`. TTFT 0,47 s au
  mieux et 1,6 s dès ~2 k tokens de contexte (notre prompt + outils +
  historique), contre 0,30 s pour qwen à contexte long ; 33–58 tok/s
  contre 110. Faible en raisonnement de l'aveu d'Apple. Et un modèle qui
  change silencieusement à chaque mise à jour macOS est la même classe
  de problème que l'auto-update Ollama du 21/10, sans ré-épinglage
  possible.
- **Juge « est-ce adressé à Olympia ? » (item 16, lead Kev parqué le
  21/10)** : c'est le seul endroit où il colle en apparence
  (classification courte, français, et surtout **ANE = ne touche pas le
  GPU de qwen/Whisper, 2 Gio** — le seul avantage structurel face à Kev-4B,
  3,6 Go et +12 ms sous génération). Mais il est génératif : pas de
  probabilité calibrée, donc pas d'équivalent au veto à p < 0,30 (le
  genou mesuré) — on retomberait sur l'« auto-score » rejeté le 13/08.
  Sans adaptateurs, la condition de reprise de l'item 16 (fine-tune sur
  ~400 tours étiquetés) est impossible. Sans pinning, un juge recalibré
  par Apple à chaque OS — incompatible avec la règle « ne pas agir plutôt
  qu'agir à tort ». Et ~0,5 s par tour au lieu de 66 ms.
- **Hors chemin chaud** (pré-étiquetage des tours de l'item 5, résumés) :
  qwen local le fait déjà, sans licence CLI machine-wide ni dépendance à
  l'OS.

**Verdict : écarté, rien d'installé ni d'accepté.** Reprendre seulement
si (a) Apple expose une sortie calibrée (logprobs / scoring) ou des
adaptateurs, ou (b) le GPU sature au point que décharger un juge sur
l'ANE devienne nécessaire — ce qui suppose d'abord l'instrumentation TTFT
(item latence). Si Fred veut quand même une mesure : `sudo fm license`,
puis `fm respond` sur ~10 commandes musique françaises et ~10 tours
latéraux de `transcripts.db` (ceux du banc Kev), question oui/non,
chrono — une heure, jetable.

### Complément (26/10, 19:50) : licence acceptée, modèle indisponible sur ce Mac — cause trouvée

Fred a accepté `sudo fm license`. `fm serve` démarre (Chat Completions
OpenAI-compatible, `/v1/chat/completions` streaming, sortie structurée
par `--schema`, outils intégrés limités à `barcode`/`ocr` — pas d'appel
d'outil utilisateur dans l'aide) mais **`fm available` → `modelNotReady`
et toute requête → 503 « model not available »**.

Cause, vérifiée dans la base d'éligibilité de l'OS
(`/private/var/db/eligibilityd/eligibility.plist`, domaine
`GREYMATTER` = Apple Intelligence) : réponse `2` (non éligible), toutes
les entrées à `3` (éligible : pays, classe d'appareil, langue appareil,
langue Siri, modèle génératif…) **sauf
`DEVICE_AND_SIRI_LANGUAGE_MATCH = 2`** — langue système `en-US`, Siri
`fr-FR` (`ELIGIBLE_DEVICE_LANGUAGES = [en]`, `ELIGIBLE_SIRI_LANGUAGE =
fr-FR`). macOS 27 exige que les deux coïncident. Conséquences visibles :
le panneau Réglages s'appelle « Siri » tout court (pas de section Apple
Intelligence), `generativeexperiencesd` journalise
`isDeviceEligible:false` toggle activé, `FeatureAccessAgent` renvoie
`deviceNotCapable`, le catalogue modèle n'a pas les assets. Pas de MDM,
Temps d'écran « Contenu et confidentialité » désactivé — écartés.

Pour mesurer il faudrait soit passer Siri en anglais (US), soit passer
le Mac en français. **Décision Fred (26/10) : ne rien changer** — la
langue Siri du foyer et l'interface du Mac priment sur un banc d'un
modèle déjà écarté sur le papier. Lead clos « non mesurable sur ce
Mac » ; si un jour les langues coïncident, attendre le téléchargement
des assets (plusieurs Go) avant `fm available`, puis dérouler le banc
décrit plus haut.

## 2026-10-28 — Latence par tour instrumentée (TTFT par étape) — préalable du 19/08

Demande de Fred (« do 2 » de la liste du jour) : instrumenter le TTFT par
tour avant tout tuning de latence — lead du 19/08 (génération de 24 s en
brouhaha, ~35 s au premier tour après restart), et préalable explicite de
Kyutai STT (un 1B en continu sur le GPU du qwen).

- **Ce qui existe déjà dans pipecat 1.3.0 et qu'on branche** :
  `PipelineParams(enable_metrics=True)` (off par défaut — jusqu'ici aucun
  service n'émettait de TTFB, et les `start_processing_metrics` de
  `GuardedWhisperSTT` étaient des no-op) et
  `pipecat.observers.user_bot_latency_observer.UserBotLatencyObserver` :
  mesure silence réel de l'utilisateur (VAD stop, corrigé de `stop_secs`)
  → `BotStartedSpeakingFrame`, et accumule entre les deux les TTFB des
  services + les durées d'appels d'outil. Rien de réécrit côté mesure.
- **Ce qu'on en fait** (`latency_metrics.py`, `bot.py`) : une ligne INFO
  `Latency tour: total 1.42s | fin de tour 0.90s | STT 0.31s | LLM TTFB
  0.52s | TTS 0.18s` par tour ; une ligne dans `transcripts.db` (table
  `latency` : kind turn/first, total, user_turn, stt, llm_ttfb, llm_runs,
  tts_ttfb, tools, detail JSON, lang) ; un server-message RTVI `latency`
  affiché sous l'orbe du dashboard. `tools/latency_report.py` : médiane /
  p90 / max par étape, premiers tours, N tours les plus lents avec le texte
  du tour. `Turn N ended: 12.3s` (TurnTrackingObserver, déjà actif) donne
  en plus la durée de l'échange complet.
- **Sémantique à garder en tête en lisant les chiffres** :
  - `total` = silence → **première** parole. Sur un tour à outil avec
    filler parlé (« Je regarde ça. ») c'est le temps jusqu'au filler ; la
    réponse finale n'est pas mesurée à part (l'observer remet ses
    compteurs à zéro à la première parole). Le « 12 s ressenties » d'un
    tour multi-étapes se lit dans `Turn N ended`, pas dans `total`.
  - `llm` = TTFB du **premier** run LLM du cycle (prefill + premier token),
    `llm_runs` compte les runs vus avant la première parole.
  - `stt` = TTFB Whisper au sens pipecat (segment remis → transcription),
    pas « fin de parole → transcription » ; `user_turn` (silence → tour
    relâché par l'agrégateur) couvre ce délai-là, VAD `stop_secs` compris.
  - `first` = connexion → première parole — ne se produira pas tant que le
    bot ne parle pas en premier (pipecat n'émet cet événement que si aucune
    parole utilisateur n'a précédé). Le cas « ~35 s après restart » est
    donc simplement le **premier `turn` de chaque session**, que
    `latency_report.py` isole.
  - Une parole du bot sans run LLM dans le cycle (alarme du minuteur,
    filler d'un tour clavier après un énoncé rejeté) est **ignorée**
    (DEBUG `Latency skipped`) : ce n'est pas une latence.
- **Les messages RTVI `metrics` bruts ne sont pas transmis au dashboard**
  (`metrics_enabled=False`) : un message par métrique par tour encombrerait
  le canal, le résumé suffit ; à rouvrir pour un dashboard v2.
- **Coût** : nul sur le chemin chaud (compteurs `time.time()` dans les
  services, un `to_thread` d'insert sqlite par tour).
- **État au 28/10, 10 h : code testé hors-ligne (`tools/test_latency_metrics.py`,
  régressions voice_guard/workshop OK), PAS vérifié en session réelle** :
  un téléphone était connecté (`/api/health` connections=1) au moment de
  déployer, donc pas de `kickstart`. À faire au prochain redémarrage : un
  tour vocal réel → vérifier la ligne `Latency` dans le log, la ligne
  sous l'orbe, puis `tools/latency_report.py`. Décision de tuning :
  **aucune avant une semaine d'usage** — la question du 19/08 (contention
  GPU en brouhaha ?) se lira dans les tours les plus lents du rapport.

## 2026-11-13 — LiquidCodec / LFM3-Audio-2B : aucun rôle dans la boucle actuelle, candidat local parqué pour le « mode débat » (analyse, rien de mesuré)

Source : billet Liquid AI « LiquidCodec » (https://www.liquid.ai/blog/liquidcodec),
lu le 13/11. Question de Fred : « est-ce que ça aide notre setup ? ».

- **Ce que c'est** : un codec audio *streaming* (tokenizer + détokenizer),
  ~74 M params, 12,5 Hz (une trame / 80 ms), 24 kHz, encodeur causal,
  quantification GFSQ. Conçu pour alimenter LFM3-Audio-2B et LFM3-Omni-2B
  (modèles audio-natifs, sortis en même temps). Ce n'est **ni un STT, ni
  un TTS, ni un speech-to-speech autonome**. Poids HF (Transformers) +
  GGUF via les modèles LFM3 ; pas de MLX ; licence non précisée dans le
  billet ; français dans le jeu d'éval. Vitesse annoncée (CPU mono-thread,
  FP32, M4 Max) : encode RTF 0,0028 (~361× temps réel), decode 0,0115
  (~87×).
- **Verdict : non pour la boucle principale.** Le codec seul n'a aucun
  point d'accroche dans Whisper → qwen → Kokoro (tout passe par du texte).
  Il n'a de sens qu'avec LFM3-Audio-2B, c'est-à-dire en remplaçant toute la
  chaîne, ce qui heurte des décisions prises :
  - voice_guard (gate d'attention, filtres d'hallucination, phrase stop)
    est calibré sur les transcriptions Whisper — un modèle audio-natif
    ne fournit pas (ou mal) ce texte à filtrer.
  - un 2e modèle 2B résident à côté du qwen épinglé = la contention GPU
    des 24 s du 19/08, même raison qui bloque Kyutai STT derrière le
    rapport de latence (28/10).
  - TTS : le plan est Kyutai Pocket TTS (100 M, CPU) pour **soulager** le
    GPU ; un 2B pour parler va dans le mauvais sens par rapport à Kokoro.
  - plugins : rien sur l'appel d'outils en français au niveau de qwen.
- **Où ça peut servir** : item 13 du roadmap (« mode débat » speech-to-speech
  opt-in), parqué avec des modèles cloud uniquement et écarté comme boucle
  principale parce que l'audio continu vers le cloud rompt voice_guard.
  LFM3-Audio-2B en local (llama.cpp) serait le premier candidat **local**
  crédible pour ce mode, ce qui lève l'objection privacy. Reste un lead :
  session parallèle que le gate ouvre, « Olympia stop » (canal brut) tue.
- **Rien d'implémenté, rien de mesuré.** À reconsidérer seulement si le
  mode débat est promu ; il faudra alors mesurer sur ce Mac : charge GPU
  à côté de qwen, qualité française, latence bout-en-bout.

## 2026-11-21 — Inkling 2 Mini (`inkling-2-mini`) : éliminé du chemin chaud (latence/mémoire), candidat secondaire caméra ou delegate

Source : `ollama.com/library/inkling-2-mini` (Thinking Machines Lab, sorti le
20/11/2026, Apache 2.0). Architecture `inkling2_loop`, 26,4 B totaux / ~3,4 B
actifs bruts (~5,4 B effectifs : les 12 couches centrales bouclent 3× par
token = 48 passes de couches), multimodal texte+vision, contexte natif 1 M
(1 048 576), quant `nvfp4`, runner `mlx` dans Ollama `0.40.17`. Capacités
déclarées : `completion`, `vision`, `tools`, `thinking` (niveaux `false`,
`true`, `none`, `minimal`, `low`, `medium`, `high` [défaut], `xhigh`, `max`).

**Banc comparatif mesuré le 21/11** sur ce Mac (M5 Max 64 Go, 0 connexion
téléphone active) avec le chemin exact de `bot.py` (endpoint OpenAI
`/v1/chat/completions`, `temperature: 0.2`, `reasoning_effort: "none"`, vrai
prompt système FR + les 10 schémas d'outils des plugins, 7 requêtes courtes +
tour long 12 206 chars ×3 + banc 18 cas outils/pièges). Tag dérivé
`inkling-2-mini-ctx32k` (`PARAMETER num_ctx 32768`) vs titulaire
`qwen3.6:35b-a3b-q4_K_M-ctx32k` :

- **Thinking et discipline outils : sans faute.** `reasoning_effort: "none"`
  est bien honoré (`0` chunk de raisonnement sur tous les essais, contrairement
  à gemma4:26b et LFM2.5). Français naturel et concis (`tu`, sans markdown),
  **18/18** au banc outils/pièges (`web_search` `type:"news"` sur l'actu,
  `voir_la_meteo_d`, `mettre_un_minuteur`, `home_assistant`, `sonos_musique`,
  `request_feature`, `0` appel sur les 4 pièges de culture générale/calcul).
- **Éliminatoire n°1 — latence vocale (~3–4× plus lent que qwen).**
  - TTFC court médian : **1,81 s** (1,36–2,21 s ; jusqu'à **4,51 s** sur
    `sonos_musique`) contre **0,58 s** pour qwen (0,33–0,73 s ; max 0,90 s
    sur les 18 cas outils).
  - Contexte long (12 206 chars) : **7,20 s** au 1er tour (prefill froid),
    **2,26 s** médian à chaud (2,17–2,26 s) contre **1,41 s** froid et
    **0,04 s** à chaud pour qwen (prompt cache).
  - Débit de décodage : **29–44 tok/s** (24 tok/s en prefill long) contre
    ~55–106 tok/s pour qwen. Cause structurelle : le bouclage 3× des couches
    centrales + absence du gain de latence sur cache de préfixe.
- **Éliminatoire n°2 — empreinte résidente (`ollama ps`).** `33 Go` résidents
  en runner `mlx` à `ctx32k` contre `23 Go` pour qwen (`llamacpp`) : **+10 Go**,
  et son chargement évince qwen de la mémoire (56 Go cumulés sur 64 Go).
- **Verdict : éliminé du chemin chaud (`bot.py`), `qwen3.6:35b-a3b-q4_K_M-ctx32k`
  ré-épinglé (`Forever`).** Rôles secondaires possibles (hors latence vocale) :
  piste **caméra/vision** (remplacer ou concurrencer `muse-glimmer` grâce à la
  vision native) ou worker **`delegate()`** de fond (remplacer `nemotron`).
  Les poids (~20 Go, tags `inkling-2-mini:latest` et `inkling-2-mini-ctx32k`)
  restent sur disque pour décision de Fred (`ollama rm` si non gardé).

## 2026-11-21 — Suite d'échange VoiceGate : barre `SHORT_WAKE_SIM` (0,40) pour l'activateur déjà lié

Constat sur les sessions des 19–20/11 (`data/merlin.log`) : deux réponses
directes de Fred à une question de clarification d'Olympia ont été rejetées
en cours d'échange alors qu'il était déjà l'activateur et le meilleur profil :
- 19/11 13:15:56 : `[Les deux. Bye, Harts.]` (2,4 s, 4 mots) — `meilleur profil fred (sim=0.42)`
- 20/11 09:02:41 : `[Dans la cuisine.]` (1,9 s, 3 mots) — `meilleur profil fred (sim=0.41)`
(Même motif le 28/09 : `[Arrête la musique.]`, `sim=0.38`.)

Cause : `duration` inclut ~1 s de tampon VAD (pré-roll + `stop_secs=0.8`),
donc une réponse brève à 3 mots (~0,9 s de parole utile) dépasse
`VERIFY_MIN_SECS` (1,0 s) et `VERIFY_MIN_WORDS` (3) et subissait la barre
pleine `SPEAKER_THRESHOLD` (0,45).

- **Correctif (`voice_guard.py`)** : en cours d'échange (`activator` lié et
  attentif), si le score contre l'activateur (ou l'ancre vive quand le nom
  est identifié comme l'activateur ou ambigu) atteint `min(threshold,
  SHORT_WAKE_SIM)` = **0,40**, le tour est accepté. La marge inter-profils
  (`ATTRIB_MARGIN=0,15`) reste exigée pour identifier un nom, et **ni
  l'ancre ni le profil stocké ne sont enrichis** sous `0,45` (pas de
  pollution d'ancre).
- **Vérifié** : `tools/test_voice_guard.py` (`test_mid_exchange_activator_leniency`
  couvre acceptation `0.42` sans allonger `_anchor`/`_adapt`, rejet autre profil à
  `0.42`, rejet inconnu `< 0.40`).
- **Deux autres rejets notés cette semaine (inchangés)** : 19/11 12:42:21
  faux stop brut `[CHUTE JOUE]` sur « Euh… joue… » dans les 3 s suivant l'éveil ;
  20/11 09:03:35 `[Olympia.]` à `fred 0.33 / autre 0.21` avec musique en cours.

## 2026-11-21 — Latence TTS Kokoro : session ONNX partagée (`threads=16`), découpe 1re clause, exécution hors boucle

Mesures en usage réel (`data/transcripts.db`, 9 tours via `tools/latency_report.py`) :
`tts_ttfb_secs` médian **0,36 s**, p90 **0,63 s**, max **0,88 s** (sur la liste
d'enceintes de 140 chars du 19/11 12:44:31, contre 0,18–0,21 s sur les phrases
courtes « Je lance ça. » / « Je suis là. »).

Causes mesurées dans Pipecat (`SimpleTextAggregator`) + `kokoro-onnx` :
1. `SimpleTextAggregator` attend `.`/`!`/`?`/`;`/`…` + un caractère de lookahead
   avant de lancer `run_tts` ; une phrase longue avec `:` ou `,` bloque jusqu'au
   point final.
2. `Kokoro.create_stream` ne coupe qu'à `MAX_PHONEME_LENGTH` (510) → toute
   phrase normale est synthétisée en un seul `sess.run(...)` avant le 1er octet.
3. `KokoroTTSService` rechargeait `kokoro-v1.0.onnx` (325 Mo) à chaque session
   avec `intra_op_num_threads=0` (défaut ORT), et exécutait `phonemize()` +
   `trim_audio()` sur la boucle asyncio.

Banc CPU/CoreML sur ce Mac (18 cœurs, phrase réelle de 140 chars `ff_siwis`) :
- `CPUExecutionProvider`, `threads=0` : **882–893 ms**
- `CPUExecutionProvider`, `intra_op_num_threads=12, inter=1` : **786 ms**
- `CPUExecutionProvider`, `intra_op_num_threads=16, inter=1` : **679 ms** (~23 % plus rapide)
- `CoreMLExecutionProvider` : **923–948 ms** (1060/2476 nœuds supportés sur 129 partitions → écarté)
- 1re clause seule (`« Oui, voici la liste des enceintes que je peux contrôler : »`, 56 chars) : **317 ms** (CPU `threads=12`, avant même que le LLM finisse les 84 chars suivants).

- **Implémentation (`tts_tuning.py`, `bot.py`)** :
  - `get_shared_kokoro` + `preload_kokoro` au démarrage FastAPI (`lifespan`),
    `MERLIN_KOKORO_THREADS` (défaut `min(16, cpus-2)` = 16).
  - `FirstClauseTextAggregator` (`MERLIN_TTS_CLAUSE_SPLIT=1`,
    `MERLIN_TTS_CLAUSE_MIN_CHARS=28`) : coupe uniquement le **premier** morceau
    du tour sur `,`, `:`, `—`, `–` suivi d'un espace une fois le seuil atteint
    (ne coupe jamais `12,5`, `14:30`, ni les préfixes courts comme `Oui,`), puis
    repasse en mode phrase normal.
  - `FastKokoroTTSService` : sous-classe `KokoroTTSService`, réutilise la session
    partagée sans rechargement par session, passe `speed` par appel (sans
    monkeypatcher l'instance partagée), et déporte `phonemize` (protégé par verrou
    espeak-ng) + `_create_audio` + `trim_audio` dans `asyncio.to_thread`.
- **Vérifié** : `tools/test_tts_tuning.py`, `tools/test_latency_metrics.py`,
  `tools/test_voice_guard.py`.

## 2026-11-25 — Ternary Bonsai 2.5 27B (PrismML) : qualifié mais dominé par qwen, pas de changement

Source : annonce prismml.com du 24/11 (ternaire de **Qwen3.8 27B dense**,
Apache 2.0, « 5,9 Go »). Pack testé : `prism-ml/Ternary-Bonsai-2.5-27B-mlx-2bit`
(8,6 Go, 2 bits group 128, tour vision fp16, loader maison obligatoire —
transformées de Hadamard, `mlx_lm.load()` refuse ; mlx 0.32 / mlx-vlm 0.6.3
dans un venv à part). Pas d'Ollama, pas de serveur OpenAI avec tool-calls.

Bench rejoué sur les deux modèles le même jour (`tools/bench_llm/`,
reconstruction du protocole 14-15/08 dont les scripts étaient perdus : prompt
système FR réel + les 10 schémas d'outils réels, temp 0,2, reasoning off,
6 questions × 3, tour long ~10 k chars, 18 cas outils). Bonsai mesuré AVEC
un cache de préfixe (système + outils pré-remplis une fois, copiés à chaque
tour = équivalent du cache d'Ollama ; sorties vérifiées identiques au
froid à temp 0). Attention : le `PromptCacheState` de mlx-vlm est FAUX sur
cette archi hybride (48/64 couches à attention linéaire, état non
trimmable) — ne pas l'utiliser tel quel.

| | qwen3.6:35b-a3b-ctx32k | Bonsai 2.5 27B |
|---|---|---|
| TTFT médian court (préfixe en cache) | 0,04 s | 0,14 s |
| TTFT médian long (historique en cache) | 0,04 s | 0,18 s |
| Prefill à froid (6,8 k tokens) | 1,49 s | **9,7 s** (~700–880 tok/s) |
| Décodage | 122 tok/s | 50 tok/s |
| Outils (18) | 18/18 (`news` 18/18) | 18/18 (`news` 18/18) |
| Outil parasite sur questions sans outil | 2/18 (dessert → web_search) | 0/18 |
| Mémoire | 23,5 Go (`/api/ps`) | 8,5 Go poids chargés ; 12,2 Go avec le préfixe en cache, pic 12,6 Go sur un tour court, 13,1 Go sur 6,8 k tokens à froid |

- **Outils : à égalité.** Bonsai choisit bien `voir_la_meteo_d` pour la
  météo et ne cherche pas quand ce n'est pas utile. Il met `type:"news"` un
  peu partout (le prix du gazole, les films), ce qui est sans gravité.
- **Français : défauts différents de chaque côté.** qwen déforme
  « vingt-trois » (« vingt-troiga », 3/3) et se trompe sur 17×23. Bonsai
  calcule juste 2 fois sur 3, mais écrit « buena noche » (2/3) et « le vélo
  a-t-il tombé », et répond « Plante, lumière. » quand on lui demande « en
  deux mots ».
- **Le prefill est le point faible.** À chaque raté de cache, il faut 4 s
  pour le préfixe seul et 10 s pour un long historique. En production, ça
  arrive au premier tour de chaque session et chaque fois que
  `HistoryTrimmer` coupe le début de l'historique (au-delà de 40 messages).
  À taille égale, qwen tient en 1,5 s.
- **Mémoire : le seul vrai atout.** Le « 5,9 Go » annoncé correspond au
  GGUF. Le pack MLX fait 8,6 Go sur disque, 8,5 Go une fois chargé, et
  12–13 Go en service. Le premier relevé de 19,6 Go était gonflé par le
  bench lui-même (copies du snapshot, logits pleine taille sur le prefill du
  préfixe) : ne pas le citer. À côté du qwen (23,5 Go), il reste environ
  27 Go libres sur 64 Go.
- **Décision : on garde qwen.** Bonsai n'apporte rien sur le chemin chaud,
  et l'intégrer demanderait un serveur maison (rendu du template avec les
  outils, parser XML `<function=…>`, cache de préfixe hybride). Il reste un
  candidat de secours pour le mode débat (item 13) ou un worker de fond, à
  condition de le servir derrière un vrai serveur avec cache de préfixe. La
  tête MTP n'a pas été testée : l'éditeur annonce un gain de vitesse, mais
  avoue qu'il n'a pas mesuré le débit sur Apple. Les poids ne sont pas
  installés dans le projet ; ils sont restés dans le scratchpad de la
  session.

**Cohabitation mesurée (même jour).** Question : peut-il rester résident à
côté du qwen épinglé pour un mode débat ou un worker de fond ? Sonde du
chemin chaud : Whisper fp16 turbo sur 8 clips, qwen sur 12 questions, un
tour long et 6 cas outils. On la lance une fois Bonsai éteint, puis une
fois pendant que Bonsai génère en continu (400 tokens par boucle) :

| | Bonsai éteint | Bonsai génère |
|---|---|---|
| Whisper (médiane / max) | 0,13 / 0,13 s | 0,19 / 0,20 s (+50 %) |
| qwen TTFT (médiane / max) | 0,32 / 0,69 s | 0,44 / **1,22 s** |
| qwen décodage | 128 tok/s | **66 tok/s** (÷2) |
| qwen tour long, à froid | 1,39 s | 1,81 s |
| qwen appel d'outil complet (médiane) | 0,72 s | 1,27 s |
| Bonsai décodage | 47 tok/s seul | 24 tok/s pendant la sonde |

- **Mémoire : pas de risque.** Résidents ensemble, environ 36 Go sur 64.
  83 % de mémoire libre, limite GPU par défaut. Comme il tourne hors
  d'Ollama, il ne peut pas déclencher l'éviction du 21/08 (Hermes).
- **GPU : il y a de la contention.** Le GPU est partagé et les deux
  modèles se partagent la bande passante mémoire. Pendant que Bonsai
  génère, chaque étape vocale ralentit, et l'écart s'accumule sur un tour
  à plusieurs passes. C'est le mécanisme soupçonné derrière la génération
  de 24 s du 19/08. Le décodage à 66 tok/s reste au-dessus du débit de
  parole ; le vrai coût est le TTFT et l'aller-retour des outils.
- **Règle si on l'adopte un jour : résident oui, concurrent non.** Le
  worker se met en pause pendant qu'un tour vocal est actif (dès la parole
  détectée, jusqu'à la fin du TTS) et ne tourne que pendant les silences.
  Pour le mode débat, les deux modèles parlent à tour de rôle, donc ça ne
  pose pas de problème. Rien n'est implémenté.

## 2026-12-07 — Qwen4-35B-A3B (Ollama `q4_K_M-ctx32k` vs `LiteRT-LM` Metal) : qualifié sous Ollama mais dominé en latence par `qwen3.6`, `LiteRT-LM` écarté

Sources testées (sortie Qwen 4 du 04/12, Apache 2.0, M5 Max 64 Go, `connections: 0`) :
1. **Ollama `0.40.21`** (`llamacpp`) : `qwen4:35b-a3b-q4_K_M` (37 Go disque, archi `qwen4exp`, 56,4 B totaux = décodeur MoE 35B/A3.8B + table n-gram Engram ~20,5 B en `mmap` + projecteur vision 447 M + `draft_num_predict: 4`), testé via le tag dérivé `qwen4:35b-a3b-q4_K_M-ctx32k` (`PARAMETER num_ctx 32768`).
2. **LiteRT-LM `0.21.0.dev20261206`** (`litert-lm-nightly`, blog `litert-community/qwen4-in-litertlm`) : `litert-community/Qwen4-35B-A3B` (`qwen4-35b-a3b.litertlm`, 27,4 GiB / 29,4 Go, `litert-lm serve` sur `:9379/v1` avec `backend: "gpu"` [Metal / ML Drift], `vision_backend: "gpu"`, `max_num_tokens: 32768`, `thinking: false`, `cache: "disk"`). `litert-lm describe` indique `Speculative Decoding: NO` dans ce paquet `.litertlm` et `Text Default Backend: CPU` (`config.json` indispensable).

Même protocole sur les trois cibles (`tools/bench_llm/bench.py` + sonde OpenAI multi-tours 6 tours + 9 cas outils/pièges maison FR + 10 cas mode anglais apprenant/Franglais STT, `temperature: 0.2`, `reasoning_effort: "none"`) :

| | `qwen3.6:35b-a3b-ctx32k` (Ollama) | `qwen4:35b-a3b-ctx32k` (Ollama) | `Qwen4-35B-A3B` (`litert-lm serve`) |
|---|---|---|---|
| Disque / Mémoire résidente | 23 Go / **23 Go** (`100% GPU`) | 37 Go / **21–22 Go** (`100% GPU`) | 29,4 Go / **~18,8 Go** RSS (+ buffers Metal) |
| Fuite thinking (`reasoning_effort:"none"`) | **0 chunk** | **0 chunk** | **0 chunk** |
| TTFT court (préfixe système+outils en cache) | **0,023 s** | **0,025 s** | **0,94 s** *(pas de cache de préfixe)* |
| TTFT préfixe froid (système + 10 outils, résident) | 0,47 s (tour 1 : 0,29 s) | **0,42 s** (tour 1 : 0,33 s) | 0,96–0,99 s (init Metal 1er appel : 25 s) |
| TTFT multi-tours à chaud (tours 2–6 linéaires) | **0,080 s** | 0,131 s | 0,152 s |
| TTFT appel d'outil (médiane 18 cas) | **0,68 s** | 0,82 s | 1,49 s *(préfixe non caché)* |
| Contexte long (~10 k chars) à froid | **1,29 s** | 2,40–2,46 s | 2,17 s |
| Contexte long (~10 k chars) suite chaude / replay | **0,09 s / 0,03 s** | 0,11 s / **0,03 s** | 0,17 s / **2,00 s** *(miss si non-linéaire)* |
| Décodage (médiane) | **141 tok/s** | 81–82 tok/s | 96 tok/s |
| Outils web/météo FR (18 cas / `news` strict) | **18/18** (`voir_la_meteo_d` 3/3) | **18/18** (`voir_la_meteo_d` 1/3, `web_search` 2/3) | **18/18** (`voir_la_meteo_d` 3/3) |
| Outil parasite sur latence sans outil | 0/18 | 0/18 | 0/18 |
| Maison + pièges FR (9 cas) | 8/9 *(minuteur → `request_feature`)* | **9/9** | 8/9 *(minuteur → `request_feature`)* |
| Anglais apprenant + Franglais STT (10 cas) | **10/10** | 9/10 *(minuteur → `request_feature`)* | 7/10 *(« made AO » → météo OK, 3 minuteurs → `request_feature`/refus)* |

- **Ce que Qwen 4 apporte réellement :**
  - **Empreinte VRAM active réduite (21–22 Go vs 23 Go sous Ollama)** malgré 56,4 B de paramètres totaux et la vision embarquée : la table Engram (~20,5 B) reste mappée (`mmap`) depuis le SSD sans gonfler le GPU, et l'attention hybride 3:1 (30 Gated DeltaNet + 10 Qwen Sparse Attention) allège le KV cache. Rechargement complet depuis le SSD mesuré à ~5,6 s (intercepté quand `com.merlin.monitor` a ré-épinglé `qwen3.6` à la frontière des 5 min).
  - **Ton conversationnel FR et compréhension STT dégradé** : répond naturellement une recette de crumble aux pommes là où `qwen3.6` refuse parfois (« *Je ne sais pas encore chercher des idées de recettes…* »), et retrouve l'intention météo sur « *What is the made AO tomorrow in La Rochelle?* » → `voir_la_meteo_d(La Rochelle)`.
- **Pourquoi `qwen3.6` garde le chemin chaud vocal :**
  1. **Prefill long à froid ×1,7 à ×1,9 plus rapide** (**1,29 s** contre **2,17–2,46 s**) et **décodage ×1,5 à ×1,7 plus rapide** (**141 tok/s** contre **81–96 tok/s**), ce qui donne ~140 ms d'avance sur chaque génération JSON d'appel d'outil (**0,68 s vs 0,82 s**, cumulatif sur les tours Sonos/météo en 2–3 passes).
  2. **Fuite de caractères chinois en français (bloquant TTS sans filtre)** : sur « *Combien font dix-sept fois vingt-trois ?* », `Qwen4-35B-A3B` répond « *Dix-sept fois vingt-trois, ça fait trois cent九十-un.* » aussi bien sous Ollama que sous LiteRT-LM (défaut des poids de base sur l'arithmétique française ; `ff_siwis` dans Kokoro avale ou écorche les sinogrammes).
- **Pourquoi `LiteRT-LM` (`litert-lm serve`) est écarté comme runtime serveur :**
  - Lecture du code (`litert_lm_cli/commands/serve/util.py`) confirmée par la mesure : le serveur repose sur `http.server.HTTPServer` (mono-thread bloquant) et **ne possède pas de cache de préfixe**. Il ne conserve qu'UNE seule conversation active (`conversation_cache_key` comparant toute la liste `messages[:-1]`). Conséquence : les suites linéaires d'une même session tombent bien à **0,15 s** (`Conversation cache hit`), mais chaque tour 1 d'une nouvelle session WebRTC, chaque coupe de `HistoryTrimmer` ou la moindre requête concurrente (dashboard + téléphone) détruit la conversation en cache et repaye **0,95–1,0 s** de prefill système+outils (contre **0,023–0,025 s** sur le cache de préfixe `llamacpp` d'Ollama). De plus, le paquet `.litertlm` actuel n'embarque pas la tête MTP (`Speculative Decoding: NO`) et imposerait un daemon `launchd` + un check monitor dédiés.
- **Bug collatéral découvert et corrigé le jour même (`plugins/request_feature.py`, `build_skill.py`, `approve_skill.py`) :**
  - Les seuls échecs d'outils maison/anglais sur les trois bancs venaient tous de `mettre_un_minuteur` détourné vers `request_feature` (ou d'un refus « *I don't have a timer tool yet* »). Cause trouvée dans `plugins/request_feature.py` (lignes 19–28, ainsi que les exemples de `build_skill.py` et `approve_skill.py`) : écrits avant les plugins maison, leurs `SCHEMA` citaient littéralement *« (contrôler la maison, mettre un minuteur, jouer de la musique, gérer un agenda...) »* et *« (ex : 'mettre un minuteur') »* comme exemples d'actions qu'Olympia ne savait PAS encore faire.
  - **Correctif appliqué** : exemples remplacés par des capacités réellement absentes (`gérer une liste de courses`, `envoyer un e-mail`, `consulter un agenda`, `prendre une note`) + règle explicite de ne jamais appeler `request_feature` si un outil existant couvre déjà l'action. Re-mesuré aussitôt sur `qwen3.6:35b-a3b-q4_K_M-ctx32k` : **9/9** maison + pièges FR (8/9 avant) et **10/10** anglais apprenant/Franglais STT (dont « *What is the made AO tomorrow in La Rochelle?* » → `voir_la_meteo_d`). Chargé automatiquement par `load_plugins()` dès la prochaine session WebRTC sans redémarrer le bot.
- **Décision :** **`qwen3.6:35b-a3b-q4_K_M-ctx32k` reste le titulaire épinglé (`Forever`)**, `litert-lm serve` est arrêté. `qwen4:35b-a3b-q4_K_M-ctx32k` devient le meilleur candidat de réserve si une fonctionnalité **vision/caméra** locale est ajoutée (un seul modèle résident à 21–22 Go au lieu de charger un second VLM, sous réserve d'un strip regex CJK avant Kokoro). Les poids téléchargés restent sur disque pour décision de Fred ; nettoyage si non conservés :
  - Ollama (~37 Go) : `ollama rm qwen4:35b-a3b-q4_K_M qwen4:35b-a3b-q4_K_M-ctx32k`
  - LiteRT-LM (~29,4 Go + binaire) : `~/.local/bin/litert-lm delete qwen4-35b-a3b` (et `uv tool uninstall litert-lm-nightly`).

## 2026-12-15 — `RightNowAI/duplex-v0` : écarté (CUDA/vLLM ~65–75 Go VRAM, anglais seul, raisonnement ~9 s ; analyse, rien de mesuré)

Source : carte HF `RightNowAI/duplex-v0` (Apache 2.0, preview full-duplex speech-to-speech avec raisonnement), lue le 15/12.

- **Ce que c'est** : pas un modèle autonome léger, mais un assemblage autour de **`stepfun-ai/Step-Audio-R1.1` (~33 B)** + décodeur audio **`Step-Audio2`** servis via l'image Docker **vLLM (CUDA)** de StepFun, auxquels RightNow ajoute deux petits checkpoints entraînés maison (safetensors) :
  - **Streaming Audio Encoder** (`38,7 M` params)
  - **Turn Controller** (`89,0 M` params) — détection de fin de tour et distinction backchannels (*« mm-hm »*) vs vraie interruption/barge-in (arrêt annoncé en ~240 ms).
  - Interface WebSocket (entrée 16 kHz par trames de 80 ms, sortie 24 kHz + transcriptions).
- **Verdict : écarté (ni boucle principale, ni « mode débat » local sur ce Mac).**
  - **Matériel / runtime incompatibles** : dépendance CUDA + image vLLM StepFun et **~65–75 Go de VRAM** en configuration native (1 appelant concurrent par GPU) — ne tourne ni en MLX/Apple Silicon, ni dans les 64 Go du M5 Max à côté de `qwen3.6` (23 Go).
  - **Langue** : preview entraînée et évaluée **anglais + locuteurs synthétiques uniquement**.
  - **Profil de latence** : amorce/filler en ~1,0 s médian, mais **~9 s** de silence/raisonnement avant la réponse complète — à l'opposé du chemin chaud `reasoning_effort: "none"`.
  - **Architecture** : mêmes incompatibilités structurelles déjà actées pour le speech-to-speech (`voice_guard` calibré sur Whisper, appels d'outils FR non couverts ; voir entrée `2026-11-13` sur LFM3-Audio-2B).
- **Seule brique éventuellement inspirante** : le duo léger **Turn Controller 89 M + Streaming Audio Encoder 38,7 M** (Apache 2.0) comme référence d'architecture pour la détection sémantique de fin de tour / backchannel vs barge-in — non réutilisable tel quel en français (entraîné anglais/synthétique).
- **Rien d'implémenté, rien de téléchargé, rien de mesuré.**

## 2026-12-15 — Qwen4-35B-A3B ré-évalué via `oMLX 0.8.6rc2` (`oQ4e-mtp` + `Multilingual-Fix-LoRA-MLX`) : les deux blocages du 07/12 sont levés

Suite à la cartographie communauté Qwen4 de `@shuenrui` (09/12), deux pistes ont été mesurées sur le M5 Max 64 Go (`connections: 0`, même protocole FR `tools/bench_llm` + 9 cas maison/pièges FR + 10 cas anglais apprenant/Franglais STT + 10 cas de stress arithmétique/Hanzi FR, `temperature: 0.2`, `reasoning_effort: "none"`) :

1. **Ollama `0.40.21` — tuning `draft_num_predict` sur `qwen4:35b-a3b-q4_K_M-ctx32k`** (`presence_penalty` déjà à `0` dans le modèle, donc le conseil `presence_penalty: 0` ne suffit pas contre les fuites CJK) :
   - `draft_num_predict: 4` (défaut) : **83,1 tok/s**, prefill 10 k froid **2,34 s**, fuite `trois cent九十-un` présente.
   - `draft_num_predict: 3` : **92,0 tok/s** (+10,7 %), prefill 10 k froid **2,34 s**, fuite `九十` présente.
   - `draft_num_predict: 2` : **93,5 tok/s** (+12,5 %), prefill 10 k froid **2,61 s**, fuite `九十` présente.
   - Constat : gain réel (+12,5 %) mais toujours loin de `qwen3.6` (141 tok/s / 1,29 s) et fuite CJK non corrigée. (Note : Ollama propose désormais `qwen4:35b-a3b-dflash2-nvfp4` depuis le 12/12, non tiré car sans LoRA multilingual-fix et le runner MLX/nvfp4 d'Ollama avait régressé en outils sur `qwen3.6`.)
2. **`oMLX v0.8.6rc2` (`/Applications/oMLX.app`, DMG macOS 26/27 avec noyaux Metal Qwen4 précompilés)** + **`mlx-community/Qwen4-35B-A3B-oQ4e-mtp`** (`35,2 Go` disque, `qwen4_ple_ssd_offload: true`, cache préfixe RAM 4 Go + SSD paginé) :
   - **Pass 1 (Lightning MTP seul)** : `21,92 Go` RAM, **111,0 tok/s**, prefill 10 k froid `1,61 s`, fuite `九十` reproduite.
   - **Pass 2 (`RadixArk/Qwen4-35B-A3B-Dflash2`, 0,79 Go, quantifié 4-bit)** : `21,74 Go` RAM, **113,2 tok/s** médian (pics à **144,6 tok/s**), fuite `九十` reproduite. Note : `dflash_enabled` entre en conflit avec `lora_adapter` dans `oMLX` (`model_settings.py`).
   - **Pass 3 & banc complet (`mtp_enabled: true` + `lpetflo/Qwen4-35B-A3B-Multilingual-Fix-LoRA-MLX`, ~18 Mo sur `lm_head` uniquement)** : Lightning MTP et le LoRA `lm_head` **coexistent nativement** dans `oMLX 0.8.6rc2` (PR `#6227`).

| | `qwen3.6:35b-a3b-ctx32k` (Ollama, 07/12) | `qwen4:35b-a3b-ctx32k` (Ollama `d4`/`d2`) | `Qwen4 oQ4e-mtp + MTP + LoRA` (`oMLX 0.8.6rc2`) |
|---|---|---|---|
| Mémoire résidente active | 23 Go (`100% GPU`) | 21–22 Go (`100% GPU`) | **21,35 Go** (`PLE mmap` + cache 4 Go) |
| Fuite thinking (`reasoning_effort:"none"`) | **0** | **0** | **0** |
| Fuite CJK / Hanzi (tous tours + 10 stress FR) | **0** | fuite `九十` | **0 / 69 réponses** (`0/10` stress) |
| TTFT court à chaud (préfixe en cache) | **0,023 s** | 0,025 s | 0,052 s (hot cache) / 0,106 s (1er passage) |
| TTFT appel d'outil (médiane 18 cas) | 0,68 s | 0,82 s | **0,363 s** *(×1,87 plus rapide)* |
| Contexte long (~10 k chars, 5 640 tok) à froid | 1,29 s | 2,34–2,61 s | **0,742 s** *(×1,74 plus rapide, ~4 480 tok/s)* |
| Contexte long replay / suite chaude | **0,03 s / 0,09 s** | 0,03 s / 0,11 s | 0,067 s / 0,159 s *(persistant SSD)* |
| Décodage (médiane prose FR courte) | **141 tok/s** | 83 / 93,5 tok/s | **121–127 tok/s** *(pics 138–145 tok/s)* |
| Outils web/météo FR (18 cas / `news` strict) | **18/18** (`météo` 3/3) | **18/18** (`météo` 1/3) | **18/18 strict** (`météo` 2/3, `web_search` 1/3) |
| Outil parasite sur latence sans outil | 0/18 | 0/18 | **0/18** |
| Maison + pièges FR (9 cas) | **9/9** | **9/9** | 8/9 *(a cherché l'heure à Tokyo via `web_search`)* |
| Anglais apprenant + Franglais STT (10 cas) | **10/10** | 9/10 | 9/10 *(sur « agenda », propose de créer l'outil avant d'appeler `request_feature`)* |

- **Verdict :** `oMLX 0.8.6rc2` + `Qwen4-35B-A3B-oQ4e-mtp` (`qwen4_ple_ssd_offload: true`, `mtp_enabled: true`) + `Multilingual-Fix-LoRA-MLX` lève **les deux blocages** du 07/12 (0 fuite Hanzi, prefill 10 k à froid presque 2× plus rapide que `qwen3.6`, TTFT d'appel d'outil quasi divisé par 2, 1,7 Go de RAM en moins que `qwen3.6`, et vision prête à l'emploi).
- **Bascule en production appliquée le 15/12 (accord de Fred) :**
  - `ops/launchd/com.merlin.omlx.plist` installé et bootstrappé (`127.0.0.1:8000`, `--headless`, `ProcessType: Interactive`, cache RAM 4 Go + SSD paginé `~/.omlx/cache`, `is_pinned: true`, `ttl_seconds: null` dans `~/.omlx/model_settings.json` → préchargé en 7 s, **~21,9 GiB** résidents).
  - `bot.py` basculé sur `http://127.0.0.1:8000/v1` + `Qwen4-35B-A3B-oQ4e-mtp` (`_preload_llm()` gère oMLX via `/api/status` + ping 1 token et conserve le chemin Ollama `:11434` en rollback).
  - `ops/check-ai-stack.sh` migré sur `oMLX :8000` (`/health`) + `/api/status` (auto-rechargement si absent) : **5/5 ok**.
  - Vérifié bout-en-bout après `launchctl kickstart -k com.merlin.bot` via 3 sondes `tools/probe_rtvi.py` (`PROBE OK` : arithmétique FR 0 Hanzi, météo FR Lyon via outil, météo EN Franglais « *made AO* » La Rochelle via outil, 0 erreur dans `data/merlin.log`).
  - Nettoyage : `qwen3.6` déchargé d'Ollama (`ollama ps` vide, conservé sur disque en rollback instantané via `LLM_BASE_URL` / `LLM_MODEL` — **plus vrai depuis le 25/12**, voir 2026-12-25 « Ollama retiré »), tags inutilisés `qwen4:35b-a3b-q4_K_M*` (~37 Go) et `~/.omlx/models/Qwen4-35B-A3B-Dflash2` (0,8 Go) supprimés. Note : `oMLX v0.8.6rc2` est une release candidate — mettre à jour vers `0.8.6` stable dès sa sortie.

## 2026-12-15 — Banc STT sur 64 clips réels (`Whisper fp16` vs `Parakeet v3` vs `Kyutai 1B`) + anatomie de la latence `fin de tour`

Mesuré sur les **64 clips audio réels** du foyer capturés via le canal prod (`data/speaker-eval/` : 20 `camille` FR, 24 `fred` FR, 20 `fred-en` EN accent français ; 1 m, 2–3 m, voix douce, ordres courts, dos au téléphone) + contention GPU en parallèle de `oMLX` (`Qwen4-35B-A3B-oQ4e-mtp` actif sur `:8000`) + 10 phrases d'éveil/domaine « Olympia » (FR+EN, Kokoro) :

| | `whisper-large-v3-turbo` (fp16, actuel) | `parakeet-tdt-0.6b-v3` (`parakeet-mlx`) | `kyutai/stt-1b-en_fr-mlx` (`moshi-mlx`) |
|---|---|---|---|
| Mémoire pic Metal | 2,56 Go | **2,49 Go** | 2,01 Go |
| Latence médiane / p90 (FR / EN) | 97,5–97,8 / 94,8 ms (p90 106–116 ms) | **38,4–39,6 / 36,2 ms** (p90 50–63 ms, **×2,5**) | batch 1,69–1,93 s ; streaming **30,8–31,0 ms / trame 80 ms** (~38 % GPU continu) |
| WER `camille` FR (20 clips) | 10,28 % (22/214) | **7,01 %** (15/214, **−32 %**) | 42,06 % (90/214) |
| WER `fred` FR (24 clips, aligné script) | 28,88 % (67/232) | **20,26 %** (47/232, **−30 %**) | 48,71 % (113/232) |
| WER `fred-en` EN (20 clips, accent FR) | 16,98 % (36/212) | **15,09 %** (32/212, **−11 %**) | 70,28 % (149/212) |
| Éveil « Olympia » (6 FR + 4 EN) | 10/10 *(avec `initial_prompt`)* | **10/10** *(sans prompt ; `Beam` booster dispo)* | — |
| Contention GPU vs `oMLX` Qwen4 (idle `44,5 ms` / `156,8 tok/s`) | — *(batch ponctuel ~100 ms)* | **`43,9 ms` / `153,8 tok/s` (−1,9 %)** même en rafale 4×/s | `48,9 ms` / `144,8 tok/s` (−7,7 %), `32,6 ms`/trame (`0/56` > 80 ms) |

- **Verdict Kyutai STT (`stt-1b-en_fr-mlx`) : ÉCARTÉ.** Contrairement à l'hypothèse « upgrade stratégique » du 21/08, le modèle **décroche brutalement en champ lointain / voix douce / ordres courts FR** (bascule en anglais halluciné : *« Allume la lumière de la cuisine »* → *« I didn't even know that I could »* ; *« Baisse le volume dans le séjour »* → *« That's the ring of essentials »*) et **s'effondre sur l'anglais avec accent français** (70,3 % WER). De plus, il occupe ~38 % du GPU en continu et impose 0,5 s de délai fixe.
- **Verdict Parakeet v3 (`mlx-community/parakeet-tdt-0.6b-v3`) : CANDIDAT PROMU.** 2,5× plus rapide que Whisper fp16 (`36–40 ms` vs `95–98 ms`), nettement meilleur en WER sur les 3 jeux réels du foyer (corrige *« bolets »*→*« volets »*, *« abandonnée »*→*« randonnée »*, *« half past six minutes »*→*« half past six in winter »*), 10/10 sur « Olympia » sans prompt, et contention quasi nulle avec `oMLX` (−1,9 % même en rafale). Point à vérifier avant bascule : comportement sur silences/bruits de fond (pas de `no_speech_prob`/`avg_logprob` façon Whisper — s'appuyer sur le plancher RMS + filtre d'hallucinations, à tester sur bruits réels).
- **Découverte majeure sur la latence en production (session réelle du 15/12 17h28 sous `oMLX`) :**
  - Sur le tour chaud (*« Qu'est-ce qu'on peut faire ensemble ? »*, total **1,74 s**), le LLM `oMLX` ne prend que **13 ms** TTFB et Whisper seulement **121 ms** ; **`1,00 s`** provient de la prise de tour : **`0,80 s`** de silence statique Silero VAD (`vad_stop_secs=0.8`) **alors que `Local Smart Turn v3.2` tourne déjà en parallèle** (et loggue explicitement un `WARNING` demandant `stop_secs=0.2` !) + **`0,20 s`** d'attente morte dans `TurnAnalyzerUserTurnStopStrategy` après réception d'une transcription batch déjà finale.
  - **Implémenté et déployé le 15/12 (accord de Fred) :**
    - Vérification bruit/silence Parakeet v3 : **0/7 hallucinations** (silences 1 s/3 s, bruit blanc 0,005–0,08 RMS, ronflette 60 Hz, clic). Installé `parakeet-mlx==0.8.2` (+ `dacite==1.9.3`, `--no-upgrade`, aucune dépendance épinglée modifiée) dans `venv` et `requirements.txt`.
    - `voice_guard.py` : `GuardedParakeetSTT` (singleton partagé `get_shared_parakeet()` + `preload_stt()` au démarrage du bot en 1,7 s, `ttfs_p99_latency=0.15`, `STTSettings(model=..., language=...)`), `ttfs_p99_latency=0.20` ajouté sur `GuardedWhisperSTT`, fabrique `create_stt()` pilotée par `MERLIN_STT_ENGINE=parakeet|whisper` (défaut `parakeet`).
    - `lang_profile.py` : `vad_stop_secs` abaissé de `0,8 → 0,5 s` FR (`MERLIN_VAD_STOP_SECS`) et `1,0 → 0,7 s` EN (`MERLIN_VAD_STOP_SECS_EN`) — compromis volontaire au-dessus de `0,2 s` pour ne pas découper les pauses respiratoires mi-phrase devant `VoiceGate`/`EchoAwareMinWordsStrategy` (qui réinitialise `TurnAnalyzerUserTurnStopStrategy` à l'arrivée du 1er `TranscriptionFrame`).
    - Validé : tests offline 100 % OK (`test_voice_guard`, `test_wake_word`, `test_latency_metrics`, `test_tts_tuning`), bot relancé (`connections: 0`), monitor 5/5 ok, sondes audio WebRTC FR+EN (`tools/probe_rtvi.py`) passées (`VAD stop → Parakeet + TitaNet + VoiceGate` en **~101 ms** à chaud, attente fallback `TurnAnalyzer` tombée à `0 s`).

## 2026-12-16 — Retour d'usage réel (24 tours Parakeet v3 + `oMLX` Qwen4) : ajustements fins (`lang_profile.py`)

Première session matinale complète (24 tours réels : 16 simples, 8 outils + 159 énoncés ambiants filtrés sans aucun faux éveil ; 0 erreur, 0 fuite CJK/Hanzi, `oMLX` stable toute la nuit) :
- **Latence mesurée en prod :** tours simples médiane **1,23 s** (`min 1,05 s`, `p90 1,46 s`, contre 2,12 s la veille) ; `fin de tour` **0,59 s** (`p90 0,62 s` vs 1,57–2,00 s) ; `oMLX` Qwen4 TTFB **0,01 s** (`p90 0,02 s`) ; Kokoro TTS **0,19 s** ; tours outils médiane **1,50 s**.
- **Trois frottements observés et corrigés dans `lang_profile.py` :**
  1. **`vad_stop_secs` FR `0,5 → 0,65 s`** : deux coupures sur pause naturelle à `0,5 s` (*« Olympia… »* avant la commande, et *« Cuisine et euh… [séjour] »*). À `0,65 s`, on garde ~350 ms de gain net sur l'ancien `0,8 s + 0,2 s` d'attente morte.
  2. **Clôture polie (`FR.closer_filler`)** : *« Ça ira merci. »* n'avait pas fermé l'échange (`ira` absent de `closer_filler`), laissant la fenêtre ouverte sur la musique Sonos → ajout de `ira`, `suffira`, `suffit`, `tout` (+ test de régression dans `tools/test_voice_guard.py`).
  3. **Questions de politesse Qwen 4 (`FR_SYSTEM_PROMPT`)** : deux fins de réponse (*« Comment puis-je t'aider aujourd'hui ? »*, *« Qu'est-ce que je peux faire pour toi d'autre ? »*) ont armé la fenêtre longue 15 s pendant la musique → règle renforcée avec ces formulations exactes.
- **Limitation Parakeet v3 consignée (à surveiller) :** sans verrou `language="fr"`, les mots français très courts/marmonnés ou paroles de chansons anglaises dans la fenêtre de suivi peuvent basculer en anglais (*« À Bordeaux »* → *« A ball. »*, paroles de *Thinking Out Loud*). Hors fenêtre, VoiceGate filtre tout (159/159).
- **Noms d'artistes anglais/britanniques déformés par le STT FR (`plugins/sonos_musique.py`, même jour) :**
  - **Fix retenu (réparation phonétique côté LLM, 0 ms) :** consigne explicite ajoutée au `SCHEMA` de `sonos_musique` (reconstruire l'orthographe réelle des artistes/titres anglais/britanniques déformés phonétiquement avant l'appel). Mesuré sur `oMLX` Qwen 4 (`temperature: 0.2`, `reasoning_effort: "none"`) : **6/12 → 11/12** sur les cas de base (`Radiaoed`→`Radiohead`, `Oazisse`→`Oasis`, `Arktik Monki`→`Arctic Monkeys`, `Doua Lipa`→`Dua Lipa`, `Dévid Boï`→`David Bowie`) + **5/6** sur des artistes britanniques jamais cités dans le schéma (`Pink Floïde`→`Pink Floyd`, `Eltonne Jaune`→`Elton John`, `Lède Zépline`→`Led Zeppelin`, `Roliing Ston`→`Rolling Stones`, `Dépeche Maode`→`Depeche Mode`), soit **16/18** total. Tests `tools/test_sonos_musique.py` 100 % OK ; chargé à chaud par `load_plugins()` sans restart.
  - **Piste écartée (`parakeet_mlx.boost` en `Beam(3)`) :** benché sur 10 phrases FR avec artistes britanniques (31 puis 250 artistes NAS+UK boostés) : **×5 plus lent** (`36,9 ms` `Greedy` → `185,7–196,2 ms` `Beam`, pics `315 ms`), tronque parfois le dernier mot (*« dans le bu »*), et ne corrige que 2–3 noms sur 10. On garde Parakeet en `Greedy()`.

## 2026-12-21 — Cerveau familial indépendant partagé avec OpenClaw + boucle d'auto-amélioration

- **Décision d'architecture : coffre indépendant (`~/Developer/ai/family-brain`) + accès à deux vitesses.**
  - **Pourquoi pas tout router par OpenClaw `/v1/chat/completions` :** casserait la latence médiane de 1,23 s (prompt lourd, `thinkingDefault: "low"`, boucle agent), contournerait les schémas calibrés (`sonos_musique`, `lang_profile`), et ouvrirait les droits opérateur d'OpenClaw aux voix non-Fred.
  - **Pourquoi pas mettre le cerveau dans `~/.openclaw/workspace` :** la mémoire familiale en Markdown/Git doit rester indépendante d'OpenClaw (compatible Obsidian, portable, prête pour des agents multi-famille isolés : OpenClaw documente explicitement que le mode multi-utilisateur sur un seul agent n'est pas une frontière de confidentialité).
  - **Architecture retenue :**
    1. **Coffre pur Markdown/Git (`~/Developer/ai/family-brain`)** partitionné par confidentialité : `shared/` (foyer), `members/<prenom>/` (privé par adulte + `kids/`), `system/` (admin/méta).
    2. **Lib + MCP zéro-dépendance (`mcp/family_brain.py`, `mcp/server.py`)** en Python stdlib (`sqlite3` FTS5 `remove_diacritics 2` + `fcntl.flock` + ACL par `--actor`). Merlin Voice l'importe directement (~5 ms, 0 IPC) ; OpenClaw la monte en MCP stdio (`--actor fred`) + indexe les sous-arbres autorisés via `agents.entries.main.memory.search.extraPaths` (`evergreen: true`) — les futurs agents `camille`/`family` n'hériteront pas de `members/fred/`.
    3. **Attribution du locuteur (`bot.py`) :** `UserTranscriptLogger` propage `frame.speaker_name` sur `llm.merlin_speaker` à chaque tour vocal (et `on_client_message` pour le chat clavier authentifié par Bearer) ; `plugins/_brain_common.py` applique les ACL et filtre `ask_openclaw` (mappé par défaut sur `fred:main` uniquement via `MERLIN_OPENCLAW_AGENT_MAP`).
    4. **Préfixe de session statique :** `_system_prompt()` ajoute `system/household_brief.md` (~400 tokens) une fois par session pour garder le cache KV `oMLX` chaud.
    5. **Auto-amélioration en 3 niveaux :**
       - *Niveau 1 (auto, réversible)* : cron OpenClaw `02:30` (`mcp/sync_voice.py`, lecture seule `?mode=ro` sur `transcripts.db`) distille les tours propres hors mode privé vers `shared/memory/YYYY-MM-DD.md` avant Dreaming `03:00` et rafraîchit `household_brief.md`.
       - *Niveau 2 (`propose` puis `auto` optionnel)* : OpenClaw `skill-workshop` passé en `autonomous.mode: "propose"` (revue via `/learn drafts` ou UI) tant que la qualité sur `Qwen4-35B-A3B` n'est pas calibrée.
       - *Niveau 3 (humain obligatoire)* : `sync_voice.py` mine les rejets `[filtré: …]` et latences ≥ 4 s vers `system/learnings/YYYY-MM-DD.md`, un cron dimanche `18:00` synthétise au plus 5 propositions dans `system/learnings/weekly-review-latest.md` sans jamais modifier code, seuils `voice_guard.py`, ni config OpenClaw. `workshop.py` garde ses gates AST + smoke test + approbation explicite ; `request_feature` duplique aussi vers `system/backlog.md`.
- **Anti-régression schémas atelier :** exemples obsolètes (*« liste de courses »*, *« e-mail »*, *« agenda »*, *« note »*) remplacés dans `request_feature.py`, `build_skill.py` et `approve_skill.py` par *« horaires de marée »* / *« horaires de train SNCF »* (leçon du 2026-12-07).

## 2026-12-23 — Mistral 5 Nano (`NemoChonk-Nano-95B-A7B-Preview`) : écarté du chemin chaud (thinking non désactivable + mémoire ; analyse, rien de mesuré ni téléchargé)

Sources lues le 23/12 : carte HF `mistralai/NemoChonk-Nano-95B-A7B-Preview` (preview du 17/12, MoE 95,2 B / **6,7 B actifs**, 512 experts routés top-10 en MXFP4 natif, 32 couches récurrentes GDP + 8 d'attention creuse à 1 tête KV, tête MTP 3 tokens, contexte 1 M, texte + image, licence « Mistral 5 Ecosystem Open-Weight » = MIT modifiée), banc Mac `libre-software.net` (M5 Ultra 96 Go, `oMLX 0.8.8`), test téléphonique Dasha (18/12), banc Pondhouse, doc Unsloth, cartes communautaires (`sh0wie`, `LookAtMyQuant`, `PaulWCZ/nemochonk_mlx`, `atbender`), notes de version `oMLX 0.8.7`/`0.8.8`.

- **Bloquant n°1 — le thinking n'a pas de « off » (même classe que gemma4:26b le 15/08 et LFM2.5 le 21/10).**
  - Carte officielle : `reasoning_effort` = `low` / `high` (défaut) / `max`, rien d'autre. `libre-software.net` : « there is no "off" ». OpenRouter renvoie un HTTP 400 sur `"none"` (« Reasoning is mandatory for this endpoint »). `oMLX 0.8.7` (#6607) « mappe `reasoning_effort` sur les niveaux que le modèle connaît » : notre `"none"` serait donc rabattu sur `low`, pas honoré. Une seule carte communautaire (`sh0wie`) parle d'un mode « off », sans mesure.
  - Coût mesuré par Dasha à l'effort minimal : **médiane 52,5 tokens de raisonnement, p90 243,5** avant le premier mot ou appel d'outil. À ~107 tok/s (chiffre `oMLX 0.8.8` M5 Max, oQ4e + Lightning MTP, 1 requête), cela fait **~0,5 s médian et ~2,3 s au p90** ajoutés au premier contenu — estimation, pas une mesure. Titulaire en prod : TTFB LLM 0,01 s, TTFT outil ~0,34–0,38 s. Le p90 dépasse le seuil d'élimination (~1 s) fixé le 21/10.
- **Bloquant n°2 — mémoire sur les 64 Go de `thor`.**
  - `oQ4e-mtp` : 58,5 Go sur disque, pic **62–65 Go** mesuré sur un Mac 96 Go. `oQ3e-mtp` : 45,5 Go chargés, demande `sudo sysctl iogpu.wired_limit_mb=56000`, jamais testé sur un Mac 64 Go. Qwen4 occupe 21,9 Go ; les deux ne cohabitent pas.
  - Le 3 bits abîme d'abord le multilingue : même premier token que l'original sur **74,3 %** des prompts multilingues en oQ3e contre **89,0 %** en oQ4e (chiffres mlx-community) ; Unsloth note que le chat multilingue est le jeu le plus dur à 2–3 bits. Aucune donnée spécifique au français nulle part.
  - Nuance (notes `oMLX 0.8.8`, #6717) : Nano tourne sur un Mac 64 Go via **MoE Expert Offload** (experts lus depuis le SSD). Aucun débit publié pour ce mode ; ça lève « ça ne charge pas », pas la latence.
- **Comportement vocal (Dasha, hébergé, anglais, raisonnement actif — donc indicatif seulement)** : chaîne de pensée **prononcée** dans 4/48 appels, markdown brut lu par le TTS dans 4/48, un blocage LLM de 64,65 s, 1 fausse confirmation sur 60, bon outil 44/47, 0 réponse sous 1 s sur 109. Verdict de l'auteur : « unsafe for production voice agents as tested ». Contraire à la préférence « ne pas agir à tort ».
- **Ce qui est réellement nouveau côté efficacité (aucun ne lève le bloquant n°1)** :
  - Tête MTP intégrée : `oMLX` profondeur 2 = 102 → 155 tok/s en moyenne sur M5 Ultra (décodage glouton ; acceptation sous échantillonnage recommandé temp 1,0 / `min_p` 0,005 non mesurée).
  - Experts entraînés en MXFP4 : le 4 bits est quasi sans perte (Unsloth `UD-Q4_K_XL` 98,28 % top-1 vs référence 8 bits).
  - `LookAtMyQuant` 32 Go : 32,46 Go résidents, 59,4 tok/s sur M5 Max 128 Go, qualité dans le bruit de l'original (81,25 % vs 77,50 %, p = 0,108, 240 essais) — mais moteur propre (`lamq serve`), pas `oMLX`, ni TTFT, ni outils, ni français.
  - Experts streamés depuis le SSD : 26,5–29,7 tok/s dans 12,9 Go sur M5 Max (`lamq`), 5 tok/s sur un M1 16 Go (`atbender`). Élagage d'experts `REAP-384` : 37,8 GiB, « 94,82 % match », méthode non expliquée.
- **Pour, sur papier (chiffres Mistral, effort `max`, donc hors de notre régime)** : indice AA 35,6 contre 24,7 pour Qwen4-35B-A3B, non-hallucination AA-Omniscience 82,4 contre 79,6.
- **Verdict : pas de bascule, pas de banc.** Le test d'élimination cheap (premier contenu sous `reasoning_effort` le plus bas, compte des chunks de raisonnement) coûterait 45,5 Go de téléchargement **et** le déchargement de Qwen4, donc Olympia coupée pendant le test : pas rentable tant que le bloquant n°1 est documenté par quatre sources indépendantes.
- **Ce qui rouvre le dossier** : une version non-preview de Mistral avec un vrai mode sans raisonnement (ou une mesure auto-hébergée de `enable_thinking=False` au niveau du template, que Dasha cite comme test suivant non fait) ; un build de qualité 4 bits ≤ ~35 Go servi par `oMLX` ; des résultats d'appels d'outils en français.

## 2026-12-23 — `oMLX 0.8.6rc2` → `0.8.8` (stable) : mesuré avant/après, pas de régression ; `0.8.9` (sortie le jour même) volontairement non prise

Demande de Fred. Clôt le « à suivre : monter vers `oMLX 0.8.6` stable » du 15/12 (`0.8.6` a été remplacée le jour même par le hotfix `0.8.7`, puis `0.8.8` le 21/12).

- **Pourquoi `0.8.8` et pas `0.8.9`** : `0.8.9` est sortie le 23/12 à 10:39 UTC, ~6 h avant la mise à jour. Elle retouche les chemins de décodage Qwen4 (#6913, #6161), a déjà eu une régression Qwen4 corrigée juste avant le tag (#6893 → #6920, correctif bien inclus dans `v0.8.9`), et recalcule une fois le cache SSD des modèles à profil LoRA (le nôtre). Ses gains visent le multi-requêtes et DFlash, pas notre régime (1 requête, Lightning MTP + LoRA). À reprendre après quelques jours de recul.
- **Procédure** (`connections: 0` vérifié avant chaque coupure) : DMG `oMLX-0.8.8-macos26-27.dmg` depuis la release GitHub, **sha256 conforme** au digest publié (`cfe85a3f…4614de`), signature `Developer ID Application: Heejun Kim (PSK5Q5T46L)` identique à l'app installée, notarisation acceptée par Gatekeeper. `launchctl bootout com.merlin.omlx` → ancienne app déplacée dans `~/.omlx/rollback/oMLX-0.8.6rc2.app` → `ditto` de la nouvelle → `launchctl bootstrap`. **29 s d'indisponibilité**, modèle épinglé rechargé tout seul. Plist inchangé.
- **Chargement vérifié dans `~/.omlx/logs/server.log`** : `Lightning MTP enabled`, `LoRA adapter …Multilingual-Fix-LoRA-MLX: 1 projections`, `PLE mode: mmap`, `Pinned model`, `Loaded model … (actual: 21.36GB)`. `model_settings.json` inchangé ; `settings.json` gagne seulement `integrations.omp_model: null`.
- **Banc avant/après, même session, même protocole** (`tools/bench_llm` pointé sur `:8000`, vrai prompt FR + **14** schémas d'outils actuels = 3 376 tokens de préfixe, `temperature: 0.2`, `reasoning_effort: "none"`, + 10 cas de stress arithmétique FR, + tour long rendu réellement froid par un nonce en tête d'historique). Les chiffres ne sont pas comparables un à un à ceux du 15/12 (10 outils à l'époque).

| | `0.8.6rc2` | `0.8.8` |
|---|---|---|
| Mémoire modèle (`/api/status`) | 21,94 Go | 21,94 Go |
| TTFT court, préfixe en cache (médiane / p90, 18 runs) | 0,096 / 0,117 s | **0,068 / 0,102 s** |
| TTFT appel d'outil (médiane / p90, 18 cas) | 0,376 / 0,436 s | **0,339 / 0,373 s** |
| Contexte long froid (6 721 tokens, 3 runs) | 0,877 / 0,844 / 0,830 s | 0,911 / 0,871 / 0,851 s |
| Contexte long, replay | 0,142 s | 0,133 s |
| Décodage prose FR (3 runs) | 136 / 128 / 121 tok/s | 125 / 138 / 117 tok/s |
| Outils 18 cas (strict) | 18/18 | 17/18, puis **200/200** en re-mesure |
| Outil parasite sur les 6 questions sans outil | 0/18 | 0/18 |
| Chunks de raisonnement (`reasoning_effort:"none"`) | 0 | 0 |
| Fuite CJK / Hanzi | 0/49 réponses | 0/49 réponses |

  Lecture : TTFT court et TTFT outil un peu meilleurs (~−10 %), prefill froid et décodage dans le bruit (écart ≤ 4 %, 3 runs). Aucun gain spectaculaire attendu ni constaté : l'intérêt est de quitter une release candidate.
- **Le seul raté, à surveiller** : 1 requête sur ~300 en `0.8.8` (« Qui a gagné le dernier Grand Prix de Formule 1 ? », 1er passage) a généré 200 tokens sans rien de visible puis `finish_reason=length`. Log serveur : `Unclosed tool-call envelope at end of stream; withheld 582 characters` (enveloppe `<tool_call><function=web_search>` jamais refermée = appel d'outil qui s'emballe). Non reproduit : 20/20 sur la même question, 180/180 sur les 18 cas ×10. Historique `0.8.6rc2` : **0 `finish_reason=length`** sur 324 complétions du 16 au 22/12. Un événement ne permet pas de conclure à une régression. `bot.py` n'envoie pas de `max_tokens` : en prod un tel emballement irait jusqu'au plafond serveur. Pour vérifier après quelques jours : `grep -c "Unclosed tool-call envelope" ~/.omlx/logs/server.log*`.
- **Bout en bout** : `ops/check-ai-stack.sh` **5/5 ok** ; sondes `tools/probe_rtvi.py` `PROBE OK` (arithmétique FR sans Hanzi, météo FR Lyon via outil, session EN). 0 erreur dans `data/merlin.log` (seuls les `WARNING Media stream error` de déconnexion des sondes).
- **Deux constats préexistants, PAS causés par la mise à jour (identiques sur les deux versions)** :
  1. **Franglais « made AO » cassé depuis le 15/12** : « *What is the made AO tomorrow in La Rochelle?* » n'appelle plus la météo. A/B fait exprès (retour temporaire en `0.8.6rc2`, 5 sondes, puis retour en `0.8.8`) : **0/5 sur `0.8.6rc2`** (5 demandes de reformulation) et **0/5 sur `0.8.8`** (4 reformulations + 1 « *I don't have a tool for tide schedules yet… build a tide tool?* »). Le 15/12 la sonde passait. Hypothèse non vérifiée : les changements de prompt du 21/12 (exemple « horaires de marée » dans `request_feature`/`build_skill`/`approve_skill`, 4 plugins cerveau, `household_brief.md`) — la réponse « tide tool » pointe vers l'exemple marée + La Rochelle. Échoue du bon côté (ne pas agir), mais c'est une régression du cas mode-anglais du 07/12 : à re-mesurer sur les 10 cas anglais.
  2. **Arithmétique fausse sans raisonnement** : « dix-sept fois vingt-trois » → « trois cent quarante-neuf » (391 attendu) et « quatre-vingt-seize divisé par huit » → « douze et demi » (12 attendu), sur les deux versions. Les bancs précédents ne vérifiaient que l'absence de Hanzi, pas l'exactitude.
- **Avertissement de démarrage nouveau, sans action** : `Metal cap (51.8GB) is below the oMLX memory ceiling (58.9GB)… Raise it with: sudo sysctl iogpu.wired_limit_mb=60293`. Non appliqué : l'enforcer tourne en `tier=balanced, ceiling=44.8GB`, sous le plafond Metal, et le modèle fait 21,9 Go. Le plafond rapporté par `/api/status` passe de 41,94 à 47,9 Go.
- **À surveiller (issue amont ouverte #6895, `0.8.8`)** : un `omlx-server` monté à 98,75 Go de RSS **au repos** jusqu'au kernel panic sur un M5 Ultra 96 Go (tier `Aggressive`, hot cache à 0, modèle de 47,6 Go). Non reproduit par le mainteneur, config différente de la nôtre (`balanced`, hot cache 4 Go, 21,9 Go). Le monitor ne regarde pas le RSS.
- **Rollback** : `launchctl bootout gui/$(id -u)/com.merlin.omlx`, remettre `~/.omlx/rollback/oMLX-0.8.6rc2.app` à la place de `/Applications/oMLX.app`, `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.merlin.omlx.plist` (fait une fois pour l'A/B : ~30 s). Sauvegardes `model_settings.json.0.8.6rc2` et `settings.json.0.8.6rc2` au même endroit. Ménage quand `0.8.8` aura fait ses preuves : `rm -rf ~/.omlx/rollback` (1,7 Go).

## 2026-12-23 — Client natif iOS/iPadOS « Olympia » : lead du 06/09 rouvert, v0 construite (`ios/`)

**Demande de Fred** : une vraie app pour dépasser les limites du client web, avec la boule de l'Atlas Studio de Toké (document « Atlas Studio iPad — interface », reçu le 23/12). Décision d'usage, pas de nouvelle mesure : l'analyse du 06/09 reste vraie (l'app ne touche aucun plafond côté Mac).

- **Transport : SmallWebRTC + RTVI, à l'identique du dashboard. Serveur inchangé pour le transport** (une seule addition ensuite : le message `interrupt`, voir plus bas). L'app refait ce que fait `static/index.html` : piste micro + un transceiver audio `recvonly`, canal de données `pipecat`, `ping` brut toutes les secondes, `client-ready` 1.4.0, chat écrit par le `client-message` `chat` (pas `send-text`, cf. 17/08), `lang` dans `/api/offer`. Écartés : (1) le SDK iOS Pipecat — pas vérifié contre SmallWebRTC, et il ferait lui-même la requête d'offre, donc pas de contrôle sur le certificat ni sur l'en-tête Bearer ; (2) un nouveau transport WebSocket PCM comme chez Toké — demanderait de toucher le pipeline calibré. Dépendance unique : `stasel/WebRTC` 159.0.0 (binaire, SwiftPM).
- **Les états de la boule sont déduits côté app** (le serveur n'envoie pas d'état) par une machine à états pure et testée (`OlympiaCore/Dialogue.swift`) : veille (connecté, attend « Olympia ») → écoute (`user-started-speaking`, ou fenêtre de suivi de 12 s après la voix, = `MERLIN_FOLLOWUP_SECS`) → « je cherche » (`gate-decision` accepté, `bot-llm-started`, outil en cours) → parle → écoute. Un tour rejeté hors fenêtre de suivi retombe en veille. **Mode privé** lu dans le `reason` des `gate-decision` (`privé`, `… mode privé`, `fin du mode privé …`) : si ces libellés changent dans `voice_guard.py` / `dashboard_api.py`, il faut suivre dans `Dialogue.applyGate` (test `testPrivacyHoldAndBothWaysOut`). L'app utilise `bot-llm-stopped` (RTVI standard, pas utilisé par le dashboard) pour finir un tour écrit silencieux.
- **Boule** : valeurs du document de Toké (nuée de points liés, 3 anneaux pointillés 0,490 / 0,435 / 0,380, couleurs par état, transitions ~0,5 s, attaque rapide / relâche lente, 13 % du rayon au plus fort). Niveau sonore lu dans les statistiques WebRTC 10×/s (`media-source` = micro, `inbound-rtp` = voix). Ajout propre à Olympia : état « mode privé » (anneaux violets `#8E6BBF`, presque à l'arrêt). Non repris de l'Atlas Studio : cartes en orbite, fenêtres, grille, densité, Live Activity, Face ID — Merlin n'envoie pas d'écrans.
- **Certificat** : le jeton Bearer ne part que si iOS fait confiance au certificat, ou si son empreinte SHA-256 est exactement celle que l'utilisateur a approuvée dans l'app (alerte au premier contact, à comparer avec `openssl x509 -in cert.pem -noout -fingerprint -sha256`). Pas de `NSAllowsArbitraryLoads`. Jeton dans le trousseau.
- **Reconnexion** : la liaison tombée (ICE `failed`/`closed`, `disconnected` > 2,5 s, canal fermé, canal jamais ouvert en 8 s) est rouverte seule, 1-2-4-8-15 s, tout de suite au retour du réseau. Pas de nouvel essai automatique si quelqu'un doit agir (token refusé, certificat inconnu, micro refusé).
- **Vérifié le 23/12** : 25 tests `swift test` ; au simulateur iPad, session réelle contre le bot **sans audio** (`OLYMPIA_TEST_NO_AUDIO=1`) : empreinte approuvée, 200 sur `/api/offer`, ICE connecté, `client-ready` vu dans `data/merlin.log` (`library='olympia-ios'`), chat écrit silencieux « test reçu » revenu au fil, retour en veille ; boucle de reconnexion sur un port fermé ; mises en page iPad et iPhone sur captures ; build signé installé sur l'iPad de Fred.
- **PAS vérifié** : tout ce qui est audio (capture, lecture, annulation d'écho en mode `videoChat`, boule qui suit le son), l'écran verrouillé / l'arrière-plan, le comportement du gate locuteur sur ce **nouveau canal acoustique** (traitement voix d'iOS ≠ Safari : s'attendre à des scores TitaNet différents, même règle que l'item 14 — top-up avant de conclure), les boutons Chut / Réveiller en session réelle (la reconnexion après un vrai redémarrage du bot a été vérifiée plus tard le même soir, voir plus bas).
- **Incident pendant les essais** : au simulateur, l'unité audio (`AURemoteIO::Initialize`, délai RPC dépassé) a fait planter l'app juste après l'offre → **une session à moitié ouverte est restée 60 s sur le bot** (`connections: 1`, ICE en `checking`) avant que SmallWebRTC la ferme seul. Propre au simulateur (pas de micro utilisable) ; d'où le mode d'essai sans audio. À retenir : un client qui meurt entre l'offre et l'ICE occupe un pipeline pendant 60 s.
- **Essais sur appareil réel, iPad mini 6 (iPadOS 27.3), 23/12 au soir, pilotés par Device MCP (`device-mcp-cli`)** :
  - **Passé** : lancement après approbation du profil développeur dans Réglages ; invites micro et réseau local ; empreinte affichée par l'app identique à celle de `cert.pem` (comparée avant « Faire confiance ») ; session réelle **avec audio** sans plantage (le plantage `AURemoteIO` était bien propre au simulateur) ; **voix d'Olympia jouée** sur un tour écrit à voix haute (boule rouge « touche pour me couper », puis verte pendant la fenêtre de suivi ; niveau `inbound-rtp` mesuré non nul) ; **session tenue 25 s app en arrière-plan puis 30 s écran verrouillé** (`connections: 1`, aucun `No audio frame received` côté bot, minuteries de l'app toujours actives) ; « Déconnecter » ferme la session côté bot en moins de 2 s.
  - **Micro : NON validé, et le blocage n'est pas dans l'app.** Pendant toute la session, `media-source` rapporte une énergie **exactement nulle** (`0.000e+00` sur 12 s, durée d'échantillons qui avance). Contre-essai hors WebRTC et sans traitement de la voix (`AVAudioEngine`, catégorie `record`, mode `measurement`, `OLYMPIA_TEST_RAWMIC=1`) : 96 000 échantillons, **RMS = 0 et crête = 0**. Un micro ouvert ne rend jamais des zéros exacts : l'iPad mini livrait du silence numérique à l'app (session audio pourtant correcte : `PlayAndRecord` / `VideoChat`, entrée `MicrophoneBuiltIn`, sortie `Speaker`, permission accordée, `inputMuted=false`). Cause non établie ; piste la plus probable : étui fermé (coupure matérielle du micro sur les iPad récents) alors que l'écran était tenu allumé par l'automatisation. À refaire étui ouvert, avec une vraie voix.
  - **Conséquence** : aucun tour vocal réel n'a été fait (ni capture, ni annulation d'écho, ni verdict du gate sur ce canal). L'essai par la voix du Mac (`say`) n'a rien donné : la sortie son du Mac était coupée, laissée telle quelle.
  - **Corrigé d'après les mesures** : le niveau de la voix saturait à 1 pendant toute la phrase (Kokoro arrive près du plein niveau) → gain 1,0 pour la voix, 1,7 gardé pour le micro (non mesuré). La ligne de latence ignore désormais le « premier tour » (le serveur le chronomètre depuis la connexion : 96,9 s affichés).
  - **Constats serveur** : une app tuée (sans « Déconnecter ») laisse sa session ~25 s sur le bot avant fermeture ; une app qui meurt entre l'offre et l'ICE, 60 s.
- **Tour vocal réel validé par Fred (23/12, après ces essais)** : « testé, ça marche vraiment bien ». Le micro fonctionne donc sur appareil ; le silence numérique mesuré plus haut venait bien de l'état de l'iPad pendant l'essai automatisé, pas de l'app. Pas de mesure associée : les scores locuteur sur ce canal, l'annulation d'écho en parole simultanée et la tenue sur une longue session restent à regarder à l'usage (`data/merlin.log`, `VoiceGate`).
- **Couper la voix depuis l'app — seul changement serveur (23/12, accord de Fred)** : `bot.py` `on_client_message` accepte un `client-message` de type `interrupt` → `rtvi.interrupt_bot()` (même coupe qu'une prise de parole, **sans** le mode privé de `/api/stop`). L'app coupe son propre son tout de suite, envoie le message, et rend le son au `bot-stopped-speaking`. Mesuré au simulateur (session sans audio, réponse longue, toucher 1,5 s après le début) : `client interrupt` reçu, voix arrêtée 0,25 s plus tard. **Vérifié ensuite sur l'iPad mini en session audio réelle (23:19, toucher par Device MCP)** : voix lancée à 23:19:16,86, `client interrupt` à 23:19:19,908, `Bot stopped speaking` à 23:19:19,913 ; boule revenue au vert, son de l'app rétabli. Un serveur plus ancien ignore le message (l'app reste muette jusqu'à la fin de la phrase). **Règle de Fred (23/12) : les essais de l'app se font uniquement sur l'iPad mini** — pas au simulateur, pas sur un autre iPad. À savoir pour Device MCP : pendant une session Olympia, iOS considère l'iPad « en appel » et refuse de (re)démarrer la recopie d'écran ; `elements`, `tap`, `type` et `screenshot` marchent quand même. Redémarrage du bot à 22:59 pour le charger, **alors qu'une session de l'app était en cours** (`connections: 1`) : la session est tombée et l'app s'est reconnectée seule 16 s après — reconnexion sur vrai redémarrage vérifiée.
- **Limites connues de la v0** : (1) après une coupe, le fil affiche quand même toute la réponse écrite, pas seulement ce qui a été dit ; (2) profil de signature gratuit : l'app installée expire le 30/12, à réinstaller tous les 7 jours sans compte développeur payant ; (3) pas d'icône d'app ; (4) les panneaux Décisions du gate, Outils (détail) et Atelier du dashboard ne sont pas repris — le dashboard web reste l'outil de réglage.

## 2026-12-23 (nuit) — App Olympia : l'atelier dans l'app (étoile sur la boule, pastille, feuille avec Construire / Activer / Écarter)

- **Demande de Fred** : voir dans l'app où en est un outil en construction, avec Activer / Écarter, et un signal sur la boule : « une étoile qui gravite vers une des orbites lointaines ».
- **Lecture et décisions : aucun changement serveur** (le lancement d'une construction en a demandé un, voir plus bas). L'app lit `GET /api/workshop` (celui du dashboard) et appelle `POST /api/workshop/approve {slug}` et `/dismiss {ts}`. Lecture toutes les 3 s pendant une construction, feuille ouverte, ou dans les 45 s après un appel d'outil d'atelier vu sur le canal RTVI (`request_feature`, `build_skill`, `approve_skill`, `workshop_status`) ; sinon toutes les 15 s ; jamais app en arrière-plan. Trois lectures ratées de suite → plus d'étoile (ne pas afficher « en construction » pendant des heures parce que le Mac dort). Pas besoin de session vocale : l'étoile est là dès l'ouverture de l'app.
- **Pas de pourcentage, exprès** : `workshop.py` lance un agent en ligne de commande qui ne dit rien avant la fin. L'app montre l'étape (demandé → construction → prêt → actif) et le temps écoulé. Seule construction horodatée à ce jour : 51 s ; limite 15 min par agent.
- **L'étoile** (ajout d'Olympia au dessin de Toké, comme le mode privé) : or pâle `#FFD479`, couleur qu'aucun état n'utilise. Construction : captée depuis l'extérieur, elle fait le tour de l'anneau extérieur (0,490) en 26 s avec une traîne (9 s au premier jet : trop pressée, ralentie à la demande de Fred). Prêt : elle ralentit et se gare en haut à droite, où elle scintille. Plus rien à l'atelier : elle tombe dans la boule. Une demande « en attente » (que personne n'a lancée) n'allume pas d'étoile : ce n'est pas une progression, seule la pastille le dit.
- **Activer / Écarter** : chacun derrière une confirmation qui dit ce qui se passe (« écrit par agy, contrôles automatiques passés, personne ne l'a relu »). La feuille montre aussi la fin du rapport de l'agent, lue dans le journal (400 caractères gardés par `workshop.py`) : c'est là qu'il dit ce qu'il n'a pas pu vérifier.
- **Vérifié sur l'iPad mini (Device MCP)** : étoile en construction et garée, pastille, feuille, sur un atelier factice (`OLYMPIA_TEST_WORKSHOP`) puis sur les vraies données (Sonos « prêt », heure « en attente ») ; Activer et Écarter jusqu'au serveur sur la demande factice (réponses 404 du serveur affichées : « aucun candidat validé », « demande introuvable »), données réelles intactes.
- **Bouton « Construire » (demande de Fred, 23:45) — seul changement serveur** : `POST /api/workshop/build {ts}` dans `dashboard_api.py` lance `workshop.py <ts>` détaché, comme le plugin `build_skill`. Refus : 404 demande inconnue, 409 si elle n'est plus en attente ou si une construction tourne déjà. `workshop.process_one(ts)` construit **la demande nommée** ; sans argument, la plus ancienne en attente, comme avant (la voix passe toujours par là : `build_skill` retrouve une demande par ses mots mais lance l'atelier sans la nommer — écart connu, non touché). L'appui sur le bouton, derrière une confirmation qui parle du quota, vaut la confirmation explicite qu'exige `build_skill`. Dans l'app : bouton dans la pastille (la plus ancienne demande en attente, absent pendant une construction) et sur chaque demande en attente de la feuille. Tests : `tools/test_dashboard_api.py` (`test_build`). Bot redémarré à 23:50, `connections: 0`.
- **Vérifié sur l'iPad mini** : bouton, confirmation, appel jusqu'au serveur sur une demande factice (404 « demande introuvable » affiché dans la pastille) ; sur la vraie demande en attente, jusqu'à la confirmation puis Annuler. **Aucune vraie construction lancée par moi** (quota, et un candidat de plus à trier).
- **Rejet réel constaté** : le candidat `voir_listes_lecture_sonos` a été écarté par l'API à 23:46:49 (pas par les essais automatisés, qui n'ont touché que des demandes factices) ; ses fichiers restent dans `candidates/`.
- **Fait ensuite depuis l'app, pas par les essais automatisés (journal du bot)** : 23:52:09 construction de « Donner l'heure et la date actuelle » lancée par `POST /api/workshop/build`, candidat `donner_heure_date_actuelle` construit par agy en 27 s, activé par l'API à 23:52:52 (commits `a4bf835` et `5c5885c`). Le circuit bouton → construction → Activer marche donc de bout en bout sur l'appareil. L'étoile pendant cette construction : confirmée par Fred (« elle était là et elle a bougé »).

## 2026-12-23 (minuit) — App Olympia : connexion à l'ouverture

- **Demande de Fred** : que l'app se connecte toute seule. Jusque-là, il fallait toucher la boule à chaque ouverture (y compris après chaque réinstallation).
- **Choix** : réglage « Se connecter à l'ouverture de l'app », **activé par défaut**. À l'ouverture, si le serveur et le token sont connus, la session s'ouvre sans toucher — micro compris, c'est dit dans les Réglages. « Déconnecter » tient jusqu'au prochain toucher de la boule ou à la prochaine ouverture de l'app : revenir au premier plan ne reconnecte pas. Un lancement avec des variables `OLYMPIA_TEST_*` ne se connecte pas tout seul (il décide lui-même).
- **Vérifié sur l'iPad mini** : lancement sans toucher → session ouverte en moins de 7 s (`session started` côté bot) ; « Déconnecter » → reste hors ligne ; lancement d'essai → pas de session.

## 2026-12-24 — TTS Kokoro : marqueurs de langue prononcés, texte parlé normalisé, lexique, pause entre phrases

- **Retour de Fred** : la voix « bute souvent sur certains mots et ne fait pas assez naturelle ». Deux problèmes distincts : des bugs sur le chemin texte → phonèmes (corrigés ici) et le plafond de `ff_siwis`, seule voix française de Kokoro v1.0, dont le français passe par espeak-ng (non traité ici, voir la fin).
- **Cause n° 1, la plus audible — les marqueurs `(en)…(fr)` étaient prononcés.** espeak-ng entoure les mots qu'il lit à l'anglaise de marqueurs de changement de langue. `kokoro_onnx.Tokenizer.phonemize` appelle `phonemizer` sans `language_switch` (défaut `keep-flags`), puis ne garde que les caractères du vocabulaire Kokoro — or `(`, `)`, `e`, `n`, `f`, `r` en font tous partie. Le modèle recevait donc `ʒə lˈɑ̃s (en)ˈɛd ʃˈiəɹən(fr)` et le disait. Mesuré (`ff_siwis`, vitesse 1,0, après `trim`) : « C'est parti, je lance Ed Sheeran dans la cuisine. » 3,22 s avec marqueurs, 2,77 s sans ; « Tu peux le lire sur ton iPad avec Spotify ou Google. » 4,76 s contre 2,90 s (39 % du son était du déchet). Sur `data/transcripts.db` : **47 phrases sur 1 050** réponses d'Olympia touchées (Ed Sheeran, Roam, Spotify, Google, Chill, Gaby, iPad…), 0 après correctif (la seule parenthèse restante est une vraie parenthèse du texte).
  - **Correctif** : `tts_tuning.phonemize()` appelle `phonemizer` avec `language_switch="remove-flags"` (les mots anglais gardent leurs phonèmes anglais, sans marqueurs), même filtre de vocabulaire, même verrou espeak. Les avertissements de `phonemizer` (« language switch flags have been removed », écarts de nombre de mots) partent sur un logger muet : attendus à chaque mot anglais.
- **Cause n° 2 — noms de la maison mal lus par espeak-ng.** Relevé des phonèmes : Sonos → `sonˈo` (26 occurrences dans les transcripts), Gaby → `ɡˈeɪbi` (à l'anglaise), Dream House → `dʁˈɪːm ˈuz`, NAS épelé, Adele → `ˈadl`, iPad → « i pad », « à l'est » → `a lˈɛ`.
  - **Correctif** : `tts_lexicon.json`, des **ré-écritures en clair** (« Sonos » → « Sonosse », « Gaby » → « Gabi », « Ed Sheeran » → « Ed Chirane »), par langue, mots entiers, casse ignorée, entrée la plus longue d'abord. **Pas d'IPA, exprès** : n'importe qui peut ajouter une ligne, et la ré-écriture repasse par espeak (liaisons et accent tonique cohérents). Fichier relu quand il change (pas de redémarrage) ; un JSON cassé garde la dernière version valide. Chaque entrée de départ a été vérifiée sur les phonèmes produits, **pas à l'oreille**.
- **Cause n° 3 — conventions écrites lues à la lettre.** « 14h50 » → « quatorze ache cinquante », « 18 km/h » → « kilomètre ache », « 21°C » → « degré cé », « 3,5 » → « trois, cinq » (pause), « 12,50 € », « 10 min » → « dix main », « 1.580 hectares », 🌞 → « soleil avec visage », `**` → « astérisque astérisque ». Le LLM écrit le plus souvent les nombres en lettres (consigne du prompt), mais 6 réponses sur 76 en décembre contenaient encore des chiffres, et le prompt ne couvre pas les sorties d'outils.
  - **Correctif** : `tts_text.prepare_for_speech(text, lang)` — (a) toutes langues : émojis, restes de markdown, liens et URL retirés ; (b) français seulement : heures (« une heure », « vingt et une heures » : espeak n'accorde pas), unités, décimales, euros, milliers (espace ou point), « 2e », « n° », « M. ». Rejoué sur les 1 050 phrases réelles : 74 modifiées, relues une à une ; un faux positif trouvé et corrigé (« 1.580 » pris pour une décimale).
  - **Où** : dans `FastKokoroTTSService._prepare_batches`, **juste avant la phonémisation**. Le texte qui circule dans le pipeline ne change pas : transcripts, dashboard, app et `recent_tts_words` (filtre d'écho) voient toujours le texte d'origine. Un morceau vide après nettoyage (émoji seul) n'est pas synthétisé.
  - **Pas par le prompt** : déterministe, testable, et valable aussi pour les phrases des plugins (`TTSSpeakFrame`). Le prompt système n'a pas été touché.
- **Cause n° 4 — phrases collées.** Kokoro produit ~390 ms de silence de chaque côté ; `trim_audio` (60 dB) en laisse ~30 ms avant et ~120 ms après (mesuré à −40 dB sur 4 phrases). Comme le LLM écrit plus vite que la voix ne parle, deux phrases se suivent à ~150 ms : l'écart d'une virgule.
  - **Correctif** : `MERLIN_TTS_SENTENCE_PAUSE_MS` (défaut **150**) de silence ajouté après un morceau qui **finit une phrase** (`.`, `!`, `?`, `…`), soit ~300 ms entre deux phrases. Rien après le premier morceau coupé sur une clause (`FirstClauseTextAggregator`). Coût : la dernière phrase d'un tour rend la main 150 ms plus tard. Valeur choisie sur la mesure, **pas à l'oreille** — à ajuster après écoute (`0` = comportement d'avant).
- **Non changé, exprès** : la vitesse reste à 1,0 (`MERLIN_TTS_SPEED` ajouté pour essayer 0,95 ; `ff_siwis` débite 15–19 caractères/s) ; la découpe sur première clause du 21/11 reste active (elle fait du premier morceau un énoncé à part, ce qui peut aplatir l'intonation à la virgule — à comparer avec `MERLIN_TTS_CLAUSE_SPLIT=0` avant d'y toucher).
- **Retour arrière** : `MERLIN_TTS_NORMALIZE=0` (texte brut, lexique compris), `MERLIN_TTS_SENTENCE_PAUSE_MS=0`. Le retrait des marqueurs n'a pas d'interrupteur : c'est un bug, pas un réglage.
- **Vérifié** : `tools/test_tts_tuning.py` (texte parlé, lexique sur fichier temporaire, absence de marqueurs, pause, émoji seul → aucun son ni erreur), `tools/test_latency_metrics.py`, `tools/test_voice_guard.py`. **Non vérifié** : aucun tour vocal réel — le bot n'a pas été redémarré (`connections: 1` au moment du travail), donc rien de tout cela n'est encore chargé en production ; et aucune écoute (un assistant ne juge pas un son). Échantillons avant/après générés hors dépôt pour l'écoute de Fred.
- **Pocket TTS (Kyutai), premier essai en français** — l'audition prévue depuis le 21/08. Le modèle 100 M parle maintenant français (variante `french_24l`, voix intégrée `estelle`). Sur ce Mac, CPU seul : `uvx --with 'tokenizers<0.23' pocket-tts generate --language french` → 2,72 s d'audio en 241 ms (**11× le temps réel**) ; `tokenizers` 0.22.2 et `torch` 2.16.0 résolus ; sans l'épingle, la CLI plante (`'tokenizers.Tokenizer' object has no attribute 'get_vocab_size'`). Il prend du texte brut : pas d'espeak, donc ni marqueurs ni lexique phonétique, mais la normalisation (cause n° 3) reste utile. **Qualité non jugée** ; intégration = un service Pipecat en streaming à écrire. Ordre proposé : écouter Kokoro corrigé d'abord, puis décider.

- **Durcissement confidentialité du chat clavier (`bot.py`)** — audit suite à l'ouverture d'`ask_openclaw` et `family-brain`. Avant : sans `data.speaker` ni `gate_core.activator`, `bot.py` attribuait les messages tapés (app iOS / dashboard) à `MERLIN_DASHBOARD_SPEAKER` = `"fred"`, ouvrant `openclaw/main` (`imsg-ro`, `gog`) et `members/fred/` à tout membre du foyer utilisant l'app. **Correctif** : défaut changé en `"family"` (échec sûr, cohérent avec `openclaw_agent_for_speaker` et `family_brain.py`). Rollback / opt-in : `MERLIN_DASHBOARD_SPEAKER=fred`. Vérifié par `tools/test_brain_plugins.py` (`camille`, `family`, `None` tous bloqués sur `ask_openclaw`). Bot non redémarré (`connections: 1` au moment du changement).

## 2026-12-24 — Atelier : la voix construit la demande dont on parle ; activer ou écarter ferme la demande partout

- **Constat (23/12, journaux et `data/feature-requests.jsonl`)** : à 23:13:20 Fred demande l'heure, `request_feature` note la demande ; « Vas-y » → à 23:13:30 l'atelier construit **« voir les listes de lecture Sonos »**, une demande du 26/09 restée en attente. L'outil de l'heure n'a été construit qu'à 23:52, depuis l'app. Entre-temps Olympia a rappelé deux fois un outil Sonos que personne n'avait demandé ce soir-là. C'est l'« écart connu, non touché » noté la veille : `build_skill` retrouvait une demande par ses mots mais lançait `workshop.py` sans la nommer, donc toujours la plus ancienne.
- **Deux autres restes du même soir** : (a) l'outil de l'heure, construit, activé et utilisé, restait sous « En attente de revue » dans `family-brain/system/backlog.md` — `request_feature` y écrit une ligne à la demande, rien ne la refermait (la librairie n'avait que `log_improvement`) ; (b) le candidat Sonos, écarté à 23:46:49, gardait ses deux fichiers dans `candidates/`, ce qui se lit comme un candidat en attente.
- **Choix n° 1 — quelle demande la voix construit.** `request_feature` pose l'id (`ts`) de la demande sur le service LLM de la session (`merlin_last_request_ts`, comme `merlin_speaker`). `build_skill` choisit dans cet ordre : les demandes que les mots désignent, sinon toutes ; parmi elles, celle de la conversation ; sinon la seule qui existe (la même capacité demandée deux fois compte pour une : la plus ancienne). Puis il lance `workshop.py <ts>`, comme le bouton de l'app.
  - **Deux demandes différentes et rien pour trancher → rien n'est lancé**, l'outil renvoie la liste et Olympia demande laquelle. Règle de la maison : ne pas agir plutôt que mal agir, et une construction consomme du quota. Avant, c'était la plus ancienne.
  - Dans le schéma, une seule phrase change : « Vide = la demande en attente la plus ancienne » → « Vide = la demande dont on vient de parler ». **Non mesuré sur le modèle** (pas de cas `build_skill` dans `tools/bench_llm/`).
- **Choix n° 2 — activer ou écarter ferme la ligne du backlog.** `FamilyBrain.close_improvement(titre, outcome)` (dans `family-brain`) coche la ligne ouverte qui porte ce titre et la passe sous « Terminées », avec « fait le » ou « écartée le » et la date. Plusieurs lignes ouvertes du même titre : la plus ancienne, une par appel. Rien ne correspond : rien n'est écrit. Réservé à Fred, comme `log_improvement`. Pas exposé en outil MCP (non demandé).
  - Côté Merlin : `skill_admin.promote` (voix, CLI, dashboard, app : les quatre passent par là) note `approved_ts` sur la demande et ferme la ligne ; `POST /api/workshop/dismiss` la ferme comme écartée. Au mieux, comme le miroir d'ouverture : un cerveau familial injoignable ne fait jamais échouer une activation (testé).
  - **Le statut d'une demande activée reste `built`**, exprès : le dashboard et l'app reconnaissent un outil actif à la liste des plugins, pas au statut ; un nouveau statut aurait demandé de toucher `static/index.html` et `ios/OlympiaCore`.
- **Choix n° 3 — écarter un candidat construit supprime ses fichiers.** `skill_admin.discard_candidate` retire `candidates/<slug>.py` et son test, puis commite la suppression de ces seuls chemins (`--only`, comme `promote`). Le code reste dans l'historique git (commit « workshop: candidate skill … »). Garde : si une autre demande montre encore ce même candidat comme construit (même capacité demandée deux fois = même slug), les fichiers restent. Un candidat jamais commité est simplement supprimé.
- **Corrigé en passant — `workshop.py` écrasait la file.** `process_one` relisait la file au début d'une construction et la réécrivait entière à la fin, plusieurs minutes plus tard : une activation ou un rejet faits entre-temps étaient annulés. Pas arrivé le 23/12 (rejet à 23:46:49, construction suivante à 23:52:09), mais l'app rend le cas probable et `approved_ts` en aurait souffert. `workshop.update_request(ts, …)` relit, modifie la seule demande concernée, réécrit.
- **Rattrapage fait à la main (24/12)** : ligne « Donner l'heure et la date actuelle » fermée dans le backlog par la nouvelle fonction ; `approved_ts` posé sur la demande à l'heure du commit d'activation (`5c5885c`, 23:52:52) ; les deux fichiers `candidates/*voir_listes_lecture_sonos*` supprimés de l'arbre de travail, **non commités** (à commiter avec le reste).
- **Vérifié** : `tools/test_workshop_queue.py` (nouveau : le scénario du 23/12, choix de la demande, activation dans un dépôt git temporaire avec fermeture du backlog, cerveau injoignable, suppression et commit d'un candidat sans toucher au travail en cours à côté, rejet pendant une construction), `tools/test_dashboard_api.py` (rejet : fichiers et ligne de backlog), `tools/test_brain_plugins.py`, `tools/test_workshop_workers.py`, `family-brain/mcp/test_family_brain.py` (6/6). Les tests n'écrivent ni dans ce dépôt ni dans le vrai coffre.
- **Non vérifié** : aucun tour vocal réel, aucune vraie construction lancée (quota). Au moment du travail le bot n'était pas redémarré (`connections: 1`) ; voir le redémarrage plus bas.
- **Vu sans y toucher** : `tools/test_dashboard_api.py` (`test_build`) et `tools/test_workshop_workers.py` écrivent dans le vrai `data/workshop.log` (lignes « no pending request », « worker agy (m1) » du 23/12 à 23:49).
- **Redémarrage (24/12, 19:40:19, accord de Fred, `connections: 1`)** : `launchctl kickstart -k`, bot de retour en 2 s, Kokoro, Parakeet et le modèle `oMLX` rechargés sans erreur ; la session ouverte est tombée et l'app s'est reconnectée seule à 19:40:31. Ce redémarrage charge aussi les deux changements du jour qui l'attendaient : les correctifs TTS (entrée du 24/12 plus haut) et le défaut `MERLIN_DASHBOARD_SPEAKER=family`. Vérifié après coup : `GET /api/workshop` rend `approved_ts` sur la demande de l'heure, plus aucun candidat en attente, 0 erreur dans `data/merlin.log`. Toujours pas d'écoute ni de tour vocal réel.
- **Tests des outils activés qui cherchaient encore dans `candidates/` (24/12, à la demande de Fred)** : à l'activation, `promote` réécrit dans le test le chemin du plugin, mais ne connaissait que deux écritures. Deux tests activés étaient donc cassés sans que personne le voie : `tools/test_voir_la_meteo_d.py` depuis le 13/08 (`importlib.import_module("candidates.…")`) et `tools/test_donner_heure_date_actuelle.py` depuis le 23/12 (`ROOT / "candidates" / "….py"`). Les outils eux-mêmes marchaient. `skill_admin.retarget_test` connaît maintenant ces deux écritures, et journalise un avertissement si le test parle encore de `candidates` après réécriture (c'est l'agent qui écrit le test : une cinquième écriture reste possible). Les deux tests ont été corrigés par cette même fonction et passent ; `test_mettre_un_minuteur.py` passait déjà. Test : `tools/test_workshop_queue.py` (`test_promoted_test_finds_the_plugin`). **Chargé pour la voix et l'app depuis le second redémarrage du 24/12 à 19:53:38** (accord de Fred, `connections: 1` : bot de retour en 2 s, 0 erreur, l'app s'est reconnectée seule à 19:53:50).

## 2026-12-25 — App Olympia : nouvelle boule (sphère de rubans de lumière), ruban doré pour l'atelier à la place de l'étoile

- **Demande de Fred (24 et 25/12)** : retravailler l'animation de la boule à partir d'une référence (« Sphere — AI Voice Interaction Design », AmazingUI, sur Dribbble : une sphère de rubans de lumière, une nappe bleue au fond, des braises dorées). Travail fait sur une planche de design (« Olympia orb — Sphere study »), en interprétation propre, pas en copie. Il a ensuite dit de l'étoile de l'atelier « I am not really happy with the star », choisi le ruban doré (« Strand ») parmi trois propositions, demandé qu'il se voie mieux pendant la réflexion, validé (« Yes, keep it »), puis : « Ok let's build it for my iPad ».
- **Ce qui est construit** : la planche des rubans, palette « Sphere », portée telle quelle. `ios/OlympiaCore/Sources/OlympiaCore/OrbRibbons.swift` (forme tirée d'une graine, la même que la planche, même générateur : les deux dessinent la même boule ; mouvement ; ruban doré) et `ios/App/Orb.swift` (le dessin seul). La nuée de points de l'Atlas Studio de Toké (entrée du 23/12) avait d'abord été retirée ; elle est revenue le jour même comme second style (voir « Plusieurs boules au choix » plus bas).
- **États** (vitesse, écartement des rubans, ondulation, éclat) : hors ligne gris et arrêté ; ouverture large et rapide ; veille violette et calme ; écoute bleu-turquoise, large comme l'ouverture (demande de Fred), suit le micro ; réflexion : les rubans se serrent en une bande brillante, braises dorées ; parole violette à liseré pêche, suit la voix ; mode privé violet sombre presque à l'arrêt ; erreur rouge figée. Transitions en 0,22 s (0,16 s avant), attaque rapide / relâche lente du niveau sonore inchangées.
- **Compromis à connaître — les états ne se lisent plus par le vert / bleu / rouge.** La règle du 23/12 (« le vert dit toujours tu peux parler, le bleu je travaille ») ne tient plus sur la boule : l'écoute est bleu-turquoise, la parole violette. Ce qui distingue les états, c'est surtout le mouvement. L'écoute n'a toujours pas de légende sous la boule (« le vert est le message » : ce n'est plus vrai). Le reste de l'interface garde les anciennes couleurs (pastilles du fil, « je cherche » en bleu, « mode privé » en violet). **Pas tranché** : à voir par Fred à l'usage. La planche a une palette « Olympia » aux anciennes couleurs, jamais regardée (l'or du ruban à côté du rouge de la parole est le heurt le plus probable), non portée.
- **Le ruban doré** (remplace l'étoile `#FFD479`, même or, plus un ambre `#FFB040`) : construction → il monte de la nappe et balaie une orbite inclinée, arc ouvert à tête brillante ; prêt → il se pose en bande juste hors de la sphère, et un anneau de lumière s'élargit une fois ; plus rien à l'atelier → il redescend dans la nappe, qui s'éclaire un instant. Pendant la réflexion (rubans serrés, presque blancs) il traverse le milieu sombre de la sphère et un filet d'or est redessiné par-dessus le halo, sinon l'or se noie dans le blanc. Rubans très ouverts (écoute) : il passe à l'extérieur. En mode privé, hors ligne et en erreur, c'est ce qu'il y a de plus lumineux à l'écran : signalé à Fred, pas atténué.
- **Rendu** : `Canvas` SwiftUI en lumière additive, environ 4 500 petites formes par image (6 rubans de 160 segments, 3 échos, le ruban doré). La planche floute trois copies réduites de l'image pour le halo ; ici la plus fine est fondue dans le dessin net (×1,3) et les deux plus larges sont deux calques floutés d'une forme simplifiée, pour ne dessiner les rubans qu'une fois. Comparé à l'œil avec la planche, pas au pixel.
- **Taille** : la sphère fait 0,33 du côté du cadre de rayon (le nuage de points faisait 0,30, ses anneaux allaient jusqu'à 0,49) : elle paraît plus petite que l'ancienne boule avec ses anneaux. Réglage « Grande sphère » : 0,40, le ruban doré posé touche alors le bord du cadre.
- **Mesuré sur l'iPad mini 6 (build Debug, 25/12, 00:10–00:12, `OLYMPIA_TEST_FPS=1`)** : 60 images/s dans les sept lancements regardés (veille, ouverture, écoute + construction, réflexion + construction, parole + prêt, mode privé + construction, veille + prêt), 5,8 à 6,9 ms pour construire une image, aucun intervalle de plus de 16,7 ms. L'ancienne boule, mesurée ensuite de la même façon en veille : 60 images/s, 2,7 ms par image. **Pas mesuré** : la batterie et la chauffe sur une longue durée (la boule tourne tout le temps que l'app est ouverte).
- **Vérifié** : `swift test` (39 tests à ce moment-là, 42 avec la suite, dont la forme identique à celle de la planche, les transitions sans saut, le ruban qui monte, se pose, redescend, pas d'anneau de lumière au lancement si l'outil est déjà prêt) ; images de l'app rendues sur le Mac et comparées à la planche ; sur l'iPad mini par Device MCP, états forcés (`OLYMPIA_TEST_STATE`, `OLYMPIA_TEST_AMPLITUDE`) et atelier factice (`OLYMPIA_TEST_WORKSHOP`) : captures des états ci-dessus.
- **Non vérifié** : la boule pendant une vraie conversation (niveaux réels du micro et de la voix : seule la parole simulée a été vue) ; le passage construction → prêt et la disparition du ruban sur l'appareil (vus sur le Mac et dans les tests seulement, l'atelier factice ne change pas d'état) ; l'iPhone (écran étroit, boule de 84 points pendant la saisie) ; « Réduire les animations » d'iOS n'est pas pris en compte (l'ancienne boule ne le faisait pas non plus).
- **Plusieurs boules au choix (25/12, demande de Fred : « I want to be able to switch in the app through various setup to be able to test many options »)** : il a demandé si l'ancienne animation avait été gardée ; elle ne l'était pas (retirée de l'arbre de travail, encore dans git). Elle est revenue telle quelle, étoile comprise, dans `ios/App/OrbAtlas.swift` (`OrbGeometry.swift` et ses tests restaurés). Réglages → « Boule » : **Animation** (Rubans de lumière / Nuée de points), et pour les rubans **Couleurs** (Sphère / Olympia : vert à l'écoute, bleu à la recherche, rouge à la parole, les couleurs de la planche jamais regardées jusque-là) et **Grande sphère**. Gardé d'un lancement à l'autre (`orbStyle`, `orbPalette`, `orbLarge`), par défaut Rubans / Sphère / taille normale. Ajouter une animation = un cas de plus dans `OrbStyle` et un peintre ; les autres planches du canvas (verre fluide, sphère de points, maillage d'ondes, bulle irisée) n'étaient pas portées à ce moment-là ; les trois premières l'ont été dans la nuit (entrée suivante), pas la bulle irisée.
  - **Vérifié sur l'iPad mini (Device MCP, 00:27–00:33)** : passage Rubans → Nuée → Rubans par les Réglages, la boule change sans relancer l'app ; couleurs Olympia en veille, écoute + construction, réflexion, parole + prêt (l'or du ruban se lit bien sur le rouge) ; grande sphère en écoute et en parole. 60 images/s partout ; 7,2 à 8,4 ms par image avec la grande sphère.
  - **Non vérifié** : la grande sphère sur iPhone ; les couleurs Olympia en mode privé, hors ligne, erreur et ouverture.
  - **État laissé sur l'iPad mini** : Rubans, couleurs Sphère, « Grande sphère » **activée** (l'interrupteur n'a pas voulu se remettre par l'automatisation).

## 2026-12-25 — App Olympia : trois boules de plus (verre fluide, sphère de points, maillage d'ondes), et l'app Mac

Demande de Fred, mot pour mot : « port the other canvas except the iridescent bubble in the the switch. Once done, build a new native macos app with the same animations ».

- **Ce qui est construit, côté boules** : `OrbStyle` a cinq cas, dans cet ordre dans les Réglages : Rubans de lumière, **Verre fluide**, **Sphère de points**, **Maillage d'ondes**, Nuée de points. Chaque planche est portée avec sa palette par défaut seulement (« Lagoon » pour le verre, « Reference » pour les deux autres), ses huit états et son signe d'atelier (bande dorée en orbite, anneau doré, arc doré hachuré). La bulle irisée n'est pas portée (demande de Fred). Couleurs Olympia et « Grande sphère » restent propres aux rubans.
- **Verre fluide = un shader, pas un dessin.** La planche est un fragment shader WebGL ; il est traduit ligne à ligne en Metal (`ios/App/OrbFluidShader.swift`), animé par `FluidPainter` (`OrbFluid.swift`) et affiché par une vue Metal (`OrbFluidView.swift`), les quatre autres boules restant des `Canvas` SwiftUI.
  - **Pourquoi le texte du shader est compilé par l'app au lancement de la boule** : le Xcode 27.1 de ce Mac n'a pas le compilateur Metal (`error: cannot execute tool 'metal' due to missing Metal Toolchain; use: xcodebuild -downloadComponent MetalToolchain`). Je n'ai pas installé ce composant sans l'accord de Fred. Première idée écartée pour cette raison : un fichier `.metal` appelé par `ShaderLibrary` de SwiftUI, qui exige un shader déjà compilé. Avantage de la voie retenue : le projet se construit sur n'importe quel Xcode. Si le composant est installé un jour, rien n'oblige à revenir en arrière.
  - **Conséquence** : une vue Metal ne dessine plus quand sa fenêtre est cachée ou l'écran en veille (les `Canvas`, eux, continuent). C'est voulu par le système.
  - **Flot replié** : le shader compte en nombres 32 bits ; le temps du fluide est ramené près de zéro quand la couleur change d'état, au plus tard après quelques heures, sinon le mouvement finirait par avancer par à-coups après une journée. Un saut du motif est possible à ce moment-là. Non observé, déduit du calcul.
- **Sphère de points et Maillage d'ondes** (`OrbDots.swift`, `OrbMesh.swift`) : portés par deux sous-agents, en `Canvas`, lumière additive, halo approché par deux calques floutés comme pour les rubans. Écarts connus avec les planches : bandes du pourtour dessinées par un dégradé conique au lieu de centaines de traits ; anneau de lumière « prêt » adouci ; points du maillage regroupés par teinte voisine. La sphère de points a été comparée à la planche rejouée dans node (points identiques, pourtour à 2 % près, une bande 5 à 9 % plus sombre juste sous le contour). Le maillage n'a **pas** été comparé à la planche dans un navigateur.
- **Piège trouvé (à garder)** : dans un `drawLayer`, le calque repart en mélange normal, il n'hérite pas du `.plusLighter` du parent. Les deux nouveaux peintres le remettent. Les calques de halo des **rubans** (`Orb.swift`) ne le font pas : leur halo est donc un peu plus faible que prévu. **Laissé tel quel** : c'est le rendu que Fred a vu et gardé ; à corriger seulement s'il trouve le halo des rubans trop faible.
- **Mesuré sur l'iPad mini 6 (build Debug, 25/12, 01:13–01:50, `OLYMPIA_TEST_FPS=1`, dix secondes par cas)** : 60 images/s pour les cinq boules. Temps passé à préparer une image : rubans 5,9 ms, verre fluide 4,1 à 4,8 ms (attente de l'image Metal comprise), sphère de points 3,0 à 3,8 ms, maillage 4,1 ms, nuée 2,7 ms.
  - **Maillage, problème trouvé et corrigé** : à pleine voix (écoute, parole) il tombait à **30 images/s**, alors que son code de dessin ne prenait que 3 à 6 ms. Cause isolée par trois lancements d'essai : les deux calques floutés redessinaient toute la poussière fine (1 320 points d'aura) et un carré par point allumé. Correction : l'aura ne va plus dans le halo, le halo prend un point sur quatre (portant la lumière des quatre). Après : 60 images/s sur vingt secondes, rendu inchangé à l'œil.
- **L'app Mac** — ma lecture de « a new native macos app with the same animations » : le client Olympia lui-même sur le Mac (le paquet `OlympiaCore` l'annonçait : « iPhone, iPad, later Mac »), pas une simple vitrine d'animations. Pour que les animations se regardent aussi sans serveur, l'app Mac a un menu **Aperçu** (builds Debug).
  - **Comment** : une seconde cible `OlympiaMac` dans `ios/project.yml` (macOS 15, identifiant `com.merlin.olympia.mac`, nom « Olympia »), qui compile **les mêmes fichiers** `App/`. Ce qui diffère tient dans `App/Platform.swift` (champs de saisie, feuilles, écran gardé allumé) et quelques `#if os(iOS)` (session audio, absente sur Mac : WebRTC y ouvre le micro et le haut-parleur par défaut avec sa propre annulation d'écho). Pas de bac à sable (réseau local, trousseau). Le dossier s'appelle toujours `ios/` : non renommé, pour ne pas mêler un déplacement de fichiers à ce changement.
  - **Menus** : Réglages… (⌘,) ; **Boule** : les cinq animations (⌘1 à ⌘5), couleurs et taille des rubans ; **Aperçu** (Debug) : les huit états (⌥⌘1 à ⌥⌘8) avec parole simulée, atelier en construction / prêt / rien, retour au réel (⌥⌘0).
  - **Vérifié sur ce Mac (25/12, 01:25–01:55)** : la cible se construit et se signe ; l'app se lance ; images de sa fenêtre prises par elle-même (`OLYMPIA_TEST_SNAPSHOT`) pour rubans (veille, parole + prêt), sphère de points (réflexion + construction), maillage (écoute), et pour les feuilles Réglages et Atelier ; 60 à 66 images/s pour le maillage. Le verre fluide : l'image de la fenêtre ne contient pas ce que Metal dessine, et l'écran du Mac était en veille (la vue Metal ne dessine alors pas) ; vérifié autrement, en faisant dessiner ses images par le lancement d'essai et en relisant la texture (boule, bande dorée, fond transparent corrects).
  - **Non vérifié sur le Mac** : rien n'a été vu à l'écran (écran en veille, et pas de droit de capture d'écran : je ne me le suis pas donné) ; **aucune session réelle** (pas de connexion tentée : de nuit, sans savoir ce que fait le serveur d'un second client à côté de l'iPad, et pour ne pas faire parler le Mac) ; donc ni la demande d'accès au micro, ni celle du réseau local, ni l'écho haut-parleur → micro, ni le trousseau ; les menus (compilés, jamais ouverts) ; la nuée de points (image prise, pas regardée).
- **Outils d'essai ajoutés** : `OLYMPIA_TEST_ORB=fluid` choisit la boule au lancement (le choix reste enregistré) ; `OLYMPIA_TEST_SHEET=settings|workshop` ouvre une feuille ; sur Mac, `OLYMPIA_TEST_SNAPSHOT=/chemin.png` écrit une image de la fenêtre (et de la feuille, `-2.png` ; du verre fluide, `-fluid.png`), et `OLYMPIA_TEST_FPS=1` écrit aussi dans la sortie de l'app.
- **État laissé** : iPad mini sur Rubans, couleurs Sphère, « Grande sphère » activée, app relancée et reconnectée (`connections: 1`). App Mac construite dans `ios/build-mac/Build/Products/Debug/Olympia.app`, fermée, sans adresse ni token.

## 2026-12-25 — App Olympia : la bulle irisée, sixième boule (iPad et Mac)

Demande de Fred, mot pour mot : « implement the iridescent orb in both the iPad and macos apps ». C'est la planche qu'il avait écartée quelques heures plus tôt (« except the iridescent bubble ») ; elle a été retravaillée entre-temps sur le canvas (étincelles).

- **Ce qui est construit** : `OrbStyle.bubble`, « Bulle irisée », cinquième dans la liste (la nuée de points reste dernière ; sur Mac ⌘5, la nuée passe à ⌘6). Planche « Orb — iridescent bubble », version du canvas lue le 25/12 : une coque de croissants de couleur flous qui glissent les uns sur les autres, franges de couleur aux bords, un nuage chaud et un cœur clair à l'intérieur, des étincelles en réflexion (par salves de 6,5 s) et en parole (suivent la voix), bande dorée en orbite pour l'atelier. Les huit états et **les deux palettes de la planche** : la sienne (« Sphère » dans les Réglages) et Olympia (vert écoute, bleu réflexion, rouge parole) ; le choix « Couleurs » des Réglages vaut donc maintenant pour les rubans et la bulle. Pas de « Grande sphère » pour la bulle.
- **Comment** : comme le verre fluide, la planche est un shader WebGL, traduit en Metal (`ios/App/OrbBubbleShader.swift`), animé par `BubblePainter` (`OrbBubble.swift`). La vue Metal est désormais commune aux deux (`OrbShaderView.swift`, ex-`OrbFluidView.swift` ; protocole `ShaderOrbPainter`). Une vue garde le shader avec lequel elle est née : passer du verre à la bulle recrée la vue (`.id(style)`). Même iPad, même app Mac : les deux cibles compilent ces fichiers.
- **Fidélité** : hors étincelles, le shader de l'app a été comparé à celui de la planche instruction par instruction, par un script (101 instructions côté planche) : identiques, aux noms près. Pas de comparaison d'images côte à côte dans un navigateur.
- **Étincelles : écart voulu avec la planche, pour la charge.** La planche recalcule les 96 étincelles (position, traîne, couleur) pour chaque pixel. Mesuré tel quel sur l'iPad mini 6 : **13,7 à 14,7 ms de puce graphique par image** pendant les étincelles (1,6 ms sans), sur les 16,7 ms disponibles : 60 images/s tenues, mais sans marge, et de la chaleur pour rien. Correction : les 96 étincelles sont calculées une fois par image par `BubblePainter` (mêmes formules), le shader ne mesure plus que la distance du pixel à chacune et saute celles qui sont loin. Après : **2,7 à 3,8 ms**. Les tirages au hasard sont refaits côté processeur : le dessin des étincelles n'est pas identique point pour point à la planche, il est de même nature (vu sur Mac avant / après).
- **Mesuré sur l'iPad mini 6 (build Debug, 25/12, entre 09:10 et 09:45 environ, `OLYMPIA_TEST_FPS=1`, 13 s par cas)** : 60,0 images/s partout, attente la plus longue entre deux images 16,7 à 16,9 ms. Puce graphique par image : veille 1,6 ms, mode privé 1,7 ms, écoute + construction (palette Olympia) 2,1 ms, ouverture 3,3 ms, réflexion 1,8 à 3,4 ms selon la salve, parole + prêt 2,7 à 3,8 ms. Pour comparaison, verre fluide en parole : 1,9 ms.
  - **Nouveau dans le journal de cadence** : `gpu=…ms`, le temps de puce graphique par image, pour les deux boules en shader. Leur `draw=` n'est surtout que l'attente de l'image suivante (0,2 à 16,5 ms selon le lancement, sans rapport avec la charge) : c'est `gpu=` qu'il faut lire. Les chiffres « verre fluide 4,1 à 4,8 ms » de l'entrée précédente étaient de ce `draw=`.
- **Vérifié** : sur l'iPad mini (Device MCP), images regardées en veille, réflexion + construction, réflexion en pleine salve, parole + prêt ; le menu Animation liste six choix ; passage Verre fluide → Bulle irisée → Verre fluide par les Réglages, sans relancer l'app ; avec la bulle, les Réglages montrent « Couleurs » et pas « Grande sphère ». Sur le Mac, par les images que l'app écrit elle-même : veille, écoute, réflexion (début et milieu de salve), parole + prêt, palette Olympia en écoute ; 60 images/s, 0,3 ms de puce graphique. `swift test` : 42 tests. Les deux cibles se construisent.
- **Non vérifié** : la bulle en vraie conversation (voix réelle : seule la parole simulée a été vue) ; hors ligne et erreur (images prises sur Mac, non regardées), ouverture et mode privé (mesurés sur l'iPad, images non regardées) ; palette Olympia ailleurs qu'en écoute ; iPhone ; rien vu à l'écran du Mac (toujours par images), menus du Mac jamais ouverts.
- **À savoir** : comme pour le verre fluide, le temps du shader est replié (au changement d'état après une vingtaine de minutes, au plus tard après environ 85 min de veille continue) : un saut du motif est possible à ce moment-là. Non observé, déduit du calcul.
- **Outils d'essai** : `OLYMPIA_TEST_ORB=bubble` ; nouveau `OLYMPIA_TEST_PALETTE=sphere|olympia` (reste enregistré) ; sur Mac l'image de la vue Metal s'appelle maintenant `…-metal.png` (ex `-fluid.png`) et suit `OLYMPIA_TEST_SNAPSHOT_AFTER`.
- **État laissé** : iPad mini sur Rubans, couleurs Sphère, « Grande sphère » activée, app relancée et reconnectée (`connections: 1`). App Mac reconstruite, fermée, sur Rubans.

## 2026-12-25 — App Olympia Mac : la boule devient un widget flottant, quatre cadres au choix dans les Réglages

Demandes de Fred, mot pour mot : « For the mac app, the orb should actually be a widget like in the provided .md file. Before implementing it, let's do some designs here that we can tweak. » (le fichier : son compte rendu d'Atlas Studio Mac), puis, sur la planche « Mac widget — ball options » : « implement all ball options allowing user to modify it in a settings menu ». Entre les deux, sur les planches : « the tooltip that appears while building or ready state should appear above the orb », puis « Move them too » (toutes les bulles au-dessus de la boule).

- **Ce qui est construit** (Mac seulement, `ios/App/MacWidget.swift`) : une boule qui flotte au-dessus de toutes les fenêtres, sur tous les bureaux, sans prendre le clavier (`NSPanel` sans bord, non activant, niveau barre d'état, comme Atlas Studio). 64 points au repos, 104 en dialogue (écoute, réflexion, parole), le coin bas-droit ne bouge pas quand elle grandit. Un clic fait ce que fait un toucher sur la boule de la fenêtre (`orbTapped()` : aucun comportement vocal nouveau) ; elle se déplace en la faisant glisser (seuil de 4 points entre clic et glisser), sa place est gardée et ramenée dans l'écran. Avec elle, un point de couleur dans la barre des menus (anneau vide hors ligne et en erreur, à demi plein pendant la connexion) et son menu : état, connexion, micro, voix, chut / réveil, langue, Conversation…, Atelier…, Cadre, Animation, Couleurs, Afficher la fenêtre, Réglages…, Quitter (et Aperçu en Debug).
- **Les quatre cadres de la planche, tous construits** (`BallFrame`, Réglages → « Boule flottante » → Cadre, et menu du point) : **Anneau de métal** (disque noir à 94 %, liseré métal ; par défaut), **Verre dépoli** (le bureau flouté derrière, liseré clair), **Anneau d'état** (disque noir, liseré et halo à la couleur de l'état), **Sans disque** (la boule seule sur un halo sombre). Aucun n'est retiré : Fred n'a pas encore choisi.
- **Réglages → « Boule flottante »** : l'interrupteur « Boule flottante sur le bureau », le cadre, la taille (50 à 300 %, par pas de 5 %). Les mêmes interrupteur et cadre sont dans le menu Boule de la fenêtre.
- **L'ancienne app à fenêtre reste** : interrupteur coupé, l'app s'ouvre sur sa fenêtre comme avant, sans boule ni point. Interrupteur mis (par défaut), elle démarre sans fenêtre et sans icône dans le Dock (`LSUIElement`) ; la fenêtre s'ouvre depuis le menu du point, et toute seule quand il faut les Réglages, l'Atelier ou la question du certificat (ce sont des feuilles de la fenêtre) ; l'app est dans le Dock tant que sa fenêtre est ouverte.
- **Bulle** : au-dessus de la boule, à 10 points, alignée sur son bord extérieur (bord droit si la boule est dans la moitié droite de l'écran, gauche sinon), dessous si la boule est trop près du haut de l'écran. Elle ne paraît que s'il y a quelque chose à dire : hors ligne (« clique pour te connecter »), connexion, erreur, mode privé, micro coupé, note de l'app, atelier (« je fabrique un outil… », « 1 outil prêt · Atelier »).
- **Atelier sur la boule** : à cette taille le ruban doré se perd derrière le bord du disque ; un arc doré tourne sur le liseré pendant une construction (2,2 s par tour, arrêté si « réduire les animations »), un anneau doré plein quand un outil attend.
- **Rubans à petite taille** : épaisseur de trait et braises au moins à 0,45 point (`hairline`, passé par `Orb` à `OrbPainter`). Valeur 0 par défaut : rien ne change sur iPad ni dans la fenêtre.
- **Écarts avec la planche, à savoir** : (1) l'angle du liseré métal suit l'original d'Atlas (dégradé SwiftUI à -125°) ; la planche avait recopié « -125deg » en CSS, où l'origine des angles est décalée d'un quart de tour : les reflets ne tombent donc pas au même endroit que sur la planche ; (2) largeur du liseré, opacité du disque, remplissage de la boule, bulle « à côté » : réglables sur la planche, fixes dans l'app (valeurs par défaut de la planche) ; (3) le verre dépoli est le flou de macOS (`NSVisualEffectView`, derrière la fenêtre), pas celui du navigateur ; (4) clic sur la boule en réflexion : rien de plus que dans la fenêtre.
- **Pas fait** : le raccourci clavier global d'Atlas (⌃⌥ Espace), les panneaux flottants Conversation et Atelier de la planche (les lignes du menu ouvrent la fenêtre), le choix du coin (on la glisse).
- **Vérifié le 25/12 (vers 16:20 – 16:40), par les images que l'app écrit elle-même, build Debug** : les quatre cadres (métal en veille et en erreur à 150 %, verre avec outil prêt, anneau d'état en écoute et hors ligne, sans disque en réflexion + construction) ; grandeur 64 / 104 ; bulle au-dessus et alignée à droite, dessous et alignée à gauche pour une boule placée en haut à gauche ; arc et anneau dorés ; point de la barre des menus en veille ; démarrage sans fenêtre, hors du Dock, interrupteur mis ; fenêtre seule, dans le Dock, sans boule ni point, interrupteur coupé ; ouverture automatique de la fenêtre et des Réglages depuis le mode boule ; la section « Boule flottante » des Réglages ; une boule en shader (bulle irisée) tourne dans le widget. Les deux cibles se construisent (iPad : compilation seulement, rien installé).
- **Non vérifié** : rien n'a été vu à l'écran du Mac ni manipulé : clic, glisser, menu du point, changement de cadre ou de taille à chaud, bascule de l'interrupteur sans relancer, plusieurs écrans, plein écran. **Le verre dépoli** n'a pas pu être vu (l'image que l'app prend d'elle-même ne contient pas le flou du bureau), ni une boule en shader dans son disque (la vue Metal est écrite à part). Mode privé, connexion, micro coupé : bulle vue pour le mode privé seulement. Aucune session réelle depuis le Mac, toujours.
- **Piège rencontré** : le contour d'un rectangle arrondi SwiftUI en forme de pilule sortait avec un trait parasite à chaque bout dans les images de l'app (avec `strokeBorder` comme avec `stroke`) ; la bulle est dessinée avec une forme à elle (`Pill`), sans le trait. Et les guides d'alignement n'ont pas d'effet sur le contenu d'un `overlay` : la bulle est accrochée par une boîte de hauteur nulle.
- **Outils d'essai** (Debug, pour un lancement, sans rien enregistrer) : `OLYMPIA_TEST_WIDGET=0|1`, `OLYMPIA_TEST_FRAME=metal|glass|state|bare`, `OLYMPIA_TEST_BALL_SCALE=0.5…3`. `OLYMPIA_TEST_SNAPSHOT` écrit en plus `…-ball.png` et `…-ball-light.png` (la boule sur fond sombre et clair), `…-menubar.png` (le point), `…-2-whole.png` (une feuille qui défile, entière), et liste fenêtres et menus sur la sortie d'erreur.
- **État laissé** : app Mac reconstruite, fermée ; réglages de l'app Mac comme avant les essais (Rubans, couleurs Sphère, pas de place enregistrée pour la boule), à une clé près que macOS a écrite pour le point de la barre des menus. Rien d'installé sur l'iPad. Rien de commité.

## 2026-12-25 — App Olympia Mac : raccourci global, panneaux flottants Conversation et Atelier

Demande de Fred, mot pour mot : « add the global hotkey and the floating panels ». Ce sont les deux points laissés « pas faits » de l'entrée précédente ; les modèles sont son compte rendu d'Atlas Studio Mac (3.6 et 4.4) et la planche « Mac widget » (les deux panneaux ouverts depuis le menu).

- **Raccourci global** (`GlobalHotKey`, `ios/App/MacPanels.swift`) : une touche qui fait **exactement ce que fait un clic sur la boule** (`orbTapped()`), quelle que soit l'app devant. Par l'ancienne API Carbon `RegisterEventHotKey`, comme Atlas : aucune autorisation à demander. Choix dans Réglages → « Boule flottante » → « Raccourci global » : ⌃⌥ Espace (par défaut), ⌥ Espace, ⌃⌥ A, F5, Aucun. Si le système refuse la touche, une ligne orange le dit sous le choix. Il vaut aussi quand la boule flottante est coupée (app à fenêtre).
  - **Piège d'Atlas évité autrement** : les codes de touche sont des places sur le clavier, pas des lettres. Pour « ⌃⌥ A », l'app demande à la disposition de clavier en cours quelle touche écrit « a » (entre la place du A américain et celle du Q) au lieu de fixer la place du clavier français.
  - **À savoir** : le raccourci est actif dès le lancement, sans rien demander. Hors ligne il lance la connexion, pendant une réponse il coupe la parole, sinon il rouvre le micro s'il est coupé : rien d'autre que la boule. ⌃⌥ Espace est aussi, sur un Mac qui a plusieurs méthodes de saisie, le raccourci système « source suivante » : non essayé ici.
- **Panneaux flottants** (`FloatingPanel`) : « Conversation » et « Atelier » du menu du point sont maintenant deux lignes à cocher qui ouvrent chacune un panneau à côté de la boule (avant : elles ouvraient la fenêtre). `NSPanel` sans bord, non activant, niveau « flottant » : au-dessus des fenêtres ordinaires, un cran sous la boule ; il ne prend le clavier que si on clique dedans (écrire, copier) et ne fait jamais passer l'app devant. Fond noir à 95 %, coins de 22 points, liseré clair, en-tête de 46 points (point d'état ou doré, titre, état en un mot, rond pour fermer) ; on le déplace par l'en-tête, on le redimensionne par les bords (320 × 220 au moins).
  - **Contenu : les vraies vues de l'app**, pas les maquettes de la planche. Conversation : le même fil daté, le plus récent en haut (décision du 19/08), et le même champ de saisie que dans la fenêtre. Atelier : la même liste que la feuille (`WorkshopList`, sortie de `WorkshopSheet`), avec ses confirmations avant Construire, Activer, Écarter.
  - **Où ils s'ouvrent** : à gauche de la boule, le bas aligné sur elle, à 14 points (à sa droite si la boule est dans la moitié gauche de l'écran), ramenés dans l'écran. Le second s'ouvre **au-delà du premier**, pas par-dessus (Atlas décale de 32 points ; essayé : le second cachait le titre du premier). Replacés à chaque ouverture ; ils ne suivent pas la boule quand on la déplace.
  - **Tailles** : Conversation 360 × 430 (planche) ; Atelier 400 × 440 (planche : 360 × 300, trop court pour la vraie fiche d'un outil).
  - **La bulle se tait tant qu'un panneau est ouvert** (comme sur la planche) : elle passerait par-dessus le panneau.
  - L'atelier est interrogé toutes les 3 s tant que son panneau est ouvert, comme pour la feuille (`showPanel`).
  - Les Réglages, la question du certificat et la feuille Atelier de la fenêtre ne changent pas.
- **Écart avec la planche** : le rond pour fermer dans l'en-tête (la planche fermait par le menu seulement ; le menu marche aussi).
- **Vérifié le 25/12 (vers 20:55 – 21:10), par les images et le journal que l'app écrit elle-même, build Debug** : le système accepte l'enregistrement de chacun des quatre raccourcis ; images des deux panneaux (Conversation vide hors session, Atelier avec un outil prêt d'essai) ; places calculées pour la boule en bas à droite (là où Fred l'a mise) et en haut à gauche, un et deux panneaux ; pas de bulle quand un panneau est ouvert ; aucun panneau en mode fenêtre ; la ligne « Raccourci global » dans les Réglages. Les deux cibles se construisent, `swift test` : 42 tests.
- **Non vérifié** : **aucun appui sur la touche** (envoyer une touche demanderait l'autorisation Accessibilité), ni clic, ni saisie dans le panneau Conversation, ni glisser, ni redimensionnement, ni le rond pour fermer, ni les lignes à cocher du menu ; les confirmations de l'atelier **dans un panneau** (alertes SwiftUI sur un panneau sans bord : jamais ouvertes) ; le refus d'une touche déjà prise ; plusieurs écrans. Toujours aucune session réelle depuis le Mac par moi.
- **Outils d'essai** (Debug, pour un lancement, rien d'enregistré) : `OLYMPIA_TEST_PANEL=conversation|workshop|both`, `OLYMPIA_TEST_HOTKEY=controlOptionSpace|optionSpace|controlOptionA|f5|none`, `OLYMPIA_TEST_BALL_AT=x,y` (coin bas-droit de la boule). `OLYMPIA_TEST_SNAPSHOT` écrit aussi `…-conversation.png` et `…-workshop.png`, et la ligne `OLYMPIA hotkey=… refused=…`.
- **État laissé** : app Mac reconstruite, fermée. Réglages de l'app Mac tels que Fred les a laissés (comparés avant et après les essais : Bulle irisée, Sans disque, sa place pour la boule). Rien d'installé sur l'iPad. Rien de commité.

## 2026-12-25 — App Olympia : une icône, pour l'iPad et le Mac

Demande de Fred, mot pour mot : « Create an icon for the iPad and Macos apps ». L'app n'avait aucune icône (pas de catalogue d'images).

- **Le dessin** : la boule elle-même, pas un dessin d'après elle. La sphère de rubans de lumière (palette « Sphère »), **en parole** : rubans rose et violet, fond bleu, braises ; sur un fond presque noir avec un peu d'indigo sous la sphère. La sphère fait 0,6 de la largeur de l'icône.
- **Choix de la pose, fait par moi, pas par Fred** : huit poses rendues côte à côte (veille ×2, ouverture, écoute ×2, réflexion, parole ×2) ; retenue : parole à 7,4 s, la plus pleine et la plus colorée, qui reste un anneau lisible à 16 pixels. La planche des huit lui a été montrée. La boule choisie par défaut dans l'app est celle des rubans ; sur son Mac il avait choisi la bulle irisée : une icône d'après la bulle n'a pas été rendue.
- **Comment** : `ios/tools/icon/render.sh` copie `App/Orb*.swift` dans un paquet Swift jetable, fait avancer la boule (60 pas par seconde, voix simulée) et la peint avec `OrbPainter` ; il réécrit le jeu d'icônes. Relancé : mêmes fichiers, octet pour octet. `render.sh candidates` refait la planche des poses ; `render.sh final <état> <secondes> <volume> [taille]` en choisit une autre.
- **Fichiers** : `ios/App/Assets.xcassets/AppIcon.appiconset`, un seul jeu pour les deux cibles (`ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon` dans `project.yml`). iPad / iPhone : un carré plein de 1024, sans transparence (le système arrondit les coins). Mac : le carré arrondi du gabarit d'Apple (824 sur 1024, coins de 185, ombre légère, liseré clair), de 16 à 1024 pixels, réduits depuis le 1024.
- **Vérifié le 25/12 (vers 21:15 – 21:30)** : images regardées à 1024, 64 et 32 pixels ; les deux cibles se construisent sans avertissement sur l'icône ; le build Mac contient `AppIcon.icns` et le déclare, le build iPad contient ses icônes (60 et 76 points) et les déclare.
- **Non vérifié** : l'icône à l'écran (Finder, Dock, écran d'accueil de l'iPad) ; **rien n'a été installé sur l'iPad** (l'installer relance l'app et couperait une session en cours : à faire sur demande). Sur les macOS récents le système peut redessiner le contour d'une icône de ce format : non regardé.
- **Installation sur l'iPad mini demandée ensuite par Fred (« Install on iPad Mini »), pas faite** (25/12, vers 21:35 – 21:45) : le Mac voit l'iPad en Wi-Fi mais `devicectl` échoue à chaque essai (« Failed to allocate RSD device », six essais, aussi hors bac à sable) ; l'outil en ligne de commande de Device MCP refuse tout, même `elements` et `screenshot`, avec « On a Call » (la session qu'Olympia tient sur l'iPad), alors qu'il les acceptait en session les jours précédents. Cause non établie. À essayer : iPad déverrouillé et branché par câble, sinon fermer la session sur l'iPad. Le serveur vocal n'a pas été touché (`connections: 1` avant et après). Le serveur MCP `device-mcp` a été ajouté à la configuration de Claude Code de Fred à sa demande ; il n'était pas chargé dans la session en cours.
- **Installée sur l'iPad mini le 25/12 vers 22:20**, à la troisième demande. Ce qui a débloqué : relancer `CoreDeviceService` sur le Mac (accord de Fred : « Restart device service » ; processus de sa session qui tournait depuis le 24/11, arrêté par son numéro, relancé tout seul à la commande suivante). Avant cela, toute commande `devicectl` qui touche l'iPad échouait, câble ou non (l'iPad était en Wi-Fi). Après : `devicectl device install app` puis `process launch` passent du premier coup. Vu par captures (Device MCP) : l'app relancée, en veille, reconnectée ; **l'icône dans le Dock de l'iPad**. **Piège** : Device MCP avait repris la recopie d'écran de l'iPad, et iOS coupe alors le micro (« the app records silence ») : recopie arrêtée après les captures (`devices stop-mirroring`).
- **État laissé** : app Mac reconstruite, fermée. iPad mini : nouvelle version installée, Olympia au premier plan, session reconnectée, recopie d'écran arrêtée.

## 2026-12-25 — App Olympia Mac : l'icône de la barre des menus devient la boule en petit

Demande de Fred, mot pour mot : « Update the macos menu bar icons so it's closer to the orb design ». Jusque-là : un point plein de la couleur de l'état (gris, vert, bleu, rouge).

- **Le dessin** (`BallDot` dans `ios/App/MacWidget.swift`) : la boule de rubans réduite à 18 points. Trois anneaux de lumière aux couleurs de l'état (`OrbLook` : rubans A et B, reflet), au-dessus de la lueur du fond de la sphère ; les anneaux s'écartent comme les rubans de la boule dans cet état : large en connexion et à l'écoute, une seule bande serrée en réflexion. Braises dorées : trois en réflexion, deux en parole. Hors ligne : un seul anneau fin, gris, sans lueur.
- **Les couleurs suivent le réglage « Couleurs » de la boule** (Sphère ou Olympia). Elles sont faites pour un fond noir ; une barre des menus est claire ou sombre selon le fond d'écran : les plus sombres sont remontées vers le reflet, les plus pâles ramenées vers le ruban, pour rester lisibles sur les deux.
- **Dessiné à la main pour cette taille, pas la boule elle-même réduite** (choix de moi) : à 18 points le vrai peintre donne un halo flou. L'icône est fixe : elle change avec l'état, elle ne bouge pas. Elle ne montre pas l'outil de l'atelier, comme avant. Elle reprend la boule de rubans quelle que soit la boule choisie (bulle, verre fluide…).
- **Compromis à connaître** : avec les couleurs « Sphère », veille et parole se ressemblent (violet et bleu toutes les deux ; la parole a les anneaux un peu plus ouverts et deux braises). L'état se lit moins vite qu'avec le point vert / bleu / rouge. Avec les couleurs « Olympia », l'icône retrouve vert, bleu, rouge.
- **L'ancien point est gardé** : Réglages → Boule flottante → « Icône de la barre des menus » : « Orbe » (défaut) ou « Point de couleur » (`MenuBarIcon`, clé `menuBarIcon`).
- **Outils d'essai** (builds Debug) : `OLYMPIA_TEST_DOTS=/chemin.png` écrit la planche de toutes les icônes (8 états × Sphère, Olympia, point ; sur barre sombre et claire ; agrandie et en `-2x.png` à la taille de l'écran) puis quitte sans rien afficher ; `OLYMPIA_TEST_MENUBAR=orb|dot` pour un lancement.
- **Vérifié le 25/12 (vers 21:55 – 22:10)** : les deux cibles se construisent ; la planche regardée, agrandie et à la taille réelle, sur fond sombre et clair, après trois réglages (lueur du fond qui laissait une tache grise sur barre claire, halo des anneaux resserré, braises en parole).
- **Non vérifié** : l'icône dans la vraie barre des menus (pas d'accès à l'écran) ; la ligne des Réglages (l'app de Fred tournait : je n'ai pas lancé une deuxième boule sur son bureau, seulement le lancement qui écrit la planche et quitte) ; le changement d'icône en direct quand on change le réglage ou les couleurs.
- **État laissé** : app Mac reconstruite ; l'app que Fred avait ouverte tourne toujours avec l'ancienne version (la quitter et la rouvrir pour voir la nouvelle icône) ; ses réglages inchangés.

## 2026-12-25 — Ops : Ollama retiré de la machine, le rollback `qwen3.6` n'est plus instantané

Demandes de Fred, mot pour mot : « is ollama still needed with the current setup? », puis « Undo it », « Quit and delete », « Update the notes ».

- **Constat** : depuis la bascule oMLX du 15/12, plus rien n'appelle Ollama pour de l'inférence (dernier appel réel le 15/12 dans `~/.ollama/logs`). `bot.py` et OpenClaw pointent sur oMLX `:8000` ; `ops/check-ai-stack.sh` ne sonde pas Ollama.
- **Le rollback annoncé n'existait plus** : `qwen3.6:35b-a3b-q4_K_M-ctx32k`, noté le 15/12 « conservé sur disque en rollback instantané », était absent d'`ollama list` le 25/12. Le journal d'Ollama montre six suppressions (`/api/delete`) le 20/12 entre 19:15 et 19:17, sans nom de modèle : qui les a lancées, et lesquelles, n'est pas établi. Restaient `inkling-2-mini` et `inkling-2-mini-ctx32k` (écarté le 21/11) et `qwen3.8:27b-mlx`, 36 Go en tout.
- **Seul client restant : Codex.** `ollama launch chatgpt` (15/09) avait ajouté `openai_base_url = "http://127.0.0.1:11434/api/codex/v1"` et `model_catalog_json` à `~/.codex/config.toml` : chaque appel Codex passait par le proxy d'Ollama, y compris le worker de secours de l'atelier (`workshop.py`) et la sonde quotidienne des workers de `ops/check-ai-stack.sh`. Aucune session Codex encore sur disque n'a utilisé un modèle Ollama. Annulé par `ollama launch chatgpt --restore` ; `model_reasoning_effort` est resté à `medium` (il valait `high` avant le 15/09).
- **Fait** : les trois modèles supprimés par `ollama rm` (`~/.ollama` : 36 Go → 3,7 Mo), puis Ollama.app arrêtée (la demande de fermeture AppleScript a été refusée par l'app, `SIGTERM` sur son processus ensuite). `:11434` n'écoute plus. Puis, à la demande de Fred (« uninstall the Ollama app »), l'app désinstallée : `/Applications/Ollama.app` et ses dossiers de `~/Library` (`Application Support/Ollama`, `Caches/ollama`, `Caches/com.electron.ollama`, `WebKit/com.electron.ollama`) déplacés dans `~/.Trash/Ollama-uninstall-2026-12-25` (950 Mo, corbeille non vidée), tâche `launchd` `com.ollama.ollama` (mise à jour automatique) retirée. Restent : `~/.ollama` (3,7 Mo : journaux, clé, sauvegardes de la config Codex) et le lien `/usr/local/bin/ollama`, désormais cassé, qui appartient à `root` (`sudo rm` à faire par Fred).
- **Conséquence pour le rollback LLM** : le chemin Ollama de `bot.py` (`_preload_llm`, env `LLM_BASE_URL` / `LLM_MODEL` / `LLM_API_KEY`) est conservé dans le code, mais il faut désormais réinstaller Ollama.app, `ollama pull qwen3.6:35b-a3b-q4_K_M` (~23 Go) et recréer le tag `-ctx32k` (Modelfile `PARAMETER num_ctx 32768`, voir 2026-08-15) avant de poser les variables. Le rollback rapide qui reste est celui d'oMLX (`~/.omlx/rollback/`, voir 2026-12-23).
- **Vérifié le 25/12 (vers 21:15 – 21:25)** : `codex exec --sandbox read-only "Réponds uniquement OK."` depuis ce dépôt répond `OK`, sans nouvelle ligne dans le journal d'Ollama ; après l'arrêt, oMLX `:8000` répond 200 avec `Qwen4-35B-A3B-oQ4e-mtp` listé, le bot `:7860` 200, la passerelle OpenClaw `:18789` 200.
- **Non vérifié** : `ops/check-ai-stack.sh` n'a pas été relancé à la main ; si les enregistrements de tâche de fond d'Ollama encore listés par macOS disparaissent d'eux-mêmes (l'app n'étant plus dans `/Applications`, aucun processus ni tâche `launchd` Ollama ne tourne) ; le rollback Ollama lui-même n'a pas été rejoué.
- **Notes mises à jour** : commentaire de `bot.py` (bloc `LLM_BASE_URL`), `CLAUDE.md` (Monitor), `ROADMAP.md` (entrée du 15/12), mention dans l'entrée 2026-12-15 ci-dessus. `bot.py` : commentaire seul, bot non relancé. Rien de commité.

## 2026-12-25 — App Olympia Mac : écrire à la boule (« pastille »), mode Texte seul sans micro

Demande de Fred, mot pour mot : « With the macos app, I want to be able to use Olympia with text only from the orb widget. What do you propose? Let's work on some design before implementing anything ». Trois dispositions dessinées sur le canevas (planche `project/MacWidgetText.dc.html` : A Pastille, B Carte, C Panneau) ; il a choisi « A · Pill ». Douze moments de la pastille dessinés (`project/MacWidgetTextPill.dc.html`), puis « Build it ».

- **Ce que c'est** : un champ d'une ligne qui sort de la boule vers le milieu de l'écran (`PillPanel`, `ios/App/MacPill.swift`), la réponse dans la bulle de la boule. Rien d'autre à l'écran.
- **Le réglage « Texte seul »** (Réglages → « Boule flottante », et menu du point : « Texte seul (sans micro) »), **coupé par défaut** : la voix reste telle quelle tant qu'on ne le coche pas (règle : les variantes restent derrière un interrupteur).
  - En texte seul, la session s'ouvre **sans piste micro** : l'app n'en propose pas (`LinkConfig.mic = false`), ne demande pas l'autorisation du micro, et dit au serveur de ne plus attendre de son (message `signalling` / `trackStatus` de pipecat, `RTVI.audioInput(enabled:)`), sans quoi il écrit « No audio frame received » toutes les 2 s. **`bot.py` n'a pas changé.**
  - Les réponses sont **muettes** tant que « Voix » n'est pas coché dans le menu ; coché, elle parle sans que le micro soit ouvert.
  - Un clic sur la boule (ou le raccourci global) **ouvre ou ferme le champ** au lieu d'ouvrir le micro ; pendant qu'elle parle, il lui coupe toujours la parole. Hors ligne, ouvrir le champ lance la connexion. La boule garde sa taille de repos (elle n'écoute pas, elle ne grossit pas).
  - Changer le réglage en cours de session rouvre la session (avec ou sans micro).
- **En mode voix**, le champ existe aussi : menu du point → « Écrire à Olympia… » (une fois connecté). Le clic sur la boule y garde son rôle d'avant.
- **Les règles de la planche, telles que construites** :
  - Le champ s'ouvre du côté du milieu de l'écran (boule à gauche → champ à droite), 340 points de large, le curseur dedans. Il grandit jusqu'à trois lignes puis défile. Entrée envoie, Maj-Entrée va à la ligne, Échap ferme.
  - Dès l'envoi : trois points dans la bulle, et le bouton Envoyer devient **Stop**. Stop l'arrête (`interrupt`), garde ce qui est déjà écrit, et le reste de la réponse est jeté s'il arrive encore. Le champ reste libre pendant qu'elle travaille.
  - Un outil en cours est nommé dans la bulle par son nom brut (`family_lists en cours…`).
  - La réponse s'écrit dans la bulle au fil de l'eau ; la boule bouge doucement pendant ce temps. La question suivante remplace la bulle.
  - Au-delà de quatre lignes : coupée, avec « Suite dans Conversation › » ; un clic sur la bulle ouvre alors le panneau Conversation. Sur une réponse courte restée après fermeture, le clic rouvre le champ.
  - Après Échap, la réponse reste 8 s, plus longtemps sous le pointeur ou si elle travaille encore.
  - Pas de serveur : bulle d'erreur rouge, le texte tapé reste ; Entrée relance la connexion et le message part dès qu'elle est établie (dans les 20 s, s'il n'a pas été modifié).
  - Boule en haut de l'écran : la bulle pend dessous. Au survol, au repos : « écrire · ⌃⌥ Espace » (ou « clique pour écrire » sans raccourci).
  - Panneau Conversation ouvert : le champ se ferme, et un clic sur la boule met le curseur dans le champ du panneau (un seul endroit où écrire à la fois).
- **Laissé de côté, exprès** : pas de réglage de la voix dans la pastille (c'est « Voix » du menu) ; pas de nom lisible pour les outils ; pas d'historique dans la pastille (c'est le panneau Conversation).
- **Machine d'états commune (`Dialogue`, donc l'iPad aussi)** : un message écrit passe **tout de suite** à « réfléchit » (avant : seulement au premier mot du modèle) ; `stopped()` (arrêt demandé), `reply(to:)` (la réponse à un message donné), `listens` (sans micro, elle ne se remet pas à écouter après avoir parlé). Cinq tests ajoutés, 47 en tout.
- **Fenêtres** : le champ est un panneau à part, sans bord, non activant, qui **peut** prendre le clavier (comme Spotlight) sans faire passer l'app devant ; la boule, elle, ne le prend jamais. La surface de la boule passe de 250 à 340 points de large pour la bulle de réponse (396 points pour une réponse longue).
- **Vérifié le 25/12 (vers 22:55 – 23:25), build Debug à part (`ios/build-pill`), par les images et le journal que l'app écrit elle-même** :
  - les douze moments, sans serveur (`OLYMPIA_TEST_PILL_SCENE`), boule à droite, à gauche, en haut à gauche et en haut à droite ;
  - **trois vraies sessions texte seul** avec le bot local : question tapée dans le champ → points → réponse écrite dans la bulle (« 2 + 2 font 4. ») ; réponse longue arrêtée par Stop (le serveur écrit « client interrupt », plus rien n'arrive, le texte déjà écrit reste) ; champ fermé, la réponse part 8 s après ; question envoyée pendant une panne simulée, partie d'elle-même à la connexion ;
  - **le micro reste fermé** : pendant la session, CoreAudio dit que le processus d'essai n'enregistre pas (`kAudioProcessPropertyIsRunningInput` = 0) ; côté serveur, le message `trackStatus` est reçu et aucune ligne « No audio frame » ;
  - le clavier : de **vraies frappes** (événements clavier postés à l'app, ~2 s) arrivent dans le champ, Maj-Entrée fait une deuxième ligne, le panneau est fenêtre clé sans que l'app passe devant ; Échap ferme et garde le brouillon ; clic sur la boule ferme puis rouvre ;
  - clic sur la bulle : ouvre le panneau Conversation (réponse longue), rouvre le champ (réponse restée) ;
  - mode voix inchangé hors ligne (« clique pour te connecter ») ; les deux cibles se construisent (iOS : simulateur, compilation seule).
- **Non vérifié** : **rien à la main** — le vrai pointeur (survol, clic sur la boule et sur la bulle), glisser la boule champ ouvert, le raccourci ⌃⌥ Espace, les deux lignes du menu, l'interrupteur des Réglages, le changement de mode en cours de session, « Voix » coché en texte seul (elle parle, micro fermé), le curseur mis dans le panneau Conversation, les accents par touches mortes ou une méthode de saisie, plusieurs écrans. Sur l'iPad : rien d'installé, donc le passage immédiat à « réfléchit » d'un message écrit n'y est pas vu.
- **Outils d'essai** (Debug, pour un lancement, rien d'enregistré) : `OLYMPIA_TEST_TEXT_ONLY=1`, `OLYMPIA_TEST_PILL=open|key`, `OLYMPIA_TEST_PILL_SCENE=…`, `OLYMPIA_TEST_PILL_KEYS="…↩"`, `OLYMPIA_TEST_PILL_KEYS_AFTER`, `OLYMPIA_TEST_PILL_STOP_AFTER`, `OLYMPIA_TEST_PILL_CLOSE_AFTER`, `OLYMPIA_TEST_PILL_CLICK_AFTER`, `OLYMPIA_TEST_BALL_CLICK_AFTER=1,3`, `OLYMPIA_TEST_PILL_HOVER=ball|bubble`, `OLYMPIA_TEST_EVENTS=1` (chaque événement du serveur dans le journal). `OLYMPIA_TEST_SNAPSHOT_AFTER=3,9` prend plusieurs images ; `…-pill.png` et `…-widget.png` (boule et champ ensemble) s'ajoutent, avec la ligne `OLYMPIA pill …`. **Tout lancement avec un `OLYMPIA_TEST_PILL…` autre que `=key` ne prend pas le clavier** (on peut l'essayer pendant que quelqu'un tape).
- **État laissé** : l'app de Fred (lancée depuis `ios/build-mac`) tourne toujours avec **l'ancien build** et n'a pas été touchée ; ses réglages comparés avant et après les essais : identiques. Le build avec la pastille est dans `ios/build-pill` (ignoré par git, 684 Mo). Les questions d'essai (2 + 2, une histoire de dragon, « dis bonjour ») sont passées par le vrai bot, en portée « famille », sans outil. Rien d'installé sur l'iPad. Rien de commité.

## 2026-12-25 — App Olympia Mac : texte plus petit dans le panneau Conversation

Remarque de Fred après avoir relancé l'app avec la pastille, mot pour mot : « the texts in the conversation window are too big given the available space? ». Le panneau flottant (360 points de large) reprenait les tailles de la fenêtre et de l'iPad : messages à 16 points, cinq échanges à peine dans le panneau.

- **Fait** : le fil a deux jeux de tailles (`ThreadMetrics`, `ios/App/ConversationPanel.swift`). `regular` : la fenêtre et l'iPad, **inchangés**. `compact` : le panneau flottant du Mac, messages à **13 points** (la taille de corps du Mac), heure et nom à 10,5, outil à 11, marges de 16 au lieu de 20, 11 points entre deux échanges, champ à 13 points avec des boutons de 28 au lieu de 36.
- **Vérifié le 25/12 (vers 23:30)** par deux images du panneau avec la conversation d'exemple, avant et après : sept échanges visibles au lieu de cinq, la question de Camille tient sur une ligne, rien de coupé. Les deux cibles se construisent.
- **Non vérifié** : pas de réglage de taille (c'est une seule taille, choisie par moi : à dire si 13 est trop petit) ; le panneau Atelier n'a pas été touché.

## 2026-12-25 — App Olympia Mac : panneau Conversation dans l'ordre d'une discussion, le plus récent en bas

Demande de Fred, mot pour mot : « Reverse the order in the conversation window, autoscroll to bottom whenever a new text I typed is added to the conversation ».

- **Fait, dans le panneau flottant du Mac seulement** (`ConversationPanel(newestLast: true)`, `ios/App/ConversationPanel.swift`) : le plus ancien en haut, le plus récent en bas, juste au-dessus du champ. **La fenêtre et l'iPad gardent le plus récent en haut** (décision du 19/08, non rediscutée : il a parlé de « the conversation window », et les variantes restent).
- **Défilement** : chaque message tapé fait descendre le fil jusqu'en bas, où qu'on soit dans le fil. Le panneau s'ouvre sur le dernier échange, et suit la réponse qui s'écrit tant qu'on n'est pas remonté (`defaultScrollAnchor(.bottom)`). Un fil plus court que le panneau commence quand même en haut.
- **Ce que je n'ai pas fait, exprès** : un tour à la voix ou une réponse ne ramènent pas en bas si on est remonté lire (il a demandé « text I typed »).
- **Vérifié le 25/12 (vers 23:37)** par trois images du panneau, build à part, sans serveur : la conversation d'exemple dans le nouvel ordre ; quatre messages tapés par un interrupteur d'essai, le fil déborde et reste calé en bas à chaque message, la réponse sous chaque message visible. Les deux cibles se construisent.
- **Non vérifié** : remonter dans le fil à la main puis taper (la descente est demandée à chaque message, mais je n'ai pas pu remonter le fil sans souris) ; une vraie réponse qui s'écrit mot à mot.
- **Outil d'essai** : `OLYMPIA_TEST_TYPED="un|deux"` avec `OLYMPIA_TEST_THREAD=1`, sans serveur : chaque texte est tapé puis reçoit une réponse factice (`OLYMPIA_TEST_TYPED_AFTER=2`).

## 2026-12-26 — App Olympia Mac : un clic sur la bulle ouvre un panneau (réponse → Conversation, ligne de l'atelier → Atelier)

Demande de Fred, mot pour mot : « Open the conversation panel when I tap on the pill ». « The pill » pouvait être la bulle de réponse ou le champ : question posée, il a choisi **la bulle de réponse**.

- **Fait** (`BallPanel.bubbleClicked`, `ios/App/MacWidget.swift`) : un clic sur une réponse dans la bulle ouvre le panneau Conversation, que la réponse soit courte ou coupée. Le champ se ferme pour lui laisser la place, comme avant.
- **Ce qui change par rapport au 25/12** : sur une réponse courte restée après fermeture du champ, le clic rouvrait le champ ; il ouvre maintenant Conversation. Pour rouvrir le champ : clic sur la boule ou raccourci.
- **Ligne de l'atelier, ajoutée le même jour** : après relance, Fred a écrit « I am tapping on "1 outil pret..." pill but nothing happens ». C'était donc cette bulle-là qu'il cliquait. Question posée (Atelier ou Conversation), il a choisi **Atelier** : un clic sur « 1 outil prêt · Atelier » ouvre le panneau Atelier, où l'outil s'active ou s'écarte. « je fabrique un outil… » fait pareil (choix de moi, par cohérence : c'est la même ligne de l'atelier). Le code : `BallBubble.click` (`ios/App/MacPill.swift`) dit quel panneau un clic ouvre.
- **Inchangé** : la ligne « Suite dans Conversation › » ne s'affiche que sur une réponse coupée (une réponse courte ne dit pas qu'elle se clique) ; les points, le nom d'un outil en cours, les lignes d'état de la session (erreur, connexion) et l'aide au survol ne se cliquent pas ; un clic dans le champ y met toujours le curseur.
- **Vérifié le 26/12** par trois lancements du build à part, sans serveur, avec le clic d'essai (`OLYMPIA_TEST_PILL_CLICK_AFTER=3`) sur les scènes `answer` (courte, champ ouvert), `closed` (courte, champ fermé) et `more` (coupée) : dans les trois le panneau Conversation est à l'écran après le clic et le champ est fermé. 47 tests d'OlympiaCore passent, préférences de l'app identiques avant et après.
- **Vérifié pour l'atelier, le 26/12 (vers 16:00)**, même méthode : `OLYMPIA_TEST_WORKSHOP=ready` puis `building` avec le clic d'essai → le panneau Atelier est à l'écran (image : l'outil d'exemple « prêt », boutons Activer et Écarter) ; scène `error` → le clic ne fait rien ; scène `closed` → Conversation s'ouvre toujours. Préférences identiques.
- **Non vérifié** : le clic avec le vrai pointeur ; la cible iPad n'a pas été reconstruite (les fichiers modifiés sont réservés au Mac).

## 2026-12-26 — App Olympia Mac : panneau Atelier redessiné (cartes, texte plus lisible, boutons dessinés à la main)

Demande de Fred, mot pour mot : « In the Atelier panel, the "Activer" button is barely visible. Why? Also I think the overall design of the panel can be greatly improve. The texts are not very legible. You can maybe try different text sizes or placement. The tool timeline is great though ».

- **Pourquoi « Activer » ne se voyait pas** : c'était un bouton coloré du système (`.borderedProminent` teinté en vert, texte forcé en noir). Le système retire sa couleur à ce bouton dans une fenêtre qui n'a pas le clavier, et le panneau flottant ne le prend que pour taper : il restait donc du texte noir sur un fond gris foncé. Vu tel quel sur l'image du panneau prise par l'app (fenêtre sans clavier). Dans la feuille de la fenêtre et de l'iPad, qui a le clavier, le bouton est vert.
- **Pourquoi le texte se lisait mal** : la liste du système dans un panneau presque noir, avec ses gris « secondaire » et « tertiaire » (la ligne des faits, en chasse fixe de 11 points et gris tertiaire, était la pire), et un panneau de 400 points pour du texte de 14 à 17.
- **Fait, dans le panneau flottant du Mac seulement** (`WorkshopList(compact: true)`, `ios/App/WorkshopViews.swift`) ; **la feuille de la fenêtre et de l'iPad garde la liste, inchangée** :
  - une **carte** par demande, une pour « Fabriqués ici, actifs », le journal replié dessous ;
  - dans la carte, de haut en bas : nom (15 points, gras) et étiquette d'étape, la phrase demandée, **la frise des étapes telle quelle** (il l'aime), la phrase qui dit où on en est (13 points, gris clair fixe), « Ce que l'agent dit de son travail » replié avec sa flèche, **les boutons**, puis les petites lignes : nom du fichier seul sur sa ligne, et « par agy · demandé 26 déc. à 15:59 · construit en 0:42 » en clair (date sans l'année) ;
  - **boutons dessinés à la main** (`PanelButtonStyle`) : « Activer » plein vert, « Construire » plein or, texte noir ; « Écarter » et « Annuler la demande » en contour corail. Ils ne dépendent plus de la fenêtre qui a le clavier ;
  - **gris fixés à la main** (`Ink` : 0,96 / 0,84 / 0,70 / 0,58 de blanc) à la place des gris du système.
- **Choix de moi, à juger par lui** : les tailles (15 / 13 / 12,5 / 11,5), l'ordre dans la carte (boutons avant les petites lignes), les cartes elles-mêmes. Une seule proposition, pas de variantes côte à côte.
- **Vérifié le 26/12 (vers 16:05)** par les images du panneau prises par l'app, build à part, sans serveur, avant et après, aux quatre étapes (`OLYMPIA_TEST_PANEL=workshop` avec `OLYMPIA_TEST_WORKSHOP=ready|building|failed|queued`), plus les replis ouverts : « Activer » vert et lisible fenêtre sans clavier, rien de coupé, la frise tient dans la carte. Les deux cibles se construisent. Préférences de l'app identiques avant et après.
- **Non vérifié** : un clic réel sur les nouveaux boutons et sur les replis (seules des images ont été prises) ; l'alerte de confirmation depuis le panneau ; un nom d'outil très long ; plusieurs demandes à la fois ; le panneau redimensionné.
- **Outil d'essai** : `OLYMPIA_TEST_WORKSHOP_OPEN=1` ouvre les replis au lancement, pour une image.

## 2026-12-26 — Atelier : l'annonce « outil prêt » se perdait, l'agent ne vérifiait rien sur le vrai service, deux modèles de secours morts

Demande de Fred (16:05) : « la fabrication d'outils ne marche pas bien, vérifie ; on peut sans doute changer le modèle ».

- **Ce qui s'est passé le 26/12** (`data/transcripts.db`, `data/merlin.log`, `data/workshop.log`) : 15:43:44, au clavier, « Liste moi les listes de lecture sonos que tu vois » → « je n'ai pas d'outil » ; 15:44:18 demande notée ; 15:44:26 construction lancée ; 15:45:12 candidat `lister_playlists_sonos_disponibles` construit par agy (`claude-sonnet-5-5-high`, 46 s), contrôles passés, notification envoyée. **La chaîne demande → construction → candidat marche.** Trois défauts autour :
- **(1) L'annonce « un outil attend ton accord » était consommée par une session à qui personne ne parlait.** `bot._skill_ready_note` marquait `announced` en construisant le prompt. Or une session se ferme au bout de 5 min sans échange et l'app en rouvre une aussitôt : celle de 15:46:29 a pris la note, personne ne s'est adressé à Olympia, elle s'est fermée à 15:51. Olympia n'a donc jamais dit que l'outil était prêt (restaient la notification et le panneau Atelier). **Fix** : lire les candidats en attente ne change plus rien (`skill_admin.unannounced` : pas annoncé, encore dans `candidates/`, pas dans `plugins/`) ; la session note l'annonce (`skill_admin.mark_announced`) **après la première réponse d'Olympia avec du texte** (`AssistantResponseLogger(on_first_reply=…)`). Un outil déjà activé ou écarté n'est plus annoncé. Limite connue : deux sessions ouvertes en même temps (Mac et iPad) peuvent l'annoncer chacune une fois.
- **(2) Le candidat du jour oubliait 2 playlists sur 60**, dont « Loulou&Gaby ». Lancé en lecture seule contre le vrai Home Assistant : 58 noms. Son filtre ne reconnaît une playlist dans les favoris qu'à son identifiant (`SQ:`, `A:PLAYLISTS`) ; les playlists de streaming étoilées sont en `FV:2/n`, rangées dans le dossier `object.container.playlistContainer`. L'agent l'avait écrit dans son compte rendu (« hypothèse à vérifier à la revue ») : il n'avait rien lancé contre le vrai service. Candidat corrigé à la main (tout ce qui est dans le dossier Playlists est une playlist) : **60 sur 60**, contrôles repassés. Repris aussi de la construction Hydrogen : il n'interroge plus une enceinte `unavailable` (il prenait la première par ordre alphabétique, quelle qu'elle soit). Toujours en attente d'accord, non commité.
- **(3) Deux secours morts dans `AGY_MODELS`** : `gemini-4-argon-high` et `gemini-3.8-flash-high` ne sont plus dans le catalogue d'agy 1.6.4 (« invalid model selection », rc=1 — la bascule sur refus marche toujours). Catalogue du jour : Claude Sonnet 5.5 et Opus 5.5 (low/medium/high), Gemini Neon, Carbon, Helium, Hydrogen. Pas de Claude plus récent que 5.5 dans agy.

**Banc (26/12, 16:10)**, même méthode que le 22/10 : le vrai `build_prompt` sur la demande du jour, une copie du dépôt par modèle (git worktree sur `a927d27`, venv lié, `data/ha-url`, `ha-token` et les caches Sonos copiés pour que l'agent ait les mêmes moyens qu'en production), flags de prod, puis `gate_ast`, le test généré, et **le plugin appelé pour de bon contre Home Assistant, comparé aux 60 playlists réelles** (46 favoris du dossier Playlists ∪ 55 du NAS).

| Modèle agy | Durée | Contrôles | Contre le vrai service |
|---|---|---|---|
| claude-sonnet-5-5-high (production, 15:44) | 46 s | ✓ | 58/60, rien vérifié par l'agent |
| claude-opus-5-5-high | 99 s | ✓ | 58/60, même angle mort, rien vérifié par l'agent (il le dit aussi) |
| gemini-4-neon-high | 235 s | ✓ | 60/60 (+ 4 alias du foyer), 11 Ko, bricolage `sys.path` |
| gemini-4-carbon-high | arrêté à 6 min 15 | — | aucun fichier écrit à ce moment-là ; déjà plus lent que Neon, non retenu |
| **claude-sonnet-5-5-high + étape de vérification** | **112 s** | ✓ | **60/60** : l'agent a navigué dans le vrai HA en lecture seule, trouvé le bon nœud (`playlist` / `SQ:`, son premier essai `playlists` renvoyait « Media not found »), corrigé son dédoublonnage, et listé ce qu'il n'a pas vérifié |
| gemini-4-hydrogen-high + étape de vérification (16:22, à la demande de Fred) | 143 s | ✓ | 60/60 (+ 4 alias du foyer) : a vérifié sur le vrai HA en lecture seule, n'a rien écrit hors de `candidates/`, a vu qu'une enceinte était `unavailable` et en choisit une joignable ; 8,5 Ko, bricolage `sys.path`, pas de plafond sur le nombre de noms rendus |

- **Lecture : le modèle n'était pas le problème, la consigne oui.** Opus n'apporte rien sur ce cas et met deux fois plus de temps. Ce qui change le résultat, c'est de demander la vérification.
- **Décision n° 1 — `build_prompt` demande une vérification en lecture seule** : si le plugin lit un service réel joignable depuis le Mac, l'agent le lance une fois contre ce service, sans aucun appel qui change un état (pas de musique, pas de lumière, pas d'écriture), corrige ce que ça révèle, et dit dans son compte rendu ce qu'il a vérifié ou non. Le test généré reste hors-ligne. **Ce que ça change, à juger par Fred** : pendant une construction, l'agent touche le vrai Home Assistant. Il en avait déjà les moyens (il tourne dans le dépôt, sans demande de permission, le jeton est dans `data/`) ; c'est la consigne qui est nouvelle. La lecture seule est demandée, pas imposée par un mécanisme. Une seule mesure, sur un seul outil.
- **Décision n° 2 — `AGY_MODEL` par défaut = `claude-sonnet-5-5-high,claude-opus-5-5-high,gemini-4-neon-high`.** Sonnet reste en tête (le plus rapide, correct avec la nouvelle consigne), Opus en second, Neon remplace les deux Gemini disparus. Le contrôle quotidien des workers (`ops/check-ai-stack.sh`) lit cette liste.
- **Hydrogen (complément, 16:22)** : seul Gemini mesuré avec la consigne actuelle. Correct, 30 s de plus que Sonnet avec la même consigne, sur une seule construction chacun : écart non concluant. Neon n'a été mesuré qu'avec l'ancienne consigne, les deux Gemini ne sont donc pas comparables entre eux. **Décision de Fred (26/12) : l'ordre reste Sonnet → Opus → Neon ; Hydrogen n'entre pas dans la liste.**
- **En passant** : chaque ligne de `data/workshop.log` était écrite deux fois quand l'atelier est lancé par la voix ou par l'app (sa sortie standard est déjà ce fichier) ; `workshop.log` n'imprime plus quand c'est le cas. `tools/test_workshop_workers.py` n'écrit plus dans le vrai journal (lignes « m1 », « boom » du 23 et du 24/12).
- **Vérifié** : `tools/test_workshop_queue.py` (9 cas, dont deux nouveaux : l'annonce survit à des sessions muettes et n'est notée qu'après une réponse ; une ligne de journal écrite une fois), `tools/test_workshop_workers.py`, `tools/test_dashboard_api.py`, `import bot`. Le prompt en place est, au caractère près, celui du banc.
- **Non vérifié** : aucun tour réel avec le bot (pas de redémarrage : le correctif de l'annonce est dans `bot.py`, il ne sera chargé qu'au prochain redémarrage ; la liste de modèles et la consigne, elles, sont lues à chaque construction) ; aucune construction de bout en bout par la voix avec la nouvelle consigne ; l'outil Sonos lu à voix haute (30 noms par défaut sur 60).

### Complément (26/12, 16:34–16:37) : outil Sonos activé, bot redémarré (demande de Fred)

- **Activation** à 16:34:24 par `tools/approve_skill.py` (commit `660fd0b`, avec les deux retouches à la main) : `approved_ts` noté sur la demande, ligne fermée dans le backlog du cerveau familial, test déplacé dans `tools/` et qui passe.
- **Redémarrage** à 16:34:29, `connections: 2` avant (accord de Fred) : `launchctl kickstart -k`, bot de retour en 2 s, Kokoro et Parakeet rechargés, les deux apps reconnectées seules en moins de 20 s. Il charge le correctif de l'annonce. Une erreur au journal, à l'ouverture de la première session (`_receive_audio … 'NoneType' object has no attribute 'recv'`), de la même famille que celle vue à chaque ouverture de session avant le redémarrage.
- **Essai réel, au clavier et sans son** (`tools/probe_rtvi.py`, la phrase de 15:43) : Olympia appelle `lister_playlists_sonos_disponibles` et cite 30 noms, dont « Découverte » et « Loulou&Gaby ». **Elle ne disait pas qu'il y en a 60.** Retouche dans le plugin : quand la liste est coupée, le résultat porte une consigne (dire le total, proposer de chercher par nom). Re-essai : « Il y en a 60 en tout. En voici les 30 premières… ». « Une playlist avec soul dans le nom ? » → appel avec `filtre: "soul"` → « Soul ». Retouche non commitée.
- **Non vérifié** : la liste dite à voix haute (30 noms, c'est long) ; le correctif de l'annonce en situation réelle (plus aucun candidat en attente : il servira à la prochaine construction) ; une construction de bout en bout avec la nouvelle consigne.

## 2026-12-26 — App Olympia Mac : le panneau Atelier s'écarte du champ d'écriture

Demande de Fred, mot pour mot : « can we fix the default opening position of the Atelier view? when the prompt pill is opened, they overlap ».

- **Pourquoi ils se recouvraient** : le panneau s'ouvre à côté de la boule, son bas sur celui de la boule, et le champ sort de la boule du même côté, à sa hauteur. Le panneau Conversation n'a pas ce défaut : il ferme le champ (il a le sien). L'Atelier, lui, peut rester ouvert avec le champ.
- **Fait** (`FloatingPanel.makeWay`, `ios/App/MacPanels.swift` ; `MacShell.clearField`, `ios/App/MacWidget.swift`) : quand le panneau Atelier et le champ sont ouverts ensemble et se touchent, le panneau se place **au-dessus du champ** si l'écran a la place, son bord côté boule aligné sur celui du champ ; sinon **dessous** ; sinon **au-delà du champ**, sur la même ligne (panneau, champ, boule). Dans les deux ordres : panneau ouvert champ déjà là, ou champ ouvert panneau déjà là.
- **Ce qui ne change pas** : sans champ ouvert, le panneau s'ouvre où il s'ouvrait. Un panneau que Fred a déplacé et qui ne touche pas le champ ne bouge pas. Quand le champ se ferme, le panneau reste où il est.
- **Choix de moi** : la place gardée libre est celle du champ à trois lignes (il grandit sans que rien ne bouge), donc avec une seule ligne il reste environ 44 points de vide entre le champ et un panneau placé au-dessus.
- **Vérifié le 26/12 (vers 16:35)**, build à part, sans serveur, par les rectangles des fenêtres écrits par l'app (écran de 1408 × 960), boule à six endroits : en bas à droite et en bas à gauche → au-dessus ; en haut à droite → dessous ; à mi-hauteur, à droite et à gauche → au-delà du champ (440 points de panneau ne tiennent ni au-dessus ni dessous) ; au milieu de l'écran → au-dessus. Aucun recouvrement dans les six cas. Ordre inverse (panneau d'abord, puis clic d'essai sur la boule) : le panneau passe de (582, 60) à (626, 158). Panneau seul : place inchangée. Préférences identiques.
- **Non vérifié** : aucune image de l'écran entier (je n'ai que les rectangles) ; plusieurs écrans ; le panneau Atelier redimensionné ; les deux panneaux et le champ ensemble (impossible : Conversation ferme le champ).

## 2026-12-26 — App Olympia Mac : une seule identité par Mac (Fred, en dur), session d'une seule personne côté serveur

Demande de Fred, mot pour mot : « Let's work on the macos app. On the contrary of the iPad app, it should carry and support only 1 identity (only from the family). The identity would be setup thanks to some authentication. But that's for later. For now, you can hardcode the identity to Fred ».

- **Le principe** : l'iPad est l'appareil de la famille, plusieurs personnes lui parlent et c'est la voix qui dit qui (gate du foyer). Le Mac est l'appareil d'une personne : il porte une identité, un membre inscrit du foyer, et ses sessions sont les siennes.
- **App** (`DeviceIdentity`, `ios/App/Platform.swift`) : sur Mac, l'identité est `fred`, en dur, en attendant de pouvoir s'identifier dans l'app ; `nil` sur iPhone et iPad, où rien ne change. Sur Mac : l'offre porte `identity` ; les messages écrits partent à ce nom ; le bouton Chut vise cette personne ; dans les Réglages, le champ « Prénom enregistré » est remplacé par une ligne « Identité : Fred », non modifiable. Le réglage `speaker` reste enregistré mais n'est plus lu sur Mac.
- **Serveur** : `/api/offer` accepte `identity` (`dashboard_api.session_identity`). Absent : session partagée, comme avant (iPad, dashboard). Présent : ce doit être un profil de `data/voices/`, sinon 404 « personne inconnue » et aucune session n'est créée. `run_bot(…, identity)` ouvre alors une **session d'une seule personne** :
  - écrit : le tour est attribué à cette personne, quel que soit le `speaker` du message ;
  - voix (`GateCore(only=…)`) : les voix restent comparées à **tous** les profils (la marge d'attribution joue toujours), mais seule cette personne ouvre un échange, lève le mode privé ou est inscrite. La voix d'un autre membre est écartée, mot d'éveil ou non, en plein échange ou non, mode famille ou non : motif `session de fred — voix de camille (sim=…)`. Seuil : la barre de l'éveil court (0,40), la plus basse à laquelle un nom est posé ; en dessous, c'est une voix inconnue et les règles habituelles s'appliquent.
- **Ce qui ne change pas, volontairement** : « Olympia chut » reste ouvert à toute voix (un faux stop coûte un réveil, un stop manqué est une faute de vie privée) ; une voix invérifiable (embedding indisponible) passe comme ailleurs et reste **sans nom** : l'identité de la session restreint, elle ne prête pas le nom de Fred à une voix non reconnue. Aucun seuil du gate n'a été retouché.
- **Choix de moi, à juger par Fred** : (1) le refus des autres voix dans une session Mac, que j'ai lu dans « support only 1 identity » ; (2) l'inscription de quelqu'un d'autre n'a pas lieu dans une session Mac (une voix non reconnue y reste inconnue au lieu d'être prise pour l'inscrit) ; (3) `/api/stop` inchangé : il vise toujours les sessions dont la personne est l'activateur, donc le bouton Chut ne fait rien sur une session Texte seul où personne n'a parlé (comme avant).
- **Limite connue** : l'identité n'est pas prouvée. Comme le champ `speaker` avant elle, n'importe quel client qui a le token du foyer peut ouvrir une session au nom d'un membre. C'est ce que l'authentification devra fermer.
- **Vérifié le 26/12** : `tools/test_voice_guard.py` (nouveau cas `test_one_person_session` : autre membre refusé à l'éveil, à l'éveil court, en plein échange et en mode famille ; inconnu toujours inconnu ; stop par toute voix, levée du mode privé par la personne seule ; pas d'inscription d'un tiers ; voix invérifiable sans nom ; sans `only`, rien ne change), `tools/test_dashboard_api.py` (`test_session_identity`), `bot.py` analysé sans erreur ; build Mac et build iPad (compilation seule) ; image des Réglages du build Mac d'essai : « Identité : Fred ».
- **Non vérifié** : aucune session réelle. Le bot n'a pas été redémarré (`connections: 1` au moment du travail) : tant qu'il ne l'est pas, il ignore `identity` et seule la partie app joue (messages écrits au nom de Fred). Aucun tour à la voix depuis le Mac, donc le refus d'une autre voix n'a été vu que dans les tests. L'app que Fred utilise (`ios/build-mac`) n'a pas été reconstruite.
- **En passant** : un lancement d'essai avec `OLYMPIA_TEST_WIDGET=0` écrit `widgetOn = 0` dans les préférences (et la visibilité de l'icône de barre des menus), contrairement à ce que dit le commentaire d'`AppSettings.init`. Constaté et remis en place à la main ce jour ; pas corrigé.

### Complément (26/12, 21:33–21:35) : mis en service (demande de Fred : « Put it live »)

- **App** : `ios/build-mac` reconstruit, l'app de Fred quittée puis rouverte sur ce build. Préférences identiques avant et après.
- **Bot redémarré** à 21:33:28, `connections: 1` avant (l'app Mac) : `launchctl kickstart -k`, de retour en 2 s. L'app rouverte s'est connectée seule à 21:33:41 : `session started: … (lang=fr, identity=fred)` au journal.
- **Essais réels** avec `tools/probe_rtvi.py`, qui accepte maintenant `MERLIN_PROBE_IDENTITY` : `intrus` → HTTP 404 et aucune session au journal ; `fred` + un message écrit → session `identity=fred`, réponse écrite reçue, `PROBE OK`.
- **Toujours non vérifié** : aucun tour à la voix depuis le Mac (le refus d'une autre voix n'est vu que dans les tests) ; l'attribution d'un tour écrit à Fred n'est pas observable de l'extérieur (rien ne la journalise, `transcripts.db` note `NULL` pour le clavier) : elle tient à la lecture du code, pas à une mesure.

## 2026-12-26 — App Olympia Mac : une croix ferme la réponse dans la bulle

Demandes de Fred, mot pour mot : « Add a close button at the top right corner of the response bubble », puis, la croix d'abord toujours visible : « can you keep the close button hidden until the mouse is hovering neaby? ».

- **Fait** (`BubbleClose`, `BallPlace.close`, `BallPanel.closeClicked`, `ios/App/MacWidget.swift` ; `PillModel.dismiss`, `ios/App/MacPill.swift`) : quand la bulle tient une réponse, une petite croix ronde (18 points) est posée sur son coin haut droit. **Elle est cachée tant que le pointeur est loin** : elle sort (fondu de 0,15 s) quand il est sur la bulle ou à moins de 24 points d'elle (`PillModel.nearBubble`, `BubbleClose.reach`), et repart quand il s'éloigne. Un clic dessus retire la réponse de la bulle tout de suite, sans attendre les 8 secondes, et n'ouvre rien. La réponse reste dans le fil (panneau Conversation) ; si Olympia écrivait encore, elle continue. Le champ, s'il est ouvert, reste ouvert.
- **Ce qui ne change pas** : un clic ailleurs sur la réponse ouvre toujours le panneau Conversation. Les autres bulles (état de la session, erreur, atelier, points, outil en cours) n'ont pas de croix.
- **Choix de moi** : la croix est **à cheval sur le contour**, pas dans la bulle, pour que la réponse garde toute sa largeur (rien à recalculer pour « Suite dans Conversation ») ; « près » vaut 24 points autour de la bulle ; la croix s'éclaircit sous le pointeur ; la zone qui prend le clic dépasse le dessin de 4 points de chaque côté ; un appui sur la croix relâché ailleurs ne fait rien ; **cachée, la croix ne prend pas le clic** : sa place redevient celle de la bulle (un clic y ouvre Conversation). Quand la bulle arrive sous un pointeur qui ne bouge pas, l'app regarde où il est (`BallPanel.pointerNow`), pour que la croix soit là sans attendre un mouvement.
- **Piège rencontré** : suivre la place de la croix comme celle de la bulle (`onGeometryChange` + `onDisappear`) ne marche pas : à l'apparition, SwiftUI pose la vue deux fois, et celle qui s'en va vide la place après que la nouvelle l'a écrite (vu au journal : deux mesures, puis « gone »). La place est donc **calculée depuis celle de la bulle** (`BallPlace.close`), avec les mêmes deux nombres que le dessin (`BubbleClose.side`, `BubbleClose.inset`).
- **Vérifié le 26/12 (vers 21:55, puis 22:00 pour la croix cachée)**, build à part, sans serveur, par des appuis de souris envoyés au panneau de la boule sans toucher au pointeur (`OLYMPIA_TEST_PILL_PRESS_AFTER`, nouveau, avec `OLYMPIA_TEST_PILL_PRESS=bubble|slide`), le pointeur dit par le lancement (`OLYMPIA_TEST_PILL_HOVER=near|close`) et par les images de l'app : pointeur loin → pas de croix à l'image, et un appui à sa place ouvre Conversation ; pointeur près → croix à l'image ; pointeur dessus → croix plus claire ; croix → bulle vide, aucun panneau ouvert, champ toujours là (réponse courte champ ouvert, champ fermé, réponse longue ; boule en haut à gauche et en haut à droite, bulle dessous) ; milieu de la bulle → panneau Conversation ; appui sur la croix relâché au milieu → rien, la réponse reste ; ligne d'erreur et « hors ligne » → pas de croix, l'appui n'est pris par rien. Préférences identiques avant et après.
- **Non vérifié** : aucun clic avec le vrai pointeur, **ni la sortie de la croix à son approche** (les essais disent où est le pointeur, ils ne le déplacent pas) : si les mouvements du pointeur n'arrivent pas à l'app au-dessus de la partie transparente du panneau, la croix ne sortira qu'une fois le pointeur sur la bulle même ; la croix pendant qu'une vraie réponse s'écrit (les scènes d'essai sont des réponses finies) ; la lecture par VoiceOver.

## 2026-12-26 — App Olympia : pilotage à distance des builds Debug, pour essayer l'iPad sans recopie d'écran

Demande de Fred (session `personal-dex`), mot pour mot : « The main issue is that a device is not able to listen to mic when device-mcp is mirroring its screen. We need to find a way to be able to test and pilot the real device with that constraint. » Puis, à la proposition de brancher l'iPad en USB : « I need to use Wifi ». Puis, sur la liste des solutions : « Build it ».

- **Le constat de départ** (25/12, plus haut) : tant que Device MCP recopie l'écran de l'iPad, iOS donne à l'app du silence numérique. Or tout ce que Device MCP sait faire pour voir et toucher passe par la recopie. Relevé le 26/12, recopie arrêtée : `elements`, `screenshot`, `processes`, `apps foreground` et `devices info` refusent (« Mirroring iPad Mini is stopped ») ; `device-log` et `battery` ne sont pas refusés.
- **Écarté** : le « Camera Mode » de Device MCP (`set_camera_mode`, décrit comme fait pour la caméra ou le micro en gardant le pilotage) est **en USB seulement** ; Fred garde l'iPad en Wi-Fi. Jamais essayé. Les essais d'interface de Xcode (vrais touchers sans recopie) : non essayés, on ne sait pas si le micro y reste vivant.
- **Ce qui est construit** : dans les builds Debug, lancée avec `OLYMPIA_TEST_REMOTE=1` (port 7861, ou le port donné), l'app écoute sur le réseau (`ios/App/DebugRemote.swift`, `NWListener`, HTTP en clair, une requête par connexion). Elle donne son état (`/state`), l'image qu'elle prend d'elle-même (`/screenshot`), les niveaux micro / voix sur quelques secondes (`/levels`), la conversation (`/thread`), et fait les gestes : boule, texte écrit, couper, Chut / Réveiller, connecter / déconnecter, micro, son, feuilles, réglages, aperçus (`GET /` donne la liste). `tools/olympia_remote.py` l'enrobe côté Mac. **Aucun changement serveur.** Le découpage HTTP est dans `OlympiaCore` (`RemoteHTTP.swift`), couvert par `swift test`.
- **Choix** :
  - **Pour un lancement seulement**, pas un réglage gardé : l'iPad de la famille n'écoute le réseau que quand un essai l'a demandé ; un lancement normal referme le port (vérifié).
  - **Le token du serveur** en `Authorization: Bearer` : qui l'a peut déjà tout faire sur le serveur vocal. Une app sans token ne répond à personne. Comparaison octet par octet, sans sortie anticipée.
  - **`OLYMPIA_TEST_REMOTE` seule ne change pas le lancement** : l'app se connecte comme d'habitude (les autres `OLYMPIA_TEST_…` continuent d'empêcher la connexion automatique).
  - **Les réglages ne passent que par une liste fermée** (`orbStyle`, `orbPalette`, `orbLarge`, `lang`, `speakReplies`, `keepAwake`, `autoConnect`, `panelOpen`, `speaker`) : ni le serveur ni le token.
  - **`micSilent`** : vrai quand l'énergie totale du micro (compteur de la connexion) n'a pas bougé alors que sa durée avançait. C'est la signature mesurée le 23/12 et le 25/12 ; une pièce silencieuse ne donne jamais zéro.
- **Pièges rencontrés** :
  - **Image noire** : `drawHierarchy(afterScreenUpdates:)` rend une image entièrement noire sur l'iPad mini, avec `true` comme avec `false` (app au premier plan, session ouverte). Cause non établie. L'image est donc redessinée couche par couche (`layer.render`), ce qui marche, mais sans ce que Metal dessine. L'app essaie d'abord la première façon et garde la seconde si l'image est noire ; `/state` dit laquelle a servi (`remote.lastPicture`).
  - **Python ne joint pas l'iPad** depuis l'app de bureau de Claude : « No route to host », alors que `curl` répond au même moment (accès « Réseau local » de macOS, que les outils du système ont d'office). L'outil passe donc par `/usr/bin/curl`, le token donné sur l'entrée standard.
- **Vérifié le 26/12 (22:15 – 22:27)** : `swift test`, 53 tests (6 nouveaux). Les deux cibles se construisent. **Sur le Mac**, build à part, sans serveur (une deuxième copie de l'app, port 7862, celle de Fred laissée telle quelle) : 401 sans token et avec un mauvais, état, conversation d'exemple, aperçu « parole + outil prêt », images, feuille, réglage changé puis remis, réglage refusé, route inconnue. **Sur l'iPad mini, en Wi-Fi, recopie arrêtée du début à la fin** (`iPad-Mini.local`) : l'app lancée avec la variable se connecte seule (`connected: true`) ; `screenCaptured: false` ; **micro vivant** : sur 5 s, énergie 1,65e-3, niveau de la boule 0,35 au plus, `micSilent: false`, entrée `MicrophoneBuiltIn`, `inputMuted: false` ; son coupé puis « Quelle heure est-il ? » envoyé par le pilotage → outil `donner_heure_date_actuelle`, réponse « Il est 22 heures 25. » lue dans `/thread`, rien dit à voix haute ; son remis ; feuille Réglages ouverte, vue à l'image, refermée ; images de l'écran principal (boule de rubans, boutons, bouton son barré pendant l'essai).
- **Contre-épreuve, recopie en marche (26/12, 22:32 – 22:35, accord de Fred : « Run the check »)**, tout mesuré par le pilotage, `levels` sur 5 s à chaque fois :
  - recopie arrêtée, session ouverte : énergie du micro 2,5e-4, `micSilent: false`, `screenCaptured: false` ;
  - `start_mirroring` pendant la session : refusé (« On a Call ») ; session fermée par `disconnect`, la recopie démarre ;
  - recopie en marche, session rouverte par `connect` : **énergie exactement 0 sur deux mesures de suite, `micSilent: true`, `screenCaptured: true`** (entrée toujours `MicrophoneBuiltIn`, `inputMuted: false` : rien dans la session audio ne le dit) ;
  - **recopie arrêtée, même session : toujours 0**, trois mesures jusqu'à 30 s après l'arrêt, alors que `screenCaptured` est revenu à `false` ;
  - session rouverte (`disconnect`, `connect`) : énergie 1,0e-4 puis 3,1e-4, `micSilent: false`.
  - **À retenir : arrêter la recopie ne suffit pas, il faut rouvrir la session (ou relancer l'app).** Une seule série de mesures ; je n'ai pas attendu plus de 30 s pour voir si le micro revient seul. Les 25/12 et avant, la recopie a été arrêtée « après les captures » sans que l'app soit toujours relancée : l'iPad a pu rester sourd jusqu'à sa relance suivante, sans que personne le mesure.
- **L'app rouvre sa session seule quand la recopie s'arrête (26/12, 22:36 – 22:43, accord de Fred : « Build it »)** :
  - **Ce qui est construit** : sur iPhone et iPad, l'app suit `isSceneCaptured` (`CaptureWatch`, `OlympiaApp.swift`). Quand la recopie ou l'enregistrement de l'écran **s'arrête**, `DialogueModel.screenCaptureChanged` attend 1 s, lit les compteurs du micro de la connexion à 2 s d'écart, et si l'énergie n'a pas bougé d'un chiffre alors que la durée avançait (`MicSilence.isDigital`, dans `OlympiaCore`, la même règle que `micSilent` du pilotage), rouvre la session (`connect()`), avec une ligne à l'écran (« Micro coupé par la recopie d'écran : session rouverte ») et au journal (`OLYMPIA capture ended, microphone silent: session reopened`). **Dans tous les builds**, pas seulement Debug : c'est l'iPad de la famille qu'il s'agit de ne pas laisser sourd.
  - **Choix** : rien pendant la recopie (une session neuve y serait aussi sourde) ; **on mesure avant d'agir** (un enregistrement d'écran qui ne coupe pas le micro ne coûte donc rien : pas de silence, pas de réouverture) ; seulement si une session est ouverte, micro voulu et envoyé ; si une réponse est en cours, on attend sa fin (60 s au plus) ; une recopie qui reprend annule la vérification. Les compteurs (`WebRTCLink.rawAudio`) ne sont plus réservés aux builds Debug.
  - **Vérifié** : `swift test`, 56 tests (3 nouveaux pour `MicSilence`) ; les deux cibles se construisent. **Sur l'iPad mini, un cycle** : session ouverte sous la recopie (énergie 0, `micSilent: true`, `screenCaptured: true`) ; `stop_mirroring` ; **sans que je touche à la session, le serveur ouvre une session neuve pour l'iPad à 22:41:43,98**, 4 à 5 s après l'arrêt ; ensuite énergie 1,3e-5 puis 8,9e-5 sur 4 s, `micSilent: false`. Au contrôle d'avant (même geste, build d'avant), la session restait sourde 30 s.
  - **Non vérifié** : la ligne au journal de l'appareil et la ligne à l'écran (pas lues : 10 s après, `note` était déjà vide) ; un seul cycle ; la recopie qui s'arrête au milieu d'une réponse ; l'enregistrement d'écran du centre de contrôle et AirPlay (attendu : même signal `isSceneCaptured`, jamais essayés) ; un build Release ; le Mac (rien de branché : pas de recopie Device MCP sur Mac). La session rouverte est une session neuve côté serveur.
- **Non vérifié** : un vrai tour à la voix pendant le pilotage (personne n'a parlé ; le niveau mesuré est le bruit de la pièce) ; les boules Metal à l'image (absentes par construction, non regardé) ; `/hush`, `/wake`, `/stop`, `/connect`, `/disconnect`, `/certificate/approve` et `/preview` sur l'iPad (les aperçus vus sur le Mac seulement) ; l'app en arrière-plan ou l'iPad verrouillé (409 attendu) ; Codex et Antigravity (leur accès au réseau local peut différer).
- **État laissé** : iPad mini sur le build du jour (qui contient aussi les changements du 26/12 pas encore commités : identité du Mac, croix de la bulle), relancé **sans** la variable (port 7861 fermé, vérifié), session reconnectée, recopie arrêtée, réglages inchangés. Trois installations et quatre relances de l'app sur l'iPad pendant l'essai, aucune session en cours à ce moment-là (`connections: 1` = le Mac) ; deux relances de plus pour la contre-épreuve, puis une installation et deux relances pour la réouverture automatique ; dernier état : build avec la réouverture automatique, relancé sans la variable à 22:42:28 (session neuve, port 7861 fermé, recopie arrêtée). Rien de committé.

### 2026-12-27 — Surveillance OAuth `gog` dans `ops/check-ai-stack.sh`

- **Problème** : le projet GCP personnel de `gog` (`frajaona@gmail.com`) est en mode *Testing* (scopes restreints Gmail/Drive), donc Google révoque le refresh token tous les 7 jours ; sans surveillance, `olympia-radar` perd silencieusement Gmail/Drive/Calendar.
- **Correctif** : `ops/check-ai-stack.sh` (`com.merlin.monitor`, toutes les 5 min) exécute `gog auth list --check --json --no-input` (si `gog` et `~/Library/Application Support/gogcli/credentials.json` existent), avec cache `/tmp/merlin-gog.state` (60 min quand ok, 15 min après échec) et alerte via `notify.py` sur transition si `valid != true` ou si `created_at` dépasse `MERLIN_GOG_MAX_AGE_HOURS` (défaut `144` h = 6 j, préavis ~24 h ; `0` désactive la limite d'âge).
