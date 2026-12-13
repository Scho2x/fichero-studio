import AppKit
import PDFKit

// Moteur de conversion repris de Thermal Studio v0.3 :
// texte net (seuil adaptatif), photos tramées (Floyd-Steinberg serpentin),
// fonds gris allégés (trame de Bayer). Porté en Swift pour Fichero Studio.

enum ThermalMode: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case text = "Texte"
    case photo = "Photo"
    var id: String { rawValue }
    var hint: String {
        switch self {
        case .auto: return "Analyse chaque zone : texte net, photos tramées, fonds gris allégés."
        case .text: return "Lisibilité maximale : fonds gris supprimés, texte renforcé."
        case .photo: return "Tramage sur toute la page."
        }
    }
}

struct A4Params: Sendable, Equatable {
    var mode: ThermalMode = .auto
    var thickness: Double = 50     // « Épaisseur du texte » 0…100
    var clarity: Double = 50       // « Clarté des photos » 0…100
    var marginMM: Int = 3
    var rotateLandscape = true
    var fold = true                // papier en feuilles (hauteur A4 fixe) ou rouleau
}

enum A4Geometry {
    static let dpi = 203.0
    static let fullWidth = 1678          // 210 mm à 203 DPI (page complète, pour l'export PDF)
    static let fullHeight = 2376         // 297 mm
    static let printWidth = Hardware.a4WidthPx   // 1648 : largeur de la tête
    static let printRows = Hardware.a4PageRows   // 2360
    static var mm: Double { dpi / 25.4 }
}

private let bayer: [Int] = [0,32,8,40,2,34,10,42,48,16,56,24,50,18,58,26,12,44,4,36,14,46,6,38,60,28,52,20,62,30,54,22,
                            3,35,11,43,1,33,9,41,51,19,59,27,49,17,57,25,15,47,7,39,13,45,5,37,63,31,55,23,61,29,53,21]

/// Convertit une image RGBA (W×H) en image 1 bit. Retourne aussi la part de surface « photo ».
func thermalConvert(rgba: [UInt8], width W: Int, height H: Int, params s: A4Params) -> (Bitmap, Double) {
    let N = W * H
    let dpi = A4Geometry.dpi
    let k = 0.20 - 0.0012 * s.thickness
    let tmax = 180 + 0.5 * s.thickness
    let dark = 55.0
    let fill = s.mode == .auto
    let gamma = 1.15 - 0.007 * s.clarity

    var gL = [UInt8](repeating: 0, count: N)
    var gD = [UInt8](repeating: 0, count: N)
    rgba.withUnsafeBufferPointer { d in
        for i in 0..<N {
            let j = i * 4
            let r = Int(d[j]), g = Int(d[j + 1]), b = Int(d[j + 2])
            let L = (r * 77 + g * 150 + b * 29) >> 8
            let mx = max(r, g, b), mn = min(r, g, b)
            gL[i] = UInt8(L)
            let v = L - (((mx - mn) * 115) >> 8)
            gD[i] = UInt8(max(0, v))
        }
    }

    // 2. zones photo par blocs
    let B = Int((24 * dpi / 300).rounded())
    let bw = (W + B - 1) / B, bh = (H + B - 1) / B, nb = bw * bh
    var cls = [UInt8](repeating: 0, count: nb)
    if s.mode == .photo {
        for i in 0..<nb { cls[i] = 1 }
    } else {
        var bMean = [Float](repeating: 0, count: nb), bSd = [Float](repeating: 0, count: nb)
        var bWh = [Float](repeating: 0, count: nb), bFlat = [Float](repeating: 0, count: nb)
        var seed = [UInt8](repeating: 0, count: nb)
        var hb = [Int](repeating: 0, count: 32)
        for by in 0..<bh {
            for bx in 0..<bw {
                var n = 0, sum = 0, sq = 0, mid = 0, wh = 0, fl = 0
                for q in 0..<32 { hb[q] = 0 }
                let y1 = min(H, (by + 1) * B), x1 = min(W, (bx + 1) * B)
                for y in (by * B)..<y1 {
                    var i = y * W + bx * B
                    for x in (bx * B)..<x1 {
                        let g = Int(gL[i])
                        n += 1; sum += g; sq += g * g; hb[g >> 3] += 1
                        if g >= 235 { wh += 1 } else if g > 40 && g < 215 { mid += 1 }
                        let gr = x + 1 < W ? Int(gL[i + 1]) : g
                        let gb = y + 1 < H ? Int(gL[i + W]) : g
                        if gr == g && gb == g { fl += 1 }
                        i += 1
                    }
                }
                var t1 = 0, t2 = 0, pop = 0
                let pmin = Double(n) * 0.03
                for q in 0..<32 {
                    let v = hb[q]
                    if Double(v) >= pmin { pop += 1 }
                    if v > t1 { t2 = t1; t1 = v } else if v > t2 { t2 = v }
                }
                let b = by * bw + bx
                let mean = Double(sum) / Double(n)
                bMean[b] = Float(mean)
                bSd[b] = Float(max(0, Double(sq) / Double(n) - mean * mean).squareRoot())
                let midR = Float(mid) / Float(n)
                bWh[b] = Float(wh) / Float(n)
                bFlat[b] = Float(fl) / Float(n)
                if midR > 0.25 && pop >= 3 && bWh[b] < 0.3 && bFlat[b] < 0.6 { seed[b] = 1 }
            }
        }
        // graines isolées supprimées
        var c2 = [UInt8](repeating: 0, count: nb)
        for by in 0..<bh {
            for bx in 0..<bw where seed[by * bw + bx] != 0 {
                var c = 0
                for dy in -1...1 { for dx in -1...1 {
                    let yy = by + dy, xx = bx + dx
                    if yy >= 0 && yy < bh && xx >= 0 && xx < bw { c += Int(seed[yy * bw + xx]) }
                } }
                if c >= 3 { c2[by * bw + bx] = 1 }
            }
        }
        // croissance
        var stack: [Int] = []
        for b in 0..<nb where c2[b] != 0 { stack.append(b) }
        while let b = stack.popLast() {
            let by = b / bw, bx = b - by * bw
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let xx = bx + dx, yy = by + dy
                if xx < 0 || yy < 0 || xx >= bw || yy >= bh { continue }
                let nk = yy * bw + xx
                if c2[nk] != 0 { continue }
                if bMean[nk] <= 235 && ((bFlat[nk] < 0.6 && bWh[nk] < 0.3) || (bSd[nk] < 12 && bFlat[nk] < 0.92)) {
                    c2[nk] = 1; stack.append(nk)
                }
            }
        }
        // bords de photo
        for by in 0..<bh {
            for bx in 0..<bw {
                let b = by * bw + bx
                if c2[b] != 0 || bFlat[b] >= 0.8 { continue }
                var a = false
                for dy in -1...1 { for dx in -1...1 {
                    let yy = by + dy, xx = bx + dx
                    if yy >= 0 && yy < bh && xx >= 0 && xx < bw && c2[yy * bw + xx] == 1 { a = true }
                } }
                if a { c2[b] = 2 }
            }
        }
        cls = c2
    }
    var xb = [Int](repeating: 0, count: W)
    for x in 0..<W { xb[x] = x / B }

    // 3. image intégrale
    let W1 = W + 1
    var II = [UInt32](repeating: 0, count: W1 * (H + 1))
    for y in 0..<H {
        var rs: UInt32 = 0
        let o = (y + 1) * W1, p = y * W1, r = y * W
        for x in 0..<W {
            rs += UInt32(gD[r + x])
            II[o + x + 1] = II[p + x + 1] + rs
        }
    }

    // 4. cellules uniformes 8 px (fonds gris)
    let C = 8, cw = (W + C - 1) / C, ch = (H + C - 1) / C
    var flat = [UInt8](repeating: 0, count: cw * ch)
    if fill {
        for cy in 0..<ch {
            for cx in 0..<cw {
                var n = 0, sum = 0, sq = 0
                let y1 = min(H, cy * C + C), x1 = min(W, cx * C + C)
                for y in (cy * C)..<y1 {
                    var i = y * W + cx * C
                    for _ in (cx * C)..<x1 { let g = Int(gD[i]); n += 1; sum += g; sq += g * g; i += 1 }
                }
                let m = Double(sum) / Double(n)
                let sd = max(0, Double(sq) / Double(n) - m * m).squareRoot()
                if sd < 5 && m > 45 && m < 232 { flat[cy * cw + cx] = UInt8(m.rounded()) }
            }
        }
    }

    // 5. texte et traits
    var bits = [UInt8](repeating: 0, count: N)
    let R = Int((20 * dpi / 300).rounded())
    let k1 = 1 - k
    var photoPx = 0
    @inline(__always) func isPhoto(_ x: Int, _ y: Int) -> Bool {
        let c = cls[(y / B) * bw + xb[x]]
        return c == 1 || (c == 2 && gL[y * W + x] < 248)
    }
    for y in 0..<H {
        let y0 = max(0, y - R), y1 = min(H, y + R + 1)
        let o0 = y0 * W1, o1 = y1 * W1, dh = y1 - y0
        let brow = (y / B) * bw, crow = (y >> 3) * cw, bay = (y & 7) * 8, row = y * W
        for x in 0..<W {
            let cb = cls[brow + xb[x]]
            if cb == 1 || (cb == 2 && gL[row + x] < 248) { photoPx += 1; continue }
            let g = Double(gD[row + x])
            var black: Bool
            let f = fill ? Int(flat[crow + (x >> 3)]) : 0
            if g < dark {
                black = true
            } else if f > 0 {
                let t = Double(235 - f) / 180
                black = t > 0 && Double(bayer[bay + (x & 7)]) < pow(min(t, 1), 1.6) * 64
            } else if g >= tmax {
                black = false
            } else {
                let x0 = max(0, x - R), x1 = min(W, x + R + 1)
                let sum = Double(II[o1 + x1]) - Double(II[o0 + x1]) - Double(II[o1 + x0]) + Double(II[o0 + x0])
                black = g * Double((x1 - x0) * dh) < sum * k1
            }
            if black { bits[row + x] = 1 }
        }
    }

    // 6. photos : étalement + gamma + Floyd-Steinberg serpentin
    if photoPx > 0 {
        var hist = [Int](repeating: 0, count: 256)
        var cnt = 0
        for y in 0..<H { for x in 0..<W where isPhoto(x, y) { hist[Int(gL[y * W + x])] += 1; cnt += 1 } }
        var lo = 0, hi = 255, acc = 0
        for v in 0..<256 { acc += hist[v]; if Double(acc) >= Double(cnt) * 0.005 { lo = v; break } }
        acc = 0
        for v in stride(from: 255, through: 0, by: -1) { acc += hist[v]; if Double(acc) >= Double(cnt) * 0.005 { hi = v; break } }
        if hi - lo < 40 { lo = 0; hi = 255 }
        var lut = [Float](repeating: 0, count: 256)
        for v in 0..<256 {
            let t = min(1, max(0, Double(v - lo) / Double(hi - lo)))
            lut[v] = Float(pow(t, gamma) * 255)
        }
        var fb = [Float](repeating: 0, count: N)
        for y in 0..<H { for x in 0..<W where isPhoto(x, y) { fb[y * W + x] = lut[Int(gL[y * W + x])] } }
        func isP(_ x: Int, _ y: Int) -> Bool { x >= 0 && x < W && y < H && isPhoto(x, y) }
        for y in 0..<H {
            let ltr = (y & 1) == 0, d = ltr ? 1 : -1, row = y * W
            for n in 0..<W {
                let x = ltr ? n : W - 1 - n
                if !isP(x, y) { continue }
                let i = row + x, old = fb[i]
                let nw: Float = old < 128 ? 0 : 255
                let e = old - nw
                if nw == 0 { bits[i] = 1 }
                if isP(x + d, y) { fb[i + d] += e * 0.4375 }
                if y + 1 < H {
                    if isP(x - d, y + 1) { fb[i + W - d] += e * 0.1875 }
                    if isP(x, y + 1) { fb[i + W] += e * 0.3125 }
                    if isP(x + d, y + 1) { fb[i + W + d] += e * 0.0625 }
                }
            }
        }
    }
    return (Bitmap(width: W, height: H, bits: bits), Double(photoPx) / Double(N))
}

// MARK: - Mise en page A4

/// Dessine la page `index` du document sur une page A4 complète (RGBA, 203 DPI).
func renderA4RGBA(doc: LoadedDoc, index: Int, params p: A4Params) -> (rgba: [UInt8], width: Int, height: Int) {
    let W = A4Geometry.fullWidth
    let m = Int((Double(p.marginMM) * A4Geometry.mm).rounded())
    var src = doc.pageSize(index)
    var rotate = false
    if p.rotateLandscape && src.width > src.height {
        rotate = true
        src = CGSize(width: src.height, height: src.width)
    }
    let H = p.fold ? A4Geometry.fullHeight
                   : max(16, Int((Double(W - 2 * m) * Double(src.height) / Double(max(src.width, 1))).rounded()) + 2 * m)
    var px = [UInt8](repeating: 255, count: W * H * 4)
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    px.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(data: raw.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .high
        let area = CGRect(x: m, y: m, width: W - 2 * m, height: H - 2 * m)
        if doc.isTestChart {
            drawTestChart(ctx: ctx, width: W, height: H)
            return
        }
        let target = Int(area.width)
        guard let img = doc.pageImage(index, width: rotate ? Int(area.height) : target) else { return }
        let iw = CGFloat(rotate ? img.height : img.width), ih = CGFloat(rotate ? img.width : img.height)
        let s = min(area.width / iw, area.height / ih)
        let w = iw * s, h = ih * s
        ctx.saveGState()
        ctx.translateBy(x: area.midX, y: area.midY)
        if rotate { ctx.rotate(by: -.pi / 2) }
        let dw = rotate ? h : w, dh = rotate ? w : h
        ctx.draw(img, in: CGRect(x: -dw / 2, y: -dh / 2, width: dw, height: dh))
        ctx.restoreGState()
    }
    return (px, W, H)
}

/// Page convertie, à la largeur de la page complète (pour l'export PDF).
func convertA4Page(doc: LoadedDoc, index: Int, params: A4Params) -> Bitmap {
    let r = renderA4RGBA(doc: doc, index: index, params: params)
    return thermalConvert(rgba: r.rgba, width: r.width, height: r.height, params: params).0
}

/// Page prête pour la tête d'impression : recadrée à 1648 points de large (206 mm), centrée.
func printableA4Page(_ full: Bitmap, fold: Bool) -> Bitmap {
    let pw = A4Geometry.printWidth
    let x0 = (full.width - pw) / 2
    let rows = fold ? min(full.height, A4Geometry.printRows) : full.height
    var nb = [UInt8](repeating: 0, count: pw * rows)
    for y in 0..<rows {
        for x in 0..<pw { nb[y * pw + x] = full.bits[y * full.width + x0 + x] }
    }
    return Bitmap(width: pw, height: rows, bits: nb)
}

func rgbaImage(_ px: [UInt8], width: Int, height: Int) -> CGImage? {
    guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
}

// MARK: - Pages

/// « 1-3, 5 » → [0, 1, 2, 4]. Vide = toutes.
func parsePageRange(_ s: String, count: Int) -> [Int] {
    let trimmed = s.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty { return Array(0..<count) }
    var set = Set<Int>()
    for part in trimmed.split(whereSeparator: { ",; ".contains($0) }) {
        let bounds = part.split(separator: "-").compactMap { Int($0) }
        guard let a0 = bounds.first else { continue }
        let b0 = bounds.count > 1 ? bounds[1] : a0
        for i in min(a0, b0)...max(a0, b0) where i >= 1 && i <= count { set.insert(i - 1) }
    }
    return set.sorted()
}

// MARK: - Export PDF (1 bit, 203 DPI, sans mise à l'échelle)

func exportThermalPDF(_ pages: [Bitmap], to url: URL) -> Bool {
    var box = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
    guard let ctx = CGContext(url as CFURL, mediaBox: &box,
                              [kCGPDFContextCreator as String: "Fichero Studio \(appVersion)"] as CFDictionary) else { return false }
    for p in pages {
        guard let img = p.cgImage() else { continue }
        ctx.beginPDFPage(nil)
        ctx.interpolationQuality = .none
        let w = Double(p.width) / A4Geometry.dpi * 72
        let h = Double(p.height) / A4Geometry.dpi * 72
        ctx.draw(img, in: CGRect(x: (box.width - w) / 2, y: box.height - h, width: w, height: h))
        ctx.endPDFPage()
    }
    ctx.closePDF()
    return true
}

// MARK: - Mire de test

func drawTestChart(ctx: CGContext, width W: Int, height H: Int) {
    let k = A4Geometry.dpi / 300            // le dessin d'origine est prévu pour 300 DPI
    func px(_ pt: Double) -> CGFloat { CGFloat(pt * 300 / 72 * k) }
    func R(_ v: Double) -> CGFloat { CGFloat(v * k) }
    let top = CGFloat(H)
    // y compté depuis le haut, comme dans Thermal Studio
    func text(_ s: String, _ x: Double, _ y: CGFloat, size: CGFloat, bold: Bool = false, color: NSColor = .black) {
        let font = NSFont(name: bold ? "Helvetica-Bold" : "Helvetica", size: size) ?? NSFont.systemFont(ofSize: size)
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        a.draw(at: CGPoint(x: R(x), y: top - y - a.size().height))
        NSGraphicsContext.restoreGraphicsState()
    }
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        ctx.fill(CGRect(x: x, y: top - y - h, width: w, height: h))
    }
    ctx.setFillColor(gray: 0, alpha: 1)
    var y = R(150)
    text("Mire — Fichero Studio \(appVersion) — Fichero A4 · 203 DPI", 150, y, size: px(16), bold: true)
    y += px(28)
    for pt in [5.0, 6, 7, 8, 10, 12] {
        text("\(Int(pt)) pt  Facture n° 2026-0142 — Total TTC 1 234,56 € — Arâches 74300 — 0123456789", 150, y, size: px(pt))
        y += px(pt) * 1.7
    }
    let colors: [(NSColor, String)] = [(NSColor(white: 0.53, alpha: 1), "gris moyen #888"),
                                       (NSColor(white: 0.73, alpha: 1), "gris clair #bbb"),
                                       (NSColor(red: 0.16, green: 0.44, blue: 0.84, alpha: 1), "bleu"),
                                       (NSColor(red: 0.91, green: 0.71, blue: 0, alpha: 1), "jaune")]
    for (c, l) in colors {
        text("Texte 9 pt en \(l) — doit rester lisible", 150, y, size: px(9), color: c)
        y += px(9) * 1.7
    }
    y += R(40)
    ctx.setFillColor(gray: 0, alpha: 1)
    for (i, w) in [1, 2, 3, 4].enumerated() {
        rect(R(150), y + R(Double(i) * 40), R(1000), CGFloat(w))
        text("\(w) point\(w > 1 ? "s" : "")", 1180, y + R(Double(i) * 40) - R(12), size: px(8))
    }
    // damiers 1 et 2 points
    func checker(_ x0: CGFloat, _ y0: CGFloat, _ s: Int, _ n: CGFloat) {
        ctx.setFillColor(gray: 0, alpha: 1)
        var yy = 0
        while CGFloat(yy) < n {
            var xx = 0
            while CGFloat(xx) < n {
                if ((xx / s) + (yy / s)) % 2 == 0 { rect(x0.rounded() + CGFloat(xx), y0.rounded() + CGFloat(yy), CGFloat(s), CGFloat(s)) }
                xx += s
            }
            yy += s
        }
    }
    checker(R(1500), y - R(20), 1, R(240))
    checker(R(1800), y - R(20), 2, R(240))
    text("damier 1 point", 1500, y + R(235), size: px(8))
    text("damier 2 points", 1800, y + R(235), size: px(8))
    y += R(330)
    // dégradé uni
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                          colors: [CGColor(gray: 0, alpha: 1), CGColor(gray: 1, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.saveGState()
    ctx.clip(to: CGRect(x: R(150), y: top - y - R(160), width: R(2180), height: R(160)))
    ctx.drawLinearGradient(grad, start: CGPoint(x: R(150), y: 0), end: CGPoint(x: R(2330), y: 0), options: [])
    ctx.restoreGState()
    text("Dégradé uni (traité comme fond)", 150, y + R(170), size: px(8))
    y += R(240)
    // dégradé texturé (photo)
    var seed: UInt64 = 7
    func rnd() -> Double { seed = (seed * 16807) % 2147483647; return Double(seed) / 2147483647 }
    let gw = Int(R(2180)), gh = Int(R(360))
    var tex = [UInt8](repeating: 0, count: gw * gh)
    for yy in 0..<gh {
        for xx in 0..<gw {
            let base = 255 * Double(xx) / Double(gw - 1)
            let v = max(0, min(255, base + (rnd() - 0.5) * 70 + 30 * sin(Double(yy) / k / 25)))
            tex[yy * gw + xx] = UInt8(v)
        }
    }
    if let prov = CGDataProvider(data: Data(tex) as CFData),
       let img = CGImage(width: gw, height: gh, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: gw,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: prov, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
        ctx.draw(img, in: CGRect(x: R(150), y: top - y - CGFloat(gh), width: CGFloat(gw), height: CGFloat(gh)))
    }
    text("Dégradé texturé (traité comme photo)", 150, y + R(370), size: px(8))
    y += R(450)
    // aplat noir, motif QR, code-barres
    ctx.setFillColor(gray: 0, alpha: 1)
    rect(R(150), y, R(236), R(236))
    text("aplat 2 cm", 150, y + R(246), size: px(8))
    if let qr = qrCodeImage("https://milkhotel.fr — mire Fichero Studio") {
        ctx.saveGState()
        ctx.interpolationQuality = .none
        let side = CGFloat(qr.width * Int(R(300)) / qr.width)
        ctx.draw(qr, in: CGRect(x: R(550), y: top - y - side, width: side, height: side))
        ctx.restoreGState()
        text("QR code (doit rester net)", 550, y + side + R(10), size: px(8))
    }
    seed = 99
    var bx = R(1000)
    while bx < R(2300) {
        let w = R([3.0, 6, 9][Int(rnd() * 3) % 3])
        rect(bx, y, w, R(240))
        bx += w + R([3.0, 6, 9][Int(rnd() * 3) % 3])
    }
    text("barres de 3, 6 et 9 px", 1000, y + R(250), size: px(8))
    y += R(420)
    let lines = ["À l'impression, vérifier :",
                 "• damier 1 point : gris uniforme et régulier ;",
                 "• texte 5–6 pt lisible ; traits de 1 point visibles ; QR et barres nets."]
    for (i, l) in lines.enumerated() { text(l, 150, y + CGFloat(i) * px(9) * 1.8, size: px(9)) }
}
