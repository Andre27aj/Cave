import Foundation

/// Ce qu'on sait d'un fichier Windows avant de l'installer : installeur, appli portable, archive…
public struct WindowsFileInfo: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Installeur ; le moteur (NSIS, Inno Setup, MSI…) s'il est reconnu.
        case installer(String?)
        /// Programme qui se lance directement.
        case portable
        /// .zip contenant une appli ou un installeur.
        case archive
        /// .bat / .cmd
        case script
        case unknown
    }

    public var kind: Kind
    /// "x86", "x64", "ARM64"
    public var architecture: String?
    public var isDotNet = false
    public var isConsole = false
    /// ProductName / FileDescription lus dans les ressources de version.
    public var productName: String?

    public init(kind: Kind) { self.kind = kind }

    public var isInstaller: Bool { if case .installer = kind { true } else { false } }

    public var summary: String {
        var parts: [String] = []
        switch kind {
        case let .installer(engine): parts.append(engine.map { "Installeur \($0)" } ?? "Installeur")
        case .portable: parts.append("Programme")
        case .archive: parts.append("Archive")
        case .script: parts.append("Script")
        case .unknown: parts.append("Fichier non reconnu")
        }
        if let architecture { parts.append(architecture == "x86" ? "32 bits" : architecture == "x64" ? "64 bits" : architecture) }
        if isDotNet { parts.append(".NET") }
        if isConsole { parts.append("console") }
        return parts.joined(separator: " · ")
    }
}

public enum FileInspector {
    /// Signatures de moteurs d'installeurs (cherchées dans le début du fichier).
    static let installerSignatures: [(needle: String, engine: String)] = [
        ("Nullsoft.NSIS", "NSIS"), ("NullsoftInst", "NSIS"), ("Nullsoft Install System", "NSIS"),
        ("JR.Inno.Setup", "Inno Setup"), ("Inno Setup Setup Data", "Inno Setup"),
        ("InstallShield", "InstallShield"), ("WixBundleManifest", "WiX"), (".wixburn", "WiX"),
        ("SquirrelSetup", "Squirrel"), ("InstallAware", "InstallAware"),
        ("7zS.sfx", "7-Zip SFX"), ("Setup Factory", "Setup Factory"),
    ]

    static let installerWords = ["setup", "install"]

    public static func inspect(_ url: URL) -> WindowsFileInfo {
        switch url.pathExtension.lowercased() {
        case "msi", "msp": return WindowsFileInfo(kind: .installer("MSI"))
        case "zip": return WindowsFileInfo(kind: .archive)
        case "bat", "cmd": return WindowsFileInfo(kind: .script)
        default: break
        }
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return WindowsFileInfo(kind: .unknown) }
        return inspect(data, fileName: url.deletingPathExtension().lastPathComponent)
    }

    static func inspect(_ data: Data, fileName: String) -> WindowsFileInfo {
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return WindowsFileInfo(kind: .archive) }
        guard var info = peHeader(data) else { return WindowsFileInfo(kind: .unknown) }

        let head = data.prefix(16 << 20)
        let engine = installerSignatures.first { head.range(of: Data($0.needle.utf8)) != nil }?.engine
        let description = versionString("FileDescription", in: data)
        info.productName = versionString("ProductName", in: data) ?? description
        let named = installerWords.contains { fileName.lowercased().contains($0) }
        let described = installerWords.contains { (description ?? "").lowercased().contains($0) }
        info.kind = (engine != nil || named || described) ? .installer(engine) : .portable
        return info
    }

    /// Lit l'en-tête PE : architecture, sous-système (GUI/console), présence d'un en-tête CLR (.NET).
    static func peHeader(_ data: Data) -> WindowsFileInfo? {
        let r = PEIcon.Reader(d: data)
        guard r.u16(0) == 0x5A4D, let pe = r.u32(0x3C), r.u32(pe) == 0x0000_4550,
              let machine = r.u16(pe + 4) else { return nil }
        let opt = pe + 24
        var info = WindowsFileInfo(kind: .portable)
        info.architecture = [0x14C: "x86", 0x8664: "x64", 0xAA64: "ARM64"][machine]
        info.isConsole = r.u16(opt + 68) == 3
        let dirs: Int? = switch r.u16(opt) { case 0x10B: opt + 96; case 0x20B: opt + 112; default: nil }
        if let dirs, let clr = r.u32(dirs + 14 * 8) { info.isDotNet = clr != 0 }
        return info
    }

    /// Valeur d'une chaîne VS_VERSIONINFO ("ProductName"…), stockée en UTF-16LE.
    static func versionString(_ key: String, in data: Data) -> String? {
        var needle = Data()
        for unit in key.utf16 { needle.append(UInt8(unit & 0xFF)); needle.append(UInt8(unit >> 8)) }
        needle.append(contentsOf: [0, 0])
        var searchStart = data.startIndex
        while let found = data.range(of: needle, in: searchStart..<data.endIndex) {
            searchStart = found.upperBound
            var i = found.upperBound
            while (i - data.startIndex) % 4 != 0 { i += 1 }   // la valeur est alignée sur 32 bits
            var units: [UInt16] = []
            while i + 1 < data.endIndex, units.count < 128 {
                let u = UInt16(data[i]) | UInt16(data[i + 1]) << 8
                if u == 0 { break }
                units.append(u)
                i += 2
            }
            let value = String(decoding: units, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
                return value
            }
        }
        return nil
    }

    /// Nom lisible proposé pour l'appli ("npp.8.7.9.Installer.x64" -> "Npp").
    public static func suggestedName(for url: URL, info: WindowsFileInfo? = nil) -> String {
        if let product = info?.productName, product.count <= 40,
           !installerWords.contains(where: product.lowercased().contains) {
            return product
        }
        var base = url.deletingPathExtension().lastPathComponent
        for noise in ["setup", "installer", "install", "x64", "x86", "win64", "win32", "amd64", "64bit", "32bit", "64-bit", "32-bit", "portable", "_", "-", "."] {
            base = base.replacingOccurrences(of: noise, with: " ", options: .caseInsensitive)
        }
        let words = base.split(separator: " ").filter { w in
            let digits = w.lowercased().hasPrefix("v") ? w.dropFirst() : w[...]
            return !(digits.count > 0 && digits.allSatisfy(\.isNumber))
        }
        let name = words.joined(separator: " ")
        return name.isEmpty ? url.deletingPathExtension().lastPathComponent : name.prefix(1).uppercased() + name.dropFirst()
    }
}
