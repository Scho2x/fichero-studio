import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum LabelContent: String, CaseIterable, Identifiable {
    case text = "Texte"
    case qr = "QR code"
    case barcode = "Code-barres"
    case image = "Image"
    var id: String { rawValue }
}

enum A4Paper: String, CaseIterable, Identifiable {
    case fold = "Feuilles (paravent)"
    case roll = "Rouleau"
    var id: String { rawValue }
}

/// Caractéristiques relevées dans le SDK officiel (classe A40a / D11s).
enum Hardware {
    static let dotsPerMM = 8                 // 203 DPI
    static let labelWidthPx = 96             // tête de l'étiqueteuse : 12 mm
    static let a4WidthPx = 1648              // tête A4 : 206 mm
    static let a4PageRows = 2360             // ~295 mm, marge de sécurité sur 297 mm
}

@MainActor
final class AppState: ObservableObject {
    @Published var mode: PrinterModel = .label

    // MARK: Étiquette
    @Published var labelLength = 30 { didSet { save(labelLength, "labelLength") } }
    @Published var labelContent: LabelContent = .text
    @Published var labelText = "Milkhotel"
    @Published var autoFit = true { didSet { save(autoFit, "autoFit") } }
    @Published var fontSize: Double = 40 { didSet { save(fontSize, "fontSize") } }
    @Published var bold = true { didSet { save(bold, "bold") } }
    @Published var italic = false { didSet { save(italic, "italic") } }
    @Published var fontFamily = systemFontName { didSet { save(fontFamily, "fontFamily") } }
    @Published var alignment = 1
    @Published var offsetLength: Double = 0 { didSet { save(offsetLength, "offsetLength") } }
    @Published var offsetHeight: Double = 0 { didSet { save(offsetHeight, "offsetHeight") } }
    @Published var calibrationPattern = false
    @Published var qrText = "https://milkhotel.fr"
    @Published var barcodeText = "123456789"
    @Published var labelImage: CGImage?
    @Published var labelImageName = ""
    @Published var labelDensity = 1 { didSet { save(labelDensity, "labelDensity") } }

    // Étiquettes en série
    @Published var batch: LabelBatch?
    @Published var batchIndex = 0
    @Published var batchHeader = true { didSet { reloadBatch() } }
    private var batchURL: URL?

    // MARK: A4
    @Published var a4Doc: LoadedDoc?
    @Published var a4PageIndex = 0
    @Published var a4Paper: A4Paper = .fold
    @Published var a4Range = ""
    @Published var a4Density = 2 { didSet { save(a4Density, "a4Density") } }
    @Published var thermalMode: ThermalMode = .auto
    @Published var thickness: Double = 50 { didSet { save(thickness, "thickness") } }
    @Published var clarity: Double = 50 { didSet { save(clarity, "clarity") } }
    @Published var marginMM = 3 { didSet { save(marginMM, "marginMM") } }
    @Published var rotateLandscape = true
    @Published var showOriginal = false
    @Published var rendering = false

    // MARK: Commun
    @Published var ditherMode: DitherMode = .sharp
    @Published var brightness: Double = 0
    @Published var contrast: Double = 1
    @Published var copies = 1
    @Published var flip = false
    @Published var preview: CGImage?
    @Published var message: String?

    private var imageVersion = 0
    private var docVersion = 0

    init() {
        let d = UserDefaults.standard
        if d.object(forKey: "autoFit") != nil { autoFit = d.bool(forKey: "autoFit") }
        if d.object(forKey: "fontSize") != nil { fontSize = d.double(forKey: "fontSize") }
        if d.object(forKey: "bold") != nil { bold = d.bool(forKey: "bold") }
        if d.object(forKey: "italic") != nil { italic = d.bool(forKey: "italic") }
        if let f = d.string(forKey: "fontFamily") { fontFamily = f }
        if d.object(forKey: "offsetLength") != nil { offsetLength = d.double(forKey: "offsetLength") }
        if d.object(forKey: "offsetHeight") != nil { offsetHeight = d.double(forKey: "offsetHeight") }
        if d.object(forKey: "labelDensity") != nil { labelDensity = d.integer(forKey: "labelDensity") }
        if d.object(forKey: "labelLength") != nil { labelLength = d.integer(forKey: "labelLength") }
        if d.object(forKey: "a4Density") != nil { a4Density = d.integer(forKey: "a4Density") }
        if d.object(forKey: "thickness") != nil { thickness = d.double(forKey: "thickness") }
        if d.object(forKey: "clarity") != nil { clarity = d.double(forKey: "clarity") }
        if d.object(forKey: "marginMM") != nil { marginMM = d.integer(forKey: "marginMM") }
    }

    private func save(_ v: Any, _ key: String) { UserDefaults.standard.set(v, forKey: key) }

    var a4Params: A4Params {
        A4Params(mode: thermalMode, thickness: thickness, clarity: clarity, marginMM: marginMM,
                 rotateLandscape: rotateLandscape, fold: a4Paper == .fold)
    }

    var previewKey: String {
        [ mode.rawValue, "\(labelLength)", labelContent.rawValue, labelText, "\(autoFit)", "\(fontSize)",
          "\(bold)", "\(italic)", fontFamily, "\(offsetLength)", "\(offsetHeight)", "\(calibrationPattern)",
          "\(alignment)", qrText, barcodeText, "\(imageVersion)", "\(docVersion)", "\(batchIndex)",
          "\(batch?.count ?? -1)", "\(a4PageIndex)", a4Paper.rawValue, ditherMode.rawValue,
          "\(brightness)", "\(contrast)", thermalMode.rawValue, "\(thickness)", "\(clarity)",
          "\(marginMM)", "\(rotateLandscape)", "\(showOriginal)" ]
            .joined(separator: "|")
    }

    var canPrint: Bool {
        switch mode {
        case .label: return labelContent != .image || labelImage != nil || calibrationPattern
        case .a4: return a4Doc != nil
        }
    }

    var a4SelectedPages: [Int] {
        guard let doc = a4Doc else { return [] }
        return parsePageRange(a4Range, count: doc.pageCount)
    }

    // MARK: Fichiers

    func openFile() {
        let panel = NSOpenPanel()
        var types: [UTType] = [.pdf, .image]
        if mode == .label {
            types += [.commaSeparatedText, .tabSeparatedText, .plainText]
            if let x = UTType(filenameExtension: "xlsx") { types.append(x) }
        }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }

    func openBatch() {
        let panel = NSOpenPanel()
        var types: [UTType] = [.commaSeparatedText, .tabSeparatedText, .plainText]
        if let x = UTType(filenameExtension: "xlsx") { types.append(x) }
        panel.allowedContentTypes = types
        panel.message = "Choisissez un fichier Excel, CSV ou texte : une ligne = une étiquette."
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }

    func handleDrop(_ providers: [NSItemProvider]) {
        guard let p = providers.first else { return }
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in self.load(url) }
        }
    }

    func load(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if batchExtensions.contains(ext) {
            batchURL = url
            mode = .label
            reloadBatch()
            return
        }
        let isPDF = ext == "pdf"
        if mode == .label && !isPDF {
            guard let ns = NSImage(contentsOf: url),
                  let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                message = "Impossible d'ouvrir \(url.lastPathComponent)."
                return
            }
            labelImage = cg
            labelImageName = url.lastPathComponent
            labelContent = .image
            if ditherMode == .sharp { ditherMode = .floyd }
            imageVersion += 1
            message = nil
            return
        }
        guard let doc = LoadedDoc(url: url) else {
            message = "Impossible d'ouvrir \(url.lastPathComponent). Word, Excel, Pages : exportez d'abord en PDF."
            return
        }
        setA4Doc(doc)
    }

    func loadTestChart() {
        setA4Doc(LoadedDoc(testChart: ()))
    }

    private func setA4Doc(_ doc: LoadedDoc) {
        a4Doc = doc
        a4PageIndex = 0
        a4Range = ""
        docVersion += 1
        mode = .a4
        message = nil
    }

    private func reloadBatch() {
        guard let url = batchURL else { return }
        do {
            let b = try loadBatch(url: url, header: batchHeader)
            let hadBatch = batch != nil
            batch = b
            batchIndex = 0
            if labelContent == .image { labelContent = .text }
            // Premier chargement : modèle proposé à partir des colonnes
            if !hadBatch && !labelText.contains("{") && !qrText.contains("{") && !barcodeText.contains("{") {
                let cols = b.columns.enumerated()
                    .filter { $0.offset != b.quantityColumn }
                    .prefix(3).map { "{\($0.element)}" }
                labelText = cols.joined(separator: "\n")
            }
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    func closeBatch() {
        batch = nil
        batchURL = nil
        batchIndex = 0
    }

    func insertDate() {
        labelText = labelText.isEmpty ? "{date}" : labelText + "\n{date}"
    }

    func insertField(_ column: String) {
        let token = "{\(column)}"
        switch labelContent {
        case .qr: qrText = qrText.contains("{") ? qrText + token : token
        case .barcode: barcodeText = barcodeText.contains("{") ? barcodeText + token : token
        default: labelText = labelText.isEmpty ? token : labelText + (labelText.hasSuffix("\n") ? "" : " ") + token
        }
    }

    // MARK: Rendu étiquette

    func makeLabelBitmap(row: Int? = nil) -> Bitmap {
        let W = labelLength * Hardware.dotsPerMM
        let H = Hardware.labelWidthPx
        let aligns: [NSTextAlignment] = [.left, .center, .right]
        let align = aligns[max(0, min(2, alignment))]
        let content = labelContent
        let columns = batch?.columns ?? []
        let values: [String] = (row != nil && batch != nil) ? batch!.rows[row!] : []
        func fill(_ t: String) -> String { fillTemplate(t, columns: columns, values: values) }
        let text = fill(labelText), qr = fill(qrText), code = fill(barcodeText)
        let img = labelImage
        let size = CGFloat(fontSize), fit = autoFit
        let font = FontSpec(family: fontFamily, bold: bold, italic: italic)
        let pattern = calibrationPattern
        let mx = 12, my = 6   // marges de sécurité : 1,5 mm en longueur, 0,75 mm en hauteur

        let g = drawGray(width: W, height: H) { ctx in
            let inset = CGRect(x: 0, y: 0, width: W, height: H).insetBy(dx: CGFloat(mx), dy: CGFloat(my))
            if pattern {
                drawCalibration(ctx: ctx, width: W, height: H, lengthMM: W / Hardware.dotsPerMM)
                return
            }
            switch content {
            case .text:
                drawText(text, in: inset, ctx: ctx, size: size, font: font, align: align, autoFit: fit)
            case .qr:
                guard let q = qrCodeImage(qr) else { return }
                let modules = max(q.width, 1)
                let scale = max(1, (H - 2 * my) / modules)
                let side = modules * scale
                let r = CGRect(x: mx, y: (H - side) / 2, width: side, height: side)
                ctx.saveGState()
                ctx.interpolationQuality = .none
                ctx.draw(q, in: r)
                ctx.restoreGState()
                let tr = CGRect(x: mx + side + 8, y: my, width: W - side - 2 * mx - 8, height: H - 2 * my)
                if tr.width > 20 {
                    drawText(text, in: tr, ctx: ctx, size: size, font: font, align: align, autoFit: fit)
                }
            case .barcode:
                guard let b = barcodeImage(code) else { return }
                let scale = max(1, (W - 2 * mx) / max(b.width, 1))
                let bw = b.width * scale
                let r = CGRect(x: (W - bw) / 2, y: 28, width: bw, height: H - 28 - my)
                ctx.saveGState()
                ctx.interpolationQuality = .none
                ctx.draw(b, in: r)
                ctx.restoreGState()
                drawText(code, in: CGRect(x: mx, y: 4, width: W - 2 * mx, height: 22), ctx: ctx,
                         size: 18, font: FontSpec(family: font.family, bold: false, italic: false),
                         align: .center, autoFit: false)
            case .image:
                if let img { drawImageFit(img, in: inset, ctx: ctx) }
            }
        }
        let b = ditherImage(g, mode: pattern ? .sharp : ditherMode, brightness: brightness, contrast: contrast)
        return b.shifted(dx: Int((offsetLength * Double(Hardware.dotsPerMM)).rounded()),
                         dy: Int((offsetHeight * Double(Hardware.dotsPerMM)).rounded()))
    }

    // MARK: Aperçu

    func refreshPreview() async {
        switch mode {
        case .label:
            let row = batch != nil ? min(batchIndex, max(0, (batch?.count ?? 1) - 1)) : nil
            preview = makeLabelBitmap(row: row).cgImage()
        case .a4:
            guard let doc = a4Doc else { preview = nil; return }
            let idx = min(a4PageIndex, doc.pageCount - 1)
            let params = a4Params
            let original = showOriginal
            rendering = true
            let img: CGImage? = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                if original {
                    let r = renderA4RGBA(doc: doc, index: idx, params: params)
                    return rgbaImage(r.rgba, width: r.width, height: r.height)
                }
                return convertA4Page(doc: doc, index: idx, params: params).cgImage()
            }.value
            if !Task.isCancelled { preview = img }
            rendering = false
        }
    }

    // MARK: Impression

    func startPrint(link: PrinterLink) async {
        message = nil
        do {
            switch mode {
            case .label:
                if let b = batch, !calibrationPattern {
                    var jobs: [(Bitmap, Int)] = []
                    for r in 0..<b.count {
                        let n = b.quantity(r, fallback: copies)
                        guard n > 0 else { continue }
                        var bmp = makeLabelBitmap(row: r).rotatedCCW()
                        if flip { bmp = bmp.rotated180() }
                        jobs.append((bmp, n))
                    }
                    try await link.printLabels(jobs, density: labelDensity)
                    let total = jobs.reduce(0) { $0 + $1.1 }
                    message = "\(total) étiquettes imprimées (\(jobs.count) différentes)."
                } else {
                    var b = makeLabelBitmap().rotatedCCW()
                    if flip { b = b.rotated180() }
                    try await link.printLabel(b, copies: copies, density: labelDensity)
                    message = copies > 1 ? "\(copies) étiquettes imprimées." : "Étiquette imprimée."
                }
            case .a4:
                guard a4Doc != nil else { return }
                let pages = try await preparePages(forPrinting: true)
                try await link.printA4(pages, copies: copies, density: a4Density, fold: a4Paper == .fold)
                message = "Impression terminée."
            }
        } catch {
            message = error.localizedDescription
            link.addLog("Erreur : \(error.localizedDescription)")
        }
    }

    private func preparePages(forPrinting: Bool) async throws -> [Bitmap] {
        guard let doc = a4Doc else { return [] }
        let indices = a4SelectedPages
        guard !indices.isEmpty else { throw PrinterError.printer("Aucune page sélectionnée.") }
        let params = a4Params
        let flip = self.flip
        var out: [Bitmap] = []
        for (n, i) in indices.enumerated() {
            message = "Préparation page \(n + 1)/\(indices.count)…"
            let b = await Task.detached(priority: .userInitiated) { () -> Bitmap in
                let full = convertA4Page(doc: doc, index: i, params: params)
                let page = forPrinting ? printableA4Page(full, fold: params.fold) : full
                return flip ? page.rotated180() : page
            }.value
            out.append(b)
        }
        message = nil
        return out
    }

    func exportPDF() async {
        guard let doc = a4Doc else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(doc.baseName)_Fichero_203dpi.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let pages = try await preparePages(forPrinting: false)
            message = "Écriture du PDF…"
            let ok = await Task.detached { exportThermalPDF(pages, to: url) }.value
            message = ok ? "PDF prêt : \(url.lastPathComponent) · \(pages.count) page(s)" : "Impossible d'écrire le PDF."
        } catch {
            message = error.localizedDescription
        }
    }
}
