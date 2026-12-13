import Foundation
import CoreBluetooth

let appVersion = "0.3.0"

// MARK: - Modèles d'imprimante

enum PrinterModel: String, CaseIterable, Identifiable {
    case label, a4
    var id: String { rawValue }

    var title: String {
        switch self {
        case .label: return "Étiqueteuse"
        case .a4: return "A4"
        }
    }

    /// Devine le modèle à partir du nom Bluetooth.
    static func guess(_ name: String) -> PrinterModel? {
        let n = name.uppercased()
        if n.contains("5836") || n.hasPrefix("D11S") || n.hasPrefix("MPL11") { return .label }
        if n.contains("6181") || n.hasPrefix("D82") || n.hasPrefix("D83") || n.hasPrefix("A10_") { return .a4 }
        return nil
    }
}

struct FoundPrinter: Identifiable {
    let id: UUID
    var name: String
    var rssi: Int
    let peripheral: CBPeripheral
}

enum PrinterError: LocalizedError {
    case notConnected, cancelled, busy
    case timeout(String)
    case printer(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Imprimante non connectée."
        case .cancelled: return "Impression annulée."
        case .busy: return "Une impression est déjà en cours."
        case .timeout(let s): return "Pas de réponse de l'imprimante (\(s))."
        case .printer(let s): return s
        }
    }
}

struct PrinterStatus {
    let raw: UInt8
    var problems: [String] {
        var p: [String] = []
        if raw & 0x02 != 0 { p.append("capot ouvert") }
        if raw & 0x04 != 0 { p.append("plus de papier") }
        if raw & 0x50 != 0 { p.append("surchauffe") }
        if raw & 0x08 != 0 { p.append("batterie faible") }
        return p
    }
    var blocking: Bool { raw & (0x02 | 0x04 | 0x10 | 0x40) != 0 }
}

// Services « UART » Bluetooth connus des imprimantes LuckPrinter / AiYin
private struct UARTPair {
    let service: CBUUID
    let write: CBUUID
    let notify: CBUUID
}

private let knownUARTs: [UARTPair] = [
    UARTPair(service: CBUUID(string: "18F0"), write: CBUUID(string: "2AF1"), notify: CBUUID(string: "2AF0")),
    UARTPair(service: CBUUID(string: "FF00"), write: CBUUID(string: "FF02"), notify: CBUUID(string: "FF01")),
    UARTPair(service: CBUUID(string: "49535343-FE7D-4AE5-8FA9-9FAFD205E455"),
             write: CBUUID(string: "49535343-8841-43F4-A8D4-ECBE34729BB3"),
             notify: CBUUID(string: "49535343-1E4D-4BD9-BA61-23C647249616")),
]

func hex(_ d: Data, limit: Int = 24) -> String {
    let bytes = Array(d.prefix(limit))
    var s = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    if d.count > limit { s += " … (\(d.count) octets)" }
    return s
}

// MARK: - Liaison Bluetooth

@MainActor
final class PrinterLink: NSObject, ObservableObject {
    @Published var bluetoothReady = false
    @Published var bluetoothMessage = "Initialisation du Bluetooth…"
    @Published var scanning = false
    @Published var found: [FoundPrinter] = []
    @Published var showAll = false {
        didSet { found.removeAll(); if bluetoothReady { startScan() } }
    }
    @Published var connectedName: String?
    @Published var connecting = false
    @Published var model: PrinterModel?
    @Published var battery: Int?
    @Published var hardwareModel: String?
    @Published var busy = false
    @Published var progress: Double = 0
    @Published var statusText = "Non connectée"
    @Published var log: [String] = []
    @Published var slowTransfer = false

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var pendingName = ""
    private var pendingServices = 0
    private var rx = Data()
    private var cancelRequested = false
    private var manualDisconnect = false
    private let lastPrinterKey = "lastPrinterID"

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func addLog(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        log.append("\(f.string(from: Date()))  \(s)")
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    // MARK: Recherche / connexion

    func startScan() {
        guard bluetoothReady else { return }
        central.stopScan()
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanning = true
        if connectedName == nil && !connecting { statusText = "Recherche des imprimantes…" }
    }

    func stopScan() {
        central.stopScan()
        scanning = false
    }

    func connect(_ f: FoundPrinter) {
        guard !connecting else { return }
        if peripheral != nil { disconnect() }
        manualDisconnect = false
        connecting = true
        pendingName = f.name
        statusText = "Connexion à \(f.name)…"
        addLog("Connexion à \(f.name)")
        peripheral = f.peripheral
        f.peripheral.delegate = self
        central.connect(f.peripheral, options: nil)
        let p = f.peripheral
        Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            if self.connecting && self.peripheral === p {
                self.failConnection("délai de connexion dépassé")
            }
        }
    }

    func disconnect() {
        manualDisconnect = true
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        resetConnection()
        statusText = "Déconnectée"
    }

    private func resetConnection() {
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        connectedName = nil
        connecting = false
        battery = nil
        hardwareModel = nil
    }

    private func failConnection(_ why: String) {
        addLog("Échec de connexion : \(why)")
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        resetConnection()
        statusText = "Échec de connexion (\(why))"
        startScan()
    }

    private func finishConnection(write: CBCharacteristic, notify: CBCharacteristic) {
        guard connecting, let p = peripheral else { return }
        writeChar = write
        notifyChar = notify
        p.setNotifyValue(true, for: notify)
        connecting = false
        connectedName = pendingName
        model = PrinterModel.guess(pendingName) ?? model
        statusText = "Connectée"
        addLog("Connectée — service \(write.service?.uuid.uuidString ?? "?"), écriture \(write.uuid.uuidString), notification \(notify.uuid.uuidString)")
        UserDefaults.standard.set(p.identifier.uuidString, forKey: lastPrinterKey)
        stopScan()
        Task { await self.refreshInfo() }
    }

    private func pickCharacteristics(in services: [CBService]) -> (CBCharacteristic, CBCharacteristic)? {
        for pair in knownUARTs {
            guard let s = services.first(where: { $0.uuid == pair.service }),
                  let chars = s.characteristics,
                  let w = chars.first(where: { $0.uuid == pair.write }),
                  let n = chars.first(where: { $0.uuid == pair.notify }) else { continue }
            return (w, n)
        }
        return nil
    }

    private func pickGeneric(in services: [CBService]) -> (CBCharacteristic, CBCharacteristic)? {
        for s in services {
            guard let chars = s.characteristics else { continue }
            let w = chars.first { $0.properties.contains(.writeWithoutResponse) } ?? chars.first { $0.properties.contains(.write) }
            let n = chars.first { $0.properties.contains(.notify) }
            if let w, let n { return (w, n) }
        }
        return nil
    }

    // MARK: Entrées / sorties

    private func pause(_ ms: UInt64) async throws {
        try await Task.sleep(nanoseconds: ms * 1_000_000)
        if cancelRequested { throw PrinterError.cancelled }
    }

    /// Envoie des données découpées en paquets, avec contrôle de flux.
    private func write(_ data: Data, progressBase: Double = -1, progressSpan: Double = 0) async throws {
        guard let p = peripheral, let w = writeChar, p.state == .connected else { throw PrinterError.notConnected }
        let withoutResponse = w.properties.contains(.writeWithoutResponse)
        let type: CBCharacteristicWriteType = withoutResponse ? .withoutResponse : .withResponse
        var chunk = p.maximumWriteValueLength(for: type)
        chunk = max(20, min(chunk, slowTransfer ? 100 : 180))
        let gap: UInt64 = slowTransfer ? 20_000_000 : (withoutResponse ? 4_000_000 : 15_000_000)
        var offset = 0
        while offset < data.count {
            if cancelRequested { throw PrinterError.cancelled }
            guard p.state == .connected else { throw PrinterError.notConnected }
            if withoutResponse {
                var waited = 0
                while !p.canSendWriteWithoutResponse {
                    try await Task.sleep(nanoseconds: 2_000_000)
                    waited += 1
                    if waited > 5000 { throw PrinterError.timeout("transfert bloqué") }
                }
            }
            let end = min(offset + chunk, data.count)
            p.writeValue(data.subdata(in: offset..<end), for: w, type: type)
            offset = end
            if progressBase >= 0 {
                progress = progressBase + progressSpan * Double(offset) / Double(data.count)
            }
            if data.count > chunk { try await Task.sleep(nanoseconds: gap) }
        }
    }

    /// Envoie une commande et attend une réponse (nil si rien dans le délai).
    private func request(_ bytes: [UInt8], timeout: Double) async throws -> Data? {
        rx.removeAll()
        try await write(Data(bytes))
        return try await waitResponse(timeout: timeout, label: hex(Data(bytes)))
    }

    private func waitResponse(timeout: Double, label: String) async throws -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        while rx.isEmpty && Date() < deadline {
            if cancelRequested { throw PrinterError.cancelled }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        if rx.isEmpty {
            addLog("→ \(label) : pas de réponse")
            return nil
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        let r = rx
        addLog("→ \(label) : \(hex(r))  \(printable(r))")
        return r
    }

    private func printable(_ d: Data) -> String {
        let s = String(decoding: d, as: UTF8.self).filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "|" || $0 == "_" }
        return s.isEmpty ? "" : "« \(s) »"
    }

    // MARK: Infos

    func refreshInfo() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        try? await Task.sleep(nanoseconds: 400_000_000)
        if let r = try? await request([0x10, 0xFF, 0x20, 0xF0], timeout: 1.5) {
            let s = String(decoding: r, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            if !s.isEmpty { hardwareModel = s }
        }
        if let r = try? await request([0x10, 0xFF, 0x50, 0xF1], timeout: 1.5), r.count >= 2, let last = r.last {
            battery = Int(last)
        }
    }

    func cancel() {
        cancelRequested = true
        addLog("Annulation demandée")
    }

    private func begin() throws {
        guard peripheral != nil, writeChar != nil else { throw PrinterError.notConnected }
        guard !busy else { throw PrinterError.busy }
        busy = true
        cancelRequested = false
        progress = 0
    }

    private func end() {
        busy = false
        progress = 0
        if connectedName != nil { statusText = "Connectée" }
    }

    private func checkStatus() async throws {
        guard let r = try await request([0x10, 0xFF, 0x40], timeout: 1.5) else { return }
        guard r.count == 1, let b = r.first else { return }
        let st = PrinterStatus(raw: b)
        if st.blocking {
            throw PrinterError.printer("Imprimante : " + st.problems.joined(separator: ", ") + ".")
        }
    }

    /// Fin de tâche (AiYin) : 10 FF FE 45, attend 0xAA ou « OK ».
    private func finishJob() async throws {
        guard let r = try await request([0x10, 0xFF, 0xFE, 0x45], timeout: 60) else {
            throw PrinterError.timeout("fin d'impression")
        }
        let bytes = Array(r)
        if bytes.first == 0xAA || r.starts(with: Data("OK".utf8)) { return }
        if bytes.count >= 2, bytes[0] == 0xFF {
            let e = bytes[1]
            var p: [String] = []
            if e & 0x01 != 0 { p.append("surchauffe") }
            if e & 0x02 != 0 { p.append("capot ouvert") }
            if e & 0x04 != 0 { p.append("plus de papier") }
            if e & 0x08 != 0 { p.append("batterie faible") }
            if !p.isEmpty { throw PrinterError.printer("Imprimante : " + p.joined(separator: ", ") + ".") }
        }
    }

    // MARK: Impression étiquette (D11s / FICHERO_5836)

    func printLabel(_ bmp: Bitmap, copies: Int, density: Int) async throws {
        try await printLabels([(bmp, copies)], density: density)
    }

    /// Imprime une suite d'étiquettes différentes, chacune en `n` exemplaires.
    func printLabels(_ jobs: [(Bitmap, Int)], density: Int) async throws {
        try begin()
        defer { end() }
        let total = jobs.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return }
        addLog("— \(jobs.count) étiquette(s) différente(s), \(total) au total, densité \(density)")
        try await checkStatus()
        _ = try await request([0x10, 0xFF, 0x10, 0x00, UInt8(clamping: density)], timeout: 1.5)
        try await pause(100)
        _ = try await request([0x10, 0xFF, 0x84, 0x00], timeout: 1.5)
        var done = 0
        for (bmp, copies) in jobs {
            let raster = bmp.rasterCommand()
            for _ in 0..<copies {
                statusText = "Étiquette \(done + 1)/\(total)…"
                try await write(Data(count: 12))
                try await pause(50)
                try await write(Data([0x10, 0xFF, 0xFE, 0x01]))
                try await pause(50)
                try await write(raster, progressBase: Double(done) / Double(total), progressSpan: 1.0 / Double(total))
                try await pause(500)
                try await write(Data([0x1D, 0x0C]))
                try await pause(300)
                try await finishJob()
                done += 1
            }
        }
        addLog("\(done) étiquette(s) imprimée(s)")
    }

    // MARK: Impression A4 (FICHERO_6181, classe A40a du SDK)

    func printA4(_ pages: [Bitmap], copies: Int, density: Int, fold: Bool) async throws {
        try begin()
        defer { end() }
        let jobs = (0..<copies).flatMap { _ in pages }
        addLog("— A4 : \(jobs.count) page(s), \(fold ? "paravent" : "rouleau"), densité \(density)")
        try await checkStatus()
        _ = try await request([0x10, 0xFF, 0x10, 0x00, UInt8(clamping: density)], timeout: 1.5)
        try await pause(100)
        for (i, page) in jobs.enumerated() {
            statusText = "Page \(i + 1)/\(jobs.count)…"
            let raster = page.rasterCommand()
            let base = Double(i) / Double(jobs.count)
            let span = 1.0 / Double(jobs.count)
            let t0 = Date()
            if fold {
                _ = try await request([0x10, 0xFF, 0x10, 0x03, 0x03], timeout: 1.0)
                try await write(Data(count: 12))
                try await pause(50)
                _ = try await request([0x10, 0xFF, 0xFE, 0x01], timeout: 1.0)
                rx.removeAll()
                try await write(raster, progressBase: base, progressSpan: span)
                _ = try await waitResponse(timeout: 3, label: "image")
                _ = try await request([0x1D, 0x0C], timeout: 2.0)
            } else {
                _ = try await request([0x10, 0xFF, 0xFE, 0x01], timeout: 1.0)
                try await write(Data(count: 12))
                try await pause(50)
                _ = try await request([0x10, 0xFF, 0x10, 0x03, 0x01], timeout: 1.0)
                rx.removeAll()
                try await write(raster, progressBase: base, progressSpan: span)
                _ = try await waitResponse(timeout: 3, label: "image")
            }
            let secs = Date().timeIntervalSince(t0)
            addLog(String(format: "Page %d envoyée : %d Ko en %.1f s", i + 1, raster.count / 1024, secs))
            try await finishJob()
        }
        addLog("Impression A4 terminée")
    }
}

// MARK: - Délégués CoreBluetooth

extension PrinterLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            switch state {
            case .poweredOn:
                self.bluetoothReady = true
                self.bluetoothMessage = ""
                self.startScan()
            case .poweredOff:
                self.bluetoothReady = false
                self.bluetoothMessage = "Le Bluetooth est désactivé."
            case .unauthorized:
                self.bluetoothReady = false
                self.bluetoothMessage = "Accès Bluetooth refusé : Réglages Système › Confidentialité et sécurité › Bluetooth."
            case .unsupported:
                self.bluetoothReady = false
                self.bluetoothMessage = "Bluetooth non disponible sur ce Mac."
            default:
                self.bluetoothReady = false
                self.bluetoothMessage = "Bluetooth en cours d'initialisation…"
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let rssi = RSSI.intValue
        MainActor.assumeIsolated {
            guard let name, !name.isEmpty else { return }
            let isFichero = PrinterModel.guess(name) != nil || name.uppercased().contains("FICHERO")
            if !self.showAll && !isFichero { return }
            if let i = self.found.firstIndex(where: { $0.id == peripheral.identifier }) {
                self.found[i].rssi = rssi
                self.found[i].name = name
            } else {
                self.found.append(FoundPrinter(id: peripheral.identifier, name: name, rssi: rssi, peripheral: peripheral))
                self.addLog("Trouvée : \(name)")
            }
            // Reconnexion automatique à la dernière imprimante utilisée
            if self.connectedName == nil && !self.connecting && !self.manualDisconnect,
               UserDefaults.standard.string(forKey: self.lastPrinterKey) == peripheral.identifier.uuidString,
               let f = self.found.first(where: { $0.id == peripheral.identifier }) {
                self.connect(f)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            self.addLog("Lien Bluetooth établi, recherche des services…")
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let msg = error?.localizedDescription ?? "erreur inconnue"
        MainActor.assumeIsolated { self.failConnection(msg) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard self.peripheral === peripheral || self.peripheral == nil else { return }
            if self.busy { self.cancelRequested = true }
            let wasConnected = self.connectedName != nil
            self.resetConnection()
            if wasConnected {
                self.statusText = "Imprimante déconnectée"
                self.addLog("Déconnexion")
            }
            self.startScan()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            let services = peripheral.services ?? []
            if services.isEmpty {
                self.failConnection("aucun service Bluetooth")
                return
            }
            self.pendingServices = services.count
            for s in services { peripheral.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard self.connecting else { return }
            self.pendingServices -= 1
            let services = peripheral.services ?? []
            if let pair = self.pickCharacteristics(in: services) {
                self.finishConnection(write: pair.0, notify: pair.1)
            } else if self.pendingServices <= 0 {
                if let pair = self.pickGeneric(in: services) {
                    self.finishConnection(write: pair.0, notify: pair.1)
                } else {
                    self.failConnection("service d'impression introuvable")
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let value = characteristic.value
        MainActor.assumeIsolated {
            if let value { self.rx.append(value) }
        }
    }
}
