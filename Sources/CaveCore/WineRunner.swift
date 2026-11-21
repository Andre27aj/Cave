import Foundation

/// Pilote Wine pour une bouteille donnée : environnement, lancement, installation, réglages.
public struct WineRunner: Sendable {
    public let wine: WineInstallation
    public let bottles: BottleManager

    public init(wine: WineInstallation, bottles: BottleManager) {
        self.wine = wine
        self.bottles = bottles
    }

    /// DLL Direct3D remplacées par DXVK (natives d'abord, builtin en secours).
    public static let dxvkOverrides = "d3d9,d3d10core,d3d11,dxgi=n,b"

    public func environment(for bottle: Bottle, debug: Bool = false, extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["WINEPREFIX"] = bottles.prefix(bottle.id).path
        env["WINEDEBUG"] = debug ? "warn+all" : "-all"
        env["MVK_CONFIG_LOG_LEVEL"] = debug ? "2" : "0"
        env["WINEDLLOVERRIDES"] = bottle.dxvk ? Self.dxvkOverrides : "winemenubuilder.exe=d"
        if bottle.dxvk { env["WINEDLLOVERRIDES"]! += ";winemenubuilder.exe=d" }
        let extraPath = [wine.binDirectory.path, "/opt/homebrew/bin", "/usr/local/bin"].joined(separator: ":")
        env["PATH"] = extraPath + ":" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        env["WINE"] = wine.wine.path
        env["WINESERVER"] = wine.wineserver.path
        for (k, v) in bottle.env { env[k] = v }
        for (k, v) in extra { env[k] = v }
        return env
    }

    /// Arguments wine pour un fichier : `.msi` via msiexec, `.bat` via cmd, sinon direct.
    public static func wineArguments(for file: URL, args: [String] = []) -> [String] {
        switch file.pathExtension.lowercased() {
        case "msi": return ["msiexec", "/i", file.path] + args
        case "bat", "cmd": return ["cmd", "/c", file.path] + args
        default: return [file.path] + args
        }
    }

    // MARK: Commandes qui attendent la fin

    @discardableResult
    public func run(_ bottle: Bottle, _ arguments: [String], logName: String = "wine",
                    currentDirectory: URL? = nil, check: Bool = false) async throws -> ProcessResult {
        try await Shell.run(wine.wine, arguments, environment: environment(for: bottle),
                            currentDirectory: currentDirectory, log: bottles.log(bottle.id, logName), check: check)
    }

    public func wineboot(_ bottle: Bottle) async throws {
        try await run(bottle, ["wineboot", "--init"], logName: "setup", check: true)
        await waitForServer(bottle)
    }

    public func setWindowsVersion(_ bottle: Bottle, _ version: String) async throws {
        try await run(bottle, ["winecfg", "-v", version], logName: "setup", check: true)
        await waitForServer(bottle)
    }

    /// Exécute un installeur (exe ou msi) et attend que tous ses process Wine soient terminés.
    public func runInstaller(_ bottle: Bottle, file: URL, args: [String]) async throws -> Int32 {
        let result = try await run(bottle, Self.wineArguments(for: file, args: args), logName: "install",
                                   currentDirectory: file.deletingLastPathComponent())
        await waitForServer(bottle)
        return result.status
    }

    public func waitForServer(_ bottle: Bottle) async {
        _ = try? await Shell.run(wine.wineserver, ["-w"], environment: environment(for: bottle))
    }

    public func killServer(_ bottle: Bottle) async {
        _ = try? await Shell.run(wine.wineserver, ["-k"], environment: environment(for: bottle))
    }

    // MARK: Lancement d'une appli (non bloquant)

    /// Lance l'appli et renvoie le `Process`. `onExit` est appelé à la fermeture.
    public func launch(_ bottle: Bottle, executable: URL, arguments: [String] = [],
                       onExit: (@Sendable (Int32) -> Void)? = nil) throws -> Process {
        let process = Process()
        process.executableURL = wine.wine
        process.arguments = Self.wineArguments(for: executable, args: arguments)
        process.environment = environment(for: bottle)
        process.currentDirectoryURL = executable.deletingLastPathComponent()
        let handle = Shell.openLog(bottles.log(bottle.id, "run"))
        handle?.write(Data("\n=== Lancement \(executable.lastPathComponent) [\(Date())] ===\n".utf8))
        process.standardOutput = handle ?? FileHandle.nullDevice
        process.standardError = handle ?? FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { p in
            try? handle?.close()
            onExit?(p.terminationStatus)
        }
        try process.run()
        return process
    }

    /// Ouvre un outil Wine intégré (winecfg, regedit, explorer, taskmgr…) sans attendre.
    public func openTool(_ bottle: Bottle, _ tool: String) throws {
        let process = Process()
        process.executableURL = wine.wine
        process.arguments = [tool]
        process.environment = environment(for: bottle)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
