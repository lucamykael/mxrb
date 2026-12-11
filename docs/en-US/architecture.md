# Mendix project architecture in MXRB

[Português](../pt-BR/architecture.md) · **English** · [Deutsch](../de-DE/architecture.md)

MXRB represents a Mendix project as editable Ruby while preserving the native
model required for a safe round trip. Ruby is the source-facing language; no
parallel MDL-like syntax is introduced.

## Mendix compatibility principles

- Mendix qualified names remain canonical inside the model.
- Existing native units are preserved when no typed Ruby abstraction exists.
- A typed edit replaces only the structure that Ruby explicitly owns.
- MPR v1 contents stay in SQLite; MPR v2 contents stay in `mprcontents/`.
- UUIDs, BSON GUIDs, containment and content hashes are handled by MXRB.
- Official `mx`, MxBuild and Runtime are compatibility gates, not core APIs.

## Canonical structure

```text
project.rb
app/
  security/
  navigation/
modules/
  Sales/
    module.rb
    domain/
      model.rb
      entities/
    application/
      use_cases/
      queries/
    presentation/
      pages/
      client_actions/
    infrastructure/
      integrations/
      services/
    security/
```

The structure is deliberately regular. Exported files can be reviewed in Git,
edited in Ruby and regenerated without flattening Mendix folders or dropping
unknown documents.

## Clean Architecture mapping

### `domain/`

Contains entities, attributes, associations, value rules and domain events.
It must not depend on presentation or infrastructure details.

```ruby
entity :Order do
  string :Number, documentation: "Stable order number"
  decimal :Total, default: 0
  association "Sales.Customer", name: "Order_Customer"
end
```

Association cardinality follows the Mendix type/owner model:

```ruby
# 1:N (default): Reference + Default
association "Sales.Customer", name: "Order_Customer"

# 1:1: Reference + Both
association "Sales.Profile", name: "Customer_Profile", owner: :Both

# N:N: ReferenceSet + Default
association "Sales.Tag", name: "Order_Tags", type: :ReferenceSet
```

### `application/`

Contains use cases, queries, validations and jobs. A microflow is not
automatically a service: its role is determined by its responsibility.

```ruby
microflow :CreateOrder do
  return_type :Order
  create_object "Sales.Order", as: :order
  return_value :order
end
```

### `presentation/`

Contains pages, UI entry points and client-side nanoflows. Feature-oriented
folders are preferred when a module has several independent user journeys.

### `infrastructure/`

Contains integrations, published/consumed services, adapters and technical
implementation details. Repository abstractions are used only at real
boundaries; ordinary Mendix CRUD does not require ceremonial wrappers.

## Dependency rule

Dependencies point inward:

```text
presentation ─┐
              ├─> application ─> domain
infrastructure┘
```

The semantic graph validates missing targets, cycles, cross-module relations
and forbidden architectural dependencies.

`mxrb lint` warns, with the rule `forbidden_layer_dependency`, about three
dependencies:

- a page, snippet, layout or nanoflow that references an infrastructure
  artifact;
- an entity whose event calls an infrastructure microflow;
- an infrastructure artifact that references the presentation.

The layer of each artifact is the one used by the export: `API_` and `INT_`
microflows and integration documents are infrastructure; the other microflows
are application. The rule is a warning and does not fail the lint. It does not
cover what native Mendix normally does: an application microflow that opens a
page or calls an integration, and an external entity bound to its consumed
service.

## Root file

`project.rb` loads the application-level configuration, native baseline and
module aggregators. It should contain orchestration, not business behavior.

```ruby
Mxrb.define("Shop.mpr") do
  mendix_version "11.12.1"
  native_units File.join(__dir__, ".mxrb", "native_units.json")
  load File.join(__dir__, "modules", "Sales", "module.rb")
end
```

## Ruby-to-Mendix flow

1. Ruby definitions are evaluated.
2. The writer creates or opens the target MPR.
3. Native units are restored first.
4. Typed overlays are matched by stable Mendix names.
5. Changed flow/page structures are regenerated.
6. Hashes and v1/v2 storage are updated.
7. `mxrb validate`, `mx check` and MxBuild can act as successive gates.

## Mendix-to-Ruby flow

1. MXRB indexes all project units.
2. Typed modules, entities, pages, menus and flows are exported.
3. Deep page/flow structures remain editable Ruby.
4. Unknown units are written to `.mxrb/native_units.json`.
5. Canonical fingerprints permit exact reuse of unchanged native graphs.

## Safe round-trip strategy

### Preserving update

Use the exported native baseline when editing an existing project. This mode
keeps structures outside the currently typed surface without treating them as
discardable opaque data.

### Reconstruction

For a new project, MXRB creates the SQLite schema, root unit, module tree and
v2 `.mxunit` files when required. Exact official validation still depends on
the matching Mendix toolchain.

Rebuilding an exported project without its native baseline
(`.mxrb/native_units.json`) has these limits:

- The administrator password is not exported to public Ruby; it stays in the
  baseline. A rebuild without the baseline writes a placeholder that must be
  replaced.
- Identifiers of units and of security records (user roles, demo users,
  password policy) are generated again. The structural comparison normalizes
  UUIDs and does not report that change.
- Folders, `ModuleSettings`, `ModuleGuidMapping` and `ProjectConversion` have
  no DSL; they exist only in the baseline.
- Integrations and widgets without a typed declaration are rebuilt from native
  fragments stored in `.mxrb/native_fragments`, not from readable Ruby.
- `--mode ruby` has no rebuild without a baseline: compilation always starts
  from the runtime copy or from the Mendix sidecar.

These are not the only limits. For a real project, a rebuild without the
baseline is not equivalent to the original. Measured on 2026-12-11 with the
public Sudoku project (11.12.1), removing `native_units.json` from a
Mendix-mode export: with the baseline, 0 structural differences; without it,
2,983 differences, concentrated in microflow and nanoflow bodies, domain
metadata and Marketplace module metadata. The result passes `mxrb validate`,
but MxBuild 11.12.1 rejects it with one consistency error (a duplicate variable
name in a microflow).

No gate measures a rebuild without the baseline; `script/validate_ruby_app`
and `script/validate_matrix` rebuild with it. To edit an existing project, keep
the baseline.

A Mendix-mode export writes demo user passwords and the configuration database
password into public Ruby, because they are part of the model. Treat
`project.rb` and `app/settings` with the same care as the MPR.

## Naming conventions

- Mendix names are preserved exactly.
- Ruby filenames use `snake_case`.
- Ruby symbols may adapt names for readability.
- Comparisons use Mendix-qualified identity, never filenames.
- Renames are previewed across the semantic graph before being applied.

## Source of truth

Ruby is authoritative for explicitly declared typed structures. The native
manifest is authoritative for preserved structures outside that declaration.
When a deep Ruby structure is edited, its fingerprint changes and the writer
regenerates that structure rather than silently restoring the old native one.
