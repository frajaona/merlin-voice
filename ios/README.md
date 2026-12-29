# Olympia — app iPhone / iPad / Mac

Client natif de Merlin Voice. Même protocole que le dashboard web
(`static/index.html`) : WebRTC vers `/api/offer`, événements RTVI sur le canal
de données, plus un message à elle : `interrupt` (toucher la boule coupe la voix,
géré dans `bot.py`). La boule est une sphère de rubans de lumière (planche
« Sphere study », `docs/DECISIONS.md` 2026-12-25). Cinq autres sont au choix
pour comparer, Réglages → « Boule » : verre fluide, sphère de points, maillage
d'ondes, bulle irisée (même planche), et la nuée de points d'origine (Atlas
Studio de Toké).
Décisions et état de validation : `docs/DECISIONS.md` 2026-12-23 et 2026-12-25.

Deux cibles partagent les fichiers de `App/` : `Olympia` (iPhone, iPad) et
`OlympiaMac` (Mac). Le dossier s'appelle `ios/` pour des raisons d'histoire.

## Construire

    cd ios
    xcodegen generate            # crée Olympia.xcodeproj depuis project.yml
    open Olympia.xcodeproj

Le projet Xcode, `App/Info.plist` et `Mac/Info.plist` sont générés : on modifie
`project.yml`. L'app Mac en ligne de commande :

    xcodebuild -project Olympia.xcodeproj -scheme OlympiaMac -configuration Debug \
      -destination 'platform=macOS,arch=arm64' -derivedDataPath build-mac -allowProvisioningUpdates build
    open build-mac/Build/Products/Debug/Olympia.app

Sur Mac : Réglages… est dans le menu Olympia (⌘,) ; le menu Boule change
d'animation (⌘1 à ⌘6) ; le menu Aperçu (builds Debug) montre n'importe quel état
et un atelier factice sans serveur.
Pour un appareil, l'équipe de signature est dans un fichier non suivi :

    echo 'DEVELOPMENT_TEAM = XXXXXXXXXX' > Signing.local.xcconfig

Avec un compte Apple gratuit, l'app installée expire au bout de 7 jours.

## Premier lancement

Réglages (roue dentée) : adresse du Mac (`192.168.x.x` ou `thor.local`, le port
7860 et `https` sont ajoutés) et token (`cat data/auth-token` sur le Mac).
Au premier contact l'app montre l'empreinte du certificat ; la comparer avec

    openssl x509 -in cert.pem -noout -fingerprint -sha256

## Organisation

    OlympiaCore/     paquet Swift sans UI, testé : messages RTVI, machine à
                     états du dialogue (→ état de la boule, fil), forme et
                     mouvement de la boule (`OrbRibbons.swift`)
    App/
      Orb.swift            la boule : choix du style, dessin des rubans (Canvas)
      OrbFluid*.swift      verre fluide : animation et shader Metal
      OrbBubble*.swift     bulle irisée : animation et shader Metal
      OrbShaderView.swift  la vue Metal des deux (shader compilé par l'app
                           au lancement de la boule)
      OrbDots.swift        sphère de points (Canvas)
      OrbMesh.swift        maillage d'ondes (Canvas)
      OrbAtlas.swift       la première boule (nuée de points, étoile)
      Platform.swift       ce qui diffère entre iPhone / iPad et Mac
      WebRTCLink.swift     la session WebRTC + canal de données
      ServerAPI.swift      /api/offer, /api/stop, /api/resume, certificat, trousseau
      DialogueModel.swift  l'état observable de l'app, reconnexion, essais
      MainScreen.swift     écran iPad (large) et iPhone (étroit)
      ConversationPanel.swift, SettingsSheet.swift

Tests : `cd OlympiaCore && swift test` (sur le Mac, sans simulateur).

## Regarder un état sans serveur (builds Debug)

    xcrun simctl launch booted com.merlin.olympia   # précédé de :
    SIMCTL_CHILD_OLYMPIA_TEST_STATE=speaking        # offline opening idle listening thinking speaking privacy error
    SIMCTL_CHILD_OLYMPIA_TEST_AMPLITUDE=0.8         # parole simulée, 0…1
    SIMCTL_CHILD_OLYMPIA_TEST_THREAD=1              # conversation d'exemple

Session réelle depuis le simulateur (son micro n'est pas fiable : sans audio) :

    SIMCTL_CHILD_OLYMPIA_TEST_NO_AUDIO=1 SIMCTL_CHILD_OLYMPIA_TEST_SERVER=localhost \
    SIMCTL_CHILD_OLYMPIA_TEST_TOKEN="$(cat ../data/auth-token)" SIMCTL_CHILD_OLYMPIA_TEST_TRUST=1 \
    xcrun simctl launch booted com.merlin.olympia

Sur un appareil réel, les mêmes variables passent par
`xcrun devicectl device process launch --environment-variables '{…}'`.
`OLYMPIA_TEST_LEVELS=1` écrit chaque seconde les niveaux micro / voix et l'état
de la session audio dans le journal de l'appareil (lignes `OLYMPIA …`) ;
`OLYMPIA_TEST_RAWMIC=1` mesure d'abord le micro brut, hors WebRTC.
`OLYMPIA_TEST_WORKSHOP=building|ready|failed|queued` montre un atelier factice
(ruban doré sur la boule, pastille, feuille) sans lancer de vraie construction ;
`OLYMPIA_TEST_WORKSHOP=board` en montre un avec une demande dans chaque état.
Sur Mac, `OLYMPIA_TEST_TAB=tools` ouvre le panneau de la fenêtre sur l'onglet
« Outils » et `OLYMPIA_TEST_TOOL=essai-train` choisit la ligne ouverte
(`essai-maree`, `-train`, `-salon`, `-cantine`, `-air`, `-heure`, `-meteo`, `-minuteur`,
`tool-<fichier>` pour un outil d'origine ; `none` : aucune).
Avec `board`, `OLYMPIA_TEST_REVISION=building|ready|done` ajoute une révision de l'outil météo
(sa ligne s'appelle `essai-meteo-revision`) et `OLYMPIA_TEST_BENCH=form|empty|confirm|running|result|failed|prompt|revision`
montre un moment de « Essayer » ou « Modifier » sur cet outil, sans serveur.
`OLYMPIA_TEST_FPS=1` écrit chaque seconde la cadence de la boule dans le journal
(lignes `OLYMPIA orb fps=… draw=…ms` ; pour le verre fluide et la bulle, lire
`gpu=…ms`, le temps de puce graphique par image).
`OLYMPIA_TEST_ORB=ribbons|fluid|dots|mesh|bubble|atlas` choisit la boule et
`OLYMPIA_TEST_PALETTE=sphere|olympia` les couleurs des rubans et de la bulle (ces
choix restent enregistrés) ; `OLYMPIA_TEST_SHEET=settings|workshop` ouvre une feuille.

Sur Mac, les mêmes variables se passent au binaire, et
`OLYMPIA_TEST_SNAPSHOT=/chemin.png` écrit une image de la fenêtre au bout de
6 s (`OLYMPIA_TEST_SNAPSHOT_AFTER`) : il n'y a pas de Device MCP pour le Mac.
Ce que Metal dessine (verre fluide, bulle) n'y figure pas : il est écrit à côté,
en `…-metal.png`, sur fond transparent.

    OLYMPIA_TEST_ORB=mesh OLYMPIA_TEST_STATE=speaking OLYMPIA_TEST_AMPLITUDE=0.8 \
      OLYMPIA_TEST_SNAPSHOT=/tmp/olympia.png build-mac/Build/Products/Debug/Olympia.app/Contents/MacOS/Olympia

`OLYMPIA_TEST_TEXT="…"` envoie un message écrit silencieux une fois connecté
(avec `OLYMPIA_TEST_CUT_AFTER=1.5` : réponse à voix haute, coupée après 1,5 s) ;
`OLYMPIA_TEST_CONNECT=0` enregistre serveur et token sans se connecter.

## Piloter l'app sans recopie d'écran (builds Debug)

Device MCP voit et touche l'iPad par une recopie d'écran, et pendant la recopie
iOS ne donne plus à l'app que du silence à la place du micro. Pour regarder et
piloter l'app **micro vivant**, elle écoute elle-même sur le réseau de la maison,
le temps d'un lancement (`App/DebugRemote.swift`) :

    xcrun devicectl device process launch --device "iPad Mini" --terminate-existing \
      --environment-variables '{"OLYMPIA_TEST_REMOTE":"1"}' com.merlin.olympia

`OLYMPIA_TEST_REMOTE=1` : port 7861 (ou le port donné). Ce lancement-là se
connecte comme un lancement normal. L'iPad doit être déverrouillé pour le
lancement ; un lancement sans la variable referme le port. Depuis le Mac :

    tools/olympia_remote.py state                  # boule, session, micro, niveaux, réglages
    tools/olympia_remote.py screenshot /tmp/o.png  # l'image que l'app prend d'elle-même
    tools/olympia_remote.py levels 5               # micro et voix sur 5 s ; micSilent = silence numérique
    tools/olympia_remote.py thread 10              # dernières entrées de la conversation
    tools/olympia_remote.py tap                    # ce que fait un doigt sur la boule
    tools/olympia_remote.py say "Quelle heure est-il ?"
    tools/olympia_remote.py post "/sheet?name=settings"
    tools/olympia_remote.py post /settings '{"orbStyle":"fluid"}'
    tools/olympia_remote.py post /preview '{"STATE":"speaking","AMPLITUDE":0.8}'
    tools/olympia_remote.py get /                  # tout ce qu'elle sait faire

- **Adresse** : `iPad-Mini.local` par défaut (`--host`, `OLYMPIA_REMOTE_HOST`).
  L'app écrit aussi ses adresses dans le journal de l'appareil quand elle se met
  à écouter (`OLYMPIA remote listening port=… addresses=…`).
- **Token** : celui du serveur (`data/auth-token`), en `Authorization: Bearer`.
  Sans lui, 401 ; une app sans token ne répond à personne. HTTP en clair sur le
  Wi-Fi de la maison, builds Debug seulement.
- **L'outil passe par `/usr/bin/curl`** : un Python lancé depuis une app qui n'a
  pas l'accès « Réseau local » de macOS reçoit « No route to host ».
- **Une réponse à voix haute sort du haut-parleur de l'iPad.** Pour un tour
  d'essai silencieux : `post "/sound?on=0"` avant, `post "/sound?on=1"` après.
- **`levels`** : `micSilent: true` = l'énergie du micro n'a pas bougé d'un
  chiffre pendant que la durée avançait. Une pièce ne donne jamais ça : c'est la
  recopie d'écran (ou un micro coupé par le système). `micSilent: false` et une
  énergie non nulle = le micro entend. `state` dit aussi `screenCaptured: true`
  tant que l'écran est recopié.
- **Après une recopie, la session reste sourde** : recopie arrêtée, le micro
  rend toujours zéro (mesuré 30 s après). Il revient quand la session est
  rouverte. **L'app le fait seule** (tous les builds, iPhone et iPad) : quand la
  recopie ou l'enregistrement de l'écran s'arrête, elle écoute les compteurs du
  micro 3 s, et s'ils n'ont pas bougé elle rouvre sa session
  (`DialogueModel.screenCaptureChanged`, `MicSilence` dans `OlympiaCore`). Vérifier
  quand même par `levels` ; à la main : `disconnect` puis `connect`, ou relancer
  l'app. Pendant une session, iOS refuse de démarrer la recopie (« On a Call ») :
  `disconnect` d'abord.
- **Limites** : les actions vont au modèle (`orbTapped()`, `send`…), pas à
  l'écran : où tombe un doigt et ce qu'un vrai toucher atteint se vérifient
  encore avec la recopie (et alors sans verdict sur le son). L'image est
  redessinée par l'app couche par couche : tout ce que SwiftUI dessine y est,
  **pas ce que Metal dessine (verre fluide, bulle irisée) ni les flous**.
  Rien quand l'app est en arrière-plan ou l'iPad verrouillé (409).

## Mac : une seule identité

L'iPad est l'appareil de la famille : la voix dit qui parle. Le Mac est celui
d'une personne : `DeviceIdentity` (`App/Platform.swift`) vaut `fred` sur Mac, en
dur en attendant de pouvoir s'identifier dans l'app, et `nil` sur iPhone et iPad.
Sur Mac, l'offre porte `identity`, les messages écrits et le bouton Chut sont à
ce nom, les Réglages montrent « Identité : Fred » à la place du champ Prénom, et
le serveur n'y répond qu'à cette voix (`docs/DECISIONS.md` 26/12). Un nom qui
n'est pas un profil de `data/voices/` est refusé par le serveur (404).
`OLYMPIA_TEST_IDENTITY=<nom>` (builds Debug, Mac) change l'identité pour un lancement.

## Mac : écrire à la boule, mode Texte seul

Réglages → « Boule flottante » → « Texte seul » (ou menu du point), coupé par
défaut. Coché : la session s'ouvre sans micro, un clic sur la boule (ou le
raccourci global) ouvre un champ à côté d'elle, la réponse s'écrit dans la bulle.
Un clic sur une réponse dans la bulle, courte ou longue, ouvre le panneau Conversation ;
un clic sur la ligne de l'atelier (« 1 outil prêt · Atelier ») ouvre le panneau Atelier.
Le panneau Atelier flottant a sa propre mise en page (cartes, `WorkshopList(compact: true)`
dans `App/WorkshopViews.swift`) ; la feuille de la fenêtre et de l'iPad garde la liste.
`OLYMPIA_TEST_WORKSHOP_OPEN=1` ouvre ses replis pour une image.
Entrée envoie, Maj-Entrée va à la ligne, Échap ferme, le bouton devient Stop
pendant qu'elle répond. En mode voix : menu du point → « Écrire à Olympia… ».
Le code : `App/MacPill.swift` ; les règles : `docs/DECISIONS.md` (25/12).

Pour le regarder sans y toucher (aucun de ces lancements ne prend le clavier,
sauf `OLYMPIA_TEST_PILL=key`) :

    OLYMPIA_TEST_HOTKEY=none OLYMPIA_TEST_TEXT_ONLY=1 OLYMPIA_TEST_BALL_AT=1100,420 \
      OLYMPIA_TEST_PILL_SCENE=answer OLYMPIA_TEST_SNAPSHOT=/tmp/pill.png OLYMPIA_TEST_SNAPSHOT_AFTER=2 \
      build-mac/Build/Products/Debug/Olympia.app/Contents/MacOS/Olympia

`OLYMPIA_TEST_PILL_SCENE` : open, typing, long, thinking, tool, answering, answer,
next, more, closed, rest, error, down. L'image `…-widget.png` montre la boule et
le champ ensemble ; la ligne `OLYMPIA pill …` du journal dit ce qui est affiché.
Avec un serveur (`OLYMPIA_TEST_SERVER`, `OLYMPIA_TEST_TOKEN`, `OLYMPIA_TEST_TRUST=1`) :
`OLYMPIA_TEST_PILL=open`, `OLYMPIA_TEST_PILL_KEYS="Bonjour↩"` (↩ Entrée, ⇧↩
Maj-Entrée, ⎋ Échap), `OLYMPIA_TEST_PILL_STOP_AFTER=1`, `OLYMPIA_TEST_PILL_CLOSE_AFTER=5`,
`OLYMPIA_TEST_PILL_CLICK_AFTER=5` (clic sur la bulle), `OLYMPIA_TEST_PILL_PRESS_AFTER=5`
(appui de souris envoyé au panneau de la boule, sans le pointeur : sur la croix de
la réponse, ou `OLYMPIA_TEST_PILL_PRESS=bubble|slide`), `OLYMPIA_TEST_BALL_CLICK_AFTER=1,3`,
`OLYMPIA_TEST_PILL_HOVER=ball|near|bubble|close`, `OLYMPIA_TEST_EVENTS=1` (événements du
serveur dans le journal), `OLYMPIA_TEST_SNAPSHOT_AFTER=3,9` (plusieurs images).
`OLYMPIA_TEST_THREAD=1 OLYMPIA_TEST_PANEL=conversation OLYMPIA_TEST_TYPED="un|deux"` :
le panneau Conversation, où chaque texte est tapé puis reçoit une réponse factice
(sans serveur), pour voir l'ordre et le défilement.

