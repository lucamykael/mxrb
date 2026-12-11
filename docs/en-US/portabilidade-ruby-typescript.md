# Real portability between Ruby, TypeScript, and Mendix

## Editing exported pages

A page exported to `app/pages/*.rb` is a leaner projection of its Mendix document,
so compilation applies your edits to the document instead of rebuilding it. The
export keeps each page's source in `.mxrb/page_baselines/`. A page that still
matches its baseline leaves the document untouched. Otherwise compilation
evaluates both versions and applies only the differences:

- the title, and the class and style of the page or of a widget;
- a widget's caption, in the translations that read the old text. Other languages
  keep theirs, so review them after changing a caption;
- removing a widget, and reordering widgets that share a parent.

Any other change fails the compilation and names the page and the field: adding a
widget, moving one to another parent, roles, the data source, other widget options
such as grid columns, and removing or renaming the page. Comments and formatting
change nothing.

The React frontend reads the same Ruby. A project without baselines, exported
before this existed, keeps its documents unchanged until it is exported again, and
`.mxrb/preserve_native_pages` turns this off for a project that keeps runtime-only
pages. A project linked to Studio Pro synchronizes through `project.rb`, whose page declarations
are the source of the document.

Layouts and snippets in `app/presentation/` follow the same rules, with baselines
in `.mxrb/presentation_baselines/`. Changing a snippet's parameters or variables
fails the compilation, as does editing a menu, image or icon, or adding or removing
a declaration.

## Native mobile pages, widgets and actions

A page on a native layout (`Forms$NativeLayoutContent`) exports as a
`native_layout` presentation widget with its `layout_type`, `show_bottom_bar`
and `sidebar` and the regions `content`, `header` (the right header placeholder)
and `sidebar`; the page content fills its placeholder at request time like any
layout. The browser renders such a page in a phone shell (`.mxrb-phone-shell`):
a phone-wide column with the page title and the header widgets on top, the
content, the sidebar when the layout has one and, when the layout shows it, the
bottom bar of the native navigation profile (`navigation.profiles[].bottom_bar`,
captions, glyph or collection icons, the open page marked). The web navigation
stays off these pages.

The pluggable widgets of Native Mobile Resources render through web adapters
driven by their own properties (`NativeWidgets.tsx`, `NativeDataWidgets.tsx`,
`NativeSignature.tsx`): accordion, activity indicator, animation (CSS keyframes
by family, with the after-animation action on the animation's timing), app
events (load, unload, resume, online and offline with their timeouts, once or
interval timer), background gradient and image, badge, bottom sheet (modal with
basic items or custom content from the trigger attribute, or expanding through
its small, large and fullscreen contents), carousel, floating action button with
secondary buttons, gallery (content per object, columns, pagination, pull down,
empty placeholder and the gallery text filter with its operators), image (static,
dynamic, URL or icon), intro screen (slides, indicators, button patterns, active
slide attribute), list view swipe (pointer drag or arrow keys reveal buttons or
run the swipe action), pie and doughnut, bar, column and line charts through the
chart adapter, popup menu, QR code (an encoder in `qrCode.ts`, byte mode, level
L, versions 1 to 10, verified against qrencode and zbar), radio buttons from the
enumeration, repeater, signature pad (pointer strokes saved as PNG into the
image object), video player and web view (iframe, messages to the page). Three
stay approximate and say so in the portability report: maps list their static
and dynamic markers with their place, action or OpenStreetMap link; the
notifications widget receives only the notifications the application itself
displays or schedules; the feedback widget keeps its form in the browser.

The JavaScript actions of Native Mobile Resources, verified by source digest
like the Nanoflow Commons ones, register browser adapters
(`nativeMobileActions.ts`) instead of their React Native source: clipboard,
vibration, connection, device info, keyboard, status bar colour, app badge,
in-app browser, file download, picture library, sound, biometrics (a browser
confirmation; support through the platform authenticator), picture taking (file
input, scaled by quality, stored through the file API), notifications
(displayed, scheduled and cancelled with the Notification API and delivered to
the Notifications widget), generic and notification permissions, and URL
parsing into an object. Push tokens and deep links without a callable handler
reject with a clear error. An action whose source imports a React Native
package and has no verified adapter now fails the export
(`JavaScript actions target React Native and have no web adapter: …`) instead
of shipping a nanoflow that breaks in the browser.

Validated on the Native Mobile Resources test project: export, portability
report, the Ruby application gate, 440 frontend tests and the native pages in
Chromium.

## OQL predicates: `LIKE`, `IN`, `DISTINCT` and `HAVING`

Views and tabular queries accept `LIKE`/`NOT LIKE` with `%` and `_`, and
`IN`/`NOT IN` with literal lists. As in Mendix 11.12.1, strings compare without
regard to case in `=`, `!=`, `<`, `<=`, `>`, `>=`, `LIKE`, `IN`, `GROUP BY`,
`DISTINCT`, `MIN`, `MAX` and `ORDER BY`. `NOT IN` with `NULL` in its list
returns no rows; `LIKE NULL` behaves as `LIKE ''`; the empty string and `NULL`
remain distinct values and groups. `SELECT DISTINCT` and `HAVING` over
aggregates, grouped columns, `AND`, `OR`, `NOT` and `IS NULL` work; `HAVING`
requires `GROUP BY`. The first stored row represents a group or distinct value
that differs only by case.

Mendix rejects `ESCAPE`, `BETWEEN`, `<>`, `HAVING` without `GROUP BY` and
columns inside `IN`; MXRB rejects them as well. Functions, `CAST`, `CASE` and
arithmetic are described under OQL expressions. Case folding uses Ruby's
`downcase`; non-ASCII collations are not certified.

All 37 queries ran on the official Mendix 11.12.1 MxBuild and Runtime installed
on Linux through `script/oql_native_oracle`, without the Windows VM. Two native
runs agreed, and matched Ruby for views, interpreted microflows and the exported
application with MPR access prohibited.
[Evidence](../evidence/oql-predicates-2026-10-09.json).

## Nanoflow data actions

Nanoflows exported to TypeScript execute database `Retrieve` (XPath, sorting, first
object, `limit`/`offset`) and association retrieves, `Commit`, `Delete`, `Rollback`,
list operations (`Head`, `Tail`, `Union`, `Intersect`, `Subtract`, `Contains`, `Sort`,
`Find`/`Filter` by attribute or expression), `Aggregate` and loops (`for each`,
`while`, `break`, `continue`). Database retrieves run on the Ruby server, which applies
XPath, ordering and access rules; XPath variables (`$minimum`, `$object`) travel in
`xpath_variables`, with read-authorized objects. As in the Mendix 11.12.1 client, list
`Sort` places empty values last in both directions, the average of an empty list is
empty and its sum is 0. Log messages now substitute `{1}`. Previously 49 of the 183
nanoflows in the corpus of real projects used one of these actions and failed.

`script/client_native_oracle` runs the same fixture in the official client (Linux
MxBuild and Runtime, headless Chromium) and in the exported Ruby app: all 15 cases
match. [Evidence](../evidence/nanoflow-data-actions-2026-10-09.json).

## Nanoflow expressions

The Mendix client evaluates nanoflow expressions in JavaScript, not Java, and the
exported TypeScript evaluator follows those semantics, as measured on the 11.12.1
client: `trim` removes every Unicode blank (including NBSP), `toLowerCase('İ')` gives
`i̇`, `substring(text, start, length)` never fails out of range, `find`/`findLast` are
`indexOf`/`lastIndexOf`, `replaceAll`/`replaceFirst`/`isMatch` use JavaScript regular
expressions (`(?i)` is invalid, `isMatch` must match the whole text) with literal
replacements (`$1` is not interpreted), `urlEncode` is `encodeURIComponent` and
`urlDecode` reads `+` as a space. Empty arguments read as `''`, `'a' + empty` is `'a'`
and concatenated numbers become text. The evaluator also handles `getCaption`/`getKey`
(translated by the page language), the `[%CurrentDateTime%]` token and the
`[%BeginOf…%]`/`[%EndOf…%]` tokens for minute, hour, day, month and year (the end is
the next period's start minus 1 ms, in the session time zone or UTC),
`$obj/Module.Assoc/Module.Entity/Attribute` paths over the associated objects the
server sends, and object equality by identity. No unsupported function or syntax
remains in the 1,146 nanoflow expressions of the corpus of real projects. The 27 cases of
`spec/fixtures/native_nanoflow_expressions` match between the official client and the
Ruby app. [Evidence](../evidence/nanoflow-expressions-2026-10-09.json).

## Nanoflow date and number functions

The Mendix client formats and parses nanoflow dates with the date-fns library, and the
exported frontend uses the same library with the pattern conversion of the 11.12.1
client: Java letters without an equivalent (`W`, `F`, `z`, `Z`, `X`) become literal
text, `E`/`EE` and `S`/`SS` widen to `EEE` and `SSS`, `u` is the ISO day of week and any
other unknown Latin letter is an error. `formatDateTime[UTC]` without a pattern,
`formatDate[UTC]` and `formatTime[UTC]` use the short style of the session language (in
English `3/5/24, 2:07 PM`, with a narrow space before AM/PM) and `toString` of a date uses
the same style with a four-digit year. `parseDateTime[UTC]` is strict (it rejects
February 30, suffixes and out-of-range hours), tries the two-digit year first and does not
limit the year to 1800–9999. Month and day names, AM/PM, eras and week rules come from the
session language.

`parseInteger`, `min`/`max` (numbers or dates), `pow`, `sqrt`, `random`,
`millisecondsBetween` … `weeksBetween` (absolute, decimal), `calendarMonthsBetween`,
`calendarYearsBetween` and the tokens `[%BeginOf/EndOfCurrentWeek%]`,
`[%BeginOf/EndOfYesterday%]` and `[%BeginOf/EndOfTomorrow%]` (with UTC variants, whose week
always starts on Sunday) follow the client's big.js: quotients, roots and distances keep
20 decimal places with the project rounding, and numbers from 1e21 or below 1e-6 print in
exponential notation. `formatDecimal` and `trimToWeeks` do not exist in nanoflows. The 42
cases of `spec/fixtures/native_nanoflow_functions` (9 expected errors), measured with the
browser in America/New_York, match between the official client and the Ruby app. Other
languages use the browser's names and were not certified in the official client.
[Evidence](../evidence/nanoflow-functions-2026-10-10.json).

## Microflow expression functions

Unlike XPath and OQL, text comparisons in expressions (`=`, `<`) and `contains`,
`startsWith` and `endsWith` are case-sensitive, as in Mendix 11.12.1. `replaceAll`,
`replaceFirst` and `isMatch` use Java regular expressions; `isMatch` requires the
whole text and replacement text is literal (`$1` is not a group). `pow` computes
with doubles, `sqrt` with 38 significant digits, `max`/`min` keep the type,
`parseInteger` rejects blanks and fractions, and `formatDecimal` follows Java's
`DecimalFormat`, rounding half up (`'#,##0.00'`, `%`, `E0`, prefixes). Text plus a
number uses the `toString` form (`'x' + 1.0` is `x1`) and an empty value joins as no
text; text with a boolean is refused (MxBuild refuses the literal `empty`).
`$latestError` exists empty outside an error handler, a member of an empty object is
empty, and an empty log parameter shows as `null` (`spec/fixtures/native_empty_objects`). Message and log parameters keep `\` and `$`. Paths such as
`$Order/M.Order_Customer/M.Customer/Name` follow references from either side and are
empty once a reference on the way is empty; crossing a reference set fails. `''` is not
`empty`, and a String attribute without a default value starts `empty`
(`spec/fixtures/native_empty_strings`, measured on the 11.12.1 Runtime). In the backend,
`@Module.Constant` takes the `MX_<Module>_<Constant>` override from the environment
(also from `.env` profiles), as a Mendix deployment does; else the default declared in
Ruby or, for private defaults kept out of the public Ruby, the value in the local
`.mxrb/mendix` sidecar. Without a value the expression fails naming the variable to set.

All 95 cases ran on the official Runtime through `script/oql_native_oracle` and match
the Ruby interpreter. [Evidence](../evidence/expression-functions-2026-10-09.json).

## Microflow date formatting

`formatDateTime`, `formatDateTimeUTC`, `formatDate`, `formatTime` and `toString` of
dates follow Java's `SimpleDateFormat` for `en_US`, as Mendix 11.12.1 does: the
letters `G y Y M L d D E u a h H k K m s S z Z X w W F`, quoted text and `''`.
`S` counts milliseconds (`S` → `45`), `Y` and `w` use weeks starting on Sunday and
`MMMM`/`EEEE` use full names. The forms without a pattern use the JDK 21 short
formats (`3/10/24, 7:05 AM`), with a narrow no-break space before AM/PM. Local forms
use the session time zone, which is UTC in system context. Zone names (`z`) are
accepted only for UTC; unknown letters are rejected. Previously the Ruby runtime
mapped a few patterns to `strftime` and ignored `SSS`, `h`, `a` and quotes.

All 55 cases ran on the official Runtime through `script/oql_native_oracle` and match
the Ruby interpreter. TypeScript nanoflows, which format on the client, remain
separate work.
[Evidence](../evidence/date-formatting-2026-10-09.json).

## Microflow date parsing

`parseDateTimeUTC` and `parseDateTime` in microflows follow the strict `en_US`
`SimpleDateFormat`: month and day names in any case (`MMM` also accepts the full
name), two-digit `yy` within 80 years before and 20 years after today, `h`/`K`/`k`
with `a`, `D` (day of year), `w` (US week), `G`, and the zones `Z`, `X` and `z`
(`UTC`, `GMT`, `EST` and UTC's long name). Missing fields default to 1970-01-01; a
valid prefix is accepted; contradicting weekdays, out-of-range hours, unknown names,
year 0 and extra blanks before names reject the text. `parseDateTime` reads the wall
time in the session time zone (UTC in system context).

Mendix uses the Julian calendar before 1582-10-15; MXRB rejects those dates
explicitly instead of shifting them. The remaining 80 cases ran on the official
Runtime through `script/oql_native_oracle` and match Ruby. TypeScript nanoflows keep
the numeric subset below. [Evidence](../evidence/date-parsing-2026-10-09.json).

## OQL expressions

Projections, `WHERE`, `HAVING` and dataset `ORDER BY` accept arithmetic (`+`, `-`,
`*`, `:` division and `%`), `+` concatenation, simple and searched `CASE`, `CAST` to
`STRING`, `INTEGER`, `LONG`, `DECIMAL`, `BOOLEAN` and `DATETIME`, and the functions
`LOWER`, `UPPER`, `LENGTH`, `REPLACE`, `COALESCE`, `ROUND`, `DATEPART` and `DATEDIFF`.
The semantics were measured on the Mendix 11.12.1 HSQLDB: `/` is a path separator,
not division; integer division truncates; decimal division truncates at the larger
operand scale (`3 : 4.0 = 0.7`); `%` truncates its operands; `ROUND` rounds half
away from zero; concatenation treats `NULL` as `''`, while `UPPER`, `LENGTH` and
arithmetic propagate `NULL`; `REPLACE` is case-sensitive; casting a decimal to text
uses eight decimals; dates use UTC, `WEEK` is the ISO week, `WEEKDAY` starts on
Sunday and `DATEDIFF` counts crossed boundaries.

As in Mendix, these fail: an untyped `NULL` literal in arithmetic, `REPLACE` with
`NULL`, `CAST` to `INTEGER` outside 32 bits, division by zero, text that does not
convert and unverified date parts. All 78 queries ran on the official MxBuild and
Runtime through `script/oql_native_oracle` and match Ruby.
[Evidence](../evidence/oql-expressions-2026-10-09.json).

## XPath retrieves

As in Mendix 11.12.1, XPath string comparisons (`=`, `!=`, `<`, `>=`) and
`contains`, `starts-with` and `ends-with` ignore case. Previously the Ruby runtime
compared case-sensitively, so `[Name = 'NORTH']` missed `North`. The 44 fixture
cases, covering `empty`, `not()`, booleans, decimals, `and`/`or` precedence, chained
predicates, `string-length` and the date functions, ran on the official Runtime
through `script/oql_native_oracle` and match Ruby.
[Evidence](../evidence/xpath-retrieve-2026-10-09.json).

## Retrieve and grid sort order

Sorted database retrieves, server-side data grids and page data sources follow
the Mendix 11.12.1 database order: `NULL` sorts first in both `ASC` and `DESC`;
the empty string is an ordinary, smallest string; strings compare without regard
to case and without numeric collation (`a10` before `A9`); `false` sorts before
`true`. Ties fall through to the next key and finally keep the stored order.
Previously Ruby sorted `NULL` last in `ASC`, compared case-sensitively and could
not sort booleans; TypeScript used the browser's numeric collation.

All eight fixture orders ran on the official Runtime through
`script/oql_native_oracle` and match the Ruby interpreter, the server-side grid
and the frontend `sortRecords`.
[Evidence](../evidence/retrieve-sort-2026-10-09.json).

Sorting through associations (`"Mod.Order_Customer/Mod.Customer/Name"`, one or more
steps) is read, written back as entity reference steps and evaluated by retrieves,
list sorts and data grids; objects without the associated object come first in both
directions, as in the Runtime.
[Association sort evidence](../evidence/association-sort-2026-10-14.json).

The list `Sort` operation sorts in memory with a different rule, also measured on
the Runtime: `NULL` sorts last in both directions and, among strings that differ
only by case, lowercase comes first, like a Java collator. Previously the Ruby
runtime ignored the keys and export dropped them; now
`list_operation :sort, :list, sort: [[attribute, :ascending]], as: :sorted`
keeps them through two Ruby → MPR cycles. Punctuation and accents are not
certified. [Evidence](../evidence/list-sort-2026-10-09.json).

## OQL datasets and tabular queries

Existing OQL datasets are exported to `app/datasets`, where query text can be
edited in Ruby and preserved through Ruby → MPR → Ruby. Verified adapters for
`Hr.RetrieveDatasetOql` and `Hr.RetrieveAdvancedOql` execute named datasets or
explicit queries against Ruby storage. Registration requires a known Java source
hash; changed implementations require an explicit adapter.

The subset includes relational joins and aggregates, `ORDER BY` on projected
columns or aliases, `LIMIT`, `OFFSET`, and one derived `FROM` source, nested up to
16 levels. Ordered subqueries require `LIMIT` or `OFFSET`. `LIMIT 0` leaves the
result unlimited. Certified ordering puts nulls first in both `ASC` and `DESC`,
matching Mendix 11.12.1 with HSQLDB; other databases and collations are not
certified. Equal sort keys have no guaranteed relative order.

Actions instantiate distinct uncommitted objects, copy compatible attributes,
and ignore unknown columns, matching the verified Java implementations. Queries
read durable values and validate names, types and syntax before reading rows.
The DSL rejects dataset creation, removal, renaming and metadata changes.
For these two actions, non-OQL sources, `SELECT *` and joins against derived sources
remain outside this subset and parameters belong to the OQL module (below); subqueries are described below. Every projection requires an explicit alias.

The matrix contains 18 queries executed through both actions, including two real
queries from `QueryApiBlogPost`. The Ruby browser runs with MPR access prohibited.
[Evidence](../evidence/oql-datasets-2026-10-08.json).

## Relational OQL views

Ruby retrieval now supports `INNER`, `LEFT`, `RIGHT` and `FULL` joins over persistent
entities, through explicit `ON` predicates or an association path (also several hops, for `INNER`
and `LEFT`).
`GROUP BY`, `COUNT(*)`, `COUNT(column)`, `SUM`, `AVG`, `MIN` and `MAX` preserve
duplicates, NULL groups, exact decimals and dates. Joined entity IDs may project
compatible reference associations. Reads use committed values; group identities
remain stable across commits. All names, clauses and types are checked before
reading rows, including empty sources. OQL is never passed to SQLite as SQL.

The bounded relational grammar starts with `SELECT` and requires projection
aliases. Parameters remain unsupported; subqueries, `UNION` and views over views are
described in the next section;
`LIKE`, `IN`, `DISTINCT` and `HAVING` are described above. Native view
queries [do not allow `ORDER BY`](https://docs.mendix.com/refguide/use-view-entities/);
sorting belongs to their consumer. Date formatting is described under Microflow
date formatting.

All 22 result sets matched original Mendix, Ruby round-trip Mendix, and the Ruby
browser with MPR access prohibited. Two native builds/runtimes and 197 browser
steps passed, preserving all input hashes.
[Evidence](../evidence/oql-relational-views-2026-10-08.json).

## OQL subqueries, `UNION` and views over views

Views and tabular queries accept `IN (SELECT …)`, `NOT IN (SELECT …)`,
`EXISTS (SELECT …)`, `NOT EXISTS` and value subqueries in `WHERE`, `HAVING` and
projections, correlated with the outer query and nested. As in Mendix 11.12.1, a
value subquery needs an aggregate function as its column or `LIMIT 1`; with
`GROUP BY` it fails when it yields more than one row. A subquery selects one column
and may order by source columns when it has `LIMIT`. `NOT IN` with a `NULL`
candidate selects nothing, and text comparisons ignore case.

`UNION` removes duplicates ignoring case and `UNION ALL` keeps them; columns take
the names of the first part. A view may read another view in `FROM` or in joins,
also in chains; a view that reads itself is rejected. Mendix rejects `ANY`, `ALL`,
`BETWEEN` and `SELECT *`, and `Count` is a reserved word.

The 30 cases of `spec/fixtures/native_oql_subqueries` match between the official
Runtime (`script/oql_native_oracle`), the Ruby interpreter and the exported Ruby app
with MPR access prohibited. [Evidence](../evidence/oql-subqueries-2026-10-10.json).

## OQL parameters and the Marketplace OQL module

`OQL.ExecuteOQLStatement`, `OQL.CountRowsOQLStatement` and the `OQL.Add…Parameter`
actions of the Marketplace OQL module have adapters selected by the SHA-256 of each
action's source and of `oql/implementation/OQL.java`; MXRB does not distribute that
code. As in the module, parameters live per thread until a statement runs, which
clears them unless `preserveParameters` is set. The statement is a dataset name or
OQL with `$Name` text, integer, decimal, boolean, date or object (compared by ID)
parameters; `amount` and `offset` page after `ORDER BY`. Each column fills the
attribute of the same name or, for IDs, the owned association `Module.Column`;
columns without a target are errors. An empty parameter in `=` acts as `IS NULL`,
like the `NULL` literal; an unset parameter is an error. Enumeration attributes read
as their keys, also in filters. The audited releases are 4.1.2 and 2.10.0; the latter
accepts only OQL (no dataset names), also maps the reserved `….ID` and
`submetaobjectname` columns, looks associations up by their unqualified name only and
fails with `NullPointerException` instead of `RuntimeException`.

Joins accept multi-step association paths (`p/M.A_B/M.B/M.B_C/M.C AS c`) for `INNER`
and `LEFT`, and ordered comparisons accept dates. The datasets of a private real project,
including those with parameters, compile and run in Ruby. The 15 cases of
`spec/fixtures/native_oql_parameters` (module sources copied from
`MXRB_OQL_MODULE_SOURCE`) match between the official Runtime and the exported Ruby
app with MPR access prohibited. [Evidence](../evidence/oql-parameters-2026-10-10.json).

## Web Feedback capture and annotation

`JS_ToggleFeedbackScreenshotWidget` and `JS_ToggleFeedbackAnnotateWidget` have
adapters selected by the original source hash. Export copies the verified ESM
bundle from the project's own `SprintrFeedbackWidget.mpk`, together with its
license; MXRB does not distribute that code. The three recognized bundles keep
the button, captions, legacy action, target container and capture settings.
The project must also supply the matching theme.

The flow supports drawing, clearing, saving PNG and cancellation. Screenshot
cancellation returns `uploadCancelled`; annotation cancellation keeps the
original action's empty return. Concurrent operations are rejected and unmounting
the last widget releases pending work. Certification uses real DOM capture and
compares the annotated PNG pixels with MPR access prohibited in the Ruby server.
The operating system screen picker, capture permissions and mobile/offline
clients are outside this evidence.

The widget's embedded html2canvas rejects some modern CSS colors
(`color()`/`color-mix()`). Capture tests use the compatible SLA Task App theme;
they do not certify DOM capture across all themes. Unknown or modified bundles
are not registered automatically. See the
[capture evidence](../evidence/feedback-capture-2026-10-08.json).

## OQL view filters

Single persistent-entity projections accept `WHERE` with `=`, `!=`, `<`, `<=`,
`>`, `>=`, `AND`, `OR`, `NOT`, parentheses and `IS [NOT] NULL`. Numeric literals
retain decimal precision; string literals accept doubled quotes. Both
`FROM ... WHERE ... SELECT` and `SELECT ... FROM ... WHERE` are accepted; keywords
inside strings are never treated as clauses.

Native Mendix 11.12.1 comparisons establish the NULL rules: equality to literal
`NULL` acts as `IS NULL`; inequality to a non-null literal includes null rows.
Column-to-column comparisons retain the unknown result. Filters read durable
values, reflect commits/deletes and validate attributes and types before reading
even an empty source. OQL text is never executed as SQL. Ordered comparisons
require numbers, strings or dates; parameters are described with the OQL module.
Joins and aggregates use the relational grammar described above.

The matrix covers 30 filters and 125 browser steps with MPR access prohibited.
[Evidence](../evidence/oql-view-filters-2026-10-07.json).

## System module users

The Ruby runtime persists `System.User`, `System.UserRole`, `System.Language` and
`System.TimeZone`, with `System.UserRoles`, `System.User_Language`,
`System.User_TimeZone` and `System.grantableRoles`, as declared by the Mendix 11.12.1
System model. Entities such as `Administration.Account` inherit the attributes of
`System.User`, and retrieving `System.User` includes the specializations. At startup
every project user role gets its `System.UserRole` (`ModelGUID` = the role's GUID,
name and description). As in the portable Runtime, the administrator is not created at
startup; on deployment `MXRB_ADMIN_PASSWORD` creates or updates the active
`AdminUserName` (default `MxAdmin`) with that password and only the `AdminUserRole`,
like M2EE's `create_admin_user`. With the exported Sudoku project, the real Administration
microflows create an account (`SaveNewAccount`), refuse a change with a wrong old
password and change the password (`ChangeMyPassword`), and sign-in keeps working. `HashedString` attributes such as `Password` are stored as BCrypt hashes (the
Mendix default algorithm) and are never sent to the browser.

`System.VerifyPassword` ignores the case of the user name and does not consider
`Active`, `Blocked` or `WebServiceUser`; an empty or wrong password or an unknown user
gives `false`. In microflows, `length` of a list returns its number of items. The 13
results of `spec/fixtures/native_system_users` match between the official Runtime and
the exported Ruby app with MPR access prohibited. Sign-in (`/api/login`) accepts the users of `MXRB_USERS_JSON` and, for other names, the
persisted `System.User`s, as the Runtime does: the name ignores case; blocked, inactive,
web service users and users without roles are refused before the password; a wrong or
empty password counts `FailedLogins` and the third blocks the user (`Blocked`,
`BlockedSince`) for 5 minutes; success resets the failures and sets `LastLogin`. The
session holds the user's ID and roles; `$currentUser` and `[%CurrentUser%]` refer to it
(empty without sign-in). `NanoflowCommons.SignIn` returns 401 without asking the server
when the name or password is empty, otherwise the sign-in status (0 offline), and
reloads the app after success, like `mx.login`. Committing a user whose password changed applies the project password
policy (minimum length, digit, upper and lower case, a symbol from the Runtime's fixed
set; a space is not a symbol), with the validation error on `Password` and the Mendix
default texts; changing other attributes does not reapply it. The 11 cases of
`spec/fixtures/native_password_policy` match. The 21 steps of
`spec/fixtures/native_system_login`, run by `script/login_native_oracle` (`POST /xas/`),
match on the official Runtime and in the Ruby app. [Evidence](../evidence/system-users-2026-10-10.json), [login](../evidence/system-sign-in-2026-10-10.json).

## Feedback image upload

The Feedback module's `JS_UploadAndConvertToFileBlobURL`,
`JS_RevokeUploadedFileFromMemory` and `JS_Recalculate_MendixModal_Error_PopUp_Zindex`
have TypeScript adapters selected by the SHA-256 of their source. Upload opens a hidden
file input and returns the `blob:` URL or the module's texts (`uploadCancelled`,
`fileTypeNotAccepted`, `fileSizeNotAccepted`, `fileNotConverted`). As in the original,
each accepted type is a regular expression tested against the MIME type, and the limit
in MB is the first significant digit of the given value plus 0.1 (`25` allows 2.1 MB).
Revocation releases the URL or fails without one; the `z-index` fix applies 500 ms later
and the module's warning selector, missing its dot, still has no effect. A differential
test ran the original source (with big.js) and the adapter on 294 scenarios with no
difference. [Evidence](../evidence/feedback-file-actions-2026-10-10.json).

## Feedback browser metadata

The verified `JS_PopulateFeedbackMetadata` and `JS_isStrictMode` versions used by
the five corpus projects have Web adapters. Metadata includes the current
page, first user role, URL, browser and screen dimensions. Nested nanoflows retain
the calling context, and popups inherit workspace roles. Mutations to record
parameters are tracked even when the action return is ignored.

The strict-mode probe creates and discards a draft. This Web runtime exposes
creation and returns `false`, including asynchronous failures, matching the
original action. In the legacy variant, zero dimensions reproduce the native empty-string-to-integer
assignment failure: previous dimensions remain and an error is logged.

The original source hash selects three behaviors: screen dimensions rejecting
zero (Sudoku and RubyBridgeSandbox), screen dimensions accepting zero (SLA Task
App), and viewport dimensions using null for zero (MyFirstModule and LearnNow).
Six native builds and runtimes, 203 frontend tests and 18 browser steps without
MPR access passed. Screenshot capture/annotation and native or strict-mode clients
remain outside this certification.
[Evidence](../evidence/feedback-browser-metadata-2026-10-07.json).

## Reading and restoring Feedback objects

The verified `JS_GetFeedbackStorageObject` and `GetStorageItemObject` getters
reuse available objects and refresh stored JSON with their current values.
Missing objects are recreated with decimals, dates and booleans preserved and a
new guid written to storage. Entity type arguments reach TypeScript nanoflows.

Restoration does not commit the object. Persistent objects receive an owner-bound
draft capability for subsequent microflow calls and explicit save. Persisted
objects are looked up again on later reads; current local context values take
precedence over stale snapshots. Access errors, malformed storage and unknown
members propagate explicitly.

Two native builds and runtimes, 21 browser steps without MPR access, and three
cases from the unchanged SLA Task App getter nanoflow passed. Restored integers
must fit the frontend's exact numeric range. Cross-browser synchronization,
AsyncStorage and offline use are not certified.
[Evidence](../evidence/feedback-object-restore-2026-10-07.json).

## Parsing numeric UTC dates

`parseDateTimeUTC(text, pattern[, fallback])` runs in Ruby microflows and
TypeScript nanoflows without MPR access. It supports numeric year, month, day,
hour, minute, second and millisecond fields, quoted literals and adjacent fields.
In nanoflows, the pattern follows Nanoflow date and number functions; microflows
follow Microflow date parsing. Invalid input uses the optional date/empty fallback
or raises an error.

Twenty cases were checked in both execution paths in Mendix 11.12.1, using the
source and rebuilt project. Both reject invalid calendar/time components.
Microflows accept a parsed prefix and support numeric offsets; nanoflows reject
trailing text and the tested offset patterns. Time-only input uses 1970-01-01 in
microflows and today's UTC date in nanoflows. These observed differences are
preserved. Names, two-digit years and local `parseDateTime` apply to microflows
only.

The Ruby suite passed 2,345 examples with 100% line and branch coverage; the
frontend passed 190 tests and 81 browser steps without MPR access.
[Evidence](../evidence/parse-datetime-utc-2026-10-07.json).

## Writing Feedback objects to storage

`JS_SetFeedbackStorageObject` and `SetStorageItemObject` use Web adapters selected
by source hash. Model parameter names are preserved: `key`/`value` for the first
action and `Key`/`Value` for the second.

The JSON contains `guid`, numeric strings, epoch dates and module-qualified
references. False, null and empty strings are retained; related objects are
represented by identifiers. The action uses the current Ruby schema without
mutating the input object. Incomplete snapshots, members missing from the schema
and integers already outside the frontend's exact range fail explicitly.

Both writers matched Mendix in two builds and two runtimes. Twelve comparisons
with original JavaScript, two unchanged real nanoflows and 25 browser steps without
MPR access also passed. Object retrieval/recreation is covered in the section above;
AsyncStorage and offline synchronization remain unsupported.
[Evidence](../evidence/feedback-object-storage-2026-10-07.json).

## Refreshing page arguments

When a change updates the context object, named page arguments referring to that
same object receive its current state. This keeps data views, conditional classes
and action arguments synchronized after nanoflows and microflows. Other objects,
primitive values and empty arguments remain intact.

The regression reproduced Sudoku's notes mode: the value changed while the page
kept displaying its initial snapshot. The real application passed 32 steps without
MPR access; a 19-step fixture covers repeated toggles and a microflow update.
[Evidence](../evidence/live-page-parameters-2026-10-07.json).

## Legacy Feedback and frontend constants

`JS_GetSingleLocalStorageObjectItem`, used by Sudoku and RubyBridgeSandbox,
has an adapter selected by source SHA-256. It uses the model parameters
`LocalStorageKey` and `ObjectItemKey` and preserves the `""` fallback for missing
items, unlike the newer getter's `null` fallback.

Frontend expressions resolve `@Module.Constant` from current Ruby definitions
exposed to the client. Private and excluded constants are omitted from the schema;
integers, booleans and decimals retain their types. Application loading replaces
previous registrations; unavailable references fail explicitly.

The unchanged exported nanoflows from both real projects passed with missing,
empty and populated storage. The fixture uses a constant as its storage key and
checks the same behavior in Ruby and Mendix.
[Evidence](../evidence/legacy-feedback-2026-10-07.json).

## Generating queryable OQL views

Declaring `oql_view` preserves the entity persistability flag. New views use
the persistent default required by Mendix database retrieval; the OQL source
still prevents physical SQLite table creation. Previously, generation forced
`Persistable=false`, causing MxBuild to reject retrieve activities. Two builds
and two runtimes in the Windows VM passed after the fix, with identical source
and rebuilt results and unchanged hashes.
[Evidence](../evidence/oql-view-persistence-2026-10-07.json).

The Ruby runtime also retrieves simple projections of one persistent entity:
columns with optional aliases and `ID` projected as a reference association.
Views read durable values, reflect commits and deletions, and reject writes.
OQL text is validated and never executed directly as SQL. The filter subset above
is supported, together with the relational extension above. Chained views still
fail explicitly.
Eight outcomes matched Ruby and both Mendix runtimes; 41 browser steps passed
without MPR access. Model retrieval across eight real projects passed for all
98 entities, including `MyFirstModule.LocationsView`.
[Execution evidence](../evidence/oql-view-execution-2026-10-07.json).

## Nanoflow Commons storage

`GetStorageItemString`, `SetStorageItemString`, `RemoveStorageItem`,
`StorageItemExists` and `ClearLocalStorage` have Web adapters selected by the
original source SHA-256. Model parameters are `Key` and `Value`. They preserve
required key/value errors, missing versus empty stored strings, removal and
clearing. `ClearLocalStorage` clears the entire current origin, as the original does.

Validation: 60 original JavaScript comparisons, 176 frontend tests, 51 Chromium
steps without MPR access, and two builds/two runtimes in the Windows VM with
identical Ruby results and unchanged hashes. All 2,326 Ruby examples passed
with 100% line/branch coverage. Real Sudoku audit and identical rebuild passed.
[Evidence](../evidence/commons-storage-2026-10-07.json).
Scope is Web `localStorage`; React Native `AsyncStorage` is not implemented.

## Nanoflow Commons actions and lists

Export registers `Base64Encode`, `Base64Decode`, `GetGuid`, `GetPlatform` and
`FindObjectWithGUID` only when implementation hashes match verified sources.
Base64 uses `js-base64` 3.7.7, the native reference version. Registration keeps
the model parameter `EntityObject` and the Feedback adapters together. Exported
nanoflows also create lists and add, remove or clear objects while preserving
references to the same list.

Validation passed 22 comparisons with original JavaScript, 169 frontend tests
and 13 Chromium steps without MPR access. Two builds and runtimes in the Windows
VM confirmed identical original/round-trip results without modifying sources.
The scenario certifies Web; environment detection is not certification of a
React Native or Cordova application.
[Evidence](../evidence/nanoflow-commons-2026-10-07.json).

## CustomChart with Plotly

`CustomChart` loads Plotly 3.0.1 on demand and applies the model's JSON data,
layout and configuration. Static and attribute traces are concatenated; context
changes redraw the chart. Dimensions, height limits, legends, axes and the
mode bar are preserved. Clicking stores the first point's `bbox` in the event
attribute, dispatches the configured action and clears the attribute. Pending
actions are guarded and the graph is purged when its component unmounts.

Acceptance compares traces, title, scale, size and click behavior before/after
an update. The frontend passed 160 tests; Chromium passed ten steps without
MPR access. The full engine adds approximately 1.33 MB gzip when requested.
The internal playground/editor, its initialization effects on sample data and
certification of every trace type are outside this contract. Other chart widgets
retain their previous option scope.

The Windows VM passed both builds and runtimes, original and rebuilt, with
results identical to Ruby and unchanged input hashes.
[Evidence](../evidence/custom-plotly-2026-10-07.json).


## Browser storage actions

Three Feedback Module actions receive TypeScript adapters when their original
source hash matches: reading a value, reading `ShowEmail`, and writing `ImageB64`.
Registration preserves model parameter names, including case. Invalid JSON,
missing values and storage failures retain the verified implementation behavior.

All 33 comparisons with original JavaScript passed. Ruby Chromium acceptance
ran ten steps without MPR access, including persistence after navigation. The
Windows VM certified the original and rebuilt projects with identical results.
Customized sources, native AsyncStorage and offline synchronization remain
outside this contract. See the [evidence](../evidence/feedback-storage-2026-10-07.json).

## Java adapters selected by verified source

Export recognizes two Feedback Module implementations by the Java source's
SHA-256: `ValidateEmail` and `XSS_Sanitizer`. Only verified versions produce
explicit registrations in `config/adapters.rb`; absent or modified sources
still require a project adapter. Runtime execution uses Ruby without an MPR
or JVM. Registrations remain editable Ruby code.

Tests compare 32 inputs with the original Java, including Unicode, empty and
null values. The legacy `XSS_Sanitizer` preserves its regular-expression
behavior; it does not replace HTML escaping or an application's sanitization
policy. Other Java/JavaScript actions and external integrations still require
their own implementation and acceptance.

## Structured captions

Captions support translations, fallback text, attribute/expression parameters,
number/date formatting and references to page, snippet or widget objects. Ruby
declarations preserve this metadata across roundtrips. The frontend uses the
selected locale and retains transported Decimal precision beyond the exact
Number range. Updating a series preserves its context.

The chart-captions scenario compares names and values before/after a change in
the native runtime. Unknown date patterns are rejected explicitly. Advanced
Plotly visual options remain a separate workstream.

## Decimal precision

Ruby uses `BigDecimal` and the frontend uses `decimal.js`. Decimal literals,
arithmetic and comparisons avoid intermediate `Float`/`Number` conversions.
Division uses the installed 11.12.1 runtime's 38 significant digits. `round`
honors `HalfUp`/`HalfEven`; export retains the project's `DecimalScale`.
`floor`, `ceil`, `abs` and `parseDecimal` also use exact values. `parseDecimal`
accepts a pattern and a default (`parseDecimal(text, '#,##0.00', 0)`) and follows
Java's en_US `DecimalFormat`: the longest prefix wins, text after the number is
ignored, `%` and `‰` divide, and the default is returned when nothing parses.
`random()` is a Decimal.

The internal API transports Decimal as `{"__mxrb_decimal":"9007199254740993.12345678"}`.
TypeScript extensions should use `bridge/decimal` helpers. Fields, page parameters,
filters, sorting, drafts and nanoflows preserve this value. Chart coordinates
convert to floating point at the presentation boundary. Long values beyond
2^53 − 1 travel with the same tag and are edited as text without losing digits.

SQLite stores canonical decimal `TEXT`, applies project scale/rounding at commit
and rejects values outside the native range. Existing `REAL` columns migrate
without dropping rows; precision lost in older writes cannot be recovered.
External SQL must use decimal comparisons rather than SQLite's textual ordering.
API clients must adopt the decimal tag alongside the regenerated frontend.
Separators of other locales remain outside this contract. In XPath, `div`
between integers truncates and arithmetic over an empty member is `NULL`, which
never compares true.

[Decimal evidence](../evidence/decimal-runtime-2026-10-06.json) and
[patterns, random and XPath arithmetic](../evidence/decimal-edges-2026-10-14.json).

## Calendar expressions

Ruby and TypeScript evaluate date creation, additions/subtractions from milliseconds
to years, period trimming and millisecond epoch conversion. Calendar operations
support UTC variants. Ruby uses the security context's IANA time zone; the frontend
uses the browser zone or an explicit evaluator `timeZone`. Subsequent requests do
not inherit the previous user's zone. Month/year shifts clamp to the final valid
day; elapsed hours and smaller units differ from calendar days across DST.

Local tests cover New York, Lord Howe and Apia transitions. The native compatibility
matrix adds 16 UTC cases in both source and round-trip projects; local tests alone
do not establish native equivalence. Formatting is described under Microflow date
formatting; parsing localized text remains a separate contract.


[Calendar evidence](../evidence/calendar-expressions-2026-10-06.json).

Microflows also evaluate `millisecondsBetween` to `weeksBetween` (the distance
regardless of order: milliseconds as a whole number, larger units as a 38-digit
decimal), `calendarMonthsBetween`/`calendarYearsBetween` (complete months/years),
`beginOf`/`endOf` Day, Week, Month and Year, `formatDateUTC`/`formatTimeUTC`, `max`/`min`
over dates and the `[%BeginOf…%]`/`[%EndOf…%]` tokens. Weeks start on Sunday, also for
XPath `[%BeginOfCurrentWeek%]`. All 80 cases match the Mendix 11.12.1 Runtime.
[Calendar function evidence](../evidence/calendar-functions-2026-10-14.json).

## Stacking and point actions — October 6, 2026

Bar and column charts support `barmode: "stack"`, accumulating category bases
in series order, including negative and zero values. Axis bounds include bases
and totals. `staticOnClickAction` and `dynamicOnClickAction` use the page event
runtime with the point record, confirmation and execution locking. Points
support click, Enter and Space; the accessible table also exposes the action.

For aggregated series, selection uses the point index in the ordered source
items, matching the certified Mendix Charts package. This is not necessarily
the first record in the aggregated category. Point updates preserve the page
context and its fields. The `chart-interactions` scenario covers horizontal and
vertical stacks, aggregate clicks, negative values and a newly created series.

Horizontal bar aggregation remains unsupported: the Charts package groups by the numeric axis and can concatenate labels. The Ruby runtime reports this limitation explicitly. Horizontal certification uses unaggregated points, including repeated categories.

## Dynamic chart series — October 6, 2026

Line and column charts support dynamic series grouped by the configured
attribute, with source ordering and independent aggregation per group. Data
changes update existing points and add new groups. Typed Ruby properties accept
`caption("Region {1}", parameters: ["$currentObject/App.Point.Region"])`;
the frontend evaluates each parameter against the series record. Numeric and
string values with the same spelling remain separate groups.

Tests cover simple expression and attribute parameters. Translations, custom
formatting and references to other page variables are not certified by this
caption projection. Stacking, point actions and advanced Plotly options remain
outside this increment. The Windows workflow runs the new `chart-series`
scenario against both source and rebuilt models.

## October 5, 2026 update

The runtime catalog discovers new models, DTOs, pages, enumerations and services
from loaded Ruby files without hand-editing the manifest. Applications marked
`runtime_model: ruby` run without opening an MPR; legacy exports must be exported
again to adopt this contract. Deleting or renaming legacy catalog entries still
requires explicit reconciliation.

UI policy now combines module roles and visibility/editability expressions with
inherited Data View restrictions. Unknown roles cannot grant access. Server
permissions remain authoritative. XPath includes string/date functions, period
keywords and session time zones, with calendar month/year boundaries and DST
tests. This does not establish universal database or native-function parity.

Persistent and transient callbacks reach subtypes. Inherited validation rules
now enforce required values, uniqueness across subtype tables, equality,
inclusive ranges and UTF-16 length at commits with events. Rejected transactions
roll back and HTTP returns structured 422 feedback. Regular expressions match as
Java's `Pattern` does (`Runtime::JavaRegex`): the syntax is rewritten where Java
and Ruby read the same text differently (`.`, `^`, `$`, `\h`, `\v`, `\Q...\E`,
`\x{...}` and the ASCII POSIX classes), and a construct with no faithful
equivalent fails instead of matching otherwise; a registered `regular_expression`
adapter still decides instead. Unsupported rules fail explicitly.
A 21-case matrix matched native Runtime: see the
[parity evidence](../evidence/validation-parity-2026-10-05.json). Equality uses
`Value` in native storage. Date-only bounds were certified; Runtime 11.12.1
rejected a bound with time that MxBuild accepted, so that variant is not certified.

Edited VetClinic Ruby sources passed service creation, a new model column,
page projection, persistence after reopening, rollback and deletion with MPR
access forbidden ([evidence](../evidence/vetclinic-ruby-2026-10-05.json)). Native
lifecycle callbacks now share the API transaction.

[Windows certification](windows-studio-pro.md) passed six local native builds
and official Runtime CRUD. VetClinic passed themed rendering and native client
API CRUD. The [report](../evidence/native-2026-10-05.json) distinguishes this from
complete form, theme, external-widget, custom Java/JS and mobile-layout parity.
The weekly workflow adds native builds and headless runtime acceptance.

## Primary direction: Mendix → Ruby + React/TypeScript

The conversion target is an editable Ruby backend and React/TypeScript web
application without the Mendix runtime. Rebuilding an MPR is a separate contract.
`runtime_only` does not mean uneditable: custom Ruby and React code can be fully
editable without a Studio Pro projection. `portability --require-native` audits
Ruby → Mendix, not completion of Mendix → Ruby.

Legacy exports may still read an internal MPR copy. New exports with
`runtime_model: ruby` build their runtime model from Ruby definitions. Untranslated
variants, custom actions without adapters, and unsupported widgets remain gaps.

Input editability, expression conditions, read-only style, placeholder, password,
maximum length, ARIA label/required state, tab order, and autocomplete are now
exported as page Ruby options. Editing `app/pages/**/*.rb` changes the Ruby
backend's page projection without rebuilding an MPR. Supported options are applied
by React. Nested Data Views cannot unlock a read-only ancestor; unknown conditions
stay locked. Module roles are evaluated together with supported expressions;
other native variants require their own contracts. Backend authorization remains separate.

Attribute-value conditions (Boolean or enumeration) are exported as
`input_condition(attribute:, conditions: [["true", true], ...], source:)` and as
`editable_when`/`visible_when` with the same pairs, without model identifiers. As
MxBuild 11.12.1 compiles them, the UI evaluates "the attribute equals one of the
marked values", with `(empty)` for no value, reading the object of the Data View
named by `source:`. Unknown sources stay locked. A Ruby export of a copy of a
private real project now passes the public-source audit and the identical round trip.

Data grid 2 exports through the typed `data_grid` call, with the datasource
`xpath:`, `sort: [sort_by(...)]`, `on_click_trigger: "double"` and a `header`
block holding the header widgets (`filtersPlaceholder`). Each `column` accepts
`association_path: [[association, entity], ...]`, `dynamic_text:` with
`parameters:`, `hidable:`, `width: "auto_fit"|"manual"`, `size:`, `alignment:`
and a block with the custom content, rendered with the row as its context.
Filters use `grid_filter(:text, operator: :contains)`; `grid_filter(:drop_down)`
lists the values of boolean or enumeration attributes and is absent over
associations. `filter_attributes: [...]` is the grid's filter list (`filterList`): a
Text filter in the header searches the String attributes of that list, and a row
shows when any of them matches the chosen operator (`defaultFilter`, a selector when
`adjustable`) after the `delay`; `valueAttribute` and `onChange` run for each new
value. A microflow, nanoflow or association source becomes `source:`
(`microflow_source(...)`, `nanoflow_source(...)` or `association(...)`, as for a Data View)
on Data grid 2, Gallery and pluggable widgets' `data_source(source: ...)`; the browser
loads the list once, with its parameter mappings, then filters, sorts and pages it
locally. The UI writes `grid-template-columns` as the native widget does:
`autoFill` shares the space by `size`, `autoFit` follows the content and `manual`
is in pixels. The runtime fills `System.grantableRoles` from the manageable roles
of the project security, so the XPath of the Administration module's
Account_Overview lists the accounts whose roles the current user may grant.

The client schema includes the System module's entities and associations
(without the password), and a `reference_selector` over a reference set such as
`System.UserRoles` becomes a multiple selection of the target objects. A
microflow button without parameter mappings passes its Data View's object to the
one unmapped parameter of a compatible entity, as Mendix does, so the Save
button of the Administration module's New Account popup creates the account. An
association Data View keeps its widgets and their drafts mounted while it
reloads the same object.

On a page with Save/Cancel, a microflow call carries the edited objects
(uncommitted), as the Mendix client does; drafts reached again through an
association keep their token, and the change applies to the same instance the
microflow commits. After a microflow in a popup, the page beneath reloads. A page
action without mapped arguments receives the object the event acts on, such as a
grid row. Labels import their caption and attribute-value visibility
(`text ..., visibility: input_condition(...)`), and buttons import their icon
collection image (`button ..., icon: "Atlas_Core.Atlas_Filled.pencil"`); an empty
caption stays empty.
Texts rendered as H1–H6 or paragraph (`text ..., render_mode: :h2`) and Link
buttons (`button ..., render_type: :link`) render as in the Mendix client; the Tab
Control uses the Atlas tab markup, and Data grid 2 shows booleans as Yes/No.
`input_condition` accepts `roles:` and `ignore_security:` when the condition also
restricts module roles; Data grid 2 in snippets uses the same typed call as in
pages; and excluded nanoflows that refer to removed model elements (Studio Pro
does not check excluded documents) get an empty body instead of stopping the
export. Copies of private real projects and Sudoku pass the
public-source audit and the identical round trip.
Data grid 2 filters offer the widget's operator selector (Contains, Starts with,
Greater than, Between, Empty...), and drop-down filters read Select/Yes/No.
The runtime creates a `System.Language` per project language with the Mendix
description (`en_US` is "English, United States"), and the Language selector
widget lists them and switches the page language.
Layout grids render with the Atlas classes (`mx-layoutgrid`, `row`,
`col-lg-*`/`col-md-*`/`col-*`, `align-self-*`), so the project theme lays them
out; a zero-specificity fallback grid covers themes without Atlas.
Widgets and layout grid rows and columns declare their design properties in
Ruby, as `design: design_values(Size: "Large", Spacing:
design_sides("margin-left": "S"))`. A toggle is `true`, an option is its name,
and spacing lists sides and options. Data views keep their typed
`design_properties`. The application resolves the current declarations with the
exported theme's `design-properties.json` files whenever it serves a document
(`btn-lg`, `spacing-inner-top`, `flex-row`...). Editing, removing or moving a
declaration changes the served classes. `.mxrb/design_classes.json` keeps only
the classes of typed native fragments that have no declaration. The sidebar toggle shows its collection icon, Data grid 2 date
filters have the calendar button, and an image viewer without contents shows the
default image.
For a signed-in user, the Language selector stores the chosen language in
`System.User_Language` (`POST /api/session/language`) and reads it back from
`/api/session`, as the Mendix client does.
Reference selectors reload their options only when server data changes, not for
each edit kept in the browser, and Data grid 2 columns over the same attribute
(such as an action column) keep their own identity.
Layout grid rows and columns, which have no names, carry their declaration with
them, so reordering them in Ruby keeps `cards` and `flex-row` on the right
elements.
As MxBuild does in `dist/widgets.css`, the export gathers the own CSS of the
`.mpk` packages of the pluggable widgets the project uses, with the assets it
refers to, into `frontend/src/generated/platform/widgets/widgets.css`, loaded
before the theme (the Language selector arrow and the date filter styles come
from there). Data grid 2 shows the arrow of the active sort and its date filter
follows the native markup.
Dynamic classes are evaluated as expressions (`'sd-pb-' + toString(...)` becomes
`sd-pb-12`), and an AutoNumber starts at its default value, as in Mendix.
When a page opens, the focus moves to its first focusable element as the page's
Autofocus allows (Always; DesktopOnly, except on touch devices; Never), unless
the user has already focused something. A layout's design property classes go to
the layout widgets embedded in the page, and the page's to its own, even when
widget names repeat.
Data views follow the model's label width: with a `label_width` above 0 their
fields are horizontal `form-group`s (`control-label col-sm-N` and
`col-sm-(12-N)`); with 0 the label sits above (`no-columns`). The data view uses
the native markup (`mx-dataview`, `form-horizontal`/`form-vertical`,
`mx-dataview-content`, `mx-dataview-controls`), check boxes are
`form-group mx-checkbox`, and reference set selectors are the multiple-selection
Combo box. Popups focus their first field once data has loaded, and empty drop
downs show a blank option.

Focus/change/leave actions preserve input focus and wait for writes where needed.
Server objects are no longer implicitly transient; failed writes, including 404,
are reported. Named grid selection feeds `listen_to` views. Multi-step association
sources traverse each link and stop at empty links without unscoped queries.

`spec/fixtures/ruby_frontend_editability/project.rb` and
`spec/fixtures/frontend_browser/ruby_editability_flow.json` test conditional
editing, selection, and persistence after reload in Ruby/React. Component tests
cover focus, rejected writes, expression semantics, and association traversal.
This verifies that slice, not the entire frontend or independence from every baseline.

Radio groups support boolean/enumeration choices, captions, horizontal/vertical
layout, keyboard selection, persistence and group focus/leave events. Inherited
read-only policies remain enforced. Unknown values are reported without mutation.
Both bare and qualified enum values are recognized; writes preserve their incoming
representation, and enum-literal conditions recognize both without conflating
different qualified types. Exported enumeration values/captions are read from Ruby
definitions, with a manifest fallback for unloaded legacy definitions. Reload the
application after editing enumeration source. Applications using `runtime_model: ruby`
discover loaded declarations and reconcile removals and renames; legacy entries
need a fresh export. The manifest remains private reconstruction metadata rather
than a manually maintained runtime catalog.

Page-title widgets use the loaded Ruby page title. Tabs show one panel, support
arrow/Home/End navigation and retain mounted drafts in previously opened panels;
unopened panels load on demand. The `ruby_frontend_core_widgets` fixture and
`frontend_browser/ruby_core_widgets_flow.json` scenario test these behaviors,
enum-based editability and persistence. Unprojected native tab variants remain open.

MXRB reports every Ruby application artifact as `native` (materialized as an
editable MPR document), `preserved_native` (kept losslessly in the Mendix
sidecar), or `runtime_only` (requires the MXRB runtime).

```bash
bundle exec mxrb portability .
bundle exec mxrb portability . --json
bundle exec mxrb portability . --require-native
```

The last command fails when runtime-only code remains. Ruby entities and their
attribute constraints materialize in the domain model. Supported microflow and
nanoflow graphs are exported with editable `native` blocks. Pages intended for
Studio Pro must use `Page.native`; an application-owned React route remains
React code and is reported honestly. The report also lists the pluggable widgets
the generated frontend renders only approximately (`[WIDGET APPROXIMATE]`, with
what is missing) or not at all (`[WIDGET UNSUPPORTED]`), with the pages, snippets
and layouts that use them. A web widget the bridge does not render itself runs
its own build instead when the project's `widgets/*.mpk` ships one (`<Name>.mjs`):
the export copies it under `frontend/src/generated/bridge/vendor/widgets` and a
generic host gives it the pluggable widget API (`EditableValue`, `ListValue` with
filtering, sorting and paging, `ActionValue`, `DynamicValue`, linked attributes,
expressions and widget regions, `Big` numbers, `mendix/filters/builders`); such a
widget leaves the report. A Dojo widget (`mxui/widget/_WidgetBase`) of the
project's packages runs the same way through a legacy host: a small AMD loader
gives it its own scripts and templates, Dojo, dijit and mxui shims, a `window.mx`
answered by the runtime (`mx.data.get`/`action`/`subscribe`, `mx.ui.action`,
`mx.session`, `mx.parser`) and `MxObject` over the page's records, so reference
sets it changes are saved like any other edit. Entity paths and constraints of
these widgets are projected as the client passes them (`Module.Assoc/Module.Entity`
and the XPath) and written back unchanged. The project's own JavaScript actions that exported
nanoflows call run from their `javascriptsource` too, unless a verified adapter
covers them: arguments arrive as the client passes them (`MxObject`, `Big`,
`Date`), `mx-global` installs the same `window.mx`, whose refresh, progress,
confirmation, message and sign-out calls reach the running application, and
changes to objects return to the nanoflow. Actions that import packages missing
from their own `node_modules` stay unavailable; actions written for React Native
need a verified adapter or fail the export. Otherwise, at runtime an unsupported widget shows a
visible placeholder (`role="alert"`, `data-mxrb-unsupported`) instead of rendering
empty.
Microflow and nanoflow properties are projected as qualified names and
translatable strings as `translatable_text([["en_US", "…"], …])`, keeping every
language and the stored translation ids when written back; this lets HTML snippets
(HTML, or JavaScript run with `this` as the element and `contextObj`), microflow
timers, CSV tables and iframe components run in the Ruby application.

Build React/TypeScript that must run inside Mendix as an official pluggable
widget:

```bash
bundle exec mxrb widgets new OrderSummary widgets-src
bundle exec mxrb widgets build widgets-src/OrderSummary --project "$PROJECT_ROOT"
bundle exec mxrb widgets sync project.rb build/App.mpr
```

The browser scaffold uses an HttpOnly, SameSite session cookie and CSRF tokens,
not a bearer token in `localStorage`. Set `MXRB_SECURE_COOKIES=true` under HTTPS.

For LazyVim, install dependencies and open the project with `nvim .`. Useful
bindings include `gd`, `gr`, `K`, `<leader>ca`, `<leader>cr`, `<leader>cf`, and
`<leader>xx`.

Official references:

- <https://docs.mendix.com/apidocs-mxsdk/apidocs/pluggable-widgets/>
- <https://www.npmjs.com/package/@mendix/generator-widget>

### Reversible editing of exported pages

Compilation synchronizes attribute bindings, DataView sources, actions and arguments, page parameters and variables, roles, and popup properties. Adding and moving widgets uses recognized native slots. To preserve identity when renaming, call `App::HomePage.rename_widget("Old", to: "New")` after configuration. Changing the type of a widget while keeping its name replaces the widget in place and keeps the widgets stored beneath it; the change is refused when another element references the widget. Layouts and snippets can be created or removed; outstanding references prevent removal. Update callers together with parameter names.

Secondary translations are explicit in `title_translations`, `caption_translations`, `placeholder_translations`, and `aria_label_translations`; the primary text remains in its original field. Marketplace properties use the embedded schema while preserving the rest of the widget. These are editing contracts, not universal certification: the [editability plan and evidence](../planning/ruby-editability.pt-BR.md) describe limitations and native validation.

The declaration `App::HomePage.navigation(caption: "Home", home: true)` also works on pages exported with `configure`: it updates the menu item and, when requested, the home page while preserving existing widgets. A second conversion retains these changes.

New layouts and snippets follow each version's storage contract, including singular `Widget` before Mendix 7.17. Scalar Marketplace properties use their native value field; local actions receive their module name and nested objects retain unedited fields. Public business and Charts fixtures verify actual edits, persistence, an HTTP call and a second conversion in the Ruby and Mendix runtimes. Results and limits are recorded in the [local certification](../evidence/ruby-editability-local-2026-11-28.json).
