# Method-oriented microflows and nanoflows

[Português](../pt-BR/method-oriented-flows.md)

New flow exports expose the sequence in `main_line`, put activities in named Ruby
methods, and move parameters, result type, permissions and other declarations to
`flow_contract`. Useful Studio Pro activity captions become method names; generic
captions use the operation and its target. Names are sanitized, reserved names are
protected and collisions receive deterministic suffixes.

```ruby
def main_line
  load_order
  decide '$Approved', if_true: :approve_order, if_false: :reject_order
  commit_order
  return_value '$Order'
end
```

The call after `decide` is the common continuation after the merge. A branch with
one activity references that activity directly instead of adding a wrapper. Empty
branches and short exits can use lambdas:

```ruby
decide '$Skip', if_true: -> { return_value '-1' }, if_false: -> {}
loop_over :Orders, as: :Order, &step(:process_order)
call_microflow 'Sales.Summarize', as: :Summary, pass: { 'Sales.Summarize.Total' => '$Total' }
rescue_all rollback: true, &step(:handle_failure)
return_value '$Summary'
```

`step(:name)`, `step(method(:name))` and `step { ... }` bind a method or small block
to the correct typed branch/loop builder. `decide` also accepts Proc values.
For multiple case values use `cases: [['ready', :process], ['new', :prepare]]`.
The explicit `branches:` mapping remains accepted for manual authoring; exports
use `if_true:`/`if_false:` and `cases:` to avoid structure hashes in public source.
Loop control restrictions remain in effect across methods. Rule decisions retain
ordered argument mappings; inheritance decisions retain their types/default arm.

`continue_on_error` after an activity is Studio Pro's "Continue" error handling:
an error of that activity is ignored and the flow goes on with the next step.

`disabled` after an activity is Studio Pro's "Disable": the activity stays in the
flow and is skipped when the flow runs, in Mendix and in the Ruby runtime.

Adding or deleting `disabled`, `continue_on_error` or `error:` applies to an
activity of the original project too. Ruby exported by an older version does not
write all of them, so there a missing option keeps what the original stores.

A path may also come back to an activity it already passed, as a retry from an
error path does. The export writes that loop with the same `as_node` and
`continue_at` pair described below.

A parameter may be optional and have a default value and documentation:

```ruby
parameter :FromView, type: :boolean, required: false, default_value: 'false',
                     documentation: 'Opened to read'
```

An option left out keeps what the original project stores.

Adding a parameter, changing its type and deleting its line all apply, even when
the activities of the flow stay the same. So does changing `return_type`; deleting
its line makes the flow return nothing. A definition written without export
metadata only adds and changes parameters: one it does not mention is kept.

`import_xml` and `call_rest` with a result mapping bind one object. `result_list: true`
binds the list of every object the mapping reads.

A `list_range` list operation takes `limit:` and `offset:` expressions. An
aggregate takes `expression:` to compute a value per object instead of reading
`attribute:`; a `reduce` also takes `initial:` and the type it `returns:`:

```ruby
list_operation :list_range, :Orders, limit: "10", offset: "$Skip", as: :Page
aggregate :Orders, function: :all, as: :AllPaid, expression: "$currentObject/Paid"
aggregate :Orders, function: :reduce, as: :Numbers, initial: "''", returns: :string,
                   expression: "$currentResult + $currentObject/Number"
```

When two paths that are not the branches of one decision reach the same activity,
for example an error path and a branch, the activity is written once. The path that
declares it labels it with `as_node`, and every other path ends with `continue_at`:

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

The generated model has one activity behind a merge, as Studio Pro draws it.
Writing the activity once per path would declare its variable twice, which Mendix
refuses. `continue_at` needs a label declared in the same flow and a preceding
step or branch on its own path.

An `annotation_flow` cannot name a merge, because Ruby declares none. The export
links such a note to the step after the merge. The original link stays as long as
the activities of the flow are not edited.

Editing a flow keeps its diagram. Every step that is still there keeps its identity,
position, size, caption and colour, also when steps are added, removed or changed
around it. A new step goes next to the one it follows, and what comes after it moves
to make room; a step that changed place keeps its caption. A merge that only bent a
line may go, because Ruby declares no merges.

Services register their completed methods with `flow :microflow, main: :main_line`
(also `:nanoflow` and `:rule`). The Mendix export uses
`microflow :Name, plan: Class.new(Mxrb::Dsl::FlowProgram) { ... }`, keeping each
file's definitions isolated. `nanoflow` and `rule` also accept `plan:`.

These methods compose the authoritative typed model at Ruby project load time;
`Service#call` executes the resulting graph through MXRB's Ruby runtime. Strings
such as `'$Approved'` are Mendix expressions. Ruby `if '$Approved'` would always
be true and is deliberately not generated. Use `return_value` or `end_flow` for
flow exits; Ruby `return` only returns from a definition method.

Existing block declarations and `native` remain accepted. Supplying both a method
plan and a definition block is rejected. IDs, references and layout keep their
existing metadata sidecars. Round-trip tests compare exact native documents
before edits, then verify changed execution and unit identities after edits.
This source layout does not add support for previously unsupported graph shapes;
their diagnostics and previous limitations remain explicit.

Embedded application Ruby is preserved. Export an existing model to a new
directory to obtain the new style without overwriting an existing Ruby project.
See `spec/method_flow_source_spec.rb` and
`spec/runtime/microflow_oracles_spec.rb` for semantic execution evidence, including
merges, early exits, loops, calls, rollback, inheritance and callback isolation.
