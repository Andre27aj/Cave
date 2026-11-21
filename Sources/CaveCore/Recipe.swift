import Foundation

public enum RecipeStatus: String, Codable, Sendable, CaseIterable {
    case works, partial, broken, untested

    public var emoji: String {
        switch self {
        case .works: "✅"
        case .partial: "⚠️"
        case .broken: "❌"
        case .untested: "❔"
        }
    }

    public var label: String {
        switch self {
        case .works: "Marche"
        case .partial: "Partiel"
        case .broken: "Ne marche pas"
        case .untested: "Non testé"
        }
    }
}

/// Décrit comment installer et configurer UNE appli. Format JSON en snake_case.
public struct Recipe: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var summary: String?
    public var category: String?
    public var homepage: URL?
    /// URL officielle de l'installeur. nil = appli déjà présente dans Wine ou installeur fourni par l'utilisateur.
    public var installerURL: URL?
    public var installerSHA256: String?
    public var installerArgs: [String]
    /// L'utilisateur doit fournir son propre installeur (logiciel payant, téléchargement derrière un compte…).
    public var userProvidesInstaller: Bool
    public var winetricks: [String]
    public var windowsVersion: String
    public var exePath: String
    public var arguments: [String]
    public var env: [String: String]
    public var dxvk: Bool
    public var status: RecipeStatus
    public var notes: String?

    enum CodingKeys: String, CodingKey {
        case id, name, summary, category, homepage, winetricks, env, dxvk, status, notes, arguments
        case installerURL = "installer_url"
        case installerSHA256 = "installer_sha256"
        case installerArgs = "installer_args"
        case userProvidesInstaller = "user_provides_installer"
        case windowsVersion = "windows_version"
        case exePath = "exe_path"
    }

    public init(id: String, name: String, summary: String? = nil, category: String? = nil, homepage: URL? = nil,
                installerURL: URL? = nil, installerSHA256: String? = nil, installerArgs: [String] = [],
                userProvidesInstaller: Bool = false, winetricks: [String] = [], windowsVersion: String = "win10",
                exePath: String, arguments: [String] = [], env: [String: String] = [:], dxvk: Bool = false,
                status: RecipeStatus = .untested, notes: String? = nil) {
        self.id = id; self.name = name; self.summary = summary; self.category = category; self.homepage = homepage
        self.installerURL = installerURL; self.installerSHA256 = installerSHA256; self.installerArgs = installerArgs
        self.userProvidesInstaller = userProvidesInstaller; self.winetricks = winetricks
        self.windowsVersion = windowsVersion; self.exePath = exePath; self.arguments = arguments
        self.env = env; self.dxvk = dxvk; self.status = status; self.notes = notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        homepage = try c.decodeIfPresent(URL.self, forKey: .homepage)
        installerURL = try c.decodeIfPresent(URL.self, forKey: .installerURL)
        installerSHA256 = try c.decodeIfPresent(String.self, forKey: .installerSHA256)
        installerArgs = try c.decodeIfPresent([String].self, forKey: .installerArgs) ?? []
        userProvidesInstaller = try c.decodeIfPresent(Bool.self, forKey: .userProvidesInstaller) ?? false
        winetricks = try c.decodeIfPresent([String].self, forKey: .winetricks) ?? []
        windowsVersion = try c.decodeIfPresent(String.self, forKey: .windowsVersion) ?? "win10"
        exePath = try c.decode(String.self, forKey: .exePath)
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        env = try c.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        dxvk = try c.decodeIfPresent(Bool.self, forKey: .dxvk) ?? false
        status = (try? c.decodeIfPresent(RecipeStatus.self, forKey: .status)) ?? .untested
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
    }

    /// Une recette sans installeur ni fichier utilisateur = appli fournie par Wine lui-même.
    public var isBuiltin: Bool { installerURL == nil && !userProvidesInstaller }
}

/// Charge le catalogue embarqué et, si configuré, un catalogue distant (repo GitHub).
public struct RecipeStore: Sendable {
    public let paths: CavePaths
    public init(paths: CavePaths = .default) { self.paths = paths }

    public static func decode(_ data: Data) throws -> [Recipe] {
        try JSONDecoder().decode([Recipe].self, from: data)
    }

    public func bundled() -> [Recipe] {
        let url = Bundle.main.url(forResource: "recipes", withExtension: "json")
            ?? Bundle.module.url(forResource: "recipes", withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        return (try? Self.decode(data)) ?? []
    }

    public func cachedRemote() -> [Recipe] {
        guard let data = try? Data(contentsOf: paths.remoteRecipesCache) else { return [] }
        return (try? Self.decode(data)) ?? []
    }

    /// Télécharge le catalogue distant (ex. raw.githubusercontent.com/<toi>/cave-recipes/main/recipes.json).
    public func fetchRemote(_ url: URL) async throws -> [Recipe] {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CaveError.downloadFailed(url.absoluteString)
        }
        let recipes = try Self.decode(data)
        try paths.ensure(paths.root)
        try data.write(to: paths.remoteRecipesCache, options: .atomic)
        return recipes
    }

    /// Catalogue final : le distant remplace l'embarqué à id égal.
    public static func merge(_ base: [Recipe], _ overrides: [Recipe]) -> [Recipe] {
        var byID = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        for r in overrides { byID[r.id] = r }
        return byID.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func all() -> [Recipe] { Self.merge(bundled(), cachedRemote()) }
}
