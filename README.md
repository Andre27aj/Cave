# Cave — tes applis Windows sur Mac, façon Steam

Une appli Mac native (SwiftUI) qui affiche une bibliothèque d'applis Windows et les lance en un clic,
**sans machine virtuelle**, grâce à [Wine](https://www.winehq.org).

```
CaveApp (SwiftUI)   Bibliothèque · Catalogue · Réglages · glisser-déposer .exe
      │
CaveCore (Swift)    WineLocator · BottleManager · WineRunner · Winetricks
      │             RecipeEngine · ProgramScanner · PEIcon · ShortcutMaker
      ▼
Wine (Gcenx) ──► Rosetta 2 ──► DXVK + MoltenVK ──► Metal
```

## Démarrer

```sh
swift build                       # moteur + appli + CLI
swift test                        # tests unitaires
swift run CaveApp                 # lance l'interface en dev
scripts/build-app.sh --install    # produit dist/Cave.app et le copie dans ~/Applications
```

Pré-requis : macOS 14+, Xcode, Rosetta (`softwareupdate --install-rosetta`).
Wine est détecté automatiquement (`/Applications/Wine Stable.app`, Homebrew…) ; sinon
**Réglages → Installer Wine** télécharge un build [Gcenx](https://github.com/Gcenx/macOS_Wine_builds)
dans `~/Library/Application Support/Cave/Wine`.
Pour la plupart des dépendances winetricks : `brew install cabextract`.

## CLI `cave` (tester des recettes sans interface)

```sh
cave status                       # Wine, winetricks, cabextract
cave recipes                      # catalogue
cave install 7zip                 # recette complète : bouteille → deps → installeur → bibliothèque
cave install multisim --file ~/Downloads/NI_Circuit_Design_Suite.exe
cave add ~/Downloads/setup.exe --name "Mon Appli"   # hors catalogue
cave launch 7-zip | cave shortcut 7-zip | cave remove 7-zip
cave run <bouteille> "C:/Program Files/App/app.exe"
cave winetricks <bouteille> corefonts vcrun2019
```

Dans le bundle, la CLI est dans `Cave.app/Contents/Helpers/cave`.
`CAVE_HOME=/tmp/x cave …` isole toutes les données (pratique pour les tests).

## Où sont les données

| Quoi | Où |
|---|---|
| Bouteilles (un faux `C:\` par appli) | `~/Library/Application Support/Cave/Bottles/<id>/prefix` |
| Logs par bouteille | `…/Bottles/<id>/logs/{setup,install,winetricks,run}.log` |
| Bibliothèque | `~/Library/Application Support/Cave/library.json` |
| Installeurs téléchargés (cache) | `~/Library/Caches/Cave/Downloads` |
| Raccourcis `.app` (Dock, Spotlight) | `~/Applications/Cave/` |

## Recettes

Une recette décrit comment installer **une** appli (`Sources/CaveCore/Resources/recipes.json`) :

| Clé | Rôle |
|---|---|
| `id`, `name`, `summary`, `category`, `homepage` | affichage dans le catalogue |
| `installer_url` | téléchargement depuis le site officiel |
| `installer_sha256` | optionnel, vérifié après téléchargement |
| `installer_args` | installation silencieuse (`/S` pour NSIS, `/qn` pour msi) |
| `user_provides_installer` | `true` = logiciel payant, l'utilisateur fournit le fichier |
| `winetricks` | dépendances (`corefonts`, `vcrun2019`, `dotnet48`…) |
| `windows_version` | `win10` par défaut |
| `exe_path` | exécutable à lancer, chemin Windows (`C:/Program Files/…`) |
| `arguments`, `env`, `dxvk` | lancement |
| `status`, `notes` | `works` · `partial` · `broken` · `untested` |

Sans `installer_url` ni `user_provides_installer`, la recette pointe vers un programme fourni par Wine
(Bloc-notes, Démineur) — utile pour vérifier l'installation.

**Catalogue communautaire** : héberge un `recipes.json` (même format) dans un repo GitHub et colle son URL
raw dans **Réglages → Recettes communautaires**. Les recettes distantes remplacent les embarquées à `id` égal,
sans republier l'appli.

## Licences

Cave n'embarque pas Wine dans le dépôt ; il le télécharge ou utilise une installation existante.
Wine est sous LGPL 2.1 — code source : <https://gitlab.winehq.org/wine/wine>. Si tu redistribues un
Wine embarqué dans `Cave.app`, joins ce lien et le texte de la licence. Ne redistribue jamais les
installeurs de logiciels payants : les recettes téléchargent depuis le site officiel ou demandent le fichier.
