import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import PDFKit

// MARK: - Image 1 bit prête à imprimer

struct Bitmap {
    let width: Int
    let height: Int
    var bits: [UInt8]   // 1 = noir (chauffe), 0 = blanc

    var bytesPerRow: Int { (width + 7) / 8 }

    func packed() -> Data {
        let bpr = bytesPerRow
        var out = [UInt8](repeating: 0, count: bpr * height)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where bits[row + x] != 0 {
                out[y * bpr + x / 8] |= UInt8(0x80 >> (x % 8))
            }
        }
        return Data(out)
    }

    /// Commande raster ESC/POS « GS v 0 ».
    func rasterCommand() -> Data {
        let bpr = bytesPerRow
        var d = Data([0x1D, 0x76, 0x30, 0x00,
                      UInt8(bpr & 0xFF), UInt8((bpr >> 8) & 0xFF),
                      UInt8(height & 0xFF), UInt8((height >> 8) & 0xFF)])
        d.append(packed())
        return d
    }

    /// Rotation de 90° dans le sens inverse des aiguilles d'une montre.
    func rotatedCCW() -> Bitmap {
        let nw = height, nh = width
        var nb = [UInt8](repeating: 0, count: nw * nh)
        for ny in 0..<nh {
            let ox = width - 1 - ny
            for nx in 0..<nw {
                nb[ny * nw + nx] = bits[nx * width + ox]
            }
        }
        return Bitmap(width: nw, height: nh, bits: nb)
    }

    /// Décale le contenu : dx > 0 vers la droite, dy > 0 vers le haut (le bord est rempli de blanc).
    func shifted(dx: Int, dy: Int) -> Bitmap {
        if dx == 0 && dy == 0 { return self }
        var nb = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let sy = y + dy
            guard sy >= 0 && sy < height else { continue }
            for x in 0..<width {
                let sx = x - dx
                guard sx >= 0 && sx < width else { continue }
                nb[y * width + x] = bits[sy * width + sx]
            }
        }
        return Bitmap(width: width, height: height, bits: nb)
    }

    func rotated180() -> Bitmap {
        Bitmap(width: width, height: height, bits: Array(bits.reversed()))
    }

    func cgImage() -> CGImage? {
        let px = bits.map { $0 != 0 ? UInt8(0) : UInt8(255) }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

// MARK: - Rendu en niveaux de gris

struct GrayImage {
    let width: Int
    let height: Int
    var px: [UInt8]   // 0 = noir, 255 = blanc
}

func drawGray(width: Int, height: Int, _ body: (CGContext) -> Void) -> GrayImage {
    var px = [UInt8](repeating: 255, count: width * height)
    let cs = CGColorSpaceCreateDeviceGray()
    px.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        body(ctx)
    }
    return GrayImage(width: width, height: height, px: px)
}

enum DitherMode: String, CaseIterable, Identifiable {
    case sharp = "Net (texte)"
    case floyd = "Tramage (photo)"
    case atkinson = "Tramage doux"
    var id: String { rawValue }
}

func ditherImage(_ g: GrayImage, mode: DitherMode, brightness: Double, contrast: Double) -> Bitmap {
    let w = g.width, h = g.height, n = w * h
    var f = [Float](repeating: 0, count: n)
    let b = Float(brightness * 128), c = Float(contrast)
    for i in 0..<n { f[i] = (Float(g.px[i]) - 128) * c + 128 + b }
    var bits = [UInt8](repeating: 0, count: n)

    f.withUnsafeMutableBufferPointer { fp in
        bits.withUnsafeMutableBufferPointer { bp in
            switch mode {
            case .sharp:
                for i in 0..<n { bp[i] = fp[i] < 128 ? 1 : 0 }
            case .floyd:
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        let old = fp[i]
                        let new: Float = old < 128 ? 0 : 255
                        bp[i] = new == 0 ? 1 : 0
                        let e = old - new
                        if x + 1 < w { fp[i + 1] += e * 7 / 16 }
                        if y + 1 < h {
                            if x > 0 { fp[i + w - 1] += e * 3 / 16 }
                            fp[i + w] += e * 5 / 16
                            if x + 1 < w { fp[i + w + 1] += e / 16 }
                        }
                    }
                }
            case .atkinson:
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        let old = fp[i]
                        let new: Float = old < 128 ? 0 : 255
                        bp[i] = new == 0 ? 1 : 0
                        let e = (old - new) / 8
                        if x + 1 < w { fp[i + 1] += e }
                        if x + 2 < w { fp[i + 2] += e }
                        if y + 1 < h {
                            if x > 0 { fp[i + w - 1] += e }
                            fp[i + w] += e
                            if x + 1 < w { fp[i + w + 1] += e }
                        }
                        if y + 2 < h { fp[i + 2 * w] += e }
                    }
                }
            }
        }
    }
    return Bitmap(width: w, height: h, bits: bits)
}

// MARK: - Outils de dessin

func drawImageFit(_ img: CGImage, in rect: CGRect, ctx: CGContext, crisp: Bool = false) {
    let iw = CGFloat(img.width), ih = CGFloat(img.height)
    guard iw > 0, ih > 0 else { return }
    let s = min(rect.width / iw, rect.height / ih)
    let w = iw * s, h = ih * s
    let r = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    ctx.saveGState()
    if crisp { ctx.interpolationQuality = .none }
    ctx.draw(img, in: r)
    ctx.restoreGState()
}

let systemFontName = "Système (SF Pro)"

/// Familles proposées en tête de liste, puis toutes celles installées.
func availableFontFamilies() -> [String] {
    let installed = NSFontManager.shared.availableFontFamilies
    let favorites = ["Helvetica Neue", "Avenir Next", "Avenir Next Condensed", "Futura", "Gill Sans",
                     "DIN Alternate", "DIN Condensed", "Arial Narrow", "Impact", "Georgia",
                     "Baskerville", "Didot", "American Typewriter", "Menlo", "Courier New",
                     "Chalkboard SE", "Marker Felt", "Noteworthy", "Bradley Hand", "Snell Roundhand"]
        .filter { installed.contains($0) }
    let rest = installed.filter { !favorites.contains($0) && !$0.hasPrefix(".") }
    return [systemFontName] + favorites + rest
}

struct FontSpec {
    var family: String
    var bold: Bool
    var italic: Bool

    func font(size: CGFloat) -> NSFont {
        let fm = NSFontManager.shared
        var f: NSFont
        if family == systemFontName {
            f = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        } else {
            var traits: NSFontTraitMask = []
            if bold { traits.insert(.boldFontMask) }
            f = fm.font(withFamily: family, traits: traits, weight: bold ? 9 : 5, size: size)
                ?? fm.font(withFamily: family, traits: [], weight: 5, size: size)
                ?? NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        }
        if italic { f = fm.convert(f, toHaveTrait: .italicFontMask) }
        return f
    }
}

private func attributed(_ text: String, size: CGFloat, font: FontSpec, align: NSTextAlignment) -> NSAttributedString {
    let p = NSMutableParagraphStyle()
    p.alignment = align
    p.lineBreakMode = .byWordWrapping
    return NSAttributedString(string: text, attributes: [.font: font.font(size: size),
                                                         .foregroundColor: NSColor.black,
                                                         .paragraphStyle: p])
}

private func textFits(_ text: String, size: CGFloat, font: FontSpec, align: NSTextAlignment, in rect: CGRect) -> Bool {
    let a = attributed(text, size: size, font: font, align: align)
    let b = a.boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                           options: [.usesLineFragmentOrigin, .usesFontLeading])
    if b.height > rect.height { return false }
    let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" })
    for w in words {
        // marge de 4 % : les jambages et l'italique dépassent un peu de la boîte mesurée
        let ws = attributed(String(w), size: size, font: font, align: align).size()
        if ws.width * 1.04 > rect.width { return false }
    }
    return true
}

func drawText(_ text: String, in rect: CGRect, ctx: CGContext, size: CGFloat, font: FontSpec,
              align: NSTextAlignment, autoFit: Bool) {
    guard !text.isEmpty, rect.width > 4, rect.height > 4 else { return }
    var s = size
    if autoFit {
        var lo: CGFloat = 6, hi: CGFloat = 220
        for _ in 0..<16 {
            let mid = (lo + hi) / 2
            if textFits(text, size: mid, font: font, align: align, in: rect) { lo = mid } else { hi = mid }
        }
        s = lo
    }
    let a = attributed(text, size: s, font: font, align: align)
    let b = a.boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                           options: [.usesLineFragmentOrigin, .usesFontLeading])
    let h = ceil(b.height)
    let drawRect = CGRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    a.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    NSGraphicsContext.restoreGraphicsState()
}

/// Gabarit de calage : cadre au ras du bord, croix au centre, repères tous les 5 mm.
func drawCalibration(ctx: CGContext, width: Int, height: Int, lengthMM: Int) {
    let w = CGFloat(width), h = CGFloat(height)
    ctx.setStrokeColor(gray: 0, alpha: 1)
    ctx.setFillColor(gray: 0, alpha: 1)
    ctx.setLineWidth(2)
    ctx.stroke(CGRect(x: 1, y: 1, width: w - 2, height: h - 2))
    ctx.setLineWidth(1)
    ctx.move(to: CGPoint(x: w / 2, y: 0)); ctx.addLine(to: CGPoint(x: w / 2, y: h))
    ctx.move(to: CGPoint(x: 0, y: h / 2)); ctx.addLine(to: CGPoint(x: w, y: h / 2))
    ctx.strokePath()
    var x: CGFloat = 40
    while x < w {
        ctx.fill(CGRect(x: x - 1, y: 0, width: 2, height: 10))
        ctx.fill(CGRect(x: x - 1, y: h - 10, width: 2, height: 10))
        x += 40
    }
    let font = FontSpec(family: systemFontName, bold: true, italic: false)
    drawText("G", in: CGRect(x: 6, y: h / 2 + 4, width: 30, height: h / 2 - 12), ctx: ctx,
             size: 22, font: font, align: .left, autoFit: false)
    drawText("D", in: CGRect(x: w - 36, y: h / 2 + 4, width: 30, height: h / 2 - 12), ctx: ctx,
             size: 22, font: font, align: .right, autoFit: false)
    drawText("\(lengthMM) mm", in: CGRect(x: w / 2 + 6, y: 8, width: w / 2 - 20, height: h / 2 - 12), ctx: ctx,
             size: 18, font: FontSpec(family: systemFontName, bold: false, italic: false), align: .left, autoFit: false)
}

private let ciContext = CIContext()

func qrCodeImage(_ s: String) -> CGImage? {
    guard !s.isEmpty else { return nil }
    let f = CIFilter.qrCodeGenerator()
    f.message = Data(s.utf8)
    f.correctionLevel = "M"
    guard let out = f.outputImage else { return nil }
    return ciContext.createCGImage(out, from: out.extent)
}

func barcodeImage(_ s: String) -> CGImage? {
    guard !s.isEmpty, let data = s.data(using: .ascii) else { return nil }
    let f = CIFilter.code128BarcodeGenerator()
    f.message = data
    f.quietSpace = 0
    f.barcodeHeight = 10
    guard let out = f.outputImage else { return nil }
    return ciContext.createCGImage(out, from: out.extent)
}

// MARK: - Documents chargés (PDF ou image)

final class LoadedDoc: @unchecked Sendable {
    let name: String
    let pdf: PDFDocument?
    let image: CGImage?
    let isTestChart: Bool

    /// Mire de test de l'imprimante A4.
    init(testChart: Void) {
        name = "Mire de test"
        pdf = nil
        image = nil
        isTestChart = true
    }

    var baseName: String { (name as NSString).deletingPathExtension }

    init?(url: URL) {
        name = url.lastPathComponent
        isTestChart = false
        if url.pathExtension.lowercased() == "pdf" {
            guard let d = PDFDocument(url: url), d.pageCount > 0 else { return nil }
            pdf = d
            image = nil
        } else {
            guard let ns = NSImage(contentsOf: url),
                  let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            pdf = nil
            image = cg
        }
    }

    var pageCount: Int { pdf?.pageCount ?? 1 }

    /// Taille de la page (en points), rotation comprise.
    func pageSize(_ i: Int) -> CGSize {
        if let pdf, let page = pdf.page(at: i) {
            let b = page.bounds(for: .mediaBox)
            return page.rotation % 180 != 0 ? CGSize(width: b.height, height: b.width) : b.size
        }
        if let image { return CGSize(width: image.width, height: image.height) }
        return CGSize(width: 210, height: 297)
    }

    /// Image de la page, pour un rendu d'environ `width` pixels de large.
    func pageImage(_ i: Int, width: Int) -> CGImage? {
        if let pdf, let page = pdf.page(at: i) {
            let sz = pageSize(i)
            let h = CGFloat(width) * sz.height / max(sz.width, 1)
            let thumb = page.thumbnail(of: CGSize(width: CGFloat(width), height: h), for: .mediaBox)
            return thumb.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return image
    }
}
