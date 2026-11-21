import Foundation

/// Une appli Windows installée, affichée dans la bibliothèque.
public struct InstalledApp: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var bottleID: String
    /// Chemin Windows ("C:/Program Files/…/app.exe").
    public var exePath: String
    public var arguments: [String]
    public var recipeID: String?
    /// Nom du PNG d'icône dans le dossier de la bouteille.
    public var iconFile: String?
    public var addedAt: Date
    public var lastLaunchedAt: Date?

    public init(id: UUID = UUID(), name: String, bottleID: String, exePath: String, arguments: [String] = [],
                recipeID: String? = nil, iconFile: String? = nil, addedAt: Date = Date(), lastLaunchedAt: Date? = nil) {
        self.id = id; self.name = name; self.bottleID = bottleID; self.exePath = exePath
        self.arguments = arguments; self.recipeID = recipeID; self.iconFile = iconFile
        self.addedAt = addedAt; self.lastLaunchedAt = lastLaunchedAt
    }
}

/// Persistance de la bibliothèque dans `library.json`.
public struct LibraryStore: Sendable {
    public let paths: CavePaths
    public init(paths: CavePaths = .default) { self.paths = paths }

    public func load() -> [InstalledApp] {
        guard let data = try? Data(contentsOf: paths.libraryFile) else { return [] }
        return (try? BottleManager.decoder.decode([InstalledApp].self, from: data)) ?? []
    }

    public func save(_ apps: [InstalledApp]) throws {
        try paths.ensure(paths.root)
        try BottleManager.encoder.encode(apps).write(to: paths.libraryFile, options: .atomic)
    }

    public func add(_ app: InstalledApp) throws {
        var apps = load()
        apps.removeAll { $0.id == app.id }
        apps.append(app)
        try save(apps)
    }

    public func update(_ app: InstalledApp) throws {
        var apps = load()
        if let i = apps.firstIndex(where: { $0.id == app.id }) { apps[i] = app } else { apps.append(app) }
        try save(apps)
    }

    public func remove(_ id: UUID) throws {
        try save(load().filter { $0.id != id })
    }
}

extension BottleManager {
    public func iconURL(for app: InstalledApp) -> URL? {
        app.iconFile.map { directory(app.bottleID).appendingPathComponent($0) }
    }

    /// Extrait l'icône de l'exe dans le dossier de la bouteille et renvoie le nom du fichier.
    public func extractIcon(exe: URL, bottleID: String, name: String) -> String? {
        let file = "icon-\(name.slug).png"
        return PEIcon.extractPNG(from: exe, to: directory(bottleID).appendingPathComponent(file)) ? file : nil
    }
}
