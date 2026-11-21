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

    public enum CustomKind: Sendable { case installer, portable }

    /// Installe un `.exe`/`.msi` glissé-déposé. Renvoie la bouteille et les exe candidats trouvés.
    public func installCustom(_ file: URL, name: String, kind: CustomKind,
                              progress: Progress = { _ in }) async throws -> (Bottle, [URL]) {
        progress(.creatingBottle)
        let bottle = try await bottles.create(name: name, wine: wine)
        do {
            switch kind {
            case .portable:
                let dir = bottles.driveC(bottle.id).appendingPathComponent("Program Files/\(name)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dest = dir.appendingPathComponent(file.lastPathComponent)
                try FileManager.default.copyItem(at: file, to: dest)
                return (bottle, [dest])
            case .installer:
                let scanner = ProgramScanner(bottles: bottles)
                let before = scanner.scan(bottle.id)
                progress(.installing)
                _ = try await runner.runInstaller(bottle, file: file, args: [])
                progress(.scanning)
                let found = scanner.newExecutables(bottle.id, before: before)
                return (bottle, found.isEmpty ? scanner.scan(bottle.id) : found)
            }
        } catch {
            try? await bottles.delete(bottle.id, wine: wine)
            throw error
        }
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
