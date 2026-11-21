import Foundation

/// Une bouteille = un préfixe Wine isolé (faux C:\, registre, DLL). Une par appli.
public struct Bottle: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var windowsVersion: String
    public var dxvk: Bool
    public var env: [String: String]
    public var createdAt: Date

    public init(id: String, name: String, windowsVersion: String = "win10", dxvk: Bool = false,
                env: [String: String] = [:], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.windowsVersion = windowsVersion
        self.dxvk = dxvk
        self.env = env
        self.createdAt = createdAt
    }

    public static let windowsVersions = ["win11", "win10", "win81", "win8", "win7", "winxp"]
}

public struct BottleManager: Sendable {
    public let paths: CavePaths
    public init(paths: CavePaths = .default) { self.paths = paths }

    public func directory(_ id: String) -> URL { paths.bottles.appendingPathComponent(id, isDirectory: true) }
    public func prefix(_ id: String) -> URL { directory(id).appendingPathComponent("prefix", isDirectory: true) }
    public func driveC(_ id: String) -> URL { prefix(id).appendingPathComponent("drive_c", isDirectory: true) }
    public func logsDirectory(_ id: String) -> URL { directory(id).appendingPathComponent("logs", isDirectory: true) }
    public func log(_ id: String, _ name: String = "wine") -> URL { logsDirectory(id).appendingPathComponent("\(name).log") }
    func metadataFile(_ id: String) -> URL { directory(id).appendingPathComponent("bottle.json") }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public func list() -> [Bottle] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: paths.bottles, includingPropertiesForKeys: nil) else { return [] }
        return items.compactMap { load($0.lastPathComponent) }.sorted { $0.createdAt < $1.createdAt }
    }

    public func load(_ id: String) -> Bottle? {
        guard let data = try? Data(contentsOf: metadataFile(id)) else { return nil }
        return try? Self.decoder.decode(Bottle.self, from: data)
    }

    public func save(_ bottle: Bottle) throws {
        try paths.ensure(directory(bottle.id))
        try Self.encoder.encode(bottle).write(to: metadataFile(bottle.id), options: .atomic)
    }

    /// Identifiant unique dérivé du nom ("Notepad++" -> "notepad", "notepad-2", …).
    public func uniqueID(for name: String) -> String {
        let base = name.slug
        var candidate = base
        var n = 2
        while FileManager.default.fileExists(atPath: directory(candidate).path) {
            candidate = "\(base)-\(n)"
            n += 1
        }
        return candidate
    }

    /// Crée le dossier, écrit les métadonnées puis initialise le préfixe avec `wineboot`.
    public func create(name: String, id: String? = nil, windowsVersion: String = "win10",
                       wine: WineInstallation) async throws -> Bottle {
        let bottle = Bottle(id: id ?? uniqueID(for: name), name: name, windowsVersion: windowsVersion)
        try save(bottle)
        try paths.ensure(logsDirectory(bottle.id))
        let runner = WineRunner(wine: wine, bottles: self)
        try await runner.wineboot(bottle)
        if windowsVersion != "win10" {
            try await runner.setWindowsVersion(bottle, windowsVersion)
        }
        return bottle
    }

    public func delete(_ id: String, wine: WineInstallation?) async throws {
        if let wine, let bottle = load(id) {
            await WineRunner(wine: wine, bottles: self).killServer(bottle)
        }
        try FileManager.default.removeItem(at: directory(id))
    }

    // MARK: Conversion de chemins

    /// "C:/Program Files/App/app.exe" ou "C:\\Program Files\\…" -> URL dans drive_c.
    public func unixPath(_ windowsPath: String, in bottleID: String) -> URL {
        var p = windowsPath.replacingOccurrences(of: "\\", with: "/")
        if p.count >= 2, p[p.index(after: p.startIndex)] == ":" {
            let drive = p.prefix(1).lowercased()
            p.removeFirst(2)
            while p.hasPrefix("/") { p.removeFirst() }
            if drive == "z" { return URL(fileURLWithPath: "/" + p) }   // Z: = racine du Mac
            let root = drive == "c" ? driveC(bottleID) : prefix(bottleID).appendingPathComponent("dosdevices/\(drive):")
            return p.isEmpty ? root : root.appendingPathComponent(p)
        }
        return URL(fileURLWithPath: p)
    }

    /// URL dans drive_c -> "C:/…". Renvoie nil si le fichier n'est pas dans la bouteille.
    public func windowsPath(_ url: URL, in bottleID: String) -> String? {
        let base = driveC(bottleID).standardizedFileURL.resolvingSymlinksInPath().path
        let full = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard full.hasPrefix(base) else { return nil }
        let rel = full.dropFirst(base.count).drop(while: { $0 == "/" })
        return "C:/" + rel
    }
}
