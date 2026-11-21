import SwiftUI
import UniformTypeIdentifiers
import CaveCore

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    var goToCatalog: () -> Void

    @State private var dropTargeted = false
    @State private var importing = false
    @State private var importingFolder = false
    @State private var settingsFor: InstalledApp?
    @State private var search = ""

    static let windowsTypes: [UTType] = [
        UTType(filenameExtension: "exe") ?? .data,
        UTType(filenameExtension: "msi") ?? .data,
        UTType(filenameExtension: "bat") ?? .data,
        .zip,
    ]
    static let windowsExtensions: Set<String> = ["exe", "msi", "zip", "bat", "cmd"]

    var filtered: [InstalledApp] {
        search.isEmpty ? model.apps : model.apps.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        Group {
            if model.apps.isEmpty {
                ContentUnavailableView {
                    Label("Ta bibliothèque est vide", systemImage: "square.grid.2x2")
                } description: {
                    Text("Installe une appli depuis le catalogue, ou glisse ici n'importe quel .exe, .msi, .zip, ou un dossier de jeux.")
                } actions: {
                    Button("Ouvrir le catalogue", action: goToCatalog).buttonStyle(.borderedProminent)
                    Button("Ajouter un .exe…") { importing = true }
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 170), spacing: 18)], spacing: 22) {
                        ForEach(filtered) { app in
                            AppTile(app: app, onSettings: { settingsFor = app })
                        }
                    }
                    .padding(24)
                }
            }
        }
        .overlay { if dropTargeted { DropOverlay() } }
        .overlay(alignment: .bottom) {
            if let status = model.jobs["custom"] {
                JobBanner(text: status).padding()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let accepted = urls.filter { $0.hasDirectoryPath || Self.windowsExtensions.contains($0.pathExtension.lowercased()) }
            guard !accepted.isEmpty else { return false }
            model.open(accepted)
            return true
        } isTargeted: { dropTargeted = $0 }
        .navigationTitle("Bibliothèque")
        .searchable(text: $search, placement: .toolbar, prompt: "Rechercher")
        .toolbar {
            Menu {
                Button("Ajouter un fichier (.exe, .msi, .zip)…") { importing = true }
                Button("Importer un dossier de jeux / d'applis…") { importingFolder = true }
            } label: { Label("Ajouter", systemImage: "plus") }
                .help("Ajouter n'importe quelle appli Windows")
                .disabled(model.jobs["custom"] != nil)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.windowsTypes) { result in
            if case let .success(url) = result { model.pendingFile = url }
        }
        .background {
            // Second sélecteur séparé : SwiftUI n'accepte qu'un fileImporter par vue.
            Color.clear.fileImporter(isPresented: $importingFolder, allowedContentTypes: [.folder]) { result in
                if case let .success(url) = result { Task { await model.importFolder(url) } }
            }
        }
        .sheet(item: $settingsFor) { app in AppSettingsView(app: app) }
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

struct AppTile: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    var onSettings: () -> Void
    @State private var hovering = false
    @State private var confirmDelete = false

    var isRunning: Bool { model.running[app.id] != nil }

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                AppIconView(image: model.icon(for: app), size: 84)
                    .scaleEffect(hovering ? 1.05 : 1)
                    .shadow(color: .black.opacity(hovering ? 0.25 : 0.12), radius: hovering ? 10 : 5, y: 3)
                if isRunning {
                    Circle().fill(.green).frame(width: 14, height: 14)
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                }
            }
            .frame(height: 96)

            Text(app.name).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)

            Button {
                if isRunning { Task { await model.stop(app) } } else { model.launch(app) }
            } label: {
                Label(isRunning ? "Arrêter" : "Lancer", systemImage: isRunning ? "stop.fill" : "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(isRunning ? .red : .accentColor)
            .controlSize(.regular)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(hovering ? Color.primary.opacity(0.06) : .clear))
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .onTapGesture(count: 2) { model.launch(app) }
        .contextMenu {
            Button("Lancer") { model.launch(app) }.disabled(isRunning)
            Button("Réglages…", action: onSettings)
            Button("Créer un raccourci dans Applications") { Task { await model.createShortcut(app) } }
            Divider()
            Button("Ouvrir le disque C:\\") { model.revealDriveC(app) }
            Button("Configuration Wine (winecfg)") { model.openTool(app, "winecfg") }
            Divider()
            Button("Supprimer…", role: .destructive) { confirmDelete = true }
        }
        .confirmationDialog("Supprimer \(app.name) ?", isPresented: $confirmDelete) {
            Button("Supprimer l'appli et sa bouteille", role: .destructive) { Task { await model.remove(app) } }
        } message: {
            Text("Tous les fichiers de la bouteille (C:\\ virtuel) seront effacés.")
        }
    }
}

struct AppIconView: View {
    let image: NSImage?
    var size: CGFloat = 64
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .padding(size * 0.08)
            } else {
                Image(systemName: "macwindow").font(.system(size: size * 0.42, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).fill(.regularMaterial))
    }
}

struct DropOverlay: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 18)
            .strokeBorder(style: StrokeStyle(lineWidth: 3, dash: [10]))
            .foregroundStyle(Color.accentColor)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.accentColor.opacity(0.08)))
            .overlay {
                Label("Dépose l'installeur Windows", systemImage: "arrow.down.app")
                    .font(.title2.weight(.semibold)).foregroundStyle(Color.accentColor)
            }
            .padding(14)
            .allowsHitTesting(false)
    }
}

struct JobBanner: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 6, y: 2)
    }
}

/// Formulaire après dépôt d'un .exe : nom + type (installeur ou appli portable).
struct AddCustomSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let file: URL
    @State private var name = ""
    @State private var kind: RecipeEngine.CustomKind = .installer
    @State private var info: WindowsFileInfo?

    var canQuickRun: Bool { ["exe", "bat", "cmd", "msi"].contains(file.pathExtension.lowercased()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                AppIconView(image: icon, size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ajouter une appli Windows").font(.title2.bold())
                    Text(file.lastPathComponent).font(.callout.monospaced()).foregroundStyle(.secondary)
                    if let info { Tag(info.summary) }
                }
            }
            Form {
                TextField("Nom", text: $name)
                Picker("Ce fichier est", selection: $kind) {
                    Text("un installeur (setup.exe, .msi)").tag(RecipeEngine.CustomKind.installer)
                    Text("l'appli elle-même (portable)").tag(RecipeEngine.CustomKind.portable)
                    Text("une archive .zip").tag(RecipeEngine.CustomKind.archive)
                }
                .pickerStyle(.radioGroup)
            }
            Text(hint).font(.footnote).foregroundStyle(.secondary)
            if info?.kind == .unknown {
                Text("Ce fichier ne ressemble pas à un programme Windows. Cave va quand même essayer.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            HStack {
                if canQuickRun {
                    Button("Juste l'ouvrir") {
                        dismiss()
                        Task { await model.quickRun(file) }
                    }
                    .help("Lance le fichier une fois, sans l'ajouter à la bibliothèque")
                }
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(kind == .installer ? "Installer" : "Ajouter") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    let chosen = kind
                    dismiss()
                    Task { await model.addCustom(file, name: n.isEmpty ? defaultName : n, kind: chosen) }
                }
                .keyboardShortcut(.defaultAction)
            }
            .disabled(model.wine == nil)
        }
        .padding(24)
        .frame(width: 480)
        .onAppear {
            let detected = FileInspector.inspect(file)
            info = detected
            name = FileInspector.suggestedName(for: file, info: detected)
            switch detected.kind {
            case .installer: kind = .installer
            case .archive: kind = .archive
            default: kind = .portable
            }
        }
    }

    var defaultName: String { FileInspector.suggestedName(for: file, info: info) }

    var hint: String {
        switch kind {
        case .installer: "Une bouteille dédiée (un faux C:\\ isolé) sera créée. Suis l'installeur normalement ; Cave trouvera ensuite le programme installé."
        case .archive: "L'archive est décompressée dans une bouteille dédiée. Si elle contient un installeur, il est lancé."
        default: "Le programme est copié dans une bouteille dédiée (avec son dossier s'il contient des DLL ou des données)."
        }
    }

    var icon: NSImage? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), let cg = PEIcon.largestImage(fromPE: data) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}

/// L'installeur a créé plusieurs exe : l'utilisateur choisit le bon.
struct PickExecutableSheet: View {
    @Environment(AppModel.self) private var model
    let pick: CustomPick
    @State private var selection: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Quel programme lancer ?").font(.title2.bold())
            if pick.candidates.isEmpty {
                ContentUnavailableView("Aucun .exe trouvé", systemImage: "questionmark.folder",
                                       description: Text("L'installation a peut-être échoué. Consulte les logs de la bouteille \(pick.bottle.name)."))
            } else {
                List(pick.candidates, id: \.self, selection: $selection) { url in
                    HStack {
                        AppIconView(image: iconImage(url), size: 28)
                        VStack(alignment: .leading) {
                            Text(url.lastPathComponent).font(.body.weight(.medium))
                            Text(model.bottles.windowsPath(url, in: pick.bottle.id) ?? url.path)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .tag(url)
                }
                .frame(minHeight: 220)
            }
            HStack {
                Button("Abandonner", role: .destructive) { Task { await model.cancelCustom(pick) } }
                Spacer()
                Button("Ajouter à la bibliothèque") {
                    guard let selection else { return }
                    do { try model.finishCustom(name: pick.name, bottle: pick.bottle, exe: selection) } catch { model.report(error) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
        }
        .padding(24)
        .frame(width: 540)
        .onAppear { selection = pick.candidates.first }
    }

    func iconImage(_ url: URL) -> NSImage? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let cg = PEIcon.largestImage(fromPE: data) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}
