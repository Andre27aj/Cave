import Foundation

/// Une installation de Wine utilisable (dossier `bin` contenant `wine` et `wineserver`).
public struct WineInstallation: Sendable, Hashable, Codable {
    public let binDirectory: URL
    public var wine: URL { binDirectory.appendingPathComponent("wine") }
    public var wineserver: URL { binDirectory.appendingPathComponent("wineserver") }
    /// Dossier qui contient éventuellement les `.dylib` (MoltenVK, etc.).
    public var libDirectory: URL { binDirectory.deletingLastPathComponent().appendingPathComponent("lib") }

    public init(binDirectory: URL) { self.binDirectory = binDirectory }

    public func version() async -> String? {
        guard let r = try? await Shell.run(wine, ["--version"]), r.status == 0 else { return nil }
        return r.output.split(separator: "\n").last.map { String($0).trimmingCharacters(in: .whitespaces) }
    }
}

public enum WineLocator {
    /// Ordre de recherche : Wine embarqué par Cave, puis builds Gcenx/WineHQ, puis Homebrew.
    public static func candidates(paths: CavePaths) -> [URL] {
        var dirs: [URL] = []
        if let custom = ProcessInfo.processInfo.environment["CAVE_WINE_BIN"] {
            dirs.append(URL(fileURLWithPath: custom))
        }
        dirs += embeddedBinDirectories(in: paths.wine)
        for app in ["Wine Stable", "Wine Devel", "Wine Staging"] {
            for base in ["/Applications", NSHomeDirectory() + "/Applications"] {
                dirs.append(URL(fileURLWithPath: "\(base)/\(app).app/Contents/Resources/wine/bin"))
            }
        }
        dirs.append(URL(fileURLWithPath: "/opt/homebrew/bin"))
        dirs.append(URL(fileURLWithPath: "/usr/local/bin"))
        return dirs
    }

    public static func find(paths: CavePaths = .default) -> WineInstallation? {
        let fm = FileManager.default
        for dir in candidates(paths: paths) {
            let wine = dir.appendingPathComponent("wine")
            if fm.isExecutableFile(atPath: wine.path) {
                // Résout les liens symboliques (/usr/local/bin/wine -> .app)
                let resolved = wine.resolvingSymlinksInPath().deletingLastPathComponent()
                return WineInstallation(binDirectory: resolved)
            }
        }
        return nil
    }

    /// Cherche `*/bin/wine` dans le dossier Wine embarqué (structure d'une archive Gcenx).
    static func embeddedBinDirectories(in root: URL) -> [URL] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walker {
            if url.pathComponents.count - root.pathComponents.count > 6 { walker.skipDescendants(); continue }
            if url.lastPathComponent == "wine", url.deletingLastPathComponent().lastPathComponent == "bin",
               fm.isExecutableFile(atPath: url.path) {
                found.append(url.deletingLastPathComponent())
            }
        }
        return found
    }
}

/// Télécharge un build Wine pour macOS depuis github.com/Gcenx/macOS_Wine_builds.
public struct WineDownloader: Sendable {
    public let paths: CavePaths
    public init(paths: CavePaths = .default) { self.paths = paths }

    struct Release: Decodable { let tag_name: String; let assets: [Asset] }
    struct Asset: Decodable { let name: String; let browser_download_url: URL; let size: Int }

    /// Choisit la dernière archive `wine-stable` disponible, sinon `wine-devel`.
    func pickAsset() async throws -> Asset {
        let api = URL(string: "https://api.github.com/repos/Gcenx/macOS_Wine_builds/releases?per_page=30")!
        var request = URLRequest(url: api)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: request)
        let releases = try JSONDecoder().decode([Release].self, from: data)
        let assets = releases.flatMap(\.assets).filter { $0.name.hasSuffix("-osx64.tar.xz") }
        if let stable = assets.first(where: { $0.name.hasPrefix("wine-stable") }) { return stable }
        if let devel = assets.first(where: { $0.name.hasPrefix("wine-devel") }) { return devel }
        throw CaveError.downloadFailed("aucune archive Wine trouvée sur Gcenx/macOS_Wine_builds")
    }

    public func install(progress: (@Sendable (String) -> Void)? = nil) async throws -> WineInstallation {
        let asset = try await pickAsset()
        progress?("Téléchargement de \(asset.name) (\(asset.size / 1_000_000) Mo)…")
        let (tmp, response) = try await URLSession.shared.download(from: asset.browser_download_url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CaveError.downloadFailed(asset.browser_download_url.absoluteString)
        }
        progress?("Extraction…")
        let dest = try paths.ensure(paths.wine)
        try await Shell.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xJf", tmp.path, "-C", dest.path], check: true)
        try? FileManager.default.removeItem(at: tmp)
        // Retire l'attribut de quarantaine pour que macOS laisse s'exécuter les binaires.
        _ = try? await Shell.run(URL(fileURLWithPath: "/usr/bin/xattr"), ["-dr", "com.apple.quarantine", dest.path])
        guard let bin = WineLocator.embeddedBinDirectories(in: dest).first else {
            throw CaveError.downloadFailed("archive extraite mais binaire wine introuvable")
        }
        return WineInstallation(binDirectory: bin)
    }
}
