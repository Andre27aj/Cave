import Foundation

/// Trouve les `.exe` installés dans une bouteille (Program Files, AppData\Local\Programs…).
public struct ProgramScanner: Sendable {
    public let bottles: BottleManager
    public init(bottles: BottleManager) { self.bottles = bottles }

    /// Noms d'exe qui ne sont presque jamais l'appli principale.
    static let noise = ["unins", "uninst", "setup", "install", "update", "crash", "helper", "report",
                        "vcredist", "dxsetup", "elevate", "repair", "register", "service", "gup.exe"]

    static func isLikelyApp(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        guard name.hasSuffix(".exe") else { return false }
        return !noise.contains(where: name.contains)
    }

    func roots(_ bottleID: String) -> [URL] {
        let c = bottles.driveC(bottleID)
        var roots = [c.appendingPathComponent("Program Files"), c.appendingPathComponent("Program Files (x86)")]
        if let users = try? FileManager.default.contentsOfDirectory(at: c.appendingPathComponent("users"), includingPropertiesForKeys: nil) {
            roots += users.map { $0.appendingPathComponent("AppData/Local/Programs") }
        }
        return roots
    }

    /// Wine pré-remplit Program Files avec ses propres outils : on les ignore.
    static let wineBuiltins: Set<String> = ["common files", "internet explorer", "windows media player",
                                            "windows nt", "windows defender", "windows mail", "windows photo viewer"]

    /// Tous les `.exe` probables, les moins profonds d'abord.
    public func scan(_ bottleID: String) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []
        for root in roots(bottleID) where fm.fileExists(atPath: root.path) {
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                             options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker {
                let depth = url.pathComponents.count - root.pathComponents.count
                if depth == 1, Self.wineBuiltins.contains(url.lastPathComponent.lowercased()) {
                    walker.skipDescendants(); continue
                }
                if depth > 5 { walker.skipDescendants(); continue }
                if Self.isLikelyApp(url) { results.append(url) }
            }
        }
        return results.sorted {
            ($0.pathComponents.count, $0.path.lowercased()) < ($1.pathComponents.count, $1.path.lowercased())
        }
    }

    /// Exe apparus entre deux scans (utile après un installeur inconnu).
    public func newExecutables(_ bottleID: String, before: [URL]) -> [URL] {
        let old = Set(before.map(\.path))
        return scan(bottleID).filter { !old.contains($0.path) }
    }
}
