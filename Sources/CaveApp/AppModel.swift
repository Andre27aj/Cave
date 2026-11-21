import AppKit
import CaveCore
import Observation

/// Résultat d'une installation hors catalogue : l'utilisateur choisit l'exe principal.
struct CustomPick: Identifiable {
    let id = UUID()
    let name: String
    let bottle: Bottle
    let candidates: [URL]
}

@MainActor @Observable
final class AppModel {
    let paths = CavePaths.default
    var bottles: BottleManager { BottleManager(paths: paths) }
    var library: LibraryStore { LibraryStore(paths: paths) }
    var store: RecipeStore { RecipeStore(paths: paths) }
    var shortcuts: ShortcutMaker { ShortcutMaker(paths: paths) }

    var wine: WineInstallation?
    var wineVersion: String?
    var recipes: [Recipe] = []
    var apps: [InstalledApp] = []
    /// Tâches en cours, par id de recette / de bouteille.
    var jobs: [String: String] = [:]
    var running: [UUID: Process] = [:]
    var errorMessage: String?
    var customPick: CustomPick?
    /// Fichier Windows en attente (glissé, importé ou ouvert depuis le Finder).
    var pendingFile: URL?
    var iconCache: [UUID: NSImage] = [:]

    var remoteRecipesURL: String {
        get { UserDefaults.standard.string(forKey: "remoteRecipesURL") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "remoteRecipesURL") }
    }

    func bootstrap() async {
        try? paths.ensure(paths.root)
        reloadApps()
        recipes = store.all()
        await locateWine()
        if let url = URL(string: remoteRecipesURL), !remoteRecipesURL.isEmpty {
            await refreshRemote(url)
        }
    }

    func locateWine() async {
        wine = WineLocator.find(paths: paths)
        wineVersion = await wine?.version()
    }

    func reloadApps() {
        apps = library.load().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        iconCache = [:]
    }

    func report(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    func requireWine() throws -> WineInstallation {
        guard let wine else { throw CaveError.wineNotFound }
        return wine
    }

    // MARK: Wine & catalogue

    func installWine() async {
        jobs["wine"] = "Préparation…"
        defer { jobs["wine"] = nil }
        do {
            _ = try await WineDownloader(paths: paths).install { msg in
                Task { @MainActor in self.jobs["wine"] = msg }
            }
            await locateWine()
        } catch { report(error) }
    }

    func refreshRemote(_ url: URL) async {
        do {
            let remote = try await store.fetchRemote(url)
            recipes = RecipeStore.merge(store.bundled(), remote)
        } catch { report(error) }
    }

    func isInstalled(_ recipe: Recipe) -> Bool { apps.contains { $0.recipeID == recipe.id } }

    func install(_ recipe: Recipe, file: URL? = nil) async {
        guard jobs[recipe.id] == nil else { return }
        jobs[recipe.id] = "Démarrage…"
        defer { jobs[recipe.id] = nil }
        let scoped = file?.startAccessingSecurityScopedResource() ?? false
        defer { if scoped { file?.stopAccessingSecurityScopedResource() } }
        do {
            let engine = RecipeEngine(paths: paths, wine: try requireWine())
            let id = recipe.id
            _ = try await engine.install(recipe, userInstaller: file) { step in
                Task { @MainActor in if self.jobs[id] != nil { self.jobs[id] = step.label } }
            }
            reloadApps()
        } catch { report(error) }
    }

    // MARK: Hors catalogue

    /// Fichiers reçus du Finder (« Ouvrir avec Cave », double-clic sur un .exe).
    func open(_ urls: [URL]) {
        for url in urls {
            if url.hasDirectoryPath { Task { await importFolder(url) } } else { pendingFile = url }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Lance un exe une fois, dans la bouteille partagée « Lancement rapide ».
    func quickRun(_ file: URL) async {
        jobs["custom"] = "Préparation du lancement rapide…"
        defer { jobs["custom"] = nil }
        do {
            let engine = RecipeEngine(paths: paths, wine: try requireWine())
            let bottle = try await engine.quickBottle()
            _ = try engine.runner.launch(bottle, executable: file)
        } catch { report(error) }
    }

    /// Ajoute tous les programmes d'un dossier (jeux déjà installés, disque externe…) sans les copier.
    func importFolder(_ dir: URL) async {
        jobs["custom"] = "Analyse de \(dir.lastPathComponent)…"
        defer { jobs["custom"] = nil }
        let scoped = dir.startAccessingSecurityScopedResource()
        defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
        do {
            let engine = RecipeEngine(paths: paths, wine: try requireWine())
            _ = try await engine.importFolder(dir) { msg in
                Task { @MainActor in if self.jobs["custom"] != nil { self.jobs["custom"] = msg } }
            }
            reloadApps()
        } catch { report(error) }
    }

    func addCustom(_ file: URL, name: String, kind: RecipeEngine.CustomKind = .auto) async {
        let key = "custom"
        jobs[key] = "Démarrage…"
        defer { jobs[key] = nil }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            let engine = RecipeEngine(paths: paths, wine: try requireWine())
            let (bottle, candidates) = try await engine.installCustom(file, name: name, kind: kind) { step in
                Task { @MainActor in if self.jobs[key] != nil { self.jobs[key] = step.label } }
            }
            if candidates.count == 1 {
                try finishCustom(name: name, bottle: bottle, exe: candidates[0])
            } else {
                customPick = CustomPick(name: name, bottle: bottle, candidates: candidates)
            }
        } catch { report(error) }
    }

    func finishCustom(name: String, bottle: Bottle, exe: URL) throws {
        _ = try RecipeEngine(paths: paths, wine: try requireWine()).register(name: name, bottle: bottle, exe: exe)
        customPick = nil
        reloadApps()
    }

    func cancelCustom(_ pick: CustomPick) async {
        customPick = nil
        try? await bottles.delete(pick.bottle.id, wine: wine)
    }

    // MARK: Lancement

    func launch(_ app: InstalledApp) {
        guard running[app.id] == nil else { return }
        do {
            guard let bottle = bottles.load(app.bottleID) else { throw CaveError.invalid("Bouteille manquante pour \(app.name).") }
            let exe = bottles.unixPath(app.exePath, in: bottle.id)
            guard FileManager.default.fileExists(atPath: exe.path) else { throw CaveError.executableNotFound(app.exePath) }
            let id = app.id
            let process = try WineRunner(wine: try requireWine(), bottles: bottles)
                .launch(bottle, executable: exe, arguments: app.arguments) { _ in
                    Task { @MainActor in self.running[id] = nil }
                }
            running[app.id] = process
            var updated = app
            updated.lastLaunchedAt = Date()
            try? library.update(updated)
            if let i = apps.firstIndex(where: { $0.id == app.id }) { apps[i] = updated }
        } catch { report(error) }
    }

    /// Ferme l'appli en arrêtant le wineserver de sa bouteille.
    func stop(_ app: InstalledApp) async {
        guard let wine, let bottle = bottles.load(app.bottleID) else { return }
        await WineRunner(wine: wine, bottles: bottles).killServer(bottle)
        running[app.id]?.terminate()
        running[app.id] = nil
    }

    func remove(_ app: InstalledApp) async {
        await stop(app)
        shortcuts.remove(for: app)
        do {
            try library.remove(app.id)
            // La bouteille n'est supprimée que si plus aucune appli ne l'utilise.
            if !library.load().contains(where: { $0.bottleID == app.bottleID }) {
                try await bottles.delete(app.bottleID, wine: wine)
            }
        } catch { report(error) }
        reloadApps()
    }

    func rename(_ app: InstalledApp, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != app.name else { return }
        var updated = app
        updated.name = trimmed
        try? library.update(updated)
        reloadApps()
    }

    // MARK: Raccourcis & outils

    func createShortcut(_ app: InstalledApp) async {
        do {
            let url = try await shortcuts.create(for: app, wine: try requireWine())
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { report(error) }
    }

    func revealDriveC(_ app: InstalledApp) {
        NSWorkspace.shared.open(bottles.driveC(app.bottleID))
    }

    func openTool(_ app: InstalledApp, _ tool: String) {
        do {
            guard let bottle = bottles.load(app.bottleID) else { return }
            try WineRunner(wine: try requireWine(), bottles: bottles).openTool(bottle, tool)
        } catch { report(error) }
    }

    func icon(for app: InstalledApp) -> NSImage? {
        if let cached = iconCache[app.id] { return cached }
        guard let url = bottles.iconURL(for: app), let image = NSImage(contentsOf: url) else { return nil }
        iconCache[app.id] = image
        return image
    }

    // MARK: Réglages de bouteille

    func bottle(for app: InstalledApp) -> Bottle? { bottles.load(app.bottleID) }

    func updateBottle(_ new: Bottle, for app: InstalledApp) async {
        guard let old = bottles.load(new.id) else { return }
        jobs[new.id] = "Application des réglages…"
        defer { jobs[new.id] = nil }
        do {
            let runner = WineRunner(wine: try requireWine(), bottles: bottles)
            try bottles.save(new)
            if old.windowsVersion != new.windowsVersion {
                try await runner.setWindowsVersion(new, new.windowsVersion)
            }
            if new.dxvk && !old.dxvk {
                jobs[new.id] = "Installation de DXVK…"
                try await Winetricks(paths: paths).install(["dxvk"], in: new, runner: runner)
            }
            if shortcuts.exists(for: app) {
                _ = try await shortcuts.create(for: app, wine: try requireWine())
            }
        } catch { report(error) }
    }

    func installVerbs(_ verbs: [String], for app: InstalledApp) async {
        guard let bottle = bottles.load(app.bottleID) else { return }
        jobs[bottle.id] = "winetricks \(verbs.joined(separator: " "))…"
        defer { jobs[bottle.id] = nil }
        do {
            try await Winetricks(paths: paths).install(verbs, in: bottle, runner: WineRunner(wine: try requireWine(), bottles: bottles))
        } catch { report(error) }
    }

    /// Dernières lignes des logs de la bouteille (lancement, installation, winetricks).
    func logs(for app: InstalledApp, maxLines: Int = 400) -> String {
        let names = ["run", "install", "winetricks", "setup"]
        var out: [String] = []
        for name in names {
            let url = bottles.log(app.bottleID, name)
            guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { continue }
            out.append("━━━ \(name).log ━━━")
            out.append(contentsOf: text.split(separator: "\n", omittingEmptySubsequences: false).suffix(maxLines / names.count).map(String.init))
        }
        return out.isEmpty ? "Aucun log pour l'instant." : out.joined(separator: "\n")
    }

    func revealLogs(_ app: InstalledApp) {
        NSWorkspace.shared.open(bottles.logsDirectory(app.bottleID))
    }
}
