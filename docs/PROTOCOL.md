# Protocole des imprimantes Fichero (famille AiYin / LuckPrinter)

## Bluetooth LE

Les imprimantes exposent plusieurs services « UART » équivalents. Fichero Studio essaie, dans l'ordre :

| Service | Écriture | Notification |
|---|---|---|
| `18F0` | `2AF1` | `2AF0` |
| `FF00` | `FF02` | `FF01` |
| `49535343-FE7D-4AE5-8FA9-9FAFD205E455` | `…8841-43F4-A8D4-ECBE34729BB3` | `…1E4D-4BD9-BA61-23C647249616` |

S'il n'en trouve aucun, il prend la première paire écriture + notification disponible. Les données sont envoyées sans accusé de réception, en paquets de 180 octets au plus, avec contrôle de flux (`canSendWriteWithoutResponse`).

## Commandes communes

| Octets | Rôle |
|---|---|
| `10 FF 40` | État (1 octet : 0x02 capot ouvert, 0x04 plus de papier, 0x08 batterie faible, 0x10/0x40 surchauffe) |
| `10 FF 20 F0` | Modèle (ASCII, ex. « D11s ») |
| `10 FF 50 F1` | Batterie (2 octets, le dernier = %) |
| `10 FF 10 00 nn` | Densité |
| `00 × 12` | Réveil |
| `10 FF FE 01` | Début d'impression (AiYin) |
| `1D 76 30 00 xL xH yL yH` + données | Image raster GS v 0, 1 bit, poids fort à gauche, 1 = noir |
| `1D 0C` | Avance à l'étiquette / la page suivante |
| `10 FF FE 45` | Fin d'impression, réponse `AA` ou « OK » |

## Étiqueteuse — FICHERO_5836 (D11s)

- Tête de 96 points (12 octets par ligne), 203 DPI, étiquettes 14 mm de haut.
- Type de papier : `10 FF 84 00` (étiquettes à espacement). Densité : 0 à 2.
- Séquence : densité → type de papier → [réveil → début → raster → `1D 0C` → fin] pour chaque exemplaire.
- Le contenu est dessiné en paysage (longueur × 96 points), puis tourné de 90° dans le sens inverse des aiguilles d'une montre.

Source : [0xMH/fichero-printer](https://github.com/0xMH/fichero-printer).

## Imprimante A4 — FICHERO_6181

Dans le SDK iOS (`FCAppKit`, classe `A40a`), elle est déclarée sous les noms `D82_`, `D82S_`, `D83_`, `A10_` et `FICHERO_6181`.

- `dpi` = 8 points/mm (203 DPI), `supportMaxWidth` = 206 → **1648 points** par ligne (206 octets), `maxDensity` = 4.
- Type de papier : `10 FF 10 03 nn`, avec `nn` = 1 rouleau, 3 paravent (feuilles), 4 tatouage.
- **Paravent** : type de papier → réveil → début → raster → `1D 0C` → fin.
- **Rouleau** : début → réveil → type de papier → raster → fin.
- Fin d'image signalée par « OK » ou `AA`.

Fichero Studio met la page en forme à 210 mm (1678 points), puis recadre au centre les 1648 points de la tête. Une page en paravent fait au plus 2360 lignes (environ 295 mm).
