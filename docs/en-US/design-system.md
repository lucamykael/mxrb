# Navigation and design system

[Português](../pt-BR/design-system.md) · **English** · [Deutsch](../de-DE/design-system.md)

Navigation and design-system round trips are part of the current typed
surface. Native profiles, filesystem assets and design-token quality tooling
are covered by the public test and fixture matrix.

## Native navigation

A Mendix navigation document is read as typed Ruby through
`project.navigation`:

```ruby
Mxrb.open("app.mpr") do |project|
  project.navigation.profiles.each do |profile|
    puts "#{profile.name} (#{profile.kind})"
    puts "  home page:      #{profile.home_page}"
    puts "  home microflow: #{profile.home_microflow}"
    puts "  sign-in page:   #{profile.sign_in_page}"
    puts "  app title:      #{profile.app_title}" # { "en_US" => "...", "nl_NL" => "..." }

    profile.role_homes.each do |home|
      puts "  #{home[:role]} -> #{home[:page] || home[:microflow]}"
    end

    profile.menu_items.each do |item|
      puts "  #{item[:caption]} -> #{item[:page] || item[:microflow]}"
    end
  end
end
```

Coverage and behavior:

- Modern `Profiles` and the legacy Mendix 5/6 profile documents
  (`DesktopProfile`, `PhoneProfile`, `TabletProfile`, hybrid and offline
  variants) are normalized into the same `NavigationProfile` objects.
- Home pages per role, nested menu trees, icons and caption translations are
  exposed as plain Ruby data.
- `offline?` flags offline-capable profiles.
- Navigation references participate in the semantic index, so
  `references_from`, rename and remove plans already account for navigation
  targets.

The same structures can be declared in the Ruby DSL and written back to the
native navigation document. Rename, remove, diff and lint operate on those
references, including user-role access to role-specific homes.

Supported settings also include legacy `enabled`/`offline_enabled` state,
translated login titles, legacy login location, not-found page or microflow
targets, and `throw_partial_sync_error`. Updates retain profile and nested
native identities. PWA and offline configuration variants not represented by
the DSL remain opaque and unchanged.

The DSL export always writes `app/navigation/navigation.rb` when the project
has a navigation document, including projects created in Studio Pro without
MXRB architecture metadata. Editing that file and loading `project.rb`
rebuilds the native navigation document; unchanged profiles rebuild
identically.

### Menu item actions

Items of a profile and of a `menu` document open a page (`page:`) or call a
`microflow:` or `nanoflow:`, with the same options:

```ruby
item "Orders", page: "Sales.Order_Overview", close_pages: 1, title: { en_US: "Orders" }
item "Refresh", nanoflow: "Sales.Refresh", progress_bar: "Blocking",
                progress_message: { en_US: "Please wait" }
item({ "pt_BR" => "Sair" }, microflow: "Sales.SignOut", disabled_during_execution: true)
```

- page: `title`, `location` (Mendix 7 and earlier) and `close_pages`, the number
  of pages to close before opening it;
- microflow and nanoflow: `progress_bar`, `progress_message` and `confirmation`;
- microflow only: `form_validations`, `asynchronous` and `use_all_pages`;
- all of them: `disabled_during_execution`.

What Ruby does not declare keeps the value of the item with the same caption. An
action Ruby does not describe, such as signing out, is kept too. A caption
without an English text names its languages in a hash.

The export uses the navigation stored in the model, so a change made in Studio
Pro after a `generate` appears in the Ruby.

## Native mobile profiles

A `Navigation$NativeNavigationProfile` is read with `kind: "Native"`. It has
a native home page or nanoflow, role-based home pages and bottom bar items.
It also carries the OTA, logging, encryption, transition, network-timeout and
native-navigation settings. It has no web menu, title or sign-in page, and the
writer generates and merges the native document rather than web profile
fields.

```ruby
navigation do
  profile :NativePhone, kind: "Native", home_page: "Field.Home",
                        settings: { ota_enabled: true, network_timeout_ms: 30_000 } do
    home_for :Inspector, page: "Field.Inspections", nanoflow: nil
    bottom_bar_item "Home", page: "Field.Home", icon: { collection: "Atlas_Core.Atlas_Filled.home" }
    bottom_bar_item "Inspections", page: "Field.Inspections", translations: { pt_BR: "Inspeções" }
  end
end
```

```ruby
module Field
  class TasksPage < Mxrb::RubyApp::Page
    mendix_name "Field.Tasks"
    native do
      layout "Atlas_Core.NativePhone_Default"
      title "Tasks"
      text :Heading, caption: "Tasks"
    end
    navigation caption: "Tasks", profile: "NativePhone"
  end
end
```

In the Ruby mode, `navigation profile: "NativePhone"` on a `native` page adds
or updates that page's bottom bar item. With `home: true`, the page also
becomes the native home page. Unknown settings fail while the DSL is
evaluated. For certification, a Sudoku copy saved with a native profile by
Studio Pro 11.12.1 was used. The Ruby-declared native page and bottom bar item
passed `mx check` and Studio Pro with 0 errors.

## Design tokens from real stylesheets

`project.design_system` scans the project directory (`theme/`,
`themesource/`, `resources/`, `widgets/`, `javasource/`,
`javascriptsource/`) for CSS custom properties and SCSS variables:

```ruby
design = project.design_system

design.tokens.each do |token|
  puts "#{token.name}: #{token.value} (#{token.kind}, #{token.path}:#{token.line})"
end

design.themes        # theme names derived from _theme-<name>.scss files
design.catalogs      # themesource/**/design-properties.json contents
```

Each `DesignToken` is an immutable value with `name`, `value`, `kind`
(`:css_custom_property` or `:scss_variable`), `theme`, `path` and `line`.

## Materializing the Ruby contract

Tokens declared through the Ruby `design_system` DSL are written to real theme
assets during generation. MXRB owns
`theme/web/_mxrb-design-system.scss`, adds one idempotent import to
`theme/web/main.scss`, and publishes color tokens as Studio `ColorPicker`
entries in `themesource/mxrb/web/design-properties.json`.

Global tokens become CSS custom properties. Named themes become
`data-mxrb-theme`/`.mxrb-theme-*` selectors; inheritance is resolved before
writing and child values override parent values. Existing `main.scss` content
is preserved. Invalid names, inheritance cycles, and values that could escape
the generated CSS declaration are rejected before writing.

## Guidelines the tooling enforces

### Prefer tokens over literals

Hard-coded colors scattered through stylesheets drift out of sync with the
theme. `literal_colors` lists tokens whose values are raw hex colors, and
`unresolved_references` lists `var(--x)` references that point to a token
that does not exist:

```ruby
design.literal_colors
design.unresolved_references.each do |issue|
  puts "#{issue[:reference]} used by #{issue[:token].name} is undefined"
end
```

### Check accessibility contrast

`contrast_ratio` computes the WCAG luminance ratio between two hex colors:

```ruby
design.contrast_ratio("#777777", "#ffffff") # => 4.48
```

Ratios of at least 4.5 are the common baseline for normal text (7 for the
enhanced level); the method returns the number so projects can assert their
own thresholds in evaluations or lint rules.

### Migrate literals with preview and safe apply

Literal replacement follows the same plan / preview / `apply!` discipline as
semantic refactoring:

```ruby
plan = project.plan_design_token_migration("#777777" => "var(--color-foreground)")

plan.changes.each do |change|
  puts "#{change.path}: #{change.occurrences} occurrence(s)"
end

plan.apply!
```

Guarantees:

- every change lists its file, before/after contents and occurrence count;
- `apply!` re-checks each file's SHA-256 against the preview and raises
  `SerializationError` if a file changed meanwhile — a stale preview is never
  written;
- each file is written through a temporary file plus atomic rename;
- a plan applies once; re-applying raises.

The same workflows are exposed by the CLI:

```sh
bundle exec mxrb design scan App.mpr
bundle exec mxrb design scan App.mpr --json
bundle exec mxrb design migrate App.mpr '#3366ff' 'var(--brand-primary)'
bundle exec mxrb design migrate App.mpr '#3366ff' 'var(--brand-primary)' --apply
```

`scan` prints each token's name, value, kind, theme, and source location, plus
literal-color and unresolved-reference totals. `migrate` remains a preview
until `--apply` is supplied. Contrast pairs declared in the Ruby contract are
checked by `mxrb lint` against their configured WCAG level.

## Themes, resources and unknown structures

Themes, images, widgets, resources, Java sources, native app assets
(`nativemobile/`) and the data snapshot (`data-snapshot.zip`) are copied through
`.mxrb/assets.json`. Every entry has a relative path, size and SHA-256 digest;
reconstruction rejects traversal, missing files and checksum mismatches.
Unknown model units remain in the lossless native baseline.

## Validation status

The typed navigation writer, design-system materializer, asset manifest,
contrast/literal lint and atomic migration are implemented. Structural round
trips pass the six-fixture matrix, including modern `Profiles` and preserved
legacy navigation shapes. See the [validation matrix](validation-matrix.md)
for the current evidence.
