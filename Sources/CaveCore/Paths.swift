import Foundation

/// Tous les emplacements disque utilisés par Cave.
/// `CAVE_HOME` permet de rediriger la racine (tests, CLI).
public struct CavePaths: Sendable {
    public let root: URL
    public let cache: URL
    public let shortcuts: URL

    public init(root: URL, cache: URL? = nil, shortcuts: URL? = nil) {
        self.root = root
        self.cache = cache ?? root.appendingPathComponent("Cache")
        self.shortcuts = shortcuts ?? root.appendingPathComponent("Shortcuts")
    }

    public static var `default`: CavePaths {
        let fm = FileManager.default
        if let custom = ProcessInfo.processInfo.environment["CAVE_HOME"], !custom.isEmpty {
            return CavePaths(root: URL(fileURLWithPath: custom, isDirectory: true))
        }
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let home = fm.homeDirectoryForCurrentUser
        return CavePaths(
            root: support.appendingPathComponent("Cave", isDirectory: true),
            cache: caches.appendingPathComponent("Cave", isDirectory: true),
            shortcuts: home.appendingPathComponent("Applications/Cave", isDirectory: true)
        )
    }

    public var bottles: URL { root.appendingPathComponent("Bottles", isDirectory: true) }
    public var wine: URL { root.appendingPathComponent("Wine", isDirectory: true) }
    public var tools: URL { root.appendingPathComponent("Tools", isDirectory: true) }
    public var downloads: URL { cache.appendingPathComponent("Downloads", isDirectory: true) }
    public var libraryFile: URL { root.appendingPathComponent("library.json") }
    public var remoteRecipesCache: URL { root.appendingPathComponent("recipes-remote.json") }

    @discardableResult
    public func ensure(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

extension String {
    /// "Notepad++ 8" -> "notepad-8"
    public var slug: String {
        let folded = folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        var out = ""
        var lastDash = false
        for ch in folded {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch)
                lastDash = false
            } else if !lastDash && !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "app" : out
    }

    /// Échappement pour un script shell entre apostrophes.
    var shellQuoted: String { "'" + replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
