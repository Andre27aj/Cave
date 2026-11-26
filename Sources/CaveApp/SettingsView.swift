import SwiftUI
import CaveCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var remoteURL = ""

    var body: some View {
        Form {
            SwiftUI.Section("Moteur Wine") {
                LabeledContent("Version", value: model.wineVersion ?? "non installé")
                if let wine = model.wine {
                    LabeledContent("Emplacement") {
                        Text(wine.binDirectory.path).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                HStack {
                    if let job = model.jobs["wine"] {
                        ProgressView().controlSize(.small)
                        Text(job).foregroundStyle(.secondary)
                    } else {
                        Button(model.wine == nil ? "Installer Wine" : "Télécharger la dernière version") {
                            Task { await model.installWine() }
                        }
                        Text("Build pré-compilé de Gcenx/macOS_Wine_builds").font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("winetricks", value: Winetricks(paths: model.paths).locate() == nil ? "téléchargé au premier usage" : "prêt")
                LabeledContent("cabextract", value: Winetricks.hasCabextract ? "prêt" : "absent — scripts/install-cabextract.sh")
            }

            SwiftUI.Section("Recettes communautaires") {
                TextField("URL du catalogue (recipes.json)", text: $remoteURL,
                          prompt: Text("https://raw.githubusercontent.com/<toi>/cave-recipes/main/recipes.json"))
                HStack {
                    Button("Mettre à jour le catalogue") {
                        model.remoteRecipesURL = remoteURL
                        if let url = URL(string: remoteURL), url.scheme?.hasPrefix("http") == true {
                            Task { await model.refreshRemote(url) }
                        }
                    }
                    .disabled(remoteURL.isEmpty)
                    Text("\(model.recipes.count) recettes").foregroundStyle(.secondary)
                }
            }

            SwiftUI.Section("Données") {
                LabeledContent("Bouteilles") {
                    Button("Afficher dans le Finder") { NSWorkspace.shared.open(model.paths.bottles) }
                }
                LabeledContent("Raccourcis .app") {
                    Button("Afficher dans le Finder") {
                        try? model.paths.ensure(model.paths.shortcuts)
                        NSWorkspace.shared.open(model.paths.shortcuts)
                    }
                }
            }

            SwiftUI.Section("À propos") {
                Text("Cave lance des applis Windows grâce à **Wine** (LGPL 2.1), sans machine virtuelle. Le code source de Wine est disponible sur [gitlab.winehq.org/wine/wine](https://gitlab.winehq.org/wine/wine). Builds macOS : [Gcenx/macOS_Wine_builds](https://github.com/Gcenx/macOS_Wine_builds). Dépendances via [winetricks](https://github.com/Winetricks/winetricks), graphismes via DXVK et MoltenVK.")
                    .font(.callout)
                Text("Cave ne redistribue aucun installeur : les recettes téléchargent depuis les sites officiels, ou tu fournis ton propre fichier.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Réglages")
        .onAppear { remoteURL = model.remoteRecipesURL }
    }
}
