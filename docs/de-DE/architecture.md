# Mendix-Projektarchitektur in MXRB

[Português](../pt-BR/architecture.md) · [English](../en-US/architecture.md) · **Deutsch**

MXRB bildet Mendix-Projekte als bearbeitbares Ruby ab und bewahrt gleichzeitig
das native Modell für sichere Roundtrips. Ruby ist die einzige öffentliche
Sprache; es gibt keine parallele MDL-ähnliche Syntax.

## Kompatibilitätsprinzipien

- Qualifizierte Mendix-Namen bleiben kanonisch.
- Native Units ohne typisierte Ruby-Abstraktion bleiben verlustfrei erhalten.
- Typisierte Änderungen ersetzen nur ausdrücklich deklarierte Strukturen.
- MPR v1 bleibt in SQLite, MPR v2 in `mprcontents/`.
- `mx`, MxBuild und Runtime sind externe Gates, keine Kern-APIs.

## Kanonische Struktur

```text
project.rb
app/{security,navigation}
modules/Sales/
  domain/
  application/
  presentation/
  infrastructure/
  security/
```

`domain` enthält Entitäten und Regeln. `application` enthält Use Cases,
Abfragen und Jobs. `presentation` enthält Seiten und clientseitige Nanoflows.
`infrastructure` enthält Integrationen, Dienste und Adapter.

Die Kardinalität folgt dem Mendix-Modell aus Typ und Eigentümer:

```ruby
# 1:N (Standard): Reference + Default
association "Sales.Customer", name: "Order_Customer"

# 1:1: Reference + Both
association "Sales.Profile", name: "Customer_Profile", owner: :Both

# N:N: ReferenceSet + Default
association "Sales.Tag", name: "Order_Tags", type: :ReferenceSet
```

## Abhängigkeitsregel

```text
presentation ─┐
              ├─> application ─> domain
infrastructure┘
```

Der semantische Graph prüft fehlende Ziele, Zyklen, Modulgrenzen und verbotene
Abhängigkeiten.

`mxrb lint` warnt mit der Regel `forbidden_layer_dependency` vor drei
Abhängigkeiten:

- Seite, Snippet, Layout oder Nanoflow, die ein Infrastruktur-Artefakt
  referenzieren;
- Entität, deren Ereignis einen Infrastruktur-Microflow aufruft;
- Infrastruktur-Artefakt, das die Präsentation referenziert.

Die Schicht entspricht dem Export: Microflows mit `API_` und `INT_` sowie
Integrationsdokumente sind Infrastruktur, die übrigen Microflows Anwendung.
Die Regel ist eine Warnung und lässt das Lint nicht scheitern. Sie erfasst
nicht, was natives Mendix üblicherweise tut: Anwendungs-Microflows, die Seiten
öffnen oder Integrationen aufrufen, und externe Entitäten mit ihrem
konsumierten Service.

## Ruby → Mendix

Definitionen werden ausgewertet, native Units zuerst wiederhergestellt und
typisierte Overlays über stabile Namen zusammengeführt. Danach aktualisiert
MXRB Hashes und v1/v2-Speicher. `mxrb validate`, `mx check` und MxBuild bilden
aufeinanderfolgende Gates.

## Mendix → Ruby

MXRB indexiert alle Units, exportiert typisierte Artefakte und schreibt nicht
typisierte Units nach `.mxrb/native_units.json`. Fingerprints erlauben die
exakte Wiederverwendung unveränderter Flow- und Seitenstrukturen.

## Namenskonventionen und Wahrheit

Mendix-Namen bleiben exakt; Ruby-Dateien verwenden `snake_case`. Ruby ist für
deklarierte typisierte Strukturen maßgeblich, das native Manifest für den
bewahrten Rest. Eine tiefe Ruby-Änderung invalidiert den Fingerprint und wird
neu generiert.
