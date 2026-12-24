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
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Token", text: $settings.token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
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
                    TextField("Prénom enregistré (facultatif)", text: $settings.speaker)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Dialogue")
                } footer: {
                    Text("Le prénom attribue tes messages écrits et sert au bouton Chut quand personne n'a encore parlé.")
                }

                Section {
                    Toggle("Se connecter à l'ouverture de l'app", isOn: $settings.autoConnect)
                    Toggle("Garder l'écran allumé en session", isOn: $settings.keepAwake)
                } footer: {
                    Text("Avec la connexion à l'ouverture, le micro s'ouvre dès que l'app démarre. Écran verrouillé ou app en arrière-plan, la session continue : le micro et la voix restent actifs.")
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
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
