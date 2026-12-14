# Navigator für macOS

Navigator ist ein nativer Dateimanager für macOS. Der Quellstand entspricht **0.3.0 Build 12**.

- Zwei unabhängige Bereiche mit eigenen Tabs, Breadcrumbs und editierbarem Pfad
- Listen-, Symbol-, Spalten- und Galerieansicht mit Vorschau und Quick Look
- Freie Symbolpositionierung, Raster, Gruppen und gespeicherte Anordnungen
- Live-Suche mit Spotlight, direkten Suchorten, kombinierten Filtern und lokaler Auswertung ausgewählter deutscher Suchanfragen
- Dateiaktionen mit Konfliktbehandlung, Rückgängig und Wiederherstellung unterbrochener Aufträge

## Entwickeln und bauen

Vorausgesetzt sind Apple Silicon, macOS 26 oder neuer und Xcode mit dem passenden macOS-SDK.

Öffne **Navigator.xcodeproj** und starte das Schema **Navigator**. Der Release-Build und die automatisierten Tests können auch im Terminal gestartet werden.

```sh
xcodebuild -project Navigator.xcodeproj -scheme Navigator -configuration Release -derivedDataPath .build/xcode build
swift test
```

Der Release-Build liegt anschließend unter **.build/xcode/Build/Products/Release/Navigator.app**. Die lokale Entwicklungs-Signatur ist ad hoc. macOS verwaltet Freigaben für geschützte Dateien und Ordner.

## Bedienung

| Tastenkürzel | Aktion |
| --- | --- |
| ⌘F | Dateien im aktiven Bereich suchen |
| ⌥⌘F | Den geöffneten Ordner nach Namen filtern |
| ⌘L | Vollständigen Pfad bearbeiten |
| ⌘T | Neuen Tab öffnen |
| ⌥⌘2 | Zweiten Bereich ein- oder ausblenden |

Die Suche versteht beispielsweise **PDFs von letzter Woche** und **Bilder größer als 10 MB**. Erkannte Filter sind sichtbar und können entfernt werden. Mit **Wörtlich suchen** lässt sich eine Eingabe als Dateiname verwenden.

## Projektstruktur

- **Sources/NavigatorApp** enthält die SwiftUI- und AppKit-Oberfläche.
- **Sources/NavigatorCore** enthält Navigation, Suche, Dateizugriff, Dokumentvorlagen und Persistenz.
- **Tests/NavigatorCoreTests** enthält die automatisierten Tests.
- **Tools** enthält die Werkzeuge zum Paketieren und Prüfen von App-Updates.

Für manuelle Tests kann **NAVIGATOR_DATA_DIRECTORY** auf ein separates Profilverzeichnis zeigen. Das Startargument **--folder** übernimmt einen absoluten Pfad zu einem eigens angelegten Testordner.
