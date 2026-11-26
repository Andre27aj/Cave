import SwiftUI
import CaveCore

/// Réglages d'une appli : nom, version de Windows, DXVK, dépendances, outils Wine, logs.
struct AppSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let app: InstalledApp

    @State private var name = ""
    @State private var bottle: Bottle?
    @State private var verbs = ""
    @State private var logs = ""
    @State private var tab = 0

    var job: String? { model.jobs[app.bottleID] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                AppIconView(image: model.icon(for: app), size: 52)
                VStack(alignment: .leading) {
                    Text(app.name).font(.title2.bold())
                    Text(app.exePath).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if let job { JobBanner(text: job) }
            }
            .padding(20)

            Picker("", selection: $tab) {
                Text("Général").tag(0)
                Text("Logs").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20)

            if tab == 0 { general } else { logView }

            Divider()
            HStack {
                Button("Créer un raccourci .app") { Task { await model.createShortcut(app) } }
                Spacer()
                Button("Fermer") { save(); dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 600, height: 560)
        .onAppear {
            name = app.name
            bottle = model.bottle(for: app)
            logs = model.logs(for: app)
        }
    }

    /// Une variable d'environnement de la bouteille vue comme un interrupteur ("1" / absente).
    func flag(_ bottle: Binding<Bottle>, _ key: String) -> Binding<Bool> {
        Binding(get: { bottle.wrappedValue.env[key] == "1" },
                set: { bottle.wrappedValue.env[key] = $0 ? "1" : nil })
    }

    var general: some View {
        Form {
            TextField("Nom", text: $name)
            if let binding = Binding($bottle) {
                Picker("Version de Windows", selection: binding.windowsVersion) {
                    ForEach(Bottle.windowsVersions, id: \.self) { v in Text(label(v)).tag(v) }
                }
                Toggle("DXVK (DirectX 9-11 → Vulkan → Metal)", isOn: binding.dxvk)
                    .help("Recommandé pour les jeux. Installé via winetricks au premier usage.")
                Toggle("Afficher FPS et perfs (HUD Metal)", isOn: flag(binding, "MTL_HUD_ENABLED"))
                    .help("Superpose le compteur d'images/s de macOS par-dessus le jeu.")
                Toggle("Synchronisation rapide (msync)", isOn: flag(binding, "WINEMSYNC"))
                    .help("Réduit la charge CPU de beaucoup de jeux. Désactive si l'appli se fige.")
                LabeledContent("Variables d'env.") {
                    Text(binding.wrappedValue.env.isEmpty ? "aucune" : binding.wrappedValue.env.map { "\($0)=\($1)" }.sorted().joined(separator: " "))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField("Dépendances winetricks", text: $verbs, prompt: Text("corefonts vcrun2019 dotnet48"))
                Button("Installer") {
                    let list = verbs.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
                    Task { await model.installVerbs(list, for: app); logs = model.logs(for: app) }
                }
                .disabled(verbs.trimmingCharacters(in: .whitespaces).isEmpty || job != nil)
            }
            if !Winetricks.hasCabextract {
                Text("Astuce : beaucoup de dépendances demandent cabextract → `scripts/install-cabextract.sh`.")
                    .font(.caption).foregroundStyle(.orange)
            }
            LabeledContent("Outils Wine") {
                HStack {
                    Button("winecfg") { model.openTool(app, "winecfg") }
                    Button("Registre") { model.openTool(app, "regedit") }
                    Button("Explorateur") { model.openTool(app, "explorer") }
                    Button("Disque C:\\") { model.revealDriveC(app) }
                }
            }
        }
        .formStyle(.grouped)
    }

    var logView: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ScrollView {
                Text(logs).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.05)))
            HStack {
                Button("Ouvrir le dossier des logs") { model.revealLogs(app) }
                Button("Rafraîchir") { logs = model.logs(for: app) }
            }
        }
        .padding(20)
    }

    func label(_ v: String) -> String {
        ["win11": "Windows 11", "win10": "Windows 10", "win81": "Windows 8.1", "win8": "Windows 8",
         "win7": "Windows 7", "winxp": "Windows XP"][v] ?? v
    }

    func save() {
        model.rename(app, to: name)
        if let bottle, bottle != model.bottle(for: app) {
            Task { await model.updateBottle(bottle, for: app) }
        }
    }
}
