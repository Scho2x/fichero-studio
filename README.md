<p align="center"><img src="docs/app-icon.png" width="128" alt="Icône Fichero Studio"></p>

# Fichero Studio

**v0.3.1** · App Mac native pour imprimer en Bluetooth sur les imprimantes thermiques **Fichero** vendues chez Action : l'**étiqueteuse** (FICHERO_5836) et l'**imprimante A4** (FICHERO_6181).

L'app officielle Fichero n'existe que pour iPhone et devient illisible sur Mac. Fichero Studio la remplace sur macOS. Elle n'a ni compte, ni cloud, ni publicité, et elle parle directement aux imprimantes en Bluetooth Low Energy.

![Étiqueteuse](docs/etiquette.jpg)

## Fonctions

### Étiqueteuse (FICHERO_5836 · D11s)
- Étiquettes 30, 40 ou 50 × 14 mm : texte, QR code (avec légende), code-barres Code 128 ou image.
- Choix de la police parmi celles du Mac, gras et italique, taille automatique ou fixe (en mm).
- **Étiquettes en série** depuis un fichier Excel (.xlsx), CSV ou texte : une ligne = une étiquette.
  - `{Colonne}` dans le texte est remplacé par la valeur de chaque ligne, `{1}`, `{2}`… par la colonne n°.
  - `{date}` donne la date du jour (JJ/MM/AAAA).
  - Une colonne « Quantité » (ou Qté, Nb, Copies) fixe le nombre d'exemplaires par ligne ; 0 = ne pas imprimer.
  - Les dates Excel sont lues en JJ/MM/AAAA, et les CSV d'Excel (séparateur « ; », encodage Windows) sont reconnus.
- **Calage** : gabarit imprimable, puis décalage en longueur et en hauteur par pas de 0,5 mm, mémorisé.
- Densité claire, moyenne ou foncée, copies, rotation à 180°.

### Imprimante A4 (FICHERO_6181)
- PDF (toutes les pages ou une sélection « 1-3, 5 ») et images.
- Moteur de conversion repris de **Thermal Studio** :
  - **Auto** : texte net (seuil adaptatif), photos tramées (Floyd-Steinberg serpentin), fonds gris allégés (trame de Bayer).
  - **Texte** : lisibilité maximale ; **Photo** : tramage de toute la page.
  - Réglages « Épaisseur du texte » et « Clarté des photos », marges 0, 3 ou 6 mm, rotation automatique des pages paysage.
- Vue Avant / Après, mire de test de l'imprimante.
- Papier en feuilles (paravent) ou en rouleau, densité 1 à 5.
- Export d'un **PDF noir et blanc pur à 203 DPI**, sans mise à l'échelle, pour imprimer depuis une autre app.

![A4](docs/a4.jpg)

### Commun
- Recherche des imprimantes et reconnexion automatique à la dernière utilisée, batterie affichée.
- Aperçu exact du rendu thermique (1 bit), avant impression.
- Journal technique copiable, option « transfert prudent » si l'impression saute.

## Installation

Il faut macOS 14 ou plus récent et les outils de développement Apple (`xcode-select --install`). Xcode complet n'est pas nécessaire.

```bash
git clone https://github.com/Scho2x/fichero-studio.git
cd fichero-studio
./build.command        # ou double-clic dans le Finder
```

Le script compile l'app, la signe localement et l'installe :
- dans `~/Applications/Fichero Studio.app` par défaut ;
- dans le dossier de ton choix avec `DEST_DIR=/chemin ./build.command`.

Au premier lancement, macOS demande l'accès au Bluetooth : il faut l'accepter.

Test du lecteur de fichiers (Excel / CSV) : `./test.command`.

## Structure

| Fichier | Rôle |
|---|---|
| `Sources/Printer.swift` | Bluetooth (CoreBluetooth) et protocole d'impression |
| `Sources/Imaging.swift` | Rendu 1 bit, tramage, texte, QR, code-barres, chargement des documents |
| `Sources/Thermal.swift` | Moteur Thermal Studio (A4), mise en page, mire, export PDF |
| `Sources/Batch.swift` | Lecture XLSX / CSV / TXT et champs `{Colonne}` |
| `Sources/AppState.swift` | État de l'app et préparation des impressions |
| `Sources/Views.swift`, `App.swift` | Interface SwiftUI |

## Protocole

Voir [docs/PROTOCOL.md](docs/PROTOCOL.md).

## Versions

- **0.3.1** : nouvelle icône.
- **0.3.0** : intégration de Thermal Studio (mode A4), étiquettes en série depuis Excel, CSV ou TXT.
- **0.2.0** : calage de l'étiquette, choix de la police, fenêtre stable.
- **0.1.0** : première version (étiqueteuse et A4 en Bluetooth).

## Crédits

- Protocole de l'étiqueteuse : [0xMH/fichero-printer](https://github.com/0xMH/fichero-printer) (MIT).
- Commandes de l'imprimante A4 relevées dans le SDK LuckPrinter de l'app officielle, pour l'interopérabilité.
- Projet indépendant, sans lien avec Fichero, Action ou Xiamen Print Future Technology.

Licence MIT — © 2026 Schō2
