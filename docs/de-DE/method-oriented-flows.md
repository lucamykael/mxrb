# Microflows und Nanoflows mit Ruby-Methoden

[Português](../pt-BR/method-oriented-flows.md) · [English](../en-US/method-oriented-flows.md) · **Deutsch**

Neue Exporte zeigen den Ablauf in `main_line`. Aktivitäten erhalten benannte
Ruby-Methoden. Parameter, Rückgabetyp, Berechtigungen und weitere Deklarationen
stehen in `flow_contract`. Aussagekräftige Beschriftungen aus Studio Pro werden
als Methodennamen verwendet; allgemeine Beschriftungen werden durch Operation
und Ziel ersetzt. Ungültige Zeichen und reservierte Namen werden behandelt,
Namenskonflikte erhalten deterministische Suffixe.

```ruby
def main_line
  load_order
  decide '$Approved', if_true: :approve_order, if_false: :reject_order
  commit_order
  return_value '$Order'
end
```

Der Aufruf nach `decide` ist die gemeinsame Fortsetzung nach der Zusammenführung
der Zweige. Ein Zweig mit nur einer Aktivität verweist direkt auf deren Methode.
Leere Zweige und kurze Ausstiege können Lambdas verwenden:

```ruby
decide '$Skip', if_true: -> { return_value '-1' }, if_false: -> {}
loop_over :Orders, as: :Order, &step(:process_order)
call_microflow 'Sales.Summarize', as: :Summary, pass: { 'Sales.Summarize.Total' => '$Total' }
rescue_all rollback: true, &step(:handle_failure)
return_value '$Summary'
```

`step(:name)`, `step(method(:name))` und `step { ... }` binden Methoden oder kleine
Blöcke an den richtigen Builder eines Zweigs oder einer Schleife. Für mehrere
Fallwerte akzeptiert `decide` etwa `cases: [['ready', :process], ['new', :prepare]]`.
`branches:` akzeptiert weiterhin eine explizite Zuordnung. Einschränkungen für
`break_loop` und `continue_loop` bleiben auch über Methodengrenzen hinweg erhalten.
Regelentscheidungen behalten die Reihenfolge ihrer Argumente; Typentscheidungen
behalten die Typen und den Standardzweig.

`continue_on_error` nach einer Aktivität entspricht der Fehlerbehandlung
„Continue“ in Studio Pro: Ein Fehler dieser Aktivität wird ignoriert und der Flow
läuft mit dem nächsten Schritt weiter.

`disabled` nach einer Aktivität entspricht „Disable“ in Studio Pro: Die Aktivität
bleibt im Flow und wird beim Ausführen übersprungen, in Mendix und in der
Ruby-Runtime.

`disabled`, `continue_on_error` oder `error:` hinzuzufügen oder zu löschen wirkt auch
auf eine Aktivität des ursprünglichen Projekts. Von einer älteren Version
exportiertes Ruby schreibt nicht alle, dort behält eine fehlende Option den
ursprünglichen Wert.

Ein Pfad kann auch zu einer Aktivität zurückkehren, die er schon durchlaufen hat,
etwa ein erneuter Versuch aus einem Fehlerpfad. Der Export schreibt diese Schleife
mit demselben Paar aus `as_node` und `continue_at`, das unten beschrieben ist.

Ein Parameter kann optional sein und einen Standardwert und eine Dokumentation haben:

```ruby
parameter :FromView, type: :boolean, required: false, default_value: 'false',
                     documentation: 'Zum Lesen geöffnet'
```

Eine weggelassene Option behält den Wert des ursprünglichen Projekts.

Einen Parameter hinzuzufügen, seinen Typ zu ändern und seine Zeile zu löschen wirkt
sich auch dann aus, wenn die Aktivitäten des Flows gleich bleiben. Das gilt auch für `return_type`; ohne
diese Zeile gibt der Flow nichts zurück. Eine Definition
ohne Exportmetadaten fügt nur hinzu und ändert: Nicht genannte Parameter bleiben.

`import_xml` und `call_rest` mit einem Ergebnis-Mapping binden ein Objekt.
`result_list: true` bindet die Liste aller Objekte, die das Mapping liest.

Eine Listenoperation `list_range` nimmt die Ausdrücke `limit:` und `offset:`. Eine
Aggregation nimmt `expression:`, um pro Objekt einen Wert zu berechnen, statt
`attribute:` zu lesen; ein `reduce` nimmt zusätzlich `initial:` und den Typ, den es
mit `returns:` zurückgibt:

```ruby
list_operation :list_range, :Orders, limit: "10", offset: "$Skip", as: :Page
aggregate :Orders, function: :all, as: :AllPaid, expression: "$currentObject/Paid"
aggregate :Orders, function: :reduce, as: :Numbers, initial: "''", returns: :string,
                   expression: "$currentResult + $currentObject/Number"
```

Erreichen zwei Pfade, die nicht die Zweige derselben Entscheidung sind, dieselbe
Aktivität, etwa ein Fehlerpfad und ein Zweig, wird die Aktivität einmal geschrieben.
Der Pfad, der sie deklariert, markiert sie mit `as_node`; jeder andere Pfad endet
mit `continue_at`:

```ruby
def create_feedback
  create_object 'Feedback.Feedback', as: :NewFeedback
  as_node 'join_1'
  return_value '$NewFeedback'
end

def handle_error
  continue_at 'join_1'
end
```

Das erzeugte Modell enthält eine Aktivität hinter einer Zusammenführung, wie
Studio Pro sie zeichnet. Stünde die Aktivität in jedem Pfad, würde ihre Variable
zweimal deklariert, was Mendix ablehnt. `continue_at` braucht eine Markierung im
selben Flow und einen vorangehenden Schritt oder Zweig auf seinem eigenen Pfad.

Ein `annotation_flow` kann keinen Merge nennen, weil Ruby keine deklariert. Der
Export verbindet eine solche Notiz mit dem Schritt nach dem Merge. Die ursprüngliche
Verbindung bleibt, solange die Aktivitäten des Flows nicht bearbeitet werden.

Beim Bearbeiten eines Flows bleibt sein Diagramm erhalten. Jeder Schritt, der noch
vorhanden ist, behält Identität, Position, Größe, Beschriftung und Farbe, auch wenn
Schritte um ihn herum hinzukommen, wegfallen oder sich ändern. Ein neuer Schritt steht
neben dem, auf den er folgt, und alles danach rückt weiter; ein verschobener Schritt
behält seine Beschriftung. Ein Merge, der nur eine Linie umlenkt, kann wegfallen, weil
Ruby keine Merges deklariert.

Services registrieren ihre vollständig definierten Methoden mit
`flow :microflow, main: :main_line`; `:nanoflow` und `:rule` funktionieren ebenso.
Der Mendix-Export nutzt
`microflow :Name, plan: Class.new(Mxrb::Dsl::FlowProgram) { ... }`, sodass Definitionen
aus verschiedenen Dateien keine globalen Konstanten teilen. Auch `nanoflow` und
`rule` akzeptieren `plan:`.

Diese Methoden erzeugen das maßgebliche typisierte Modell beim Laden des
Ruby-Projekts. `Service#call` führt den resultierenden Graphen über die Ruby-Laufzeit
von MXRB aus. Zeichenketten wie `'$Approved'` sind Mendix-Ausdrücke; ein Ruby-Ausdruck
`if '$Approved'` wäre immer wahr und wird deshalb nicht erzeugt. `return_value`
und `end_flow` deklarieren Ausgänge des Flows. Ruby-`return` verlässt lediglich die
Methode, welche die Definition zusammensetzt.

Vorhandene Blockdeklarationen und `native` bleiben gültig. Ein Methodenplan und ein
Definitionsblock können nicht gleichzeitig angegeben werden. IDs, Referenzen und
Layout bleiben in den bisherigen Metadaten-Dateien. Tests vergleichen unveränderte
native Dokumente exakt und prüfen nach Änderungen das neue Ausführungsergebnis
sowie die Identität der Einheiten. Das neue Quellformat erweitert nicht die
unterstützten Graphformen; bisherige Diagnosen und Einschränkungen bleiben bestehen.

Eingebetteter Ruby-Anwendungscode wird bewahrt. Exportieren Sie vorhandene Modelle
in ein neues Verzeichnis, um den Stil zu erhalten, ohne ein bestehendes Ruby-Projekt
zu überschreiben. Die Tests `spec/method_flow_source_spec.rb` und
`spec/runtime/microflow_oracles_spec.rb` prüfen unter anderem Zusammenführungen,
frühe Ausstiege, Schleifen, Aufrufe, Rollback, Vererbung und isolierte Callbacks.
