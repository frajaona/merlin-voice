# Merlin — roadmap d'améliorations

Suivi des améliorations progressives. Mis à jour à chaque session de travail.
(Historique détaillé et calibrations : voir les logs git et `data/merlin.log`.)

## Fait

- **2026-08-13** — Garde vocale (`voice_guard.py`) : gate locuteur (CAM++), gate
  d'attention (mot d'éveil + fenêtre de suivi), filtres d'hallucinations Whisper,
  VAD 0.3→0.6, Whisper turbo Q4→fp16, seuil locuteur calibré 0.60 sur données
  réelles (Fred 0.72–0.89, autre voix même téléphone 0.08–0.54).
- **2026-08-13** — Profils par personne (`data/voices/<nom>.npz`) + liaison à
  l'activateur : celui qui dit « Merlin » possède l'échange ; « Merlin… » passe
  le micro. Mode famille optionnel (`MERLIN_FAMILY_MODE=1`).
- **2026-08-14** — Moteur d'éveil audio brut (`wake_word.py`) : zipformer
  français en streaming sur tout l'audio micro, second canal d'éveil en OU avec
  la transcription Whisper. Validé sur audio réel (2/2 éveils).
- **2026-08-14** — Top-up d'inscription (`voice_profile.py enroll <nom>` sur un
  profil complet ajoute de la diversité) + adaptation confirmée par l'ancre
  (le profil apprend la voix lointaine/douce en cours d'usage).
- **2026-08-15** — `temperature` 0,2 par défaut dans bot.py (env
  `LLM_TEMPERATURE`) : fiabilité web_search 14/15 contre ~60 % à temp 1
  (mesures dans `docs/DECISIONS.md`).
- **2026-08-15** — **A/B tranché : qwen confirmé.** mistral-small3.2 recalé
  sur données de production (médiane 1,54 s vs 0,49 s jusqu'à la première
  phrase, croissant avec le contexte — prefill dense). Verdict et leçon de
  protocole dans `docs/DECISIONS.md`. Modèles éliminés supprimés du disque.
- **2026-08-15** — **Cold start Ollama corrigé** : `_preload_llm()` au
  démarrage épingle le modèle (`keep_alive:-1`, endpoint natif) — plus de
  rechargement de 6–7 s au premier tour d'une session.
- **2026-08-15** — **KV cache 262 K → 32 K** (tag dérivé
  `qwen3.6:35b-a3b-q4_K_M-ctx32k`) : −5 Go résidents (28 → 23 Go), TTFT
  identique mesuré avec `tools/bench_longctx.py` (nouveau bench conforme au
  protocole : tour long ~10 k chars, réglages de prod). **Historique de
  session borné** (`HistoryTrimmer`, `MERLIN_MAX_HISTORY_MSGS=40`) — la
  liste de messages ne grandit plus sans limite. **requirements.txt
  épinglé** (pipecat 1.3.0 et al.). Détails dans `docs/DECISIONS.md`.

- **2026-08-16** — **Notifications iMessage sortantes de l'atelier**
  (`notify.py`, AppleScript → Messages.app) : lancement de construction,
  échec, candidat prêt (avec la phrase d'activation). Désactivé tant que
  `data/notify.json` (`{"imessage": "+336…"}`) ou `MERLIN_NOTIFY_IMESSAGE`
  n'est pas renseigné ; best-effort (jamais bloquant). Test hors-ligne :
  `tools/test_notify.py`. WhatsApp écarté, approbation entrante différée —
  voir `docs/DECISIONS.md`.

- **2026-08-16** — **Chaîne de workers de l'atelier réparée** : le fallback
  codex était cassé (`codex exec --full-auto` supprimé du CLI) — remplacé
  par `--sandbox workspace-write` (vérifié codex-cli 0.147.0, `run_worker`
  testé en vrai : rc=0). agy re-testé OK (le timeout 900 s du 16/08 était
  transitoire, modèle et flags toujours valides). La demande de test ayant
  échoué a été retirée de la file. Détails dans `docs/DECISIONS.md`.

- **2026-08-17** — **Dashboard web + auth de `/api/offer`** (items 7 et Ops
  « endpoint ouvert »). Auth : token partagé (`MERLIN_TOKEN` ou
  `data/auth-token` auto-généré, `Authorization: Bearer`) sur `/api/offer`
  et `/api/workshop*` (`dashboard_api.py`). Dashboard : `static/index.html`
  réécrit en **vanilla JS sans build** (décision contre le Voice UI Kit
  React — voir `docs/DECISIONS.md`) — RTVI activé sur le PipelineWorker,
  panneaux : décisions VoiceGate en direct (`RTVIServerMessageFrame` émis
  par le gate), transcript attribué, cartes d'outils (report level FULL),
  file de l'atelier avec activation (POST `/api/workshop/approve`, même
  preuve de gates que la voix/CLI). Setup téléphone : ouvrir
  `https://<host>:7860/#token=<token>` une fois. Tests :
  `tools/test_dashboard_api.py` (offline) ; sonde protocole bout-en-bout :
  `tools/probe_rtvi.py` (STT→gate→server-message vérifié sur audio réel).

- **2026-08-17** — **Chat texte dans le dashboard** : barre de saisie, même
  contexte/outils que la voix, toggle 🔊/🔇, bulles bot en streaming token
  par token (`bot-llm-text`). Le clavier contourne le VoiceGate à dessein
  (authentifié par le token, contrairement au micro). Envoi via
  `client-message` custom + mode skip_tts **collant** (le `send-text` natif
  de pipecat a un bug sur les tours à outils — la réponse « silencieuse »
  parlait ; trouvé par Fred en prod) ; retour au parlé au prochain tour
  vocal accepté ; `SilentTurnTTSFilter` coupe les fillers des plugins
  (« Je regarde ça. ») pendant les tours silencieux sans toucher aux alarmes
  différées. Journalisation : tours tapés en `[clavier]` + réponses via
  `AssistantResponseLogger` côté LLM (attrape aussi les réponses
  silencieuses). Vérifié bout-en-bout sur le scénario du bug
  (`tools/probe_rtvi.py "question météo"`, modes silencieux et parlé).
  Détails `docs/DECISIONS.md`. **Écarter une demande** depuis le panneau
  atelier (POST `/api/workshop/dismiss`, id = `ts`) : pending annulé, failed
  nettoyé, built rejeté (entrée skill-ready révoquée — plus activable ni par
  la voix ni par le CLI) ; building non défaussable ; `status: "dismissed"`
  conservé dans le jsonl (récupérable à la main), masqué du panneau.

- **2026-08-18** — **Attribution du locuteur dans les transcriptions**
  (item 4) : colonne `speaker` dans `turns` (migration in-place au démarrage),
  `GateCore.last_speaker` posé sur chaque chemin d'acceptation (NULL plutôt
  qu'un nom deviné : gate désactivé et fail-open ne s'attribuent pas ; les
  tours courts sont crédités à l'activateur ; en mode famille c'est la
  personne qui a parlé, pas l'activateur — corrige aussi le champ `speaker`
  du dashboard). Tests : `tools/test_transcript_store.py` (nouveau) +
  assertions dans `test_voice_guard.py` ; vérifié bout-en-bout via
  `probe_rtvi.py` (rejet → ligne `[filtré: …]` speaker NULL).

- **2026-08-18** — **LaunchAgents remis au propre + survie au reboot** :
  `com.merlin.warmup` supprimé (curl d'un :8101 mort), `com.merlin.monitor`
  réécrit (Ollama :11434, modèle épinglé via `/api/ps`, bot :7860 ; iMessage
  via `notify.py` sur transition ok↔fail seulement), **`com.merlin.bot`
  nouveau** (KeepAlive : démarre au login, relance sur crash — le bot survit
  au reboot). Source de vérité : `ops/` (`ops/README.md` pour l'installation
  et les commandes) ; `~/scripts/check-ai-stack.sh` = wrapper. Redémarrage :
  `launchctl kickstart -k gui/$(id -u)/com.merlin.bot`. `com.wyoming.*`
  laissés (possiblement utilisés par Home Assistant — à confirmer).

- **2026-08-18** — **Phrase d'arrêt + mode privé** (« Merlin chut », « Chut
  Merlin », « Merlin stop », env `MERLIN_STOP_WORDS`) : coupe la réponse en
  cours (~20 ms via le canal audio brut, le zipformer de l'éveil), ferme
  l'échange et met le gate en **mode privé** — tout est rejeté et *rien n'est
  journalisé avec contenu* jusqu'à une réactivation vérifiée (« Merlin, tu es
  là ? » par une voix inscrite, phrase complète : pas de leniency courte, et
  l'échec d'embedding ferme au lieu d'ouvrir — la seule inversion du
  fail-open). N'importe quelle voix peut arrêter (asymétrie inverse de
  l'éveil). Double canal comme l'éveil : brut (variantes mesurées
  CHU/CHUS/SUT/CHUTE/SHUT) OU transcription Whisper (« chut/chute/stop » +
  mot d'éveil). Vérifié bout-en-bout (probe : stop → « privé », la phrase
  suivante absente de transcripts.db). Détails et calibration dans
  `docs/DECISIONS.md`. Étape vers l'item « gating de Whisper hors attention »
  (Whisper tourne encore en mode privé, mais ne stocke plus rien).
  **Compléments (même jour)** : `MERLIN_STOP_ACTIVATOR_ONLY=1` (seul
  l'activateur peut arrêter en cours d'échange, barre indulgente ; le canal
  brut ne fait alors que couper le TTS, le hold attend la transcription
  vérifiée — défaut : n'importe quelle voix) ; **`POST /api/stop
  {"speaker": "<nom>"}`** (Bearer, scopé : seules les sessions dont cette
  personne inscrite est l'activateur — 404 si non inscrite, événement
  `gate-decision` poussé au dashboard) ; **bouton « 🤫 Chut »** dans le
  dashboard (HTTP, marche depuis un navigateur sans la session WebRTC ;
  envoie l'activateur courant appris du flux gate-decision). Tests :
  `test_voice_guard.py` (activator-only), `test_dashboard_api.py`
  (/api/stop scopé) ; vérifié en vrai (probe connectée + curl → hold +
  message reçu ; 401/400/404 vérifiés).

- **2026-08-18** — **Sonos phases 0–1** (`docs/SONOS.md`) : plugin
  **`sonos_controle`** (lecture/pause/suivant/précédent, volume
  absolu/relatif/muet, aléatoire, répétition, grouper/dégrouper, statut) via
  l'API REST de HA (`http://homeassistant.local:8123`, joignable, 401 sans
  token — token à créer par Fred → `data/ha-token`). Découverte des entités
  par template `integration_entities('sonos')` (fallback : tous les
  media_player), pièces en français flou (accents/articles), ambiguïté →
  refus d'agir (principe du gate). Tests hors-ligne :
  `tools/test_sonos_controle.py` (8 cas, fake HA). Monitor : check HA ajouté
  à `ops/check-ai-stack.sh` (actif seulement si `data/ha-token` existe).
  Phase 0 close (19/08, token fourni par Fred) : **7 enceintes inventoriées**
  (Séjour, Cuisine, Bureau, Chambre, Chambre Loulou, Chambre Gaby, Sonos
  Roam — attention : friendly names ≠ entity_ids, `media_player.bureau` =
  « Chambre » et `media_player.unnamed_room` = « Bureau » ; le plugin matche
  les friendly names, c'est le bon comportement) ; **verdict décisif phase
  2 : `play_media` HA relaie les liens de partage Apple Music ET Spotify**
  (albums testés en vrai sur la Roam à 5 % — pas de fallback SoCo
  nécessaire) ; **Music.app OK** (248 playlists, Sonos visibles en AirPlay
  2) après ouverture/permissions par Fred (les requêtes bibliothèque
  timeout-aient app fermée) ; **`com.wyoming.*` : CONSERVER** (le Yellow a
  des entités actives `stt.faster_whisper`/`stt.mlx_whisper`/`tts.piper`).
  URL HA épinglée par IP dans `data/ha-url` (mDNS `.local` échoue depuis le
  process launchd). **Dernier blocage** : autorisation « Réseau local »
  macOS pour « Python » (Réglages Système → Confidentialité → Réseau
  local) — **réglé le 19/08** (il y avait PLUSIEURS entrées Python dans le
  panneau ; c'est « Python » = `org.python.python`, le framework Homebrew,
  qu'il fallait activer, PUIS redémarrer le bot — voir `docs/DECISIONS.md`).
  **Phase 1 validée bout-en-bout en vrai le 19/08** via `probe_rtvi.py` :
  statut (« rien ne joue »), reprise de lecture dans la Cuisine (vérifiée
  playing côté HA), volume à 15 (vérifié 0.15), statut avec titre réel
  (Keen' V — Outété), pause (vérifiée). Reste : test à la voix par Fred en
  conditions réelles, puis phase 2 (`sonos_musique`).

- **2026-08-19** — **Clôture polie + fenêtre question resserrée** (réponse à
  l'incident du petit-déjeuner, voir `docs/DECISIONS.md` 19/08) : « Merci. »,
  « Merci Merlin », « Au revoir » pendant un échange **ferment l'échange**
  au lieu d'être répondus (`is_polite_closer` dans `voice_guard.py`, cœurs =
  remerciements/adieux uniquement — « oui/non/ok/d'accord » passent toujours
  la leniency courte ; **seul l'activateur peut clore** (barre indulgente
  SHORT_WAKE_SIM, profil ou ancre) — toute autre voix ou voix invérifiable
  est ignorée : ni réponse, ni fermeture). `MERLIN_QUESTION_SECS` 30 → 15 et
  le prompt système interdit les
  questions de politesse en fin de réponse (c'est elles qui armaient la
  fenêtre longue en continu). Tests : `test_polite_closer` dans
  `tools/test_voice_guard.py`. Reste côté utilisateur : inscrire la famille
  (item 1) et top-up du profil de Fred en conditions cuisine.

- **2026-08-19** — **Sonos phase 2 : plugin `sonos_musique`** (« joue X dans
  la pièce Y », voir `docs/SONOS.md`). Chaîne : alias du foyer
  (`data/sonos-aliases.json`) → iTunes Search (catalogue Apple Music) →
  Spotify Web API (explicite ou secours ; credentials à créer →
  `data/spotify-app.json`) → lien de partage → lecture native via HA
  `play_media`. Correspondance douteuse (< 0.60) → demande au lieu de
  jouer ; playlists sans alias → refus assumé (perso Apple Music = phase 3) ;
  « joue <artiste> » → son album le plus en vue, annoncé. Plomberie HA
  partagée extraite dans `plugins/_sonos_common.py` (sonos_controle
  refactoré dessus). Tests : `tools/test_sonos_musique.py` (8 groupes,
  faux HA/iTunes/Spotify). Vérifié en vrai bout-en-bout : « Joue l'album
  Discovery de Daft Punk dans la cuisine » → lecture ; playlist inconnue →
  refus ; pause. **Phase 2b faite le même jour** : bibliothèque NAS +
  favoris Sonos via le websocket HA (`ws_browse` dans `_sonos_common.py` ;
  bibliothèque en cache disque quotidien `data/sonos-library.json`,
  re-scan manuel via le bouton « 🔄 NAS » du dashboard →
  `POST /api/sonos/refresh` ; favoris en mémoire 10 min) — « depuis le
  NAS » force la bibliothèque
  (conteneurs
  artiste/album jouables : « Joue Adele depuis le NAS » joue tout
  l'artiste), NAS et favoris en secours derrière les catalogues, playlists
  = alias → favoris (SQ:n) → playlists iTunes du NAS → Spotify explicite.
  Limite : listing des pistes plafonné ~1000 (titre NAS best effort).
  Leçon ops : modifier un module partagé `plugins/_*.py` exige un restart
  du bot (sys.modules), contrairement aux plugins eux-mêmes. Vérifié en
  vrai (Adele NAS, playlist favorite Chill, par la voix).

- **2026-08-19** — **Sortie du mode privé + fil inversé** (analyse de la
  session invités, voir `docs/DECISIONS.md` 19/08) : bouton « 🔔
  Réveiller » + `POST /api/resume` (lève le hold de toutes les sessions —
  la levée vocale à barre pleine reste inchangée, le bouton est l'issue
  garantie) ; refus de levée désormais journalisés (motif seulement) ;
  fil de conversation du dashboard inversé (dernier message en haut,
  boutons toujours visibles). Constats consignés : latence 24 s d'une
  génération LLM en plein brouhaha (contention GPU probable — à
  instrumenter, voir bancs d'essai) ; 2 faux éveils du canal brut en
  environnement bruyant (données pour l'item « vrai modèle d'éveil »).

- **2026-08-19** — **« Merci. » fantômes (musique dans le micro)** : retour
  de l'hallucination Whisper du 13/08 le premier jour de lecture Sonos
  (33/161 tours, mesuré — voir `docs/DECISIONS.md`). Fix : mot identique
  ×3+ = hallucination filtrée (« Merci. Merci. Merci. ») ; « oui oui »
  doublé reste valide. VAD et barre des clôtures inchangés. Lead parqué :
  gating conscient de la musique (vérification stricte des tours courts
  pendant qu'une enceinte joue) si les fantômes persistent.

- **2026-08-21** — **Notifications : Telegram prioritaire, iMessage en
  secours** (`notify.py`). Cause du changement : les iMessages envoyés
  depuis son propre Apple ID vers soi-même arrivent sans bannière iOS
  (messages « synchronisés ») — les alertes du monitor étaient visibles
  mais silencieuses. `notify.send()` = Telegram (Bot API, urllib stdlib,
  timeout 15 s, best-effort) puis fallback iMessage ; config
  `data/notify.json {"telegram": {"token", "chat_id"}}` ou env
  `MERLIN_NOTIFY_TELEGRAM_TOKEN/CHAT` ; helper `notify.py chat-id`
  (découverte du chat_id via getUpdates). Appelants migrés : `workshop.py`,
  `ops/check-ai-stack.sh`. Tests : `tools/test_notify.py` (10 cas).
  Bot créé et configuré le 21/08 (@merlin_voice_groriri_bot, token +
  chat_id dans `data/notify.json`), test réel « sent », bot relancé.

- **2026-08-21** — **Script d'inscription guidé** (`voice_profile.py enroll`
  imprime `ENROLL_SCRIPT`) : 8 phrases françaises, une condition acoustique
  par phrase (distance, voix douce, intonation, dos au téléphone, pièce
  d'usage). Le gate étant indépendant du texte, le script vise la diversité
  de conditions, pas les mots — pour éviter le profil mono-session (faux
  rejet « marées », voir `docs/DECISIONS.md` 2026-08-14 et 2026-08-21).
  À l'ouverture (neuf et top-up), le script est aussi poussé sur le
  téléphone via `notify.send()` (Telegram, fallback iMessage, best-effort)
  pour être lisible en se déplaçant dans la pièce. Testé réel : « sent ».
  Préparation à l'inscription de la femme de Fred.

- **2026-08-21** — **Hermes retiré** (gateway :8642, router :8101, webui) :
  les événements HA le traversaient et chargeaient le qwen de BASE (262 k),
  évinçant le modèle épinglé de Merlin → flapping du monitor (alertes
  Telegram en rafale) + cold starts. Services arrêtés, LaunchAgents
  supprimés (plists archivés `~/hermes-retired-20260821/`), bot relancé et
  ré-épinglé, 4/4 ok. Incident détaillé dans `docs/DECISIONS.md`.
  Monitor resserré dans la foulée : le check « LLM épinglé » greppe le tag
  exact `-ctx32k` (l'ancien grep `qwen` disait ok avec le mauvais modèle).
  Côté HA : rien à nettoyer dans la config (aucune automatisation ni
  rest_command vers :8642 — c'était Hermes qui s'abonnait au websocket HA,
  abonnement mort avec lui) ; le token longue durée « hermes » a été
  révoqué (seul « Merlin » subsiste), stack 4/4 ok après révocation.

- **2026-08-21** — **Outil `home_assistant`** (item de la revue du 13/08) :
  contrôle de la maison à la voix via le HA Yellow (REST). Périmètre = ce
  que HA expose réellement : lumières (`light`, dont les groupes de pièce
  Hue Cuisine/Chambre/Dressing/Entrée) et scènes d'éclairage (`scene`) —
  **pas de volets ni de thermostat dans HA à ce jour**, à étendre quand les
  entités existeront. Actions : allumer/éteindre (une lumière ou « tout »),
  luminosité (absolue, ±N, plus/moins = ±20), scène, statut. Même gate que
  Sonos : ambiguïté → on n'agit pas, on renvoie les candidats. Le client HA
  générique a été extrait de `_sonos_common.py` vers `plugins/_ha_common.py`
  (la « phase 1 » de `docs/SONOS.md` tenait sa promesse). Tests offline :
  `tools/test_home_assistant.py` (7 cas, fake HA) ; vérifié en réel
  (statut + allumer/éteindre Suspension Dressing). `docs/DECISIONS.md`.

- **2026-08-22** — **Attribution forte, étape 1** : (1) **marge
  d'attribution** (`ATTRIB_MARGIN` 0.05) — nommer un tour exige une avance
  sur le 2e profil, sinon « voix ambiguë » droppée avec les deux scores
  (mesuré : une phrase de camille à marge −0.02 partait chez fred) ; l'ancre
  d'échange désambiguïse les suites, les stops ne sont pas margés ;
  (2) **scoring top-3** (`TOPK_SIMS`) au lieu du centroïde — équivalent
  aujourd'hui (mesuré), robuste quand les profils se diversifient, aucun
  recalibrage de seuil nécessaire ; (3) **capture du jeu d'éval**
  (`tools/eval_capture.py`, wav+txt via le canal de prod, gitignoré) et
  **banc de modèles** (`tools/bench_speaker.py`, 5 candidats en cache).
  Fumée : TitaNet-L EER 0 % / marges +0.40 sur voix de démo (à confirmer
  sur les nôtres — item 2). Tests 13/13. `docs/DECISIONS.md` 2026-08-22.

- **2026-09-06** — **Mot d'éveil « Merlin » → « Olympia »** (demande de Fred).
  Les deux canaux re-mesurés sur parole synthétique (Kokoro) : zipformer
  brut → OLYMPIA/OLIMPIA (regex `ol[iy]mp[iy]a`, exclusion olympiade),
  Whisper → « Olympia » sur 100 % des énoncés (préfixes `olymp`/`olimp`,
  liste d'exclusion olympe/olympique/olympien/olympiade). Persona du
  system prompt renommée (« Tu es Olympia, une assistante… »), prompt
  initial Whisper, dashboard, scripts d'inscription/éval et tests mis à
  jour. Identifiants techniques inchangés (env `MERLIN_*`, `com.merlin.*`,
  logs, dépôt). Tests : voice_guard 12/12, wake_word éveil 3/4 (quirk
  décodeur après reset, idem Merlin), stop 2/3, 0 faux éveil. À valider
  sur audio réel — détails et mesures dans `docs/DECISIONS.md`.

- **2026-09-06** — **Mode anglais** (toggle FR/EN du dashboard, une langue
  par session envoyée dans `/api/offer`) : `lang_profile.py` regroupe tout ce
  qui dépend de la langue (Whisper lang + prompt, marqueurs d'hallucination,
  exclusions d'éveil, mots de stop, clôtures polies, prompt système, voix
  Kokoro, `stop_secs` VAD, moteurs d'éveil, phrases-pont des plugins) — le
  profil `fr` = constantes historiques, chemin français inchangé. Profil `en`
  pour une famille apprenante (prompt « écouteur bienveillant », mots
  français attendus dans le prompt Whisper, VAD 1,0 s). Canal d'éveil brut :
  zipformer **français conservé + anglais ajouté** (`wake_word.ENGINES`,
  OU des deux). Colonne `lang` dans `transcripts.db`. Tests : voice_guard
  13/13, wake_word 8/8 (anglais natif 4/4 éveils, 0 faux ; fr+en : éveil 3/3,
  stop 2/3, 0 faux), probe RTVI bout-en-bout en `en` (Whisper anglais, gate,
  météo via outil, réponse anglaise) et régression `fr`. Mesures et
  décisions : `docs/DECISIONS.md` 2026-09-06. **Reste à faire avant usage
  familial** : capture d'éval locuteur sur 20 phrases anglaises et banc
  tool-call anglais (voir « À faire »).

- **2026-10-22** — **Atelier réparé (mort depuis le 26/09)** : (1) PATH
  launchd — `agy`/`codex` introuvables depuis le bot → `EnvironmentVariables`
  dans `ops/launchd/com.merlin.bot.plist` ; (2) `gemini-3.1-pro-high` a
  disparu du catalogue agy → **`AGY_MODEL` = `claude-opus-4-6-thinking`**,
  tranché sur un banc réel (4 modèles, même prompt, gates de l'atelier +
  lecture : opus 92 s correct, sonnet 117 s correct, flash 583 s, gpt-oss =
  données factices). Voir `docs/DECISIONS.md` 2026-10-22.
- **2026-10-22** — **Smoke test des workers dans le monitor** (fait le jour
  même) : `ops/check-ai-stack.sh` appelle agy et codex pour de vrai une fois
  par 24 h (toutes les heures après échec), verdict persistant, alerte sur
  transition. En le testant : **le catalogue agy bascule d'un appel à
  l'autre** entre deux versions (claude 4.6 dans l'une, Opus/Sonnet 5.5 —
  et Gemini 4 Argon dans l'autre) → `AGY_MODEL` devient une liste ordonnée,
  `run_worker` passe au suivant sur « invalid model selection »/404 et
  jamais sur un vrai échec de build. Une heure plus tard le catalogue
  s'est stabilisé sur la nouvelle version (claude-4-6 parti pour de bon) :
  re-banc → **`claude-sonnet-5-5-high,claude-opus-5-5-high,gemini-4-argon-high,gemini-3.8-flash-high`**
  (sonnet 59 s, opus 136 s, argon 253 s, tous corrects). Tests :
  `tools/test_workshop_workers.py` (faux agy). Voir `docs/DECISIONS.md`
  2026-10-22.
- **2026-10-28** — **Latence par tour instrumentée** (lead du 19/08, préalable
  à tout tuning de latence et à Kyutai STT) : `enable_metrics` pipecat +
  `UserBotLatencyObserver` → par tour, silence de l'utilisateur → première
  parole du bot, avec STT / TTFB LLM / TTS / outils. Une ligne `Latency`
  dans le log, une ligne par tour dans `transcripts.db` (table `latency`),
  la dernière mesure sous l'orbe du dashboard ; `tools/latency_report.py`
  pour la médiane/p90 par étape et les tours les plus lents. Le premier
  tour après connexion (les ~35 s du 19/08) est mesuré à part. Tests :
  `tools/test_latency_metrics.py`. **Pas encore vérifié en session réelle**
  (téléphone connecté au moment du déploiement — redémarrage reporté).
  Voir `docs/DECISIONS.md` 2026-10-28.
- **2026-11-21** — **Suite d'échange VoiceGate (`voice_guard.py`)** :
  acceptation de la suite d'échange par l'activateur déjà lié dès
  `SHORT_WAKE_SIM` (0,40 au lieu de 0,45) sans allonger l'ancre ni adapter
  le profil sous 0,45. Corrige le rejet des réponses courtes à 3–4 mots
  (« Dans la cuisine. », « Les deux… ») qui dépassaient `VERIFY_MIN_SECS`
  via le tampon VAD (~1 s). Test : `tools/test_voice_guard.py`. Voir
  `docs/DECISIONS.md` 2026-11-21.
- **2026-11-21** — **Latence TTS Kokoro (`tts_tuning.py`, `bot.py`)** :
  préchargement/partage d'une session ONNX CPU (`MERLIN_KOKORO_THREADS=16`,
  `inter=1` : 882 ms → 679 ms sur 140 chars, CoreML écarté à 923–948 ms),
  découpe sur clause pour le premier morceau du tour (`FirstClauseTextAggregator`,
  `MERLIN_TTS_CLAUSE_SPLIT=1`, `MERLIN_TTS_CLAUSE_MIN_CHARS=28` : 317 ms sur la
  première clause au lieu de 786–893 ms sur la phrase entière), et phonémisation +
  trim + synthèse hors boucle asyncio (`FastKokoroTTSService`). Tests :
  `tools/test_tts_tuning.py`. Voir `docs/DECISIONS.md` 2026-11-21.
- **2026-12-07** — **Schémas d'outils de l'atelier nettoyés (`plugins/request_feature.py`,
  `plugins/build_skill.py`, `plugins/approve_skill.py`)** : leurs descriptions
  citaient encore « mettre un minuteur », « contrôler la maison » et « jouer de
  la musique » comme exemples de capacités manquantes/en attente (reliquat
  d'avant les plugins maison), ce qui détournait parfois `mettre_un_minuteur`
  vers `request_feature` (trouvé pendant le banc `Qwen4-35B-A3B`). Remplacés par
  des capacités réellement absentes (`liste de courses`, `e-mail`, `agenda`,
  `note`) + garde explicite de ne jamais appeler `request_feature` quand un
  outil existant couvre la demande. Vérifié sur `qwen3.6` : **9/9** outils/pièges
  maison FR et **10/10** outils/pièges mode anglais apprenant (rechargé à chaud
  sans restart du bot via `load_plugins()`). Voir `docs/DECISIONS.md` 2026-12-07.

- **2026-12-15** — **Bascule LLM de production : Ollama (`qwen3.6`) → `oMLX 0.8.6rc2` (`Qwen4-35B-A3B-oQ4e-mtp` + Lightning MTP + `Multilingual-Fix-LoRA-MLX`)** :
  nouveau LaunchAgent `com.merlin.omlx` (`ops/launchd/com.merlin.omlx.plist`,
  `127.0.0.1:8000`, `--headless`, cache RAM 4 Go + SSD paginé `~/.omlx/cache`,
  `is_pinned: true` + `qwen4_ple_ssd_offload: true` dans `~/.omlx/model_settings.json`
  → **~21,4–21,9 Go** RAM résidente vs 23 Go `qwen3.6`). Lève les deux blocages
  du 07/12 : **0/69 fuites Hanzi**, **0 fuite thinking**, **18/18 strict** outils FR
  (**0,363 s** TTFT outil vs 0,68 s), prefill 10 k à froid **0,742 s** (vs 1,29 s),
  **121–127 tok/s** décodage. `bot.py` (`LLM_BASE_URL` `:8000/v1`, `_preload_llm`
  compatible oMLX + rollback Ollama) et `ops/check-ai-stack.sh` (`oMLX :8000` +
  `/api/status` + auto-rechargement) migrés ; monitor **5/5 ok**, 3 sondes RTVI
  bout-en-bout FR+EN passées (`PROBE OK`). `qwen3.6` déchargé d'Ollama (gardé
  sur disque en rollback instantané) ; poids inutilisés supprimés (`qwen4` Ollama
  ~37 Go + `Dflash2` 0,8 Go). Voir `docs/DECISIONS.md` 2026-12-15.
  **Mise à jour 25/12 — le rollback Ollama n'est plus instantané** : `qwen3.6`
  n'est plus sur disque, Ollama.app est vidée puis désinstallée (voir
  `docs/DECISIONS.md` 2026-12-25 « Ollama retiré »).

- **2026-12-15** — **STT Parakeet v3 MLX + latence prise de tour (`voice_guard.py`,
  `lang_profile.py`, `bot.py`)** : suite au banc sur les 64 clips réels
  (`data/speaker-eval/` FR+EN — Parakeet v3 **36–40 ms** vs Whisper 95–98 ms,
  −11 à −32 % d'erreurs WER sur les 3 jeux, 10/10 « Olympia », 0/7 hallucination
  sur silences/bruits, −1,9 % contention avec `oMLX` ; Kyutai 1B écarté),
  intégration de `GuardedParakeetSTT` (`MERLIN_STT_ENGINE=parakeet|whisper`,
  préchargé/partagé au démarrage en 1,7 s via `preload_stt()`). En parallèle,
  suppression des **200 ms** d'attente morte dans `TurnAnalyzerUserTurnStopStrategy`
  (`ttfs_p99_latency=0.15` / `0.20` sur Whisper) et abaissement de `vad_stop_secs`
  (`0,8 → 0,5 s` FR via `MERLIN_VAD_STOP_SECS`, `1,0 → 0,7 s` EN via
  `MERLIN_VAD_STOP_SECS_EN`). Tests offline OK, bot relancé (`connections: 0`),
  monitor 5/5 ok, sondes audio WebRTC FR+EN validées (`VAD stop → STT + TitaNet
  + VoiceGate` en ~101 ms à chaud). Voir `docs/DECISIONS.md` 2026-12-15.

- **2026-12-21** — **Cerveau familial indépendant + pont OpenClaw (`~/Developer/ai/family-brain`, `plugins/_brain_common.py`, `family_lists`, `brain_search`, `brain_remember`, `ask_openclaw`)** :
  création d'un coffre Markdown/Git indépendant d'OpenClaw (`shared/` foyer,
  `members/<prenom>/` privé, `system/` méta/auto-amélioration) et d'une lib
  Python zéro-dépendance (`mcp/family_brain.py` FTS5 + verrouillage `flock` +
  ACL par acteur, et serveur MCP stdio `mcp/server.py`). Côté OpenClaw
  (`~/.openclaw/openclaw.json`) : MCP `family-brain` (`--actor fred`),
  `agents.entries.main.memory.search.extraPaths` evergreen sur `shared/` +
  `members/fred/` + `system/`, `skill-workshop` en mode `propose`, endpoint
  loopback `/v1/chat/completions` activé, et deux crons (`02:30` sync
  `transcripts.db` + minage friction `mcp/sync_voice.py` avant Dreaming 03h00 ;
  dimanche `18:00` bilan hebdo d'auto-amélioration). Côté Merlin Voice :
  `bot.py` injecte `system/household_brief.md` au démarrage de session (préfixe
  statique pour le cache `oMLX`) et propage le locuteur vérifié (`llm.merlin_speaker`)
  aux plugins ; nouveaux plugins `family_lists`, `brain_search`, `brain_remember`,
  `ask_openclaw` (escalade Fred-only par défaut via `MERLIN_OPENCLAW_AGENT_MAP`,
  débloque Calendar/Gmail/Notion/Drive via Upsy) ; exemples obsolètes nettoyés
  dans `request_feature`/`build_skill`/`approve_skill` + miroir vers `system/backlog.md`.
  Tests : `tools/test_brain_plugins.py` (5/5), `family-brain/mcp/test_family_brain.py`
  (5/5), `family-brain/mcp/test_sync_voice.py` (1/1). Voir `docs/DECISIONS.md` 2026-12-21.
- **2026-12-23** — **`oMLX 0.8.6rc2` → `0.8.8` (stable)** : DMG vérifié (sha256 + signature + notarisation),
  29 s d'indisponibilité, ancienne app gardée dans `~/.omlx/rollback/`. Banc avant/après dans la même
  session (14 outils) : TTFT court 0,096 → 0,068 s, TTFT outil 0,376 → 0,339 s, prefill froid et
  décodage dans le bruit, 0 fuite thinking, 0/49 Hanzi, monitor 5/5, sondes RTVI OK. `0.8.9` (sortie
  le jour même) volontairement non prise. Un appel d'outil emballé sur ~300 à surveiller. Voir
  `docs/DECISIONS.md` 2026-12-23.
- **2026-12-23** — **Mistral 5 Nano (`NemoChonk-Nano-95B-A7B-Preview`) analysé et écarté du chemin chaud**
  (thinking sans « off », 4 bits hors des 64 Go ; rien de mesuré ni téléchargé). Conditions de
  réouverture dans `docs/DECISIONS.md` 2026-12-23.
- **2026-12-24** — **Prononciation et rythme du TTS Kokoro (`tts_tuning.py`, `tts_text.py`,
  `tts_lexicon.json`)** — retour de Fred : « bute sur certains mots, pas assez naturel ».
  Quatre causes mesurées, quatre correctifs : (1) les marqueurs `(en)…(fr)` d'espeak-ng autour
  des mots anglais étaient **prononcés** par Kokoro (47 phrases sur 1 050 de `transcripts.db` ;
  « …ton iPad avec Spotify ou Google. » : 4,76 s → 2,90 s) → `phonemize()` maison avec
  `language_switch="remove-flags"` ; (2) noms de la maison mal lus (Sonos → « sono », Gaby à
  l'anglaise) → lexique de ré-écritures `tts_lexicon.json`, relu à chaud ; (3) conventions
  écrites lues à la lettre (« 14h50 » → « quatorze ache cinquante », `km/h`, `%`, `°C`, `3,5`,
  `€`, émojis lus à voix haute) → `tts_text.prepare_for_speech`, appliqué juste avant la
  phonémisation (le texte du pipeline, des transcripts et du filtre d'écho ne change pas) ;
  (4) phrases collées (~150 ms d'écart après `trim`) → `MERLIN_TTS_SENTENCE_PAUSE_MS=150` de
  silence après un morceau qui finit une phrase. Nouveau bouton `MERLIN_TTS_SPEED` (défaut 1,0
  inchangé). Tests : `tools/test_tts_tuning.py`. **En production depuis le redémarrage du 24/12 à
  19:40 ; rien n'a encore été jugé à l'oreille.** Voir
  `docs/DECISIONS.md` 2026-12-24.
- **2026-12-24** — **Durcissement confidentialité chat clavier (`bot.py`)** :
  `MERLIN_DASHBOARD_SPEAKER` passe du défaut `"fred"` à **`"family"`** (échec
  sûr). Un membre du foyer qui tape dans l'app ou le dashboard sans activateur
  vocal n'hérite plus de l'identité `fred` ni de l'accès `ask_openclaw` /
  `members/fred/`. Testé dans `tools/test_brain_plugins.py` (5/5) +
  `tools/test_voice_guard.py`. **Actif depuis le redémarrage du 24/12 à 19:40.**
  Voir `docs/DECISIONS.md` 2026-12-24.
- **2026-12-24** — **File de l'atelier : trois trous bouchés (`plugins/build_skill.py`,
  `plugins/request_feature.py`, `skill_admin.py`, `dashboard_api.py`, `workshop.py`, et
  `family-brain/mcp/family_brain.py`)** — constat du 23/12 : « Vas-y » après la demande de l'heure
  a construit la vieille demande Sonos du 26/09 ; l'outil de l'heure, une fois activé, restait
  « en attente » dans le backlog du cerveau familial ; le candidat Sonos écarté restait dans
  `candidates/`. (1) **La voix construit la demande dont on parle** : `request_feature` laisse
  l'id de la demande sur le service LLM, `build_skill` lance `workshop.py <ts>` ; deux demandes
  différentes en attente et rien pour trancher → rien n'est lancé, Olympia demande laquelle.
  (2) **Activer ou écarter ferme la ligne du backlog** (`FamilyBrain.close_improvement`, passée
  sous « Terminées », « fait le » ou « écartée le ») ; l'activation est notée sur la demande
  (`approved_ts`, statut `built` inchangé : rien à changer dans le dashboard ni dans l'app).
  (3) **Écarter un candidat construit supprime ses deux fichiers** de `candidates/` et commite
  la suppression (le code reste dans l'historique git). En passant : `workshop.py` ne réécrit
  plus toute la file à la fin d'une construction (il écrasait une activation ou un rejet faits
  pendant qu'il tournait). Tests : `tools/test_workshop_queue.py` (nouveau, 6 cas),
  `tools/test_dashboard_api.py`, `family-brain/mcp/test_family_brain.py`. Rattrapage à la main :
  ligne « Donner l'heure » fermée, fichiers du candidat Sonos supprimés (non commités).
  **En production depuis le redémarrage du 24/12 à 19:40** (accord de Fred, une session ouverte
  est tombée et l'app s'est reconnectée seule). Aucun tour vocal réel, et le changement d'une
  phrase dans le schéma de `build_skill` n'a pas été mesuré sur le modèle. Même jour :
  l'activation réécrit correctement le chemin du plugin dans le test déplacé
  (`skill_admin.retarget_test`) ; deux tests activés cassés pour cette raison réparés
  (`test_voir_la_meteo_d.py` depuis le 13/08, `test_donner_heure_date_actuelle.py` depuis le
  23/12) — actif depuis le second redémarrage du 24/12 à 19:53. Voir `docs/DECISIONS.md`
  2026-12-24.
- **2026-12-26** — **Atelier : annonce « outil prêt », vérification sur le vrai service, liste de
  modèles (`bot.py`, `skill_admin.py`, `workshop.py`)** — constat du jour : l'outil Sonos demandé
  à 15:44 a bien été construit en 46 s, mais (1) Olympia ne l'a jamais annoncé : la note était
  consommée par la première session ouverte, même muette — elle n'est maintenant notée qu'après
  une réponse d'Olympia ; (2) le candidat oubliait 2 playlists sur 60 parce que l'agent ne lance
  rien contre le vrai service — `build_prompt` lui demande désormais une vérification en lecture
  seule (banc : 60/60 avec, 58/60 sans, Sonnet comme Opus) ; candidat du jour corrigé à la main,
  toujours en attente d'accord ; (3) `gemini-4-argon` et `gemini-3.8-flash` ont quitté le
  catalogue agy → `AGY_MODEL` = `claude-sonnet-5-5-high,claude-opus-5-5-high,gemini-4-neon-high`.
  En passant : `data/workshop.log` n'a plus chaque ligne en double. **Outil Sonos activé et bot
  redémarré le 26/12 à 16:34** (accord de Fred, les deux apps reconnectées seules) : au clavier,
  Olympia liste les playlists, dit qu'il y en a 60 et cherche par nom. Rien essayé à la voix ;
  le correctif de l'annonce servira à la prochaine construction. Voir `docs/DECISIONS.md`
  2026-12-26.
- **2026-12-26** — **App Olympia : pilotage à distance des builds Debug, sans recopie d'écran
  (`ios/App/DebugRemote.swift`, `tools/olympia_remote.py`)** — Device MCP coupe le micro de
  l'iPad tant qu'il recopie l'écran, et Fred garde l'iPad en Wi-Fi (le « Camera Mode » de
  Device MCP est en USB seulement). Lancée avec `OLYMPIA_TEST_REMOTE=1`, l'app répond sur le
  port 7861 au token du serveur : état, image qu'elle prend d'elle-même, niveaux micro / voix
  (`micSilent`), conversation, et les gestes (boule, texte, feuilles, réglages, aperçus).
  Aucun changement serveur. Vérifié sur l'iPad mini en Wi-Fi, recopie arrêtée : micro vivant,
  tour écrit silencieux, images. **Limites** : pas de vrai toucher ; ce que Metal dessine
  (verre fluide, bulle) manque à l'image. **Contre-épreuve** : recopie en marche, micro à zéro
  exact ; recopie arrêtée, la session **reste sourde** jusqu'à sa réouverture. **L'app rouvre
  donc sa session seule quand une recopie s'arrête et que le micro est muet** (tous les builds,
  iPhone et iPad ; un cycle vérifié sur l'iPad mini). Voir `ios/README.md` et
  `docs/DECISIONS.md` 2026-12-26.
- **2026-12-27** — **Surveillance OAuth `gog` dans `ops/check-ai-stack.sh`** :
  `com.merlin.monitor` vérifie désormais `gog auth list --check --json --no-input`
  (cache 60 min si ok, 15 min si KO, dans `/tmp/merlin-gog.state`) et alerte sur
  token invalide ou âge ≥ `MERLIN_GOG_MAX_AGE_HOURS` (défaut `144` h = 6 j, soit
  ~24 h avant l'expiration 7 j du mode Testing GCP ; `0` pour désactiver l'âge).
  Voir `docs/DECISIONS.md` 2026-12-27.

## À faire (par ordre de valeur estimée)

1. ~~Top-up du profil de Fred en conditions cuisine + musique~~ **fait 21/08
   puis INVERSÉ le 22/08 — fausse bonne idée** : les embeddings musique ont
   rendu le profil poreux (famille acceptée comme fred à 0.61–0.86 toute la
   matinée, emballement de l'adaptation, inscription de Camille volée).
   Profil de Fred réinitialisé + ré-inscrit AU CALME ; gardes d'adaptation
   ajoutées (marge inter-profils, gel pendant inscription, journalisation).
   Verdict : faux rejets en musique = tour perdu assumé ou micro dédié
   (item 13) — plus jamais de top-up en bruit. `docs/DECISIONS.md`
   2026-08-22. (Le bug top-up-au-cap corrigé le 21/08 reste valable.)
2. ~~Changer de modèle d'embedding locuteur~~ **fait 24/08** :
   **CAM++ → TitaNet-L**, tranché sur le banc (`tools/bench_speaker.py`,
   44 énoncés réels : EER 31.8 % → 6.8 %, cross max 0.37 vs self p10 0.54,
   26 ms/énoncé). Seuils recalibrés sur les mesures (0.45 / marges 0.15-0.20 /
   SHORT_WAKE 0.40 — calé au-dessus du cross mesuré, leçon documentée),
   profils reconstruits depuis le jeu d'éval, vérifié bout-en-bout sur audio
   réel (passage de micro fred↔camille sans confusion). Reste : enregistrer
   le FILS (`tools/eval_capture.py start <nom>`, en vacances au 24/08 —
   à son retour) et re-passer le banc ;
   AS-norm seulement si les seuils dérivent à l'usage. `docs/DECISIONS.md`
   2026-08-24.
3. **Inscrire la famille** (action utilisateur) : `tools/voice_profile.py
   enroll <nom>`, puis la personne suit le script imprimé, seule avec
   Merlin. Vérifier le passage de micro (« Merlin, et pour moi… » en
   phrase complète).
4. **Plugin `demande_a_claude` (escalade cloud opt-in)** : outil appelé sur
   demande explicite (« demande à Claude », « réfléchis vraiment ») → modèle
   cloud en streaming, réponse parlée phrase par phrase derrière une
   phrase-pont. Backend en env `MERLIN_ESCALATE_*` (Claude Opus 5 ou Gemini
   3.1 Pro, à A/B sur usage réel). Seuls les tours escaladés quittent la
   machine ; inactif hors activateur Fred / en mode famille. Voir
   `docs/DECISIONS.md` 2026-08-21 (« Merlin plus puissant »).
5. **Exploiter transcripts.db comme jeu de test** : après ~1 semaine d'usage,
   rejouer les lignes `[filtré: …]` et les vraies transcriptions pour ajuster
   les seuils sur données réelles, enrichir `data/stt_vocab.txt` avec les mots
   mal reconnus, et comparer des variantes Whisper (fine-tunes français).
6. **`voice_profile.py prune`** : retirer les embeddings aberrants d'un profil
   (celui à consistance min ~0.47 chez Fred est un candidat).
7. **Inscription par commande vocale** : « Merlin, apprends la voix de Camille »
   → appelle un plugin qui ouvre l'inscription (aujourd'hui : CLI seulement).
8. **Gating de Whisper hors attention** (privacy + compute) : ne transcrire que
   si l'attention est ouverte ou si le moteur d'éveil vient de tirer. À peser :
   on perdrait la collecte de données STT hors attention. (Tension notée avec
   un éventuel Kyutai STT always-on — voir `docs/DECISIONS.md` 2026-08-21.)
9. **Dashboard riche v2 (mi-terme)** : le dashboard vanilla du 17/08 reste le
   client du quotidien ; une app plus ambitieuse (React ou autre, avec build)
   vivra **à côté** (ex. montée sur `/app`), en réutilisant le même contrat :
   token Bearer, REST `/api/workshop*`, messages RTVI du data channel (dont
   `server-message`/`gate-decision`). Idées : historique `transcripts.db`,
   stats du gate par locuteur, replay des tours filtrés, gestion des profils.
10. **Approbation par réponse Telegram** (entrant) : seulement si l'usage des
   notifications sortantes le justifie. Le bot Telegram existe côté sortant
   depuis le 21/08 (`notify.py`) — il manque le long-polling `getUpdates`,
   l'allowlist chat_id et le slug explicite dans la réponse (jamais un
   « oui » nu). L'option chat.db iMessage (Full Disk Access, schéma fragile)
   est abandonnée. Voir `docs/DECISIONS.md` 2026-08-16 et 2026-08-21.
11. **Entraîner un vrai modèle d'éveil** (openWakeWord custom « Merlin » sur
   données synthétiques françaises) si le zipformer montre des faiblesses en
   conditions bruyantes.
12. **Sonos multiroom** : plan complet en 4 phases dans **`docs/SONOS.md`**
   (architecture arrêtée le 18/08, voir `docs/DECISIONS.md`). Résumé : HA
   Yellow = plan de contrôle (REST), lecture toujours native Sonos (liens de
   partage), résolveurs minces (Music.app AppleScript pour Apple Music perso,
   iTunes Search pour le catalogue, alias/Web API Spotify, index NAS Sonos),
   Music.app→AirPlay 2 seulement pour les playlists perso. La phase 1 crée le
   client HA réutilisable par l'outil `home_assistant` (lumières/volets, item
   de la revue du 13/08).
13. **« Mode débat » speech-to-speech (lead parqué)** : session opt-in sur un
    modèle audio-natif cloud (GPT-Realtime-2 ou Gemini Live — pipecat 1.3.0
    embarque les deux services) en pipeline parallèle : le gate local ouvre
    la session, « Merlin stop » (canal brut, local) la tue. Écarté comme
    boucle principale (audio continu vers le cloud = rupture voice_guard).
    Exige sa propre décision privacy dans `docs/DECISIONS.md` avant tout
    code. Voir `docs/DECISIONS.md` 2026-08-21.
    **Candidat LOCAL (lead parqué le 13/11)** : LFM3-Audio-2B (Liquid AI,
    GGUF llama.cpp) avec son codec LiquidCodec (~74 M, 12,5 Hz, causal) —
    lèverait l'objection privacy du cloud pour ce mode seulement. Reste
    parqué : ne remplace PAS la boucle principale (voice_guard est calibré
    sur les transcriptions Whisper ; 2e modèle 2B résident à côté du qwen
    épinglé = scénario des 24 s du 19/08 ; pas de MLX ; outils/français
    non mesurés). Le codec seul n'apporte rien à Whisper→qwen→Kokoro.
    Voir `docs/DECISIONS.md` 2026-11-13.
14. **Micro dédié cuisine (lead PROMU le 22/08)** : la voie « diversité de
    profil en bruit » est morte (item 1, incident du 22/08) — le micro
    dédié est désormais LE levier restant contre les faux rejets en
    musique. Un micro FIXE aide doublement (SNR loin
    champ + canal acoustique constant → profil stable), mais aucun AEC ne
    soustraira la musique Sonos (source externe, pas de signal de
    référence) et le plafond « parole simultanée » demeure. Candidat déjà
    possédé : le **HA Voice Preview Edition** (`home_assistant_voice_098c6a`
    dans HA, débranché à ce jour — front-end XMOS loin champ). Intégration
    non triviale : aujourd'hui il parlerait à l'Assist de HA (servi par les
    `com.wyoming.*`) en CONTOURNANT Merlin — il faudrait un ingest audio
    Wyoming/satellite dans bot.py pour que voice_guard garde l'audio brut.
    Nouveau micro = nouveau canal → top-up du profil sur ce micro requis.

15. **Client natif iOS/iPadOS — ROUVERT le 23/12 à la demande de Fred, v0
    construite (`ios/`, app « Olympia »), tour vocal réel validé par Fred
    sur appareil le 23/12.** Même protocole que le dashboard (SmallWebRTC + RTVI),
    serveur inchangé. Boule reprise de l'Atlas Studio de Toké. Fait : cœur
    testé (`swift test`, 25 tests), session réelle au simulateur sans audio
    (certificat approuvé, token, offre/réponse, ICE, `client-ready`, chat
    écrit silencieux → réponse au fil), reconnexion automatique, build signé
    et installé sur les deux iPad. Sur iPad mini réel (23/12) : voix jouée,
    session tenue en arrière-plan et écran verrouillé, micro
    muet pendant l'essai automatisé (état de l'iPad), puis tour vocal réel
    réussi par Fred. **Reste à regarder à l'usage** : (a) scores locuteur et
    annulation d'écho sur ce canal ;
    (b) tenue en arrière-plan sur une longue durée (testé 55 s) ;
    (c) **nouveau canal acoustique** → vérifier les scores locuteur et, si
    besoin, top-up des profils sur ce canal (règle de l'item 14) ; (d) fait le 23/12 : toucher la
    boule coupe la voix côté serveur (`client-message` `interrupt` dans
    `bot.py`), vérifié sur l'iPad mini en session audio réelle ;
    (f) fait le 23/12 : l'atelier dans l'app (étoile sur la boule, pastille,
    feuille avec Construire / Activer / Écarter ; nouveau
    `POST /api/workshop/build`), vue en vrai par Fred le 23/12 ;
    (g) fait le 23/12 : connexion à l'ouverture de l'app (réglage, activé
    par défaut) ; (h) fait le 25/12 : nouvelle boule (sphère de rubans de
    lumière, ruban doré pour l'atelier à la place de l'étoile), 60 images/s
    mesurées sur l'iPad mini ; six boules au choix dans les Réglages
    (« Boule ») pour comparer : rubans, verre fluide, sphère de points,
    maillage d'ondes, bulle irisée (ajoutée le 25/12, iPad et Mac), et
    l'ancienne nuée de points, toutes à 60 images/s sur l'iPad mini ; **reste à voir par Fred** : laquelle garder,
    lisibilité des états sans le vert / bleu / rouge, taille, boule en
    vraie conversation (`docs/DECISIONS.md` 2026-12-25) ; (i) fait le
    25/12 : **app Mac** (cible `OlympiaMac`, mêmes écrans et mêmes boules,
    menus Boule et Aperçu), construite et regardée par images de sa
    fenêtre ; fait le 25/12 : sur Mac, **boule flottante** au-dessus du
    bureau (panneau sans bord, bulle au-dessus, point d'état dans la
    barre des menus), quatre cadres au choix dans les Réglages (« Boule
    flottante » : anneau de métal, verre dépoli, anneau d'état, sans
    disque), taille 50 à 300 %, l'ancienne fenêtre gardée ; regardée par
    images seulement ; **reste à voir par Fred** : la boule à l'écran
    (clic, glisser, menu du point, verre dépoli sur un vrai bureau), le
    cadre à garder ; fait le 25/12 aussi : **raccourci global** (⌃⌥ Espace
    par défaut, liste courte dans les Réglages, fait comme un clic sur la
    boule) et **panneaux flottants** Conversation et Atelier à côté de la
    boule (menu du point) ; enregistrement du raccourci et images des
    panneaux vérifiés, **appui sur la touche, saisie, glisser, boutons
    de l'atelier dans le panneau : à essayer par Fred** ; fait le 25/12 :
    **écrire à la boule** (un champ sort de la boule, la réponse dans la
    bulle ; Entrée envoie, Stop l'arrête, Échap ferme ; depuis le 26/12
    un clic sur une réponse dans la bulle, courte ou longue, ouvre le
    panneau Conversation, et un clic sur la ligne de l'atelier ouvre
    le panneau Atelier, redessiné le même jour : cartes, texte plus
    lisible, bouton « Activer » enfin visible, et il s'écarte du champ
    quand les deux sont ouverts ; une croix sur le coin haut droit d'une
    réponse la ferme, visible quand le pointeur est près de la bulle ; clics réels à essayer par Fred ; fait
    le 26/12 : **une seule identité par Mac**, `fred` en dur en attendant
    de s'identifier dans l'app : l'offre porte `identity`, le serveur
    ouvre une session d'une seule personne (écrit attribué à elle, voix
    des autres membres écartée, `GateCore(only=…)`) ; en service le
    26/12 à 21:33 (bot redémarré, app rouverte, session `identity=fred`
    au journal, nom inconnu refusé en 404), **aucun tour à la voix depuis
    le Mac, reste à faire : l'authentification**) et
    réglage
    **« Texte seul »**, coupé par défaut, qui ouvre la session sans
    micro ; vu par images et par trois vraies sessions texte avec le
    bot (micro resté fermé), **rien à la main : pointeur, raccourci,
    menu, réglage à essayer par Fred** ; **reste
    à faire** : une vraie session **à la voix** depuis le Mac (micro,
    réseau local, écho), jamais tentée ; fait le 25/12 : **icône** de
    l'app pour l'iPad et le Mac (la sphère de rubans en parole, rendue
    par le code de la boule : `ios/tools/icon/render.sh`), dans les deux
    builds, installée sur l'iPad mini (vue dans son Dock) ; fait le 25/12 : sur Mac,
    l'**icône de la barre des menus** est la boule en petit (anneaux
    de lumière aux couleurs de l'état), l'ancien point de couleur gardé
    au choix dans les Réglages ; vue sur planche seulement, **à voir
    par Fred dans la vraie barre des menus** ; (e) signature : profil
    gratuit = build à réinstaller tous les 7 jours. Voir `ios/README.md` et
    `docs/DECISIONS.md` 2026-12-23. Analyse d'origine du 06/09, toujours
    valable sur les plafonds : gains réels mais
    étroits — capture micro écran verrouillé/app en fond garantie (mode audio
    background + AVAudioSession voice-chat), maîtrise de la session audio
    (route haut-parleur/Bluetooth, AGC off, AEC matériel), PCM brut 16 kHz
    au lieu d'Opus traité par Safari, reconnexion/kiosque/pinning du cert.
    Ne touche AUCUN plafond du roadmap (faux rejets en musique, parole
    simultanée, latence LLM — tout est côté Mac) ; l'AEC n'annule que le
    TTS du téléphone, pas le Sonos. Coûts : Swift + pile WebRTC (SDK iOS
    Pipecat à vérifier contre SmallWebRTC), signature (7 jours sans compte
    payant), second code à maintenir, et **nouveau canal acoustique** →
    top-up des profils + re-mesure des seuils. À faire d'abord et à moindre
    coût : tester ce que fait Safari à l'écran verrouillé en session, ajouter
    l'auto-reconnexion au client web (aujourd'hui ICE `disconnected` →
    `disconnect()` sans retry). Rouvrir seulement si « iPad posé, écran
    éteint » devient le mode d'usage principal. Voir `docs/DECISIONS.md`
    2026-09-06.

16. **Juge textuel « est-ce adressé à Olympia ? » (Kev, lead PARQUÉ le
    21/10)** : seul trou textuel du gate = parole latérale de l'activateur
    dans la fenêtre de suivi. Kev-4B (modèle de décision, MLX, 66 ms/tour,
    3,6 Go, +12 ms sous génération qwen) sépare bien le bavardage ambiant
    (AUC 0,94) mais fait tomber les commandes musique françaises
    (« Joue … » 0,32–0,47) avec la parole latérale ; un veto sûr à p < 0,30
    ne rapporte que ~10 tours réels sur 390. Reprendre seulement après
    l'item 5 (étiqueter ~400 tours) + fine-tune (décision privacy Modal à
    prendre avant) ; banc : `tools/bench_kev_addressed.py`. Voir
    `docs/DECISIONS.md` 2026-10-21.

## À faire — reliquat de la revue du 13/08 (« The Merlin Review »)

Vérifié le 14/08 : ces points de la revue sont toujours ouverts.

### Ops

- ~~Épingler les dépendances~~ **fait 15/08** (versions du venv, procédure de
  montée de version en commentaire du fichier).
- ~~Cold start Ollama~~ **fait 15/08** (`_preload_llm()` dans bot.py,
  `keep_alive:-1` via l'endpoint natif au démarrage).
- ~~Contexte 262 K~~ **fait 15/08** : tag `-ctx32k` (num_ctx 32768), −5 Go,
  TTFT identique (`tools/bench_longctx.py`).
- ~~Contexte de session non borné~~ **fait 15/08** : `HistoryTrimmer` coupe à
  système + `MERLIN_MAX_HISTORY_MSGS` (40) sans orphaner de résultat d'outil.
- ~~Endpoint ouvert~~ **fait 17/08** : token partagé Bearer sur `/api/offer`
  et `/api/workshop*` (`dashboard_api.py`, `data/auth-token`). Tailscale
  reste possible par-dessus pour l'accès hors LAN.
- **Vrai certificat** (Tailscale serve / mkcert) pour tuer l'avertissement
  du téléphone.
- ~~LaunchAgents périmés~~ **fait 18/08** : warmup supprimé, monitor réécrit,
  `com.merlin.bot` (KeepAlive) pour la survie au reboot — voir `ops/README.md`.
  ~~Sort de `com.wyoming.*`~~ **tranché 19/08 : CONSERVER** — le Yellow a
  des entités Wyoming actives (`stt.faster_whisper`, `stt.mlx_whisper`,
  `tts.piper`, `tts.piper_2` via `integration_entities('wyoming')`), ces
  LaunchAgents servent l'assist vocal de HA.
- **Issues Pipecat upstream** à déposer (keep-alive coupe l'audio ; pacing en
  rafale — reproduisibles avec `tools/probe_barge_in.py` ; RTVI `send-text` :
  le restore de skip_tts tombe entre les deux runs LLM d'un tour à outil,
  la réponse « silencieuse » est parlée — voir `docs/DECISIONS.md` 17/08).

### Fonctionnalités

- **Mode anglais — validation avant usage familial** (implémenté le 06/09,
  voir « Fait ») : (1) ~~capture d'éval anglaise~~ **faite pour Fred le
  06/09** (`eval_capture.py start <nom> en` + `eval_speaker_lang.py`) :
  −0,11 de médiane, 16/20 acceptés, rejets = ordres courts ; simulation →
  **top-up de 8 énoncés anglais** rétablit 12/12 sans toucher au français
  (`docs/DECISIONS.md`). Reste : appliquer le top-up (`voice_profile.py
  enroll fred`, dashboard EN), puis même capture + simulation pour
  Camille ; (2) `tools/probe_tool_call.py` en anglais
  d'apprenant contre les vrais schémas (le probe minimal a donné 2/9 « I will
  set a timer » sans appel d'outil) ; (3) une session réelle
  `MERLIN_WAKE_DEBUG=1` en anglais (prononciation du nom par la famille,
  hésitations vs `stop_secs` 1,0) ; (4) à l'oreille : `MERLIN_TTS_SPEED_EN`
  0,9 et voix `bf_emma` (britannique) vs `af_heart`.

### Bancs d'essai (données avant conviction — utiliser transcripts.db)

- **Latence en conversation chargée (constat du 19/08)** : une génération
  LLM de 24 s pendant un brouhaha continu (STT/éveil/embeddings sur le
  même GPU que qwen, + interruption d'agrégation juste avant), et ~35 s
  sur le premier tour après un restart du bot (vu 2×). ~~Instrumenter le
  TTFT par tour (métriques pipecat) avant tout tuning.~~ **Instrumentation
  faite le 28/10** (table `latency`, `tools/latency_report.py`) ; reste à
  lire une semaine d'usage réel avant de toucher à quoi que ce soit.

- **LLM, étape 0 — FAIT 14/08, verdict : rester sur q4_K_M.** nvfp4/MLX
  mesuré : TTFT médian 0,09 s vs 0,33 s mais régression tool-call (9/15 vs
  14/15 à temp 0,2, un refus déterministe). Détails dans `docs/DECISIONS.md`.
  Re-tester à la prochaine release Ollama ; variante `-mtp` jamais essayée.
- ~~Fixer `temperature` ≈ 0,2 dans bot.py~~ **fait 15/08** (`LLM_TEMPERATURE`,
  défaut 0,2). Reste : vérifier à l'oreille que le ton ne devient pas
  monotone ; sinon monter à 0,3–0,4.
- ~~LLM, A/B~~ **clos 15/08 : qwen3.6:35b-a3b confirmé titulaire** après
  deux vagues de bench (7 challengers) et un A/B en production perdu par
  mistral-small3.2 sur la latence à contexte long (prefill dense). Tout est
  dans `docs/DECISIONS.md`, y compris la leçon de protocole (bench vocal =
  inclure un tour à ~10 k chars de contexte). Restent sur disque avec un
  rôle : nemotron (candidat worker delegate), muse-glimmer nvfp4-dflash
  (piste caméra), qwen3.6-nvfp4 (retest prochaine release Ollama). À
  surveiller : un MoE de la génération qwen3.8.
- ~~Challenger LFM2.5-24B-A2B~~ **éliminé 21/10** : thinking non
  désactivable (ni `reasoning_effort`, ni `think:false`), 0,8 s médian et
  jusqu'à 2,2 s en contexte long contre 0,2 à 0,3 s pour qwen, plus un
  « c'est fait » sans appel d'outil. Voir `docs/DECISIONS.md` 2026-10-21.
- ~~Challenger Inkling 2 Mini (`inkling-2-mini`)~~ **éliminé 21/11** du chemin
  chaud : `reasoning_effort:"none"` fonctionne (0 chunk de pensée) et score
  outils **18/18** en français, mais TTFC médian 1,81 s court / 2,26 s
  long (7,20 s au 1er prefill long, jusqu'à 4,51 s en outil) contre
  0,58 s / 0,04 s (1,41 s froid) pour qwen, et **33 Go** résidents en
  runner MLX (évince qwen). Poids gardés provisoirement sur disque comme
  piste caméra/vision ou `delegate()`. Voir `docs/DECISIONS.md` 2026-11-21.
- ~~Modèle Apple on-device (AFM 3 Core Advanced, CLI `fm`)~~ **écarté
  26/10** (analyse de l'article airealist.ai, rien de mesuré : `sudo fm
  license` accepté, mais modèle inéligible sur ce Mac : langue système
  en-US ≠ Siri fr-FR, Fred ne change rien) : pas de tool-call
  documenté, TTFT 0,47–1,6 s, pas de pinning de version, plus
  d'adaptateurs → ni LLM principal ni juge pour l'item 16 ; seul atout :
  tourne sur l'ANE, GPU libre. Voir `docs/DECISIONS.md` 2026-10-26.
- ~~Challenger Ternary Bonsai 2.5 27B (PrismML, ternaire de Qwen3.8 27B)~~
  **écarté 25/11** : outils 18/18 comme qwen, TTFT 0,14–0,18 s avec cache
  de préfixe, mais 50 tok/s contre 122, prefill à froid ~800 tok/s (9,7 s
  pour 6,8 k tokens contre 1,5 s), 12–13 Go en service, pas d'Ollama et un
  loader MLX maison. Bench rejouable : `tools/bench_llm/` (protocole 18 cas
  reconstruit). Voir `docs/DECISIONS.md` 2026-11-25.
- ~~Challenger Qwen4-35B-A3B (`qwen4:35b-a3b-q4_K_M-ctx32k` Ollama +
  `litert-community/Qwen4-35B-A3B` via `litert-lm serve`)~~ **mesuré 07/12,
  `qwen3.6` conservé sur le chemin chaud** : `reasoning_effort:"none"` honoré
  des deux côtés (0 chunk), outils FR 18/18, et sous Ollama empreinte GPU
  inférieure à `qwen3.6` (**21–22 Go** vs 23 Go grâce au `mmap` de la table
  Engram 20,5 B) avec le même TTFT court à chaud (**0,025 s** vs 0,023 s) ;
  mais décodage plus lent (**81 tok/s** Ollama / **96 tok/s** LiteRT-LM vs
  **141 tok/s** `qwen3.6`), prefill 10 k à froid presque 2× plus lent
  (**2,40–2,46 s** / **2,17 s** vs **1,29 s**), +140 ms sur les appels
  d'outils, et fuite de sinogrammes en français (« *trois cent九十-un* »)
  gênante pour Kokoro. `litert-lm serve` écarté comme runtime (`HTTPServer`
  mono-thread sans cache de préfixe inter-sessions → **0,95 s** au tour 1 /
  après `HistoryTrimmer`, pas de MTP dans le `.litertlm`). Gardé en réserve
  pour une éventuelle piste vision/caméra ; poids laissés sur disque au choix
  de Fred. **Bug collatéral corrigé dans la foulée** : exemples obsolètes
  (« mettre un minuteur », « contrôler la maison », « jouer de la musique »)
  retirés des schémas `request_feature` / `build_skill` / `approve_skill`
  (maison FR 8/9 → **9/9**, EN apprenant **10/10**). Voir `docs/DECISIONS.md`
  2026-12-07.
  **Mise à jour 15/12 — Basculé en production sur `oMLX 0.8.6rc2` (`oQ4e-mtp` + Lightning MTP + `Multilingual-Fix-LoRA-MLX`)** (voir « Fait » et `docs/DECISIONS.md` 2026-12-15). Tuning Ollama `draft_num_predict` 4→2 (`83 → 93,5 tok/s`) insuffisant ; `oMLX` lève les deux blocages (**21,4 Go** RAM, **0/69** fuites Hanzi, **0,363 s** TTFT outil, **0,742 s** prefill 10 k froid, **121–127 tok/s**). **Mise à jour 23/12 — passé en `oMLX 0.8.8` stable** (banc avant/après sans régression, voir `docs/DECISIONS.md` 2026-12-23). À suivre : `0.8.9` après quelques jours de recul ; re-mesurer les 10 cas anglais (le cas Franglais « made AO » ne passe plus depuis le 15/12, indépendamment de la version d'`oMLX`).
- ~~Speech-to-speech `RightNowAI/duplex-v0` (Apache 2.0, preview)~~ **écarté
  15/12** (analyse de la carte HF, rien de mesuré) : repose sur
  `Step-Audio-R1.1` (~33 B) + `Step-Audio2` via l'image vLLM CUDA de StepFun
  (~65–75 Go VRAM, pas d'Apple Silicon/MLX), anglais + locuteurs synthétiques
  uniquement, amorce en ~1 s suivie d'un trou de ~9 s de raisonnement avant
  la réponse, et mêmes blocages `voice_guard`/outils que les autres S2S (item
  13). Seule brique notable : le petit **Turn Controller** 89 M (+ encodeur
  38,7 M) pour backchannel vs barge-in, mais entraîné en anglais uniquement.
  Voir `docs/DECISIONS.md` 2026-12-15.
- ~~Ops : l'auto-update d'Ollama.app décharge le qwen épinglé~~ **fait
  21/10** : `ops/check-ai-stack.sh` ré-épingle (alerte seulement si ça
  échoue). Voir `docs/DECISIONS.md` 2026-10-21.
- **STT — banc du 15/12 tranché sur 64 clips réels (`data/speaker-eval/` FR+EN) :**
  - ~~Parakeet v3 (`mlx-community/parakeet-tdt-0.6b-v3`, `parakeet-mlx`)~~
    **FAIT le 15/12, calibré sur prod le 16/12** (voir « Fait ») : tours
    simples mesurés à **1,23 s** médiane (`fin de tour` 0,59 s, `oMLX` 0,01 s,
    TTS 0,19 s) sur 24 tours réels ; ajustements du 16/12 dans
    `lang_profile.py` : `vad_stop_secs` FR `0,5 → 0,65 s` (évite les coupures
    sur hésitations *« Olympia… »* / *« et euh… »*), ajout de `ira`/`suffira`/
    `suffit`/`tout` à `closer_filler` (*« Ça ira merci. »*), règle
    anti-question de politesse renforcée pour Qwen 4, et réparation phonétique
    des artistes/titres anglais dans le schéma `sonos_musique.py` (6/12 →
    **16/18** dont 5/6 inédits ; `parakeet_mlx.boost` `Beam` écarté car ×5
    plus lent : 186–196 ms vs 37 ms). Rollback Whisper en
    1 env (`MERLIN_STT_ENGINE=whisper`).
  - ~~Kyutai STT (`kyutai/stt-1b-en_fr-mlx`)~~ **ÉCARTÉ le 15/12** : décroche
    en champ lointain / voix douce / ordres courts FR (hallucine de l'anglais,
    42–49 % WER) et sur l'anglais avec accent FR (70,3 % WER), tout en
    consommant ~38 % du GPU en continu (`31 ms`/trame 80 ms, −7,7 % sur `oMLX`).
  - ~~Cactus Whistle (16,9 Mo, CPU)~~ écarté comme STT principal (21/10) ;
    Unmute écarté (CUDA-only). Voir `docs/DECISIONS.md` 2026-12-15.
- **Juge textuel Kev (item 16)** : banc fait le 21/10 sur 390 tours
  acceptés + 200 hors attention (`tools/bench_kev_addressed.py`) — coût OK,
  zero-shot français insuffisant, parqué. Voir `docs/DECISIONS.md`
  2026-10-21.
- **TTS** : audition **Kyutai Pocket TTS d'abord** (100 M params, temps réel
  sur CPU — soulage le GPU —, français, clonage : une voix propre à Merlin ;
  voir `docs/DECISIONS.md` 2026-08-21), puis Chatterbox Multilingual v3
  (clonage, MIT — vérifier le real-time factor sur MPS) ; Kyutai TTS 1.6B si
  Kyutai STT ; Kokoro reste le fallback derrière une env var.
  **Mise à jour 24/12 — premier essai de Pocket TTS en français sur ce Mac** :
  `uvx --with 'tokenizers<0.23' pocket-tts generate --language french` (voix
  intégrée `estelle`) : 2,72 s d'audio en 0,24 s sur CPU (11× le temps réel),
  aucun GPU. Sans l'épingle `tokenizers`, la CLI plante. Reste à faire :
  l'écoute par Fred (qualité, non jugée), puis un service Pipecat en streaming
  s'il passe. Avant cela, écouter Kokoro corrigé (entrée « Fait » du 24/12) :
  le plafond de `ff_siwis`, seule voix française de Kokoro v1.0, ne se juge
  qu'une fois les bugs de prononciation retirés. Voir `docs/DECISIONS.md`
  2026-12-24.

## Plafond connu

- **Parole simultanée** : deux voix en même temps → embedding mélangé, le tour
  est rejeté (échec sûr). Seule une vraie diarisation lèverait ça — lourd,
  pas prévu.
