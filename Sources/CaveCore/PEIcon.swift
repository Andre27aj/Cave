import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

/// Extraction de l'icône d'un exécutable Windows (format PE) sans dépendance externe.
///
/// Les icônes sont stockées dans la section ressources (.rsrc) :
/// - RT_GROUP_ICON (14) : le "répertoire" de l'icône (tailles disponibles + ID des images)
/// - RT_ICON (3) : chaque image (BMP DIB ou PNG)
/// On reconstruit un fichier `.ico` standard puis ImageIO le décode.
public enum PEIcon {
    struct Reader {
        let d: Data
        func u8(_ o: Int) -> Int? { o >= 0 && o < d.count ? Int(d[d.startIndex + o]) : nil }
        func u16(_ o: Int) -> Int? {
            guard let a = u8(o), let b = u8(o + 1) else { return nil }
            return a | b << 8
        }
        func u32(_ o: Int) -> Int? {
            guard let a = u16(o), let b = u16(o + 2) else { return nil }
            return a | b << 16
        }
        func slice(_ o: Int, _ n: Int) -> Data? {
            guard o >= 0, n >= 0, o + n <= d.count else { return nil }
            return d.subdata(in: d.startIndex + o ..< d.startIndex + o + n)
        }
    }

    struct Section { let va: Int; let vsize: Int; let raw: Int; let rawSize: Int }

    static let rtIcon = 3
    static let rtGroupIcon = 14

    /// Renvoie le contenu d'un fichier `.ico` reconstruit, ou nil si l'exe n'a pas d'icône.
    public static func icoData(fromPE data: Data) -> Data? {
        let r = Reader(d: data)
        guard r.u16(0) == 0x5A4D, let peOff = r.u32(0x3C), r.u32(peOff) == 0x0000_4550 else { return nil }
        let coff = peOff + 4
        guard let nSections = r.u16(coff + 2), let optSize = r.u16(coff + 16) else { return nil }
        let opt = coff + 20
        guard let magic = r.u16(opt) else { return nil }
        let dataDirs: Int
        switch magic {
        case 0x10B: dataDirs = opt + 96   // PE32
        case 0x20B: dataDirs = opt + 112  // PE32+
        default: return nil
        }
        guard let rsrcRVA = r.u32(dataDirs + 2 * 8), rsrcRVA != 0 else { return nil }

        var sections: [Section] = []
        let secTable = opt + optSize
        for i in 0..<nSections {
            let s = secTable + i * 40
            guard let vsize = r.u32(s + 8), let va = r.u32(s + 12), let rawSize = r.u32(s + 16), let raw = r.u32(s + 20) else { return nil }
            sections.append(Section(va: va, vsize: vsize, raw: raw, rawSize: rawSize))
        }
        func offset(_ rva: Int) -> Int? {
            for s in sections where rva >= s.va && rva < s.va + max(s.vsize, s.rawSize) {
                return rva - s.va + s.raw
            }
            return nil
        }
        guard let base = offset(rsrcRVA) else { return nil }

        /// Entrées (id, offset relatif, estRépertoire) d'un IMAGE_RESOURCE_DIRECTORY.
        func entries(_ dirOff: Int) -> [(id: Int?, off: Int, isDir: Bool)] {
            guard let named = r.u16(base + dirOff + 12), let ids = r.u16(base + dirOff + 14) else { return [] }
            var out: [(Int?, Int, Bool)] = []
            for i in 0..<(named + ids) {
                let e = base + dirOff + 16 + i * 8
                guard let name = r.u32(e), let target = r.u32(e + 4) else { break }
                let id: Int? = (name & 0x8000_0000) != 0 ? nil : name
                out.append((id, target & 0x7FFF_FFFF, (target & 0x8000_0000) != 0))
            }
            return out
        }
        /// Descend jusqu'à la première feuille (langue) et renvoie les octets.
        func leafData(_ entry: (id: Int?, off: Int, isDir: Bool)) -> Data? {
            var current = entry
            var guardDepth = 0
            while current.isDir {
                guard let first = entries(current.off).first, guardDepth < 4 else { return nil }
                current = first
                guardDepth += 1
            }
            guard let rva = r.u32(base + current.off), let size = r.u32(base + current.off + 4),
                  let off = offset(rva) else { return nil }
            return r.slice(off, size)
        }

        let types = entries(0)
        guard let groupType = types.first(where: { $0.id == rtGroupIcon && $0.isDir }),
              let iconType = types.first(where: { $0.id == rtIcon && $0.isDir }) else { return nil }

        var images: [Int: Data] = [:]
        for e in entries(iconType.off) {
            if let id = e.id, let bytes = leafData(e) { images[id] = bytes }
        }
        guard let firstGroup = entries(groupType.off).first, let group = leafData(firstGroup) else { return nil }

        // GRPICONDIR (6 octets) + n * GRPICONDIRENTRY (14 octets) -> ICONDIR + n * ICONDIRENTRY (16 octets)
        let g = Reader(d: group)
        guard let count = g.u16(4), count > 0 else { return nil }
        var parts: [(header: Data, image: Data)] = []
        for i in 0..<count {
            let e = 6 + i * 14
            guard let header = g.slice(e, 12), let id = g.u16(e + 12), let image = images[id] else { continue }
            parts.append((header, image))
        }
        guard !parts.isEmpty else { return nil }

        var ico = Data()
        func put16(_ v: Int) { ico.append(UInt8(v & 0xFF)); ico.append(UInt8(v >> 8 & 0xFF)) }
        func put32(_ v: Int) { put16(v & 0xFFFF); put16(v >> 16 & 0xFFFF) }
        put16(0); put16(1); put16(parts.count)
        var dataOffset = 6 + parts.count * 16
        for p in parts {
            ico.append(p.header.prefix(8))   // largeur, hauteur, couleurs, réservé, plans, bits
            put32(p.image.count)
            put32(dataOffset)
            dataOffset += p.image.count
        }
        for p in parts { ico.append(p.image) }
        return ico
    }

    /// Plus grande image de l'icône (à taille égale : la plus grande profondeur de couleur), décodée.
    public static func largestImage(fromPE data: Data) -> CGImage? {
        guard let ico = icoData(fromPE: data) else { return nil }
        let r = Reader(d: ico)
        guard let count = r.u16(4) else { return nil }
        var best: (score: Int, image: CGImage)?
        for i in 0..<count {
            let e = 6 + i * 16
            guard let size = r.u32(e + 8), let off = r.u32(e + 12), let bytes = r.slice(off, size),
                  let image = decodeEntry(bytes) else { continue }
            let bpp = r.u16(e + 6) ?? 0
            let score = image.width * 1000 + (bytes.starts(with: [0x89, 0x50]) ? 999 : bpp)
            if score > (best?.score ?? -1) { best = (score, image) }
        }
        return best?.image
    }

    /// Une entrée d'icône est soit un PNG, soit un DIB (BMP sans en-tête de fichier + masque AND).
    static func decodeEntry(_ bytes: Data) -> CGImage? {
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            guard let src = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        return decodeDIB(bytes)
    }

    /// Décodeur DIB maison : ImageIO gère mal la transparence des icônes 1/4/8 bits.
    static func decodeDIB(_ d: Data) -> CGImage? {
        let r = Reader(d: d)
        guard let hdr = r.u32(0), hdr >= 40, let w = r.u32(4), let h2raw = r.u32(8),
              let bpp = r.u16(14), r.u32(16) == 0 else { return nil }
        let h = abs(Int(Int32(truncatingIfNeeded: h2raw))) / 2
        guard w > 0, w <= 1024, h > 0, h <= 1024, [1, 4, 8, 24, 32].contains(bpp) else { return nil }
        let used = r.u32(32) ?? 0
        let paletteCount = bpp <= 8 ? (used > 0 ? used : 1 << bpp) : 0
        let xorOff = hdr + paletteCount * 4
        let xorStride = (w * bpp + 31) / 32 * 4
        let andOff = xorOff + xorStride * h
        let andStride = (w + 31) / 32 * 4
        let hasAndMask = andOff + andStride * h <= d.count

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        var anyAlpha = false
        for y in 0..<h {
            let row = xorOff + (h - 1 - y) * xorStride   // DIB stocké de bas en haut
            for x in 0..<w {
                var (b, g, rr, a) = (0, 0, 0, 255)
                switch bpp {
                case 32:
                    b = r.u8(row + x * 4) ?? 0; g = r.u8(row + x * 4 + 1) ?? 0
                    rr = r.u8(row + x * 4 + 2) ?? 0; a = r.u8(row + x * 4 + 3) ?? 0
                    if a != 0 { anyAlpha = true }
                case 24:
                    b = r.u8(row + x * 3) ?? 0; g = r.u8(row + x * 3 + 1) ?? 0; rr = r.u8(row + x * 3 + 2) ?? 0
                default:
                    let bit = x * bpp
                    let byte = r.u8(row + bit / 8) ?? 0
                    let shift = 8 - bpp - bit % 8
                    let idx = (byte >> shift) & ((1 << bpp) - 1)
                    let p = hdr + idx * 4
                    b = r.u8(p) ?? 0; g = r.u8(p + 1) ?? 0; rr = r.u8(p + 2) ?? 0
                }
                let o = (y * w + x) * 4
                rgba[o] = UInt8(rr); rgba[o + 1] = UInt8(g); rgba[o + 2] = UInt8(b); rgba[o + 3] = UInt8(a)
            }
        }
        // Sans canal alpha exploitable, la transparence vient du masque AND (bit à 1 = transparent).
        if !(bpp == 32 && anyAlpha) {
            for y in 0..<h {
                let row = andOff + (h - 1 - y) * andStride
                for x in 0..<w {
                    let transparent = hasAndMask && ((r.u8(row + x / 8) ?? 0) >> (7 - x % 8)) & 1 == 1
                    rgba[(y * w + x) * 4 + 3] = transparent ? 0 : 255
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Écrit l'icône de l'exe en PNG. Renvoie false si aucune icône n'est trouvée.
    @discardableResult
    public static func extractPNG(from exe: URL, to png: URL) -> Bool {
        guard let data = try? Data(contentsOf: exe, options: .mappedIfSafe),
              let image = largestImage(fromPE: data) else { return false }
        return writePNG(image, to: png)
    }

    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    /// Redimensionne (interpolation haute qualité) — utilisé pour générer les .icns.
    static func resized(_ image: CGImage, to size: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = image.width < size ? .none : .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return ctx.makeImage()
    }
}
