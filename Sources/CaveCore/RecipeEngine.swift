import Foundation
import CryptoKit

public enum InstallStep: Sendable, Equatable {
    case creatingBottle
    case configuring(String)
    case winetricks([String])
    case downloading(String)
    case installing
    case scanning
    case done

    public var label: String {
        switch self {
        case .creatingBottle: "Création de la bouteille…"
        case let .configuring(v): "Configuration (\(v))…"
        case let .winetricks(verbs): "Dépendances : \(verbs.joined(separator: ", "))…"
        case let .downloading(name): "Téléchargement de \(name)…"
        case .installing: "Installation…"
        case .scanning: "Recherche de l'exécutable…"
        case .done: "Terminé"
        }
    }
}

/// Exécute une recette de bout en bout :
/// bouteille → réglages → dépendances → installeur → enregistrement dans la bibliothèque.
public struct RecipeEngine: Sendable {
    public let paths: CavePaths
    public let wine: WineInstallation
    public let bottles: BottleManager
    public let runner: WineRunner
    public let winetricks: Winetricks
    public let library: LibraryStore

    public init(paths: CavePaths = .default, wine: WineInstallation) {
        self.paths = paths
        self.wine = wine
        self.bottles = BottleManager(paths: paths)
        self.runner = WineRunner(wine: wine, bottles: bottles)
        self.winetricks = Winetricks(paths: paths)
        self.library = LibraryStore(paths: paths)
    }

    public typealias Progress = @Sendable (InstallStep) -> Void

    public func install(_ recipe: Recipe, userInstaller: URL? = nil, progress: Progress = { _ in }) async throws -> InstalledApp {
        if recipe.userProvidesInstaller && userInstaller == nil {
            throw CaveError.installerRequired(recipe.name)
        }

        progress(.creatingBottle)
        var bottle = try await bottles.create(name: recipe.name, windowsVersion: recipe.windowsVersion, wine: wine)
        do {
            bottle.env = recipe.env
            bottle.dxvk = recipe.dxvk
            try bottles.save(bottle)

            var verbs = recipe.winetricks
            if recipe.dxvk && !verbs.contains("dxvk") { verbs.append("dxvk") }
            if !verbs.isEmpty {
                progress(.winetricks(verbs))
                try await winetricks.install(verbs, in: bottle, runner: runner)
            }

            if let installer = try await obtainInstaller(recipe, userInstaller: userInstaller, progress: progress) {
                progress(.installing)
                let status = try await runner.runInstaller(bottle, file: installer, args: recipe.installerArgs)
                // Beaucoup d'installeurs renvoient un code non nul même en cas de succès : on vérifie le résultat.
                if status != 0 {
                    try? "installer exit code \(status)\n".appendLine(to: bottles.log(bottle.id, "install"))
                }
            }

            progress(.scanning)
            let exe = bottles.unixPath(recipe.exePath, in: bottle.id)
            guard FileManager.default.fileExists(atPath: exe.path) else {
                throw CaveError.executableNotFound(recipe.exePath)
            }
            let app = InstalledApp(
                name: recipe.name, bottleID: bottle.id, exePath: recipe.exePath, arguments: recipe.arguments,
                recipeID: recipe.id, iconFile: bottles.extractIcon(exe: exe, bottleID: bottle.id, name: recipe.name)
            )
            try library.add(app)
            progress(.done)
            return app
        } catch {
            // Pas de bouteille orpheline en cas d'échec ; le log est conservé dans le cache.
            preserveLogs(bottle)
            try? await bottles.delete(bottle.id, wine: wine)
            throw error
        }
    }

    /// Télécharge (avec cache + vérification SHA-256) ou utilise le fichier fourni.
    func obtainInstaller(_ recipe: Recipe, userInstaller: URL?, progress: Progress) async throws -> URL? {
        if let userInstaller { return userInstaller }
        guard let url = recipe.installerURL else { return nil }
        let dir = try paths.ensure(paths.downloads.appendingPathComponent(recipe.id))
        let dest = dir.appendingPathComponent(url.lastPathComponent.isEmpty ? "setup.exe" : url.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path), (try? verify(dest, recipe.installerSHA256)) != nil {
            return dest
        }
        progress(.downloading(dest.lastPathComponent))
        let (tmp, response) = try await URLSession.shared.download(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw CaveError.downloadFailed("\(url.absoluteString) (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0))")
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        try verify(dest, recipe.installerSHA256)
        return dest
    }

    func verify(_ file: URL, _ expected: String?) throws {
        guard let expected, !expected.isEmpty else { return }
        let digest = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
        let actual = digest.map { String(format: "%02x", $0) }.joined()
        guard actual.lowercased() == expected.lowercased() else {
            try? FileManager.default.removeItem(at: file)
            throw CaveError.checksumMismatch(expected: expected, actual: actual)
        }
    }

    func preserveLogs(_ bottle: Bottle) {
        let src = bottles.logsDirectory(bottle.id)
        let dest = paths.cache.appendingPathComponent("failed-logs/\(bottle.id)-\(Int(Date().timeIntervalSince1970))")
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: src, to: dest)
    }

    // MARK: Appli hors catalogue

    public enum CustomKind: Sendable { case auto, installer, portable, archive }

    /// Installe n'importe quel fichier Windows (installeur, exe portable, .zip, .bat).
    /// Renvoie la bouteille et les exe candidats, les plus probables d'abord.
    public func installCustom(_ file: URL, name: String, kind: CustomKind = .auto,
                              progress: Progress = { _ in }) async throws -> (Bottle, [URL]) {
        let info = FileInspector.inspect(file)
        let resolved: CustomKind
        switch kind {
        case .auto:
            switch info.kind {
            case .installer: resolved = .installer
            case .archive: resolved = .archive
            default: resolved = .portable
            }
        default: resolved = kind
        }

        progress(.creatingBottle)
        let bottle = try await bottles.create(name: name, wine: wine)
        do {
            let scanner = ProgramScanner(bottles: bottles)
            let appDir = bottles.driveC(bottle.id).appendingPathComponent("Program Files/\(name)")
            switch resolved {
            case .portable, .auto:
                try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
                if Self.isSelfContainedFolder(file.deletingLastPathComponent()) {
                    // L'exe a besoin de ses DLL et données : on copie tout le dossier.
                    try Self.copyContents(of: file.deletingLastPathComponent(), to: appDir)
                } else {
                    try FileManager.default.copyItem(at: file, to: appDir.appendingPathComponent(file.lastPathComponent))
                }
                let main = appDir.appendingPathComponent(file.lastPathComponent)
                let others = ProgramScanner.rank(scanner.scan(folder: appDir), name: name).filter { $0 != main }
                return (bottle, [main] + others)

            case .archive:
                progress(.configuring("extraction"))
                let tmp = paths.cache.appendingPathComponent("extract/\(bottle.id)")
                try? FileManager.default.removeItem(at: tmp)
                try paths.ensure(tmp)
                defer { try? FileManager.default.removeItem(at: tmp) }
                try await Shell.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", file.path, tmp.path], check: true)
                let root = Self.singleSubfolder(tmp) ?? tmp
                if let setup = Self.findInstaller(in: root) {
                    let before = scanner.scan(bottle.id)
                    progress(.installing)
                    _ = try await runner.runInstaller(bottle, file: setup, args: [])
                    progress(.scanning)
                    let found = scanner.newExecutables(bottle.id, before: before)
                    return (bottle, ProgramScanner.rank(found.isEmpty ? scanner.scan(bottle.id) : found, name: name))
                }
                try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
                try Self.copyContents(of: root, to: appDir)
                progress(.scanning)
                return (bottle, ProgramScanner.rank(scanner.scan(folder: appDir), name: name))

            case .installer:
                let before = scanner.scan(bottle.id)
                progress(.installing)
                _ = try await runner.runInstaller(bottle, file: file, args: [])
                progress(.scanning)
                let found = scanner.newExecutables(bottle.id, before: before)
                return (bottle, ProgramScanner.rank(found.isEmpty ? scanner.scan(bottle.id) : found, name: name))
            }
        } catch {
            preserveLogs(bottle)
            try? await bottles.delete(bottle.id, wine: wine)
            throw error
        }
    }

    /// Un dossier "à soi" (pas Téléchargements/Bureau) qui contient des DLL ou des données à côté de l'exe.
    static func isSelfContainedFolder(_ dir: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let generic = ["", "/Downloads", "/Desktop", "/Documents", "/Téléchargements"].map { home + $0 }
        if generic.contains(dir.standardizedFileURL.path) || dir.path == "/" { return false }
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return false }
        if items.count > 500 { return false }
        return items.contains { ["dll", "pak", "dat", "ini", "cfg"].contains($0.pathExtension.lowercased()) || $0.hasDirectoryPath }
    }

    static func copyContents(of src: URL, to dest: URL) throws {
        let fm = FileManager.default
        for item in try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil) {
            let target = dest.appendingPathComponent(item.lastPathComponent)
            try? fm.removeItem(at: target)
            try fm.copyItem(at: item, to: target)
        }
    }

    /// Une archive qui ne contient qu'un dossier : on descend dedans.
    static func singleSubfolder(_ dir: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?
            .filter { $0.lastPathComponent != "__MACOSX" } ?? []
        guard items.count == 1, items[0].hasDirectoryPath else { return nil }
        return items[0]
    }

    /// Installeur à la racine d'une archive (setup.exe, *.msi).
    static func findInstaller(in dir: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        if let msi = items.first(where: { $0.pathExtension.lowercased() == "msi" }) { return msi }
        let exes = items.filter { $0.pathExtension.lowercased() == "exe" }
        if exes.count <= 2, let setup = exes.first(where: { FileInspector.inspect($0).isInstaller }) { return setup }
        return nil
    }

    // MARK: Import d'un dossier (jeux/applis déjà installés ailleurs)

    /// Ajoute chaque sous-dossier contenant un `.exe` comme appli, sans rien copier :
    /// les programmes restent où ils sont (lancés via le lecteur Z:) et partagent une bouteille.
    public func importFolder(_ dir: URL, progress: @Sendable (String) -> Void = { _ in }) async throws -> [InstalledApp] {
        let fm = FileManager.default
        let scanner = ProgramScanner(bottles: bottles)
        var entries: [(name: String, exe: URL)] = []
        let subs = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        for sub in subs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where sub.hasDirectoryPath {
            let name = sub.lastPathComponent
            let candidates = ProgramScanner.rank(scanner.scan(folder: sub).filter { !FileInspector.inspect($0).isInstaller }, name: name)
            if let exe = candidates.first { entries.append((name, exe)) }
        }
        // Le dossier lui-même est peut-être une appli.
        if entries.isEmpty, let exe = ProgramScanner.rank(scanner.scan(folder: dir), name: dir.lastPathComponent).first {
            entries.append((dir.lastPathComponent, exe))
        }
        guard !entries.isEmpty else { throw CaveError.invalid("Aucun programme Windows trouvé dans \(dir.lastPathComponent).") }

        progress("Création de la bouteille…")
        let bottle = try await bottles.create(name: dir.lastPathComponent, wine: wine)
        var added: [InstalledApp] = []
        for entry in entries {
            progress("Ajout de \(entry.name)…")
            added.append(try registerExternal(name: entry.name, bottle: bottle, exe: entry.exe))
        }
        return added
    }

    /// Enregistre un exe situé hors de la bouteille (chemin Z:\…), sans le copier.
    public func registerExternal(name: String, bottle: Bottle, exe: URL) throws -> InstalledApp {
        let winPath = "Z:" + exe.standardizedFileURL.path
        let app = InstalledApp(name: name, bottleID: bottle.id, exePath: winPath,
                               iconFile: bottles.extractIcon(exe: exe, bottleID: bottle.id, name: name))
        try library.add(app)
        return app
    }

    // MARK: Lancement rapide (sans ajouter à la bibliothèque)

    public static let quickBottleID = "lancement-rapide"

    /// Bouteille partagée pour ouvrir un exe une fois, sans l'installer.
    public func quickBottle() async throws -> Bottle {
        if let b = bottles.load(Self.quickBottleID) { return b }
        return try await bottles.create(name: "Lancement rapide", id: Self.quickBottleID, wine: wine)
    }

    /// Enregistre l'exe choisi par l'utilisateur dans la bibliothèque.
    public func register(name: String, bottle: Bottle, exe: URL) throws -> InstalledApp {
        guard let winPath = bottles.windowsPath(exe, in: bottle.id) else {
            throw CaveError.invalid("L'exécutable doit être dans la bouteille \(bottle.name).")
        }
        let app = InstalledApp(name: name, bottleID: bottle.id, exePath: winPath,
                               iconFile: bottles.extractIcon(exe: exe, bottleID: bottle.id, name: name))
        try library.add(app)
        return app
    }
}

extension String {
    func appendLine(to url: URL) throws {
        let handle = Shell.openLog(url)
        handle?.write(Data(utf8))
        try handle?.close()
    }
}
