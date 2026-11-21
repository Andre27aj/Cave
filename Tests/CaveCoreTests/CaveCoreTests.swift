import Foundation
import Testing
@testable import CaveCore

@Suite struct CaveCoreTests {
    let tmp: CavePaths = {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cave-tests-\(UUID().uuidString)")
        return CavePaths(root: root)
    }()

    @Test func slug() {
        #expect("Notepad++".slug == "notepad")
        #expect("Démineur Pro 2".slug == "demineur-pro-2")
        #expect("***".slug == "app")
    }

    @Test func windowsPathConversion() throws {
        let bottles = BottleManager(paths: tmp)
        let url = bottles.unixPath("C:\\Program Files\\App\\app.exe", in: "b")
        #expect(url.path.hasSuffix("Bottles/b/prefix/drive_c/Program Files/App/app.exe"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data())
        #expect(bottles.windowsPath(url, in: "b") == "C:/Program Files/App/app.exe")
        #expect(bottles.windowsPath(URL(fileURLWithPath: "/etc/hosts"), in: "b") == nil)
    }

    @Test func recipeDecodingDefaults() throws {
        let json = #"[{"id":"x","name":"X","exe_path":"C:/x.exe","installer_url":"https://e.com/s.msi","status":"bogus"}]"#
        let r = try RecipeStore.decode(Data(json.utf8))[0]
        #expect(r.windowsVersion == "win10")
        #expect(r.winetricks.isEmpty)
        #expect(r.status == .untested)
        #expect(!r.isBuiltin)
    }

    @Test func bundledCatalogIsValid() {
        let recipes = RecipeStore(paths: tmp).bundled()
        #expect(recipes.count >= 5)
        #expect(Set(recipes.map(\.id)).count == recipes.count)
    }

    @Test func remoteOverridesBundled() {
        let a = Recipe(id: "a", name: "A", exePath: "C:/a.exe", status: .untested)
        let a2 = Recipe(id: "a", name: "A", exePath: "C:/a.exe", status: .works)
        let merged = RecipeStore.merge([a], [a2])
        #expect(merged.count == 1 && merged[0].status == .works)
    }

    @Test func wineArguments() {
        #expect(WineRunner.wineArguments(for: URL(fileURLWithPath: "/x/s.msi"), args: ["/qn"]) == ["msiexec", "/i", "/x/s.msi", "/qn"])
        #expect(WineRunner.wineArguments(for: URL(fileURLWithPath: "/x/a.exe")) == ["/x/a.exe"])
    }

    @Test func scannerFiltersNoise() {
        #expect(ProgramScanner.isLikelyApp(URL(fileURLWithPath: "/a/notepad++.exe")))
        #expect(!ProgramScanner.isLikelyApp(URL(fileURLWithPath: "/a/uninstall.exe")))
        #expect(!ProgramScanner.isLikelyApp(URL(fileURLWithPath: "/a/readme.txt")))
    }

    @Test func libraryRoundTrip() throws {
        let store = LibraryStore(paths: tmp)
        let app = InstalledApp(name: "Test", bottleID: "test", exePath: "C:/t.exe")
        try store.add(app)
        #expect(store.load().map(\.id) == [app.id])
        try store.remove(app.id)
        #expect(store.load().isEmpty)
    }

    @Test func rejectsNonPE() {
        #expect(PEIcon.icoData(fromPE: Data("hello".utf8)) == nil)
        #expect(PEIcon.icoData(fromPE: Data()) == nil)
    }

    /// DIB 1 bit 2×1 : pixel gauche blanc opaque, pixel droit masqué (transparent).
    @Test func decodesIndexedDIBWithAndMask() throws {
        var d = Data()
        func le32(_ v: Int) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)]) }
        func le16(_ v: Int) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)]) }
        le32(40); le32(2); le32(2); le16(1); le16(1); le32(0); le32(0); le32(0); le32(0); le32(0); le32(0)
        d.append(contentsOf: [0, 0, 0, 0, 255, 255, 255, 0])      // palette : noir, blanc
        d.append(contentsOf: [0b1000_0000, 0, 0, 0])             // XOR : pixel 0 = blanc
        d.append(contentsOf: [0b0100_0000, 0, 0, 0])             // AND : pixel 1 transparent
        let img = try #require(PEIcon.decodeDIB(d))
        let bytes = try #require(img.dataProvider?.data as Data?)
        #expect(Array(bytes.prefix(8)) == [255, 255, 255, 255, 0, 0, 0, 0])
    }

    /// Extraction réelle sur un exe Wine si un build est installé.
    @Test func extractsIconFromRealExe() throws {
        guard let wine = WineLocator.find() else { return }
        let lib = wine.binDirectory.deletingLastPathComponent().appendingPathComponent("lib/wine/x86_64-windows/winemine.exe")
        guard FileManager.default.fileExists(atPath: lib.path) else { return }
        let data = try Data(contentsOf: lib)
        let image = try #require(PEIcon.largestImage(fromPE: data))
        #expect(image.width >= 32)
    }

    @Test func suggestedNames() {
        #expect(FileInspector.suggestedName(for: URL(fileURLWithPath: "/d/npp.8.7.9.Installer.x64.exe")) == "Npp")
        #expect(FileInspector.suggestedName(for: URL(fileURLWithPath: "/d/putty-64bit-0.83-installer.msi")) == "Putty")
        var info = WindowsFileInfo(kind: .installer("NSIS")); info.productName = "Notepad++"
        #expect(FileInspector.suggestedName(for: URL(fileURLWithPath: "/d/x.exe"), info: info) == "Notepad++")
    }

    @Test func inspectorClassifiesByExtension() {
        #expect(FileInspector.inspect(URL(fileURLWithPath: "/d/a.msi")).isInstaller)
        #expect(FileInspector.inspect(URL(fileURLWithPath: "/d/a.zip")).kind == .archive)
        #expect(FileInspector.inspect(URL(fileURLWithPath: "/d/a.bat")).kind == .script)
        #expect(FileInspector.inspect(Data("hello".utf8), fileName: "x").kind == .unknown)
    }

    @Test func rankingPrefersNamedExe() {
        let urls = [URL(fileURLWithPath: "/g/Game/tools/editor.exe"), URL(fileURLWithPath: "/g/Game/Bin/MyGame.exe")]
        #expect(ProgramScanner.rank(urls, name: "My Game").first?.lastPathComponent == "MyGame.exe")
    }

    @Test func zDriveMapsToMac() {
        #expect(BottleManager(paths: tmp).unixPath("Z:/Users/x/game.exe", in: "b").path == "/Users/x/game.exe")
    }

    @Test func inspectsRealExe() throws {
        guard let wine = WineLocator.find() else { return }
        let exe = wine.binDirectory.deletingLastPathComponent().appendingPathComponent("lib/wine/i386-windows/notepad.exe")
        guard FileManager.default.fileExists(atPath: exe.path) else { return }
        let info = FileInspector.inspect(exe)
        #expect(info.kind == .portable && info.architecture == "x86" && !info.isConsole)
    }
}
