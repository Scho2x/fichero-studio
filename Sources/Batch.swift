import Foundation

/// Lot d'étiquettes lu depuis un fichier : une ligne = une étiquette.
struct LabelBatch {
    let name: String
    var columns: [String]
    var rows: [[String]]
    var quantityColumn: Int?

    var count: Int { rows.count }

    func quantity(_ row: Int, fallback: Int) -> Int {
        guard let q = quantityColumn, q < rows[row].count else { return fallback }
        let v = rows[row][q].replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        if let d = Double(v), d >= 0 { return min(500, Int(d.rounded())) }
        return fallback
    }

    /// Remplace {Colonne}, {1}, {2}… et {date} dans un modèle.
    func fill(_ template: String, row: Int) -> String {
        fillTemplate(template, columns: columns, values: rows[row])
    }
}

func todayString() -> String {
    let f = DateFormatter()
    f.dateFormat = "dd/MM/yyyy"
    return f.string(from: Date())
}

func fillTemplate(_ template: String, columns: [String], values: [String]) -> String {
    guard template.contains("{") else { return template }
    var out = ""
    var i = template.startIndex
    while i < template.endIndex {
        if template[i] == "{", let close = template[i...].firstIndex(of: "}") {
            let key = String(template[template.index(after: i)..<close]).trimmingCharacters(in: .whitespaces)
            if let v = lookup(key, columns: columns, values: values) {
                out += v
                i = template.index(after: close)
                continue
            }
        }
        out.append(template[i])
        i = template.index(after: i)
    }
    return out
}

private func lookup(_ key: String, columns: [String], values: [String]) -> String? {
    let k = key.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    if k == "date" { return todayString() }
    if let n = Int(key), n >= 1 { return n <= values.count ? values[n - 1] : "" }
    if let idx = columns.firstIndex(where: {
        $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespaces) == k
    }) {
        return idx < values.count ? values[idx] : ""
    }
    return nil
}

enum BatchError: LocalizedError {
    case unreadable(String), empty, unsupported(String)
    var errorDescription: String? {
        switch self {
        case .unreadable(let s): return "Impossible de lire « \(s) »."
        case .empty: return "Le fichier ne contient aucune ligne."
        case .unsupported(let e): return "Format .\(e) non pris en charge : utilisez Excel (.xlsx), CSV ou texte (.txt)."
        }
    }
}

let batchExtensions = ["xlsx", "csv", "tsv", "txt"]

func loadBatch(url: URL, header: Bool) throws -> LabelBatch {
    let ext = url.pathExtension.lowercased()
    var table: [[String]]
    switch ext {
    case "xlsx": table = try readXLSX(url)
    case "csv", "tsv": table = parseCSV(try readText(url))
    case "txt":
        // une ligne = une étiquette ; « | » ou « ; » = retour à la ligne… on garde les colonnes séparées par « | »
        table = try readText(url).components(separatedBy: .newlines)
            .map { $0.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) } }
    default: throw BatchError.unsupported(ext)
    }
    table = table.filter { row in row.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
    guard !table.isEmpty else { throw BatchError.empty }
    let width = table.map(\.count).max() ?? 1
    table = table.map { $0 + Array(repeating: "", count: width - $0.count) }

    var columns: [String]
    if header && ext != "txt" && table.count > 1 {
        columns = table.removeFirst().enumerated().map { $1.isEmpty ? "Colonne \($0 + 1)" : $1 }
    } else {
        columns = (1...width).map { "Colonne \($0)" }
    }
    let qtyNames = ["quantite", "qte", "qty", "nb", "nombre", "copies", "exemplaires", "quantity"]
    let qty = columns.firstIndex {
        qtyNames.contains($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: ".", with: "").trimmingCharacters(in: .whitespaces))
    }
    return LabelBatch(name: url.lastPathComponent, columns: columns, rows: table, quantityColumn: qty)
}

private func readText(_ url: URL) throws -> String {
    guard let data = try? Data(contentsOf: url) else { throw BatchError.unreadable(url.lastPathComponent) }
    for enc in [String.Encoding.utf8, .windowsCP1252, .macOSRoman, .isoLatin1] {
        if let s = String(data: data, encoding: enc) {
            return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
        }
    }
    throw BatchError.unreadable(url.lastPathComponent)
}

/// CSV avec guillemets ; séparateur détecté (; , ou tabulation).
func parseCSV(_ text: String) -> [[String]] {
    let firstLine = text.prefix { $0 != "\n" && $0 != "\r" && $0 != "\r\n" }
    let candidates: [Character] = [";", ",", "\t"]
    let sep = candidates.max { a, b in firstLine.filter { $0 == a }.count < firstLine.filter { $0 == b }.count } ?? ";"
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quoted = false
    var chars = Array(text)
    if chars.last != "\n" { chars.append("\n") }
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if quoted {
            if c == "\"" {
                if i + 1 < chars.count && chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
            } else { field.append(c) }
        } else if c == "\"" {
            quoted = true
        } else if c == sep {
            row.append(field.trimmingCharacters(in: .whitespaces)); field = ""
        } else if c == "\n" || c == "\r" || c == "\r\n" {
            if c == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
            row.append(field.trimmingCharacters(in: .whitespaces)); field = ""
            rows.append(row); row = []
        } else {
            field.append(c)
        }
        i += 1
    }
    return rows
}

// MARK: - Excel (.xlsx) : première feuille, sans bibliothèque externe

private func readXLSX(_ url: URL) throws -> [[String]] {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fichero-xlsx-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    p.arguments = ["-q", "-o", url.path, "xl/sharedStrings.xml", "xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/styles.xml",
                   "xl/worksheets/*", "-d", tmp.path]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()

    var shared: [String] = []
    if let d = try? Data(contentsOf: tmp.appendingPathComponent("xl/sharedStrings.xml")) {
        shared = SharedStringsParser.parse(d)
    }
    // première feuille du classeur
    var sheetPath = "xl/worksheets/sheet1.xml"
    if let wb = try? Data(contentsOf: tmp.appendingPathComponent("xl/workbook.xml")),
       let rels = try? Data(contentsOf: tmp.appendingPathComponent("xl/_rels/workbook.xml.rels")),
       let rid = FirstSheetParser.parse(wb),
       let target = RelsParser.parse(rels)[rid] {
        sheetPath = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
    }
    guard let sheet = try? Data(contentsOf: tmp.appendingPathComponent(sheetPath)) else {
        throw BatchError.unreadable(url.lastPathComponent)
    }
    var dateStyles = Set<Int>()
    if let st = try? Data(contentsOf: tmp.appendingPathComponent("xl/styles.xml")) {
        dateStyles = StylesParser.parse(st)
    }
    return SheetParser.parse(sheet, shared: shared, dateStyles: dateStyles)
}

/// Repère les styles de cellule qui affichent une date.
private final class StylesParser: NSObject, XMLParserDelegate {
    var custom: [Int: String] = [:]
    var xfs: [Int] = []
    var inCellXfs = false

    static func parse(_ d: Data) -> Set<Int> {
        let p = StylesParser()
        let x = XMLParser(data: d)
        x.delegate = p
        x.parse()
        var out = Set<Int>()
        for (i, id) in p.xfs.enumerated() {
            if (14...22).contains(id) || (45...47).contains(id) { out.insert(i); continue }
            if let code = p.custom[id] {
                let bare = code.replacingOccurrences(of: "\"[^\"]*\"", with: "", options: .regularExpression).lowercased()
                if bare.contains("d") && (bare.contains("m") || bare.contains("y")) && !bare.contains("h") { out.insert(i) }
            }
        }
        return out
    }
    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if e == "numFmt", let id = Int(attributes["numFmtId"] ?? ""), let c = attributes["formatCode"] { custom[id] = c }
        if e == "cellXfs" { inCellXfs = true }
        if e == "xf" && inCellXfs { xfs.append(Int(attributes["numFmtId"] ?? "0") ?? 0) }
    }
    func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        if e == "cellXfs" { inCellXfs = false }
    }
}

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    var items: [String] = []
    var current = ""
    var inT = false
    var inRPh = false

    static func parse(_ d: Data) -> [String] {
        let p = SharedStringsParser()
        let x = XMLParser(data: d)
        x.delegate = p
        x.parse()
        return p.items
    }
    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if e == "si" { current = "" }
        if e == "t" { inT = true }
        if e == "rPh" { inRPh = true }
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) { if inT && !inRPh { current += s } }
    func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        if e == "t" { inT = false }
        if e == "rPh" { inRPh = false }
        if e == "si" { items.append(current) }
    }
}

private final class FirstSheetParser: NSObject, XMLParserDelegate {
    var rid: String?
    static func parse(_ d: Data) -> String? {
        let p = FirstSheetParser()
        let x = XMLParser(data: d)
        x.delegate = p
        x.parse()
        return p.rid
    }
    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if e == "sheet" && rid == nil { rid = attributes["r:id"] ?? attributes.first { $0.key.hasSuffix(":id") }?.value }
    }
}

private final class RelsParser: NSObject, XMLParserDelegate {
    var map: [String: String] = [:]
    static func parse(_ d: Data) -> [String: String] {
        let p = RelsParser()
        let x = XMLParser(data: d)
        x.delegate = p
        x.parse()
        return p.map
    }
    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if e == "Relationship", let id = attributes["Id"], let t = attributes["Target"] { map[id] = t }
    }
}

private final class SheetParser: NSObject, XMLParserDelegate {
    var shared: [String] = []
    var dateStyles = Set<Int>()
    var cellStyle = 0
    var rows: [Int: [Int: String]] = [:]
    var cellRef = ""
    var cellType = ""
    var value = ""
    var inValue = false
    var currentRow = 0

    static func parse(_ d: Data, shared: [String], dateStyles: Set<Int>) -> [[String]] {
        let p = SheetParser()
        p.shared = shared
        p.dateStyles = dateStyles
        let x = XMLParser(data: d)
        x.delegate = p
        x.parse()
        guard let maxRow = p.rows.keys.max() else { return [] }
        let maxCol = p.rows.values.flatMap(\.keys).max() ?? 0
        return (1...maxRow).map { r in (0...maxCol).map { c in p.rows[r]?[c] ?? "" } }
    }

    private func columnIndex(_ ref: String) -> Int {
        var n = 0
        for ch in ref.uppercased() {
            guard let a = ch.asciiValue, a >= 65, a <= 90 else { break }
            n = n * 26 + Int(a - 64)
        }
        return max(0, n - 1)
    }
    private func rowIndex(_ ref: String) -> Int { Int(ref.filter(\.isNumber)) ?? currentRow }

    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        switch e {
        case "row": currentRow = Int(attributes["r"] ?? "") ?? currentRow + 1
        case "c":
            cellRef = attributes["r"] ?? ""
            cellType = attributes["t"] ?? ""
            cellStyle = Int(attributes["s"] ?? "0") ?? 0
            value = ""
        case "v", "t": inValue = true
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) { if inValue { value += s } }
    func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        switch e {
        case "v", "t": inValue = false
        case "c":
            var v = value
            if cellType == "s", let i = Int(value), i < shared.count { v = shared[i] }
            if cellType == "b" { v = value == "1" ? "VRAI" : "FAUX" }
            if cellType.isEmpty || cellType == "n", let d = Double(value) {
                if dateStyles.contains(cellStyle) && d > 0 && d < 2_958_466 {
                    // date Excel (jours depuis le 30/12/1899)
                    let date = Date(timeIntervalSince1970: (d - 25569) * 86400)
                    let f = DateFormatter()
                    f.dateFormat = "dd/MM/yyyy"
                    f.timeZone = TimeZone(secondsFromGMT: 0)
                    v = f.string(from: date)
                } else {
                    v = d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d).replacingOccurrences(of: ".", with: ",")
                }
            }
            let r = cellRef.isEmpty ? currentRow : rowIndex(cellRef)
            rows[r, default: [:]][columnIndex(cellRef)] = v
        default: break
        }
    }
}
