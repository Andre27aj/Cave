import Foundation
import ImageIO

/// Crée un vrai bundle `.app` par appli Windows : elle se lance depuis le Dock, Spotlight, le Launchpad.
///
/// Le bundle contient un petit script shell qui appelle Wine avec l'environnement de la bouteille,
/// et une icône `.icns` générée à partir de l'icône de l'exe.
public struct ShortcutMaker: Sendable {
    public let paths: CavePaths
    public let bottles: BottleManager

    public init(paths: CavePaths = .default) {
        self.paths = paths
        self.bottles = BottleManager(paths: paths)
    }

    public func bundleURL(for app: InstalledApp) -> URL {
        let safe = app.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return paths.shortcuts.appendingPathComponent("\(safe).app", isDirectory: true)
    }

    public func exists(for app: InstalledApp) -> Bool {
        FileManager.default.fileExists(atPath: bundleURL(for: app).path)
    }

    static let forwardedEnv = ["WINEPREFIX", "WINEDEBUG", "WINEDLLOVERRIDES", "MVK_CONFIG_LOG_LEVEL", "WINE", "WINESERVER"]

    func script(for app: InstalledApp, bottle: Bottle, wine: WineInstallation) -> String {
        let runner = WineRunner(wine: wine, bottles: bottles)
        let env = runner.environment(for: bottle)
        let exe = bottles.unixPath(app.exePath, in: bottle.id)
        var keys = Self.forwardedEnv + bottle.env.keys.sorted()
        keys = keys.filter { env[$0] != nil }
        let exports = keys.map { "export \($0)=\(env[$0]!.shellQuoted)" }.joined(separator: "\n")
        let args = WineRunner.wineArguments(for: exe, args: app.arguments).map(\.shellQuoted).joined(separator: " ")
        let log = bottles.log(bottle.id, "run").path
        return """
        #!/bin/sh
        # Généré par Cave — lance « \(app.name) » via Wine.
        \(exports)
        export PATH=\("\(wine.binDirectory.path):/opt/homebrew/bin:/usr/local/bin".shellQuoted):"$PATH"
        if [ ! -x \(wine.wine.path.shellQuoted) ]; then
          osascript -e 'display alert "Wine est introuvable" message "Ouvre Cave pour réinstaller Wine."'
          exit 1
        fi
        cd \(exe.deletingLastPathComponent().path.shellQuoted) || exit 1
        echo "=== Lancement depuis le raccourci [$(date)] ===" >> \(log.shellQuoted)
        exec \(wine.wine.path.shellQuoted) \(args) >> \(log.shellQuoted) 2>&1

        """
    }

    func infoPlist(for app: InstalledApp) -> [String: Any] {
        [
            "CFBundleName": app.name,
            "CFBundleDisplayName": app.name,
            "CFBundleIdentifier": "app.cave.shortcut.\(app.bottleID)",
            "CFBundleExecutable": "launcher",
            "CFBundleIconFile": "AppIcon",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "14.0",
            "NSHighResolutionCapable": true,
            "CaveAppID": app.id.uuidString,
        ]
    }

    @discardableResult
    public func create(for app: InstalledApp, wine: WineInstallation) async throws -> URL {
        guard let bottle = bottles.load(app.bottleID) else {
            throw CaveError.invalid("Bouteille \(app.bottleID) introuvable.")
        }
        let fm = FileManager.default
        let bundle = bundleURL(for: app)
        try? fm.removeItem(at: bundle)
        let contents = bundle.appendingPathComponent("Contents")
        let macOS = contents.appendingPathComponent("MacOS")
        let resources = contents.appendingPathComponent("Resources")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)

        let launcher = macOS.appendingPathComponent("launcher")
        try script(for: app, bottle: bottle, wine: wine).write(to: launcher, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)

        let plist = try PropertyListSerialization.data(fromPropertyList: infoPlist(for: app), format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))

        if let png = bottles.iconURL(for: app), fm.fileExists(atPath: png.path) {
            try? await makeICNS(from: png, to: resources.appendingPathComponent("AppIcon.icns"))
        }
        // Prévient Finder/Dock/Spotlight du nouveau bundle.
        _ = try? await Shell.run(URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"),
                                 ["-f", bundle.path])
        return bundle
    }

    public func remove(for app: InstalledApp) {
        try? FileManager.default.removeItem(at: bundleURL(for: app))
    }

    /// PNG -> .iconset (toutes les tailles) -> .icns via `iconutil`.
    func makeICNS(from png: URL, to icns: URL) async throws {
        guard let src = CGImageSourceCreateWithURL(png as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("cave-\(UUID().uuidString).iconset")
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: iconset) }
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = size * scale
                guard let scaled = PEIcon.resized(image, to: px) else { continue }
                let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
                _ = PEIcon.writePNG(scaled, to: iconset.appendingPathComponent(name))
            }
        }
        try await Shell.run(URL(fileURLWithPath: "/usr/bin/iconutil"), ["-c", "icns", iconset.path, "-o", icns.path], check: true)
    }
}
