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
(ruban doré sur la boule, pastille, feuille) sans lancer de vraie construction.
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
