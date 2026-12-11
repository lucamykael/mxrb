# Konventionen

[Português](../pt-BR/conventions.md) · [English](../en-US/conventions.md) · **Deutsch**

- Mendix-qualifizierte Namen bleiben in Referenzen kanonisch.
- Ruby-Dateien verwenden `snake_case`, ohne Artefaktidentitäten zu ändern.
- Rename, Move, Remove und Migration werden vor Apply als Vorschau geprüft.
- Seiten- und Flow-Rollen werden in geschützten Projekten deklariert.
- Jedes Navigationsprofil besitzt ein Standardziel.
- Rollenspezifische Ziele verweisen auf Benutzerrollen mit Zugriff.
- Design-Tokens werden lokalen literalen Styles vorgezogen.
- Typisierte Writer ändern nur ausdrücklich deklarierte Felder.
- Themes, Widgets, Ressourcen und Java-Quellen sind Teil des Round-trips.
- Vor Änderungen laufen RSpec, Branch-Report und RuboCop.

Die exakte Mendix-5-Validierung läuft in der CI auf einem Windows-Runner,
wöchentlich und bei Pull Requests, die Export- und Schreibpfade berühren; sie
ist kein verpflichtender Merge-Check.

[Zurück zum Index](README.md)
