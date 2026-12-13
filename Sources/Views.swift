import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var link: PrinterLink
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: 340)
            Divider()
            MainArea()
        }
        .onChange(of: link.model) { _, m in
            if let m { state.mode = m }
        }
    }
}

// MARK: - Zone principale

struct MainArea: View {
    @EnvironmentObject var state: AppState
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Mode", selection: $state.mode) {
                    ForEach(PrinterModel.allCases) { m in Text(m.title).tag(m) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)

                if state.mode == .a4 && state.a4Doc != nil {
                    Picker("Vue", selection: $state.showOriginal) {
                        Text("Avant").tag(true)
                        Text("Après").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 130)
                    if state.rendering { ProgressView().controlSize(.small) }
                }

                Spacer()

                if state.mode == .label, let b = state.batch, b.count > 0 {
                    Button { state.batchIndex = max(0, state.batchIndex - 1) } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(state.batchIndex == 0)
                    Text("Étiquette \(state.batchIndex + 1) / \(b.count)")
                        .monospacedDigit()
                    Button { state.batchIndex = min(b.count - 1, state.batchIndex + 1) } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(state.batchIndex >= b.count - 1)
                }

                if state.mode == .a4, let doc = state.a4Doc, doc.pageCount > 1 {
                    Button { state.a4PageIndex = max(0, state.a4PageIndex - 1) } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(state.a4PageIndex == 0)
                    Text("Page \(state.a4PageIndex + 1) / \(doc.pageCount)")
                        .monospacedDigit()
                    Button { state.a4PageIndex = min(doc.pageCount - 1, state.a4PageIndex + 1) } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(state.a4PageIndex >= doc.pageCount - 1)
                }

                Button { state.openFile() } label: {
                    Label("Ouvrir…", systemImage: "folder")
                }
            }
            .padding(12)

            Divider()

            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                PreviewView()
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.accentColor, lineWidth: 3)
                        .padding(10)
                }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
                state.handleDrop(providers)
                return true
            }
        }
        .task(id: state.previewKey) {
            try? await Task.sleep(nanoseconds: state.mode == .a4 ? 300_000_000 : 100_000_000)
            if !Task.isCancelled { await state.refreshPreview() }
        }
    }
}

struct PreviewView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        GeometryReader { geo in
            if let img = state.preview {
                let iw = CGFloat(img.width)
                let ih = CGFloat(img.height)
                let maxScale: CGFloat = state.mode == .label ? 6 : 1
                let s = min((geo.size.width - 80) / iw, (geo.size.height - 90) / ih, maxScale)
                VStack(spacing: 14) {
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: max(1, iw * s), height: max(1, ih * s))
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: state.mode == .label ? 6 : 1))
                        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    Text(caption(img))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(state.mode == .a4
                         ? "Déposez un PDF ou une image ici"
                         : "Saisissez un texte à gauche, ou déposez une image ou un fichier Excel / CSV")
                        .foregroundStyle(.secondary)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    private func caption(_ img: CGImage) -> String {
        switch state.mode {
        case .label:
            let base = "Étiquette \(state.labelLength) × 14 mm — aperçu du rendu thermique"
            if let b = state.batch { return base + " — ligne \(state.batchIndex + 1) sur \(b.count)" }
            return base
        case .a4:
            let mm = img.height / Hardware.dotsPerMM
            return state.showOriginal
                ? "Avant conversion — page A4"
                : "Après conversion — 210 × \(mm) mm à 203 DPI (la tête imprime 206 mm de large)"
        }
    }
}

// MARK: - Barre latérale

struct Sidebar: View {
    @EnvironmentObject var link: PrinterLink
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PrinterBox()
                if state.mode == .label {
                    LabelSettings()
                    BatchBox()
                    CalibrationBox()
                } else {
                    A4Settings()
                    ThermalSettings()
                }
                RenderSettings()
                PrintBox()
                LogBox()
                Text("Fichero Studio v\(appVersion)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(14)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct PrinterBox: View {
    @EnvironmentObject var link: PrinterLink

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if !link.bluetoothReady {
                    Label(link.bluetoothMessage, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else if let name = link.connectedName {
                    HStack(alignment: .top) {
                        Image(systemName: "printer.fill")
                            .foregroundStyle(.green)
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).fontWeight(.semibold)
                            Text(details).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Déconnecter") { link.disconnect() }
                            .controlSize(.small)
                            .disabled(link.busy)
                    }
                } else {
                    Text(link.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(link.found) { f in
                        HStack {
                            Image(systemName: PrinterModel.guess(f.name) == .a4 ? "printer" : "tag")
                            Text(f.name).lineLimit(1)
                            Spacer()
                            Button("Connecter") { link.connect(f) }
                                .controlSize(.small)
                                .disabled(link.connecting)
                        }
                    }
                    HStack {
                        Button(link.scanning ? "Arrêter la recherche" : "Rechercher") {
                            if link.scanning { link.stopScan() } else { link.startScan() }
                        }
                        .controlSize(.small)
                        if link.scanning || link.connecting { ProgressView().controlSize(.small) }
                    }
                    Toggle("Afficher tous les appareils Bluetooth", isOn: $link.showAll)
                        .font(.caption)
                        .toggleStyle(.checkbox)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            Text("Imprimante").font(.headline)
        }
    }

    private var details: String {
        var parts: [String] = []
        if let m = link.model { parts.append(m.title) }
        if let h = link.hardwareModel { parts.append(h) }
        if let b = link.battery { parts.append("batterie \(b) %") }
        return parts.joined(separator: " · ")
    }
}

struct LabelSettings: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Format", selection: $state.labelLength) {
                    Text("30 × 14 mm").tag(30)
                    Text("40 × 14 mm").tag(40)
                    Text("50 × 14 mm").tag(50)
                }
                Picker("Contenu", selection: $state.labelContent) {
                    ForEach(LabelContent.allCases) { c in Text(c.rawValue).tag(c) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch state.labelContent {
                case .text:
                    textEditor
                case .qr:
                    TextField("Contenu du QR code (lien, texte…)", text: $state.qrText)
                        .textFieldStyle(.roundedBorder)
                    Text("Légende à droite du QR code :").font(.caption).foregroundStyle(.secondary)
                    textEditor
                case .barcode:
                    TextField("Code (Code 128)", text: $state.barcodeText)
                        .textFieldStyle(.roundedBorder)
                case .image:
                    HStack {
                        Button("Choisir une image…") { state.openFile() }
                        Text(state.labelImageName).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    }
                }

                Toggle("Retourner à 180°", isOn: $state.flip)
            }
            .padding(4)
        } label: {
            Text("Étiquette").font(.headline)
        }
    }

    @ViewBuilder private var textEditor: some View {
        TextEditor(text: $state.labelText)
            .font(.body)
            .frame(height: 64)
            .scrollContentBackground(.hidden)
            .padding(4)
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
        HStack {
            Button("Date du jour") { state.insertDate() }
                .controlSize(.small)
            Spacer()
            Picker("Alignement", selection: $state.alignment) {
                Image(systemName: "text.alignleft").tag(0)
                Image(systemName: "text.aligncenter").tag(1)
                Image(systemName: "text.alignright").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 110)
        }
        Picker("Police", selection: $state.fontFamily) {
            ForEach(fontFamilies, id: \.self) { f in
                Text(f).tag(f)
            }
        }
        HStack(spacing: 14) {
            Toggle("Gras", isOn: $state.bold).toggleStyle(.checkbox)
            Toggle("Italique", isOn: $state.italic).toggleStyle(.checkbox)
            Toggle("Taille auto", isOn: $state.autoFit).toggleStyle(.checkbox)
        }
        HStack {
            Text("Taille")
            Slider(value: $state.fontSize, in: 8...90, step: 1)
                .disabled(state.autoFit)
            Text(state.autoFit ? "auto" : String(format: "%.1f mm", state.fontSize / 8))
                .monospacedDigit()
                .foregroundStyle(state.autoFit ? .secondary : .primary)
                .frame(width: 52, alignment: .trailing)
        }
    }

    private var fontFamilies: [String] { FontCatalog.shared.families }
}

/// Liste des polices calculée une seule fois.
@MainActor
final class FontCatalog {
    static let shared = FontCatalog()
    let families = availableFontFamilies()
}

struct CalibrationBox: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var link: PrinterLink

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("Si l'impression est coupée ou décentrée : cochez « Afficher le gabarit », imprimez, puis décalez jusqu'à ce que le cadre sorte entier. Le réglage est mémorisé.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Stepper(value: $state.offsetLength, in: -8...8, step: 0.5) {
                    HStack {
                        Text("Longueur")
                        Spacer()
                        Text(String(format: "%+.1f mm", state.offsetLength)).monospacedDigit()
                    }
                }
                Stepper(value: $state.offsetHeight, in: -4...4, step: 0.5) {
                    HStack {
                        Text("Hauteur")
                        Spacer()
                        Text(String(format: "%+.1f mm", state.offsetHeight)).monospacedDigit()
                    }
                }
                Text("Longueur + : vers la droite (côté D). Hauteur + : vers le haut.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                HStack {
                    Toggle("Afficher le gabarit", isOn: $state.calibrationPattern)
                        .toggleStyle(.checkbox)
                    Spacer()
                    Button("Remettre à zéro") {
                        state.offsetLength = 0
                        state.offsetHeight = 0
                    }
                    .controlSize(.small)
                }
            }
            .padding(4)
        } label: {
            Text("Calage de l'étiquette").font(.headline)
        }
    }
}

struct A4Settings: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if let doc = state.a4Doc {
                    HStack {
                        Image(systemName: doc.isTestChart ? "checkerboard.rectangle" : (doc.pdf != nil ? "doc.richtext" : "photo"))
                        VStack(alignment: .leading) {
                            Text(doc.name).lineLimit(1)
                            Text(doc.pageCount > 1 ? "\(doc.pageCount) pages" : "1 page")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if doc.pageCount > 1 {
                        HStack {
                            Text("Pages")
                            TextField("Toutes (ex. 1-3, 5)", text: $state.a4Range)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                } else {
                    Text("Déposez un PDF ou une image dans la fenêtre. Word, Excel, Pages : exportez d'abord en PDF.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Ouvrir…") { state.openFile() }
                    Button("Mire de test") { state.loadTestChart() }
                }
                .controlSize(.small)
                Picker("Papier", selection: $state.a4Paper) {
                    ForEach(A4Paper.allCases) { p in Text(p.rawValue).tag(p) }
                }
                Picker("Marges", selection: $state.marginMM) {
                    Text("Aucune (pleine page)").tag(0)
                    Text("3 mm").tag(3)
                    Text("6 mm").tag(6)
                }
                Toggle("Pivoter les pages paysage", isOn: $state.rotateLandscape)
                    .toggleStyle(.checkbox)
                Toggle("Retourner à 180°", isOn: $state.flip)
                    .toggleStyle(.checkbox)
            }
            .padding(4)
        } label: {
            Text("Document A4").font(.headline)
        }
    }
}

/// Réglages repris de Thermal Studio.
struct ThermalSettings: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Mode", selection: $state.thermalMode) {
                    ForEach(ThermalMode.allCases) { m in Text(m.rawValue).tag(m) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(state.thermalMode.hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("Épaisseur du texte")
                    Spacer()
                    Text(state.thickness < 35 ? "fin" : state.thickness > 65 ? "gras" : "normal")
                        .foregroundStyle(.secondary)
                }
                Slider(value: $state.thickness, in: 0...100)
                HStack {
                    Text("Clarté des photos")
                    Spacer()
                    Text(state.clarity < 35 ? "sombre" : state.clarity > 65 ? "clair" : "normal")
                        .foregroundStyle(.secondary)
                }
                Slider(value: $state.clarity, in: 0...100)
            }
            .padding(4)
        } label: {
            Text("Conversion (Thermal Studio)").font(.headline)
        }
    }
}

/// Impression d'étiquettes différentes à partir d'un fichier.
struct BatchBox: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if let b = state.batch {
                    HStack(alignment: .top) {
                        Image(systemName: "tablecells")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.name).lineLimit(1)
                            Text("\(b.count) étiquettes différentes · \(total(b)) à imprimer")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Fermer") { state.closeBatch() }.controlSize(.small)
                    }
                    Toggle("La première ligne contient les titres", isOn: $state.batchHeader)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    Text("Cliquez sur une colonne pour l'insérer dans le texte :")
                        .font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(Array(b.columns.enumerated()), id: \.offset) { item in
                            Button(item.element) { state.insertField(item.element) }
                                .controlSize(.small)
                                .lineLimit(1)
                        }
                    }
                    if let q = b.quantityColumn {
                        Text("Nombre d'exemplaires lu dans la colonne « \(b.columns[q]) ».")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Pas de colonne « Quantité » : \(state.copies) exemplaire(s) par ligne (réglage Copies).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Une ligne du fichier = une étiquette. Dans le texte, {Colonne} est remplacé par la valeur de chaque ligne, et {date} par la date du jour. Une colonne « Quantité » fixe le nombre d'exemplaires.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Choisir un fichier (Excel, CSV, texte)…") { state.openBatch() }
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            Text("Étiquettes en série").font(.headline)
        }
    }

    private func total(_ b: LabelBatch) -> Int {
        (0..<b.count).reduce(0) { $0 + b.quantity($1, fallback: state.copies) }
    }
}

struct RenderSettings: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var link: PrinterLink

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if state.mode == .label {
                    Picker("Rendu", selection: $state.ditherMode) {
                        ForEach(DitherMode.allCases) { d in Text(d.rawValue).tag(d) }
                    }
                    HStack {
                        Text("Luminosité").frame(width: 78, alignment: .leading)
                        Slider(value: $state.brightness, in: -0.6...0.6)
                        Button { state.brightness = 0 } label: { Image(systemName: "arrow.counterclockwise") }
                            .buttonStyle(.borderless)
                    }
                    HStack {
                        Text("Contraste").frame(width: 78, alignment: .leading)
                        Slider(value: $state.contrast, in: 0.5...2.5)
                        Button { state.contrast = 1 } label: { Image(systemName: "arrow.counterclockwise") }
                            .buttonStyle(.borderless)
                    }
                }
                if state.mode == .label {
                    Picker("Densité", selection: $state.labelDensity) {
                        Text("Claire").tag(0)
                        Text("Moyenne").tag(1)
                        Text("Foncée").tag(2)
                    }
                    .pickerStyle(.segmented)
                } else {
                    Picker("Densité", selection: $state.a4Density) {
                        ForEach(0..<5) { i in Text("\(i + 1)").tag(i) }
                    }
                    .pickerStyle(.segmented)
                }
                Stepper("Copies : \(state.copies)", value: $state.copies, in: 1...50)
                Toggle("Transfert prudent (si l'impression saute ou s'interrompt)", isOn: $link.slowTransfer)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            .padding(4)
        } label: {
            Text("Réglages").font(.headline)
        }
    }
}

struct PrintBox: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var link: PrinterLink

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let m = link.model, link.connectedName != nil, m != state.mode {
                Label("L'imprimante connectée est l'\(m == .a4 ? "A4" : "étiqueteuse"), pas l'\(state.mode == .a4 ? "A4" : "étiqueteuse").",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Button {
                Task { await state.startPrint(link: link) }
            } label: {
                Label(printTitle, systemImage: "printer")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut("p", modifiers: .command)
            .disabled(link.connectedName == nil || link.busy || !state.canPrint)

            if state.mode == .a4 {
                Button {
                    Task { await state.exportPDF() }
                } label: {
                    Label("Exporter le PDF prêt à imprimer…", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .disabled(state.a4Doc == nil)
            }

            // Zone de hauteur fixe : la mise en page ne saute plus quand un message apparaît.
            ZStack(alignment: .topLeading) {
                if link.busy && link.connectedName != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: link.progress)
                        HStack {
                            Text(link.statusText).font(.caption).lineLimit(1)
                            Spacer()
                            Button("Annuler") { link.cancel() }.controlSize(.small)
                        }
                    }
                } else if let msg = state.message {
                    Text(msg).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .topLeading)
        }
    }
}

extension PrintBox {
    var printTitle: String {
        if state.mode == .label, let b = state.batch, !state.calibrationPattern {
            let n = (0..<b.count).reduce(0) { $0 + b.quantity($1, fallback: state.copies) }
            return "Imprimer les \(n) étiquettes"
        }
        if state.mode == .label && state.calibrationPattern { return "Imprimer le gabarit" }
        return "Imprimer"
    }
}

struct LogBox: View {
    @EnvironmentObject var link: PrinterLink
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("Journal technique", isExpanded: $expanded) {
            VStack(alignment: .trailing, spacing: 6) {
                ScrollView {
                    Text(link.log.joined(separator: "\n"))
                        .font(.system(size: 10, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 160)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor))
                Button("Copier le journal") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link.log.joined(separator: "\n"), forType: .string)
                }
                .controlSize(.small)
            }
        }
        .font(.caption)
    }
}
