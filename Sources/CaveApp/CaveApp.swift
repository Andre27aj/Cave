import SwiftUI
import AppKit
import CaveCore

/// Reçoit les fichiers ouverts depuis le Finder (double-clic sur un .exe, « Ouvrir avec »).
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onOpen: (([URL]) -> Void)?
    var pending: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        if let onOpen { onOpen(urls) } else { pending += urls }
    }
}

@main
struct CaveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    init() {
        // Nécessaire quand l'exécutable est lancé hors d'un bundle (swift run).
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        // Fenêtre unique : ouvrir un .exe depuis le Finder ne crée pas de nouvelle fenêtre.
        Window("Cave", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 540)
                .task {
                    let model = model
                    delegate.onOpen = { urls in Task { @MainActor in model.open(urls) } }
                    await model.bootstrap()
                    if !delegate.pending.isEmpty { model.open(delegate.pending); delegate.pending = [] }
                }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

enum Section: String, Hashable, CaseIterable, Identifiable {
    case library, catalog, settings
    var id: Self { self }
    var title: String {
        switch self {
        case .library: "Bibliothèque"
        case .catalog: "Catalogue"
        case .settings: "Réglages"
        }
    }
    var symbol: String {
        switch self {
        case .library: "square.grid.2x2"
        case .catalog: "books.vertical"
        case .settings: "gearshape"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var section: Section? = .library

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Section.allCases, selection: $section) { s in
                Label(s.title, systemImage: s.symbol).tag(s)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .bottom) { WineBadge().padding(10) }
        } detail: {
            switch section ?? .library {
            case .library: LibraryView(goToCatalog: { section = .catalog })
            case .catalog: CatalogView()
            case .settings: SettingsView()
            }
        }
        .alert("Oups", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(item: $model.customPick) { pick in
            PickExecutableSheet(pick: pick)
        }
        .sheet(item: $model.pendingFile) { file in AddCustomSheet(file: file) }
        .onChange(of: model.pendingFile) { if model.pendingFile != nil { section = .library } }
    }
}

/// Petit indicateur d'état de Wine en bas de la barre latérale.
struct WineBadge: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(model.wine == nil ? Color.orange : Color.green).frame(width: 7, height: 7)
            Text(model.wineVersion ?? (model.wine == nil ? "Wine absent" : "Wine"))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
    }
}
