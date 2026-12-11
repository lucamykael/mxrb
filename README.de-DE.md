# MXRB

[English](README.md) · [Português](README.pt-BR.md) · **Deutsch**

MXRB ist ein Ruby-First-Werkzeug zum Lesen, Schreiben, Exportieren, Validieren
und Testen von Mendix-Projekten (`.mpr`) ohne MDL oder `mxcli`.

## Empfohlene nächste Schritte

`--recommend` zeigt einen nummerierten Ablauf anhand der Beispiele des CLI-Handbuchs,
ohne Befehle auszuführen, `project.rb` zu laden oder externe Dienste aufzurufen.

```sh
mxrb --recommend
mxrb project inspect ./meine-app --recommend
mxrb export App.mpr meine-app --mode ruby --recommend
mxrb db up App.mpr --recommend
mxrb generate project.rb build/App.mpr --recommend --json
```

Ohne Projekt werden Erstellung, Installation der Abhängigkeiten und Start empfohlen.
Bei einem MPR folgen Validierung, Erkundung und Export. DSL- und Ruby-Projekte erhalten
unterschiedliche Abläufe mit und ohne generiertes MPR. DSL-Projekte bekommen
Drift-Prüfungen, wenn ein MPR im Projektverzeichnis liegt; Ruby-Anwendungen erhalten
gegebenenfalls die Installation der Abhängigkeiten sowie Start, Portabilitätsprüfung,
Generierung und Validierung. Die Erkennung berücksichtigt das aktuelle Verzeichnis,
übergeordnete bearbeitbare Projekte und angegebene Pfade; MPRs werden im
Projektverzeichnis und in `build/` gesucht. Bei mehreren MPRs muss eine Datei
ausdrücklich gewählt werden.

Mit `--recommend` an einem Befehl oder Unterbefehl lässt sich ein bestimmter Ablauf
erkunden. Angegebene Pfade bleiben erhalten; fehlende Argumente werden durch
Handbuchbeispiele ergänzt. Beispielnamen und Versionen sind an das Projekt anzupassen.
`--json` liefert Kontext, Hinweise, Schritte und alternative Abläufe als strukturierte Daten.
Befehlsabläufe unterscheiden `before`, `current` und `after`. Refactorings trennen
Auswirkungsanalyse, Vorschau, Anwendung und Prüfung. Native Exporte werden in eine
Arbeitskopie generiert, einschließlich `mprcontents/`, wenn vorhanden. Leere
Verzeichnisse bieten sowohl DSL- als auch Ruby-Pfade. Die Erkennung untersucht nur
Dateien; Integrität, Toolchain und Drift werden dabei nicht geprüft.
`--help` zeigt weiterhin sämtliche Befehlsoptionen.

## Funktionen

- tiefes Lesen und Schreiben von MPR v1/v2;
- Export in bearbeitbare Ruby-Projekte;
- idempotente Generierung mit Ruby-DSL;
- Scaffold für neue Projekte mit PascalCase-Hauptmodul;
- tiefe Ruby-Bearbeitung jeder nativen Unit mit verlustfreier Baseline;
- Vergleich, semantischer Diff, Referenzen und Impact-Analyse;
- sichere Umbenennung mit Vorschau;
- Verschieben eigenständiger Units zwischen Ordnern desselben Moduls;
- Entfernen eigenständiger Units nach Referenz- und Kind-Unit-Prüfung;
- Lint und ausführbare Modellbewertungen;
- Erkennung von nativem OQL und logische SQL-Ansicht nur bei vorhandenem OQL;
- isolierte, durch das Runtime synchronisierte PostgreSQL für direkte SQL-Abfragen;
- Demo-Benutzer mit lokalen `.env`-Geheimnissen und sichere Runtime-Zugangsdaten;
- Analyse von PostgreSQL-/SQL-Server-Plänen und kumulativem PostgreSQL-Workload;
- funktionale Microflow-Tests lokal oder in Docker.
- Suche und Installation wiederverwendbarer Ruby-Module mit SHA-256-Lock.
- IDE-Backend über JSON-RPC (`mxrb studio serve`): Tasks, Dateien des
  Ruby-Projekts, typisierte Bearbeitung mit Rückgängig, Ruby/Mendix-Synchronisierung
  mit Konfliktlösung und koordiniertes Schreiben des MPR ([Protokoll](docs/de-DE/studio-backend.md)).

Die Matrix bewahrt Mendix-5.21–11.12-Projekte strukturell. Die exakte native
Mendix-5-Prüfung läuft in der CI mit dem offiziellen MxBuild 5.21.4 auf einem
Windows-Runner; sie umfasst Kompilierung und Paketierung, ist kein
verpflichtender Merge-Check und enthält keine Runtime-Abnahme.

## Voraussetzungen

Ruby 4.0+, SQLite3 und für offizielle Gates das exakte Mendix-Toolchain. Lokal
wird kompatibles Java benötigt; Docker stellt JDK und Runtime bereit.

```sh
bundle install
bundle exec mxrb --version
bundle exec mxrb validate App.mpr
bundle exec mxrb export App.mpr app-ruby
bundle exec mxrb compare original.mpr rebuilt.mpr
bundle exec mxrb module search
bundle exec mxrb module add shared-kernel
bundle exec mxrb cache status App.mpr
bundle exec mxrb cache warm App.mpr
bundle exec mxrb cache clear App.mpr
bundle exec mxrb oql App.mpr --dialect postgresql
bundle exec mxrb db up App.mpr
bundle exec mxrb db credentials App.mpr --copy
bundle exec mxrb db sql App.mpr 'SELECT * FROM "sales$order" LIMIT 20'
bundle exec mxrb demo-user new manager --entity System.User --role User
```

Die MPR speichert das Modell, nicht die Anwendungsdaten. `db up` baut das
exakte portable Runtime und lässt es ein isoliertes PostgreSQL-Volume
synchronisieren. Der Zugriff ist auf Loopback beschränkt und verwendet ohne
ausdrückliches `--write` eine schreibgeschützte Rolle. Siehe
[OQL und lokaler SQL-Zugriff](docs/de-DE/oql-sql.md).

## Ruby-DSL

```ruby
Mxrb.define("Shop.mpr") do
  mendix_version "11.12.1"
  self.module :Sales do
    entity :Order do
      string :Number, documentation: "Stabile Bestellnummer"
      decimal :Total, default: 0
    end
  end
end
```

## Bewertungen und Funktionstests

```ruby
artifact "Sales.Order", kind: :entity
no_call_cycles
no_missing_internal_references
```

```ruby
microflow "erstellt Bestellung", call: "Sales.ACT_CreateOrder"
```

```sh
bundle exec mxrb evaluate Shop.mpr evaluation.rb
bundle exec mxrb test Shop.mpr functional_test.rb --docker
```

JUnit und MDL sind nicht erforderlich. Instrumentierung, Paket, Datenbank und
Uploads existieren nur in der wegwerfbaren Kopie; das Original bleibt unverändert.
Assertions prüfen Rückgabewerte und persistierten Zustand über
Entitäts-/XPath-Zählungen.

## Entwicklung

```sh
bundle exec rspec
MXRB_COVERAGE=1 bundle exec rspec
bundle exec ruby script/branch_report.rb
bundle exec rubocop
```

CI und der lokale Helper erzwingen 100 % Zeilen- und Branch-Abdeckung.

Siehe die [vollständige deutsche Dokumentation](docs/de-DE/README.md).

## Lizenz

MIT.
