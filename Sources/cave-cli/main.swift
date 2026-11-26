import Foundation
import CaveCore

// CLI de Cave : pilote le moteur sans interface (utile pour tester les recettes — Phase 0/1).

let paths = CavePaths.default
let bottles = BottleManager(paths: paths)
let library = LibraryStore(paths: paths)
var args = Array(CommandLine.arguments.dropFirst())
let command = args.isEmpty ? "help" : args.removeFirst()

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("erreur : \(message)\n".utf8))
    exit(1)
}

func requireWine() -> WineInstallation {
    guard let wine = WineLocator.find(paths: paths) else {
        fail("Wine introuvable. Lance `cave install-wine` ou installe un build Gcenx.")
    }
    return wine
}

@MainActor func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...i + 1)
    return value
}

func findApp(_ query: String) -> InstalledApp {
    let apps = library.load()
    let q = query.lowercased()
    if let app = apps.first(where: { $0.name.lowercased() == q || $0.bottleID == q || $0.id.uuidString.lowercased() == q })
        ?? apps.first(where: { $0.name.lowercased().contains(q) }) {
        return app
    }
    fail("aucune appli « \(query) » dans la bibliothèque")
}

func printStep(_ step: InstallStep) { print("  → \(step.label)") }

do {
    switch command {
    case "status":
        print("Données : \(paths.root.path)")
        if let wine = WineLocator.find(paths: paths) {
            print("Wine    : \(await wine.version() ?? "?") (\(wine.binDirectory.path))")
        } else {
            print("Wine    : introuvable")
        }
        print("winetricks : \(Winetricks(paths: paths).locate()?.path ?? "sera téléchargé au besoin")")
        print("cabextract : \(Winetricks.hasCabextract ? "ok" : "absent (scripts/install-cabextract.sh)")")
        print("Bouteilles : \(bottles.list().count) — Applis : \(library.load().count)")

    case "install-wine":
        let wine = try await WineDownloader(paths: paths).install { print($0) }
        print("Wine installé : \(wine.binDirectory.path)")

    case "recipes":
        for r in RecipeStore(paths: paths).all() {
            print("\(r.status.emoji) \(r.id.padding(toLength: 20, withPad: " ", startingAt: 0)) \(r.name)")
        }

    case "install":
        guard let id = args.first else { fail("usage : cave install <recette> [--file installeur.exe]") }
        args.removeFirst()
        let file = option("--file").map { URL(fileURLWithPath: $0) }
        guard let recipe = RecipeStore(paths: paths).all().first(where: { $0.id == id }) else { fail("recette inconnue : \(id)") }
        print("Installation de \(recipe.name)…")
        let app = try await RecipeEngine(paths: paths, wine: requireWine()).install(recipe, userInstaller: file, progress: printStep)
        print("✓ \(app.name) ajouté (bouteille \(app.bottleID), icône : \(app.iconFile ?? "aucune"))")

    case "add":
        // cave add <fichier> [--name Nom] [--portable|--installer]
        guard let path = args.first else { fail("usage : cave add <fichier> [--name Nom] [--portable|--installer]") }
        args.removeFirst()
        let file = URL(fileURLWithPath: path)
        let info = FileInspector.inspect(file)
        print("  \(info.summary)")
        let kind: RecipeEngine.CustomKind = args.contains("--portable") ? .portable : args.contains("--installer") ? .installer : .auto
        let name = option("--name") ?? FileInspector.suggestedName(for: file, info: info)
        let engine = RecipeEngine(paths: paths, wine: requireWine())
        let (bottle, candidates) = try await engine.installCustom(file, name: name, kind: kind, progress: printStep)
        guard let exe = candidates.first else { fail("aucun .exe trouvé dans la bouteille \(bottle.id)") }
        if candidates.count > 1 { print("Candidats :\n" + candidates.prefix(8).map { "   \($0.path)" }.joined(separator: "\n")) }
        let app = try engine.register(name: name, bottle: bottle, exe: exe)
        print("✓ \(app.name) → \(app.exePath)")

    case "open":
        // cave open <fichier.exe> : lance sans rien ajouter à la bibliothèque
        guard let path = args.first else { fail("usage : cave open <fichier.exe|.msi|.bat>") }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let engine = RecipeEngine(paths: paths, wine: requireWine())
        let bottle = try await engine.quickBottle()
        let process = try engine.runner.launch(bottle, executable: file, arguments: Array(args.dropFirst()))
        print("Lancé \(file.lastPathComponent) dans « \(bottle.name) » (pid \(process.processIdentifier)).")
        process.waitUntilExit()

    case "import":
        // cave import <dossier> : chaque sous-dossier avec un .exe devient une appli (rien n'est copié)
        guard let path = args.first else { fail("usage : cave import <dossier>") }
        let engine = RecipeEngine(paths: paths, wine: requireWine())
        let added = try await engine.importFolder(URL(fileURLWithPath: path)) { print("  → \($0)") }
        for app in added { print("✓ \(app.name) → \(app.exePath)") }

    case "inspect":
        guard let path = args.first else { fail("usage : cave inspect <fichier>") }
        let file = URL(fileURLWithPath: path)
        let info = FileInspector.inspect(file)
        print("\(info.summary)\nnom proposé : \(FileInspector.suggestedName(for: file, info: info))")

    case "apps":
        for app in library.load() {
            print("• \(app.name)  [\(app.bottleID)]  \(app.exePath)")
        }

    case "launch":
        guard let q = args.first else { fail("usage : cave launch <appli>") }
        let app = findApp(q)
        guard let bottle = bottles.load(app.bottleID) else { fail("bouteille manquante") }
        let runner = WineRunner(wine: requireWine(), bottles: bottles)
        let exe = bottles.unixPath(app.exePath, in: bottle.id)
        let process = try runner.launch(bottle, executable: exe, arguments: app.arguments)
        print("Lancé \(app.name) (pid \(process.processIdentifier)). Ctrl-C pour quitter.")
        process.waitUntilExit()

    case "remove":
        guard let q = args.first else { fail("usage : cave remove <appli>") }
        let app = findApp(q)
        ShortcutMaker(paths: paths).remove(for: app)
        try library.remove(app.id)
        try await bottles.delete(app.bottleID, wine: WineLocator.find(paths: paths))
        print("✓ \(app.name) supprimé")

    case "shortcut":
        guard let q = args.first else { fail("usage : cave shortcut <appli>") }
        let url = try await ShortcutMaker(paths: paths).create(for: findApp(q), wine: requireWine())
        print("✓ \(url.path)")

    case "bottles":
        for b in bottles.list() {
            print("• \(b.id)  \(b.name)  \(b.windowsVersion)\(b.dxvk ? "  DXVK" : "")")
        }

    case "run":
        guard args.count >= 2, let bottle = bottles.load(args[0]) else { fail("usage : cave run <bouteille> <fichier.exe> [args…]") }
        let runner = WineRunner(wine: requireWine(), bottles: bottles)
        let file = args[1].contains(":") ? bottles.unixPath(args[1], in: bottle.id) : URL(fileURLWithPath: args[1])
        let r = try await runner.run(bottle, WineRunner.wineArguments(for: file, args: Array(args.dropFirst(2))))
        print(r.output)
        exit(r.status)

    case "winetricks":
        guard args.count >= 2, let bottle = bottles.load(args[0]) else { fail("usage : cave winetricks <bouteille> <verbe…>") }
        try await Winetricks(paths: paths).install(Array(args.dropFirst()), in: bottle, runner: WineRunner(wine: requireWine(), bottles: bottles))
        print("✓ dépendances installées")

    case "scan":
        guard let id = args.first else { fail("usage : cave scan <bouteille>") }
        for exe in ProgramScanner(bottles: bottles).scan(id) { print(bottles.windowsPath(exe, in: id) ?? exe.path) }

    case "icon":
        guard args.count == 2 else { fail("usage : cave icon <fichier.exe> <sortie.png>") }
        let ok = PEIcon.extractPNG(from: URL(fileURLWithPath: args[0]), to: URL(fileURLWithPath: args[1]))
        print(ok ? "✓ icône extraite" : "aucune icône")
        exit(ok ? 0 : 1)

    default:
        print("""
        cave — moteur du launcher d'applis Windows

          status                         état de Wine, winetricks, bibliothèque
          install-wine                   télécharge un build Wine (Gcenx)
          recipes                        liste le catalogue
          install <recette> [--file f]   installe une recette
          add <fichier> [--name N]       ajoute n'importe quel .exe/.msi/.zip/.bat (type détecté)
          open <fichier>                 lance un exe une fois, sans l'ajouter
          import <dossier>               ajoute tous les jeux/applis d'un dossier (sans copie)
          inspect <fichier>              installeur ? portable ? 32/64 bits ? .NET ?
          apps | launch <appli> | remove <appli> | shortcut <appli>
          bottles | run <bouteille> <exe> | winetricks <bouteille> <verbes…> | scan <bouteille>
          icon <exe> <png>               extrait l'icône d'un exe
        """)
    }
} catch {
    fail(error.localizedDescription)
}
