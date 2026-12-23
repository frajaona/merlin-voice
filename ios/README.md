# Olympia — app iPhone / iPad

Client natif de Merlin Voice. Même protocole que le dashboard web
(`static/index.html`) : WebRTC vers `/api/offer`, événements RTVI sur le canal
de données, plus un message à elle : `interrupt` (toucher la boule coupe la voix,
géré dans `bot.py`). La boule vient de l'Atlas Studio
de Toké. Décisions et état de validation : `docs/DECISIONS.md` 2026-12-23.

## Construire

    cd ios
    xcodegen generate            # crée Olympia.xcodeproj depuis project.yml
    open Olympia.xcodeproj

Le projet Xcode et `App/Info.plist` sont générés : on modifie `project.yml`.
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
                     états du dialogue (→ état de la boule, fil), forme de la boule
    App/
      Orb.swift            la boule (Canvas)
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
(étoile, pastille, feuille) sans lancer de vraie construction.

`OLYMPIA_TEST_TEXT="…"` envoie un message écrit silencieux une fois connecté
(avec `OLYMPIA_TEST_CUT_AFTER=1.5` : réponse à voix haute, coupée après 1,5 s) ;
`OLYMPIA_TEST_CONNECT=0` enregistre serveur et token sans se connecter.
