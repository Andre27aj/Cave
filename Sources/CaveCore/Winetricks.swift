import Foundation

/// Installe les dépendances classiques (vcrun, dotnet, corefonts, dxvk…) via winetricks.
public struct Winetricks: Sendable {
    public let paths: CavePaths
    public init(paths: CavePaths = .default) { self.paths = paths }

    static let sourceURL = URL(string: "https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks")!

    var bundledScript: URL { paths.tools.appendingPathComponent("winetricks") }

    public func locate() -> URL? {
        let fm = FileManager.default
        let options = [bundledScript.path, "/opt/homebrew/bin/winetricks", "/usr/local/bin/winetricks"]
        return options.first(where: fm.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    /// cabextract est requis par beaucoup de verbes (vcrun*, corefonts…).
    /// Cherché dans le dossier Tools de Cave (scripts/install-cabextract.sh), le bundle, puis Homebrew.
    public static func cabextractLocations(_ paths: CavePaths = .default) -> [String] {
        var list = [paths.tools.appendingPathComponent("cabextract").path]
        if let helpers = Bundle.main.executableURL?.deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Helpers/cabextract") {
            list.append(helpers.path)
        }
        return list + ["/opt/homebrew/bin/cabextract", "/usr/local/bin/cabextract"]
    }

    public static var hasCabextract: Bool {
        cabextractLocations().contains(where: FileManager.default.isExecutableFile(atPath:))
    }

    public func ensureInstalled() async throws -> URL {
        if let existing = locate() { return existing }
        let (tmp, response) = try await URLSession.shared.download(from: Self.sourceURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CaveError.downloadFailed("winetricks")
        }
        try paths.ensure(paths.tools)
        try? FileManager.default.removeItem(at: bundledScript)
        try FileManager.default.moveItem(at: tmp, to: bundledScript)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundledScript.path)
        return bundledScript
    }

    public func install(_ verbs: [String], in bottle: Bottle, runner: WineRunner) async throws {
        let verbs = verbs.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !verbs.isEmpty else { return }
        let script = try await ensureInstalled()
        var env = runner.environment(for: bottle)
        env["WINETRICKS_LATEST_VERSION_CHECK"] = "disabled"
        // Rend visible le cabextract de Cave (Tools/ ou Helpers/) pour winetricks.
        let extraDirs = Self.cabextractLocations(paths).map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        env["PATH"] = (extraDirs + [env["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        try await Shell.run(script, ["-q", "--unattended"] + verbs, environment: env,
                            log: runner.bottles.log(bottle.id, "winetricks"), check: true)
        await runner.waitForServer(bottle)
        // Certains verbes (dotnet48…) passent la bouteille en Windows 7 sans la remettre : on restaure.
        try await runner.setWindowsVersion(bottle, bottle.windowsVersion)
        // Avec le vrai .NET, les fenêtres WPF restent blanches sous Wine : rendu logiciel.
        if verbs.contains(where: { $0.hasPrefix("dotnet") }) {
            try await runner.run(bottle, ["reg", "add", #"HKCU\Software\Microsoft\Avalon.Graphics"#,
                                          "/v", "DisableHWAcceleration", "/t", "REG_DWORD", "/d", "1", "/f"],
                                 logName: "setup", check: true)
            await runner.waitForServer(bottle)
        }
    }
}
