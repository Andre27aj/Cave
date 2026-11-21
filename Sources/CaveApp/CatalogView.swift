import SwiftUI
import CaveCore

struct CatalogView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: RecipeStatus?
    @State private var search = ""
    @State private var fileFor: Recipe?

    var grouped: [(String, [Recipe])] {
        let visible = model.recipes.filter { r in
            (filter == nil || r.status == filter)
                && (search.isEmpty || r.name.localizedCaseInsensitiveContains(search)
                    || (r.summary ?? "").localizedCaseInsensitiveContains(search))
        }
        return Dictionary(grouping: visible) { $0.category ?? "Autres" }
            .sorted { $0.key.localizedCompare($1.key) == .orderedAscending }
    }

    var body: some View {
        List {
            if model.wine == nil {
                Label("Wine n'est pas installé : va dans Réglages pour l'installer.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            ForEach(grouped, id: \.0) { category, recipes in
                SwiftUI.Section(category) {
                    ForEach(recipes) { recipe in
                        RecipeRow(recipe: recipe, onNeedFile: { fileFor = recipe })
                    }
                }
            }
        }
        .navigationTitle("Catalogue")
        .searchable(text: $search, placement: .toolbar, prompt: "Rechercher")
        .toolbar {
            Picker("Statut", selection: $filter) {
                Text("Tous").tag(RecipeStatus?.none)
                ForEach(RecipeStatus.allCases, id: \.self) { s in
                    Text("\(s.emoji) \(s.label)").tag(RecipeStatus?.some(s))
                }
            }
            .pickerStyle(.menu)
        }
        .fileImporter(isPresented: Binding(get: { fileFor != nil }, set: { if !$0 { fileFor = nil } }),
                      allowedContentTypes: LibraryView.windowsTypes) { result in
            if case let .success(url) = result, let recipe = fileFor {
                Task { await model.install(recipe, file: url) }
            }
            fileFor = nil
        }
    }
}

struct RecipeRow: View {
    @Environment(AppModel.self) private var model
    let recipe: Recipe
    var onNeedFile: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            StatusBadge(status: recipe.status)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(recipe.name).font(.headline)
                    if let home = recipe.homepage {
                        Link(destination: home) { Image(systemName: "arrow.up.right.square") }
                            .foregroundStyle(.secondary).help(home.absoluteString)
                    }
                }
                if let summary = recipe.summary { Text(summary).foregroundStyle(.secondary) }
                if let notes = recipe.notes {
                    Text(notes).font(.callout).foregroundStyle(recipe.status == .broken ? .red : .orange)
                }
                HStack(spacing: 6) {
                    if recipe.isBuiltin { Tag("Inclus dans Wine") }
                    if recipe.userProvidesInstaller { Tag("Installeur à fournir") }
                    ForEach(recipe.winetricks, id: \.self) { Tag($0) }
                    if recipe.dxvk { Tag("DXVK") }
                }
            }
            Spacer()
            action.frame(minWidth: 130, alignment: .trailing)
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder var action: some View {
        if let job = model.jobs[recipe.id] {
            VStack(alignment: .trailing, spacing: 4) {
                ProgressView().controlSize(.small)
                Text(job).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
        } else if model.isInstalled(recipe) {
            Label("Installé", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Button(recipe.userProvidesInstaller ? "Choisir l'installeur…" : "Installer") {
                if recipe.userProvidesInstaller { onNeedFile() } else { Task { await model.install(recipe) } }
            }
            .buttonStyle(.borderedProminent)
            .tint(recipe.status == .broken ? .gray : .accentColor)
            .disabled(model.wine == nil)
        }
    }
}

struct StatusBadge: View {
    let status: RecipeStatus
    var body: some View {
        Text(status.emoji).font(.title2).frame(width: 34).help(status.label)
    }
}

struct Tag: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption2.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(Color.secondary.opacity(0.15)))
    }
}
