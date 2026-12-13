import Foundation
let dir = CommandLine.arguments[1]
for f in ["Exemple etiquettes.xlsx", "exemple.csv"] {
    do {
        let b = try loadBatch(url: URL(fileURLWithPath: dir + "/" + f), header: true)
        print("== \(f): colonnes \(b.columns), quantité col \(String(describing: b.quantityColumn))")
        for r in 0..<b.count {
            print("  [\(b.quantity(r, fallback: 1))x] " + b.fill("{Produit} — DLC {DLC} {Allergènes} ({date})", row: r).replacingOccurrences(of: "\n", with: " / "))
        }
    } catch { print("ERREUR \(f): \(error)") }
}
