import OlympiaCore
import SwiftUI

struct SettingsSheet: View {
    @Environment(DialogueModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.1.20 ou thor.local", text: $settings.server)
                        .verbatimEntry(address: true)
                    SecureField("Token", text: $settings.token)
                        .verbatimEntry()
                } header: {
                    Text("Serveur")
                } footer: {
                    Text(serverFooter)
                }

                if let base = settings.baseURL, let pin = ServerAPI.storedPin(for: base) {
                    Section {
                        Text(pin)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Button("Oublier ce certificat", role: .destructive) {
                            ServerAPI.storePin(nil, for: base)
                            model.disconnect()
                        }
                    } header: {
                        Text("Certificat approuvé")
                    }
                }

                Section {
                    Picker("Langue de la session", selection: Binding(
                        get: { settings.lang },
                        set: { model.setLanguage($0) })
                    ) {
                        Text("Français").tag("fr")
                        Text("English").tag("en")
                    }
                    Toggle("Réponses écrites dites à voix haute", isOn: $settings.speakReplies)
                    #if os(macOS)
                    Picker("Mode OpenClaw (écrit)", selection: $settings.openclawMode) {
                        ForEach(OpenClawMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Picker("Fil OpenClaw", selection: $settings.openclawSession) {
                        ForEach(OpenClawSession.allCases) { session in
                            Text(session.title).tag(session)
                        }
                    }
                    #endif
                    if let name = DeviceIdentity.displayName {
                        LabeledContent("Identité", value: name)
                    } else {
                        TextField("Prénom enregistré (facultatif)", text: $settings.speaker)
                            .verbatimEntry()
                    }
                } header: {
                    Text("Dialogue")
                } footer: {
                    Text(DeviceIdentity.displayName.map {
                        "Ce Mac parle pour une seule personne de la famille : \($0). Les sessions s'ouvrent à ce nom, ce qui est écrit ici lui est attribué, le bouton Chut aussi, et Olympia n'y répond qu'à sa voix. Auto laisse Merlin router (Sonos, maison, OpenClaw) ; Direct envoie chaque message écrit directement à OpenClaw. Raccourcis : /oc force OpenClaw, /merlin force Merlin, /new ouvre un nouveau fil éphémère."
                    } ?? "Le prénom attribue tes messages écrits et sert au bouton Chut quand personne n'a encore parlé.")
                }

                Section {
                    Toggle("Se connecter à l'ouverture de l'app", isOn: $settings.autoConnect)
                    Toggle("Garder l'écran allumé en session", isOn: $settings.keepAwake)
                } footer: {
                    Text("Avec la connexion à l'ouverture, le micro s'ouvre dès que l'app démarre. Écran verrouillé ou app en arrière-plan, la session continue : le micro et la voix restent actifs.")
                }

                Section {
                    Picker("Animation", selection: $settings.orbStyle) {
                        ForEach(OrbStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    if settings.orbStyle.hasPalettes {
                        Picker("Couleurs", selection: $settings.orbPalette) {
                            Text("Sphère").tag(OrbPalette.sphere)
                            Text("Olympia").tag(OrbPalette.olympia)
                        }
                    }
                    if settings.orbStyle == .ribbons {
                        Toggle("Grande sphère", isOn: $settings.orbLarge)
                    }
                } header: {
                    Text("Boule")
                } footer: {
                    Text("Pour comparer les animations, toutes tirées de la planche de dessin. Rubans de lumière, Verre fluide, Sphère de points, Maillage d'ondes, Bulle irisée ; Nuée de points est la première boule, avec son étoile. Couleurs Olympia (rubans et bulle) : vert à l'écoute, bleu à la recherche, rouge à la parole.")
                }

                #if os(macOS)
                Section {
                    Toggle("Boule flottante sur le bureau", isOn: $settings.widgetOn)
                    Picker("Cadre", selection: $settings.ballFrame) {
                        ForEach(BallFrame.allCases) { frame in
                            Text(frame.title).tag(frame)
                        }
                    }
                    .disabled(!settings.widgetOn)
                    // Steps of 5 %, without the row of tick marks a stepped slider draws.
                    Slider(value: Binding(get: { settings.ballScale },
                                          set: { settings.ballScale = ($0 * 20).rounded() / 20 }), in: 0.5...3) {
                        Text("Taille : \(Int((settings.ballScale * 100).rounded())) %")
                    }
                    .disabled(!settings.widgetOn)
                    Picker("Icône de la barre des menus", selection: $settings.menuBarIcon) {
                        ForEach(MenuBarIcon.allCases) { icon in
                            Text(icon.title).tag(icon)
                        }
                    }
                    .disabled(!settings.widgetOn)
                    Toggle("Texte seul : écrire à la boule, micro jamais ouvert", isOn: Binding(
                        get: { settings.textOnly }, set: { model.setTextOnly($0) }))
                        .disabled(!settings.widgetOn)
                    Picker("Raccourci global", selection: $settings.hotKey) {
                        ForEach(BallHotKey.allCases) { key in
                            Text(key.title).tag(key)
                        }
                    }
                    if MacShell.state.hotKeyRefused {
                        Label("Ce raccourci est déjà pris par une autre app : choisis-en un autre.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Boule flottante")
                } footer: {
                    Text("La boule reste au-dessus des fenêtres, sur tous les bureaux ; un clic fait ce que fait un toucher sur la boule de la fenêtre, et elle se déplace en la faisant glisser. Avec elle, un point de couleur dans la barre des menus donne l'état et ouvre le menu d'Olympia ; l'app n'est dans le Dock que quand sa fenêtre est ouverte. Le raccourci global fait ce que fait un clic sur la boule, depuis n'importe quelle app. Texte seul : la session s'ouvre sans le micro, un clic sur la boule ouvre un champ où écrire (Retour envoie, Maj-Retour va à la ligne, Échap ferme) et la réponse s'affiche dans la bulle, sans voix tant que « Voix » n'est pas coché dans le menu ; changer ce réglage rouvre la session. Anneau de métal : disque noir, liseré métal. Verre dépoli : le bureau se devine à travers. Anneau d'état : le liseré prend la couleur de l'état. Sans disque : la boule seule.")
                }
                #endif

                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                }
            }
            .navigationTitle("Réglages")
            .sheetChrome()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Terminé") { dismiss() }
                }
            }
        }
    }

    private var serverFooter: String {
        let resolved = model.settings.baseURL.map { "Adresse utilisée : \($0.absoluteString). " } ?? ""
        return resolved + "Le token est sur le Mac d'Olympia : cat data/auth-token. Il est gardé dans le trousseau de cet appareil."
    }
}
