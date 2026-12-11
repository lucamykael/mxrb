# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Native page structure editing' do # rubocop:disable Metrics/BlockLength
  def element(name, type = 'DivContainer', **fields)
    { '$Type' => "Forms$#{type}", '$ID' => SecureRandom.uuid, 'Name' => name }.merge(fields.transform_keys(&:to_s))
  end

  def page(**fields) = { '$Type' => 'Forms$Page', 'Widgets' => [2] }.merge(fields.transform_keys(&:to_s))
  def entry(name) = { 'type' => 'text', 'name' => name, 'options' => { 'caption' => name } }

  def apply(raw, *changes, **options)
    Mxrb::RubyApp::PageEdits::Document.new('App.Home', raw, **options).apply(changes)
  end

  def unsupported = raise_error(Mxrb::RubyApp::PageEdits::UnsupportedEdit)

  it 'adds children to an empty root and an empty container' do
    raw = page
    apply(raw, [:children, nil, [], [], [entry('First')]])
    expect(raw['Widgets'].last).to include('Name' => 'First', '$Type' => 'Forms$DynamicText')
    box = element('Box', Widgets: [3])
    raw = page(Widgets: [2, box])
    apply(raw, [:children, { name: 'Box' }, ['children'], [], [entry('Inner')]])
    expect(box['Widgets'].first).to eq(3)
    expect(box['Widgets'].last['Name']).to eq('Inner')
  end

  it 'uses the native singular child slot and can remove its last widget' do
    box = element('Box', Widget: nil)
    raw = page(Widgets: [2, box])
    apply(raw, [:children, { name: 'Box' }, ['children'], [], [entry('Inner')]])
    expect(box['Widget']['Name']).to eq('Inner')
    apply(raw, [:remove, 'Inner'])
    expect(box['Widget']).to be_nil
  end

  it 'adds the first widget to the content of an empty layout' do
    raw = { '$Type' => 'Forms$Layout', 'Content' => { 'Widgets' => [2] } }
    apply(raw, [:children, { name: 'LayoutAppearance' }, ['children'], [], [entry('First')]])
    expect(raw.fetch('Content').fetch('Widgets').last['Name']).to eq('First')
    expect(raw).not_to have_key('Widgets')
  end

  it 'edits only the primary caption and rejects a stale primary even when another language matches' do
    items = [3, { 'LanguageCode' => 'en_US', 'Text' => 'Same' }, { 'LanguageCode' => 'pt_BR', 'Text' => 'Same' }]
    text = { '$Type' => 'Texts$Text', 'Items' => items }
    raw = page(Title: text)
    apply(raw, [:title, 'Same', 'Changed'])
    expect(text['Items'].grep(Hash).map { _1['Text'] }).to eq(%w[Changed Same])
    expect { apply(raw, [:title, 'Same', 'Unexpected']) }.to unsupported
  end

  it 'inserts into an empty layout argument and an empty grid column' do
    argument = { 'Parameter' => 'App.Shell.Main', 'Widgets' => [2] }
    raw = page(FormCall: { 'Layout' => 'App.Shell', 'Arguments' => [2, argument] })
    apply(raw, [:children, { name: 'App.Shell', type: 'layout' }, %w[regions Main], [], [entry('InLayout')]])
    expect(argument['Widgets'].last['Name']).to eq('InLayout')
    column = { 'Widget' => nil }
    grid = element('Grid', 'LayoutGrid', Rows: [2, { 'Columns' => [2, column] }])
    raw = page(Widgets: [2, grid])
    apply(raw, [:children, { name: 'Grid' }, ['options', 'rows', 0, 'columns', 0, 'widgets'], [], [entry('InGrid')]])
    expect(column['Widget']['Name']).to eq('InGrid')
  end

  it 'retains a stored child when changing its siblings and rejects ambiguous names or unknown slots' do
    child = element('Existing', 'DynamicText')
    raw = page(Widgets: [2, child])
    apply(raw, [:children, nil, [], ['Existing'], [entry('New'), entry('Existing')]])
    expect(raw['Widgets'].last).to equal(child)
    duplicate = page(Widgets: [2, element('Same'), element('Same')])
    expect { apply(duplicate, [:children, nil, [], [], [entry('Same')]]) }.to unsupported
    expect { apply(page, [:children, nil, ['unknown'], [], [entry('New')]]) }.to unsupported
    expect do
      apply(page(FormCall: { 'Arguments' => [2] }),
            [:children, { type: 'layout' }, %w[regions Missing], [], []])
    end.to unsupported
    expect { apply(page, [:children, nil, ['rows'], [], []]) }.to unsupported
  end

  it 'renames native widget references while leaving unrelated text unchanged' do
    widget = element('Old', Widget: 'Old')
    raw = page(Widgets: [2, widget], PopupCloseAction: 'Old', Caption: 'Old', Other: { 'Widget' => 'App.Home.Old' })
    apply(raw, [:rename, 'Old', 'New'])
    expect(widget['Name']).to eq('New')
    expect(raw).to include('PopupCloseAction' => 'New', 'Caption' => 'Old')
    expect(raw['Other']['Widget']).to eq('App.Home.New')
    expect { apply(page(Widgets: [2, element('Old'), element('New')]), [:rename, 'Old', 'New']) }.to unsupported
  end

  it 'changes layout calls and verifies popup mode against their destination' do
    raw = page(FormCall: { 'Form' => 'App.Old',
                           'Arguments' => [2, { 'Parameter' => 'App.Old.Main' }, { 'Parameter' => 'Main' }] })
    layout = { '$Type' => 'Forms$Layout', 'Content' => { 'LayoutType' => 'Popup' } }
    apply(raw, [:layout, 'App.Old', 'App.New'], [:popup_mode, 'modal', 'popup'], layouts: { 'App.New' => layout })
    expect(raw.dig('FormCall', 'Form')).to eq('App.New')
    expect(raw.dig('FormCall', 'Arguments')[1]['Parameter']).to eq('App.New.Main')
    expect { apply(raw, [:popup_mode, 'popup', 'modal'], layouts: { 'App.New' => layout }) }.to unsupported
    expect { apply(raw, [:layout, 'App.New', 'App.Missing']) }.to unsupported
  end

  it 'updates roles and rejects stale roles, malformed bindings and invalid root sources' do
    raw = page(AllowedRoles: [1, 'App.User'], Excluded: false)
    apply(raw, [:roles, ['App.User'], ['App.Admin']], [:excluded, false, true])
    expect(raw).to include('AllowedRoles' => [1, 'App.Admin'], 'Excluded' => true)
    expect { apply(raw, [:roles, ['App.User'], []]) }.to unsupported
    expect { apply(page, [:roles, [], []]) }.to unsupported
    expect { apply(page(Widgets: [2, element('Input')]), [:binding, 'Input', 'attribute', 'old', nil]) }.to unsupported
    expect { apply(page, [:root_source, nil, {}]) }.to unsupported
  end

  it 'guards public renames and updates semantic references' do
    klass = Class.new(Mxrb::RubyApp::Page)
    klass.configure(title: 'Example', widgets: [entry('Old')], presentation: { 'popup' => { 'close_action' => 'Old' } })
    klass.rename_widget('Old', to: 'New')
    expect(klass.widgets.first['name']).to eq('New')
    expect(klass.presentation_contract['popup']['close_action']).to eq('New')
    expect { klass.rename_widget('Old', to: 'Another') }.to raise_error(ArgumentError, /already/)
    expect { klass.rename_widget('New', to: 'not valid') }.to raise_error(ArgumentError)
    expect { klass.rename_widget('Missing', to: 'New') }.to raise_error(ArgumentError)
  end
  it 'edits the root DataView source and refuses a stale source' do
    entity = { '$Type' => 'DomainModels$EntityRef', 'Entity' => 'App.Item' }
    view = element('Details', 'DataView', DataSource: {
                     '$Type' => 'Forms$DataViewSource', 'EntityRef' => entity,
                     'ForceFullObjects' => false
                   })
    raw = page(Widgets: [2, view])
    before = { 'kind' => 'context', 'entity' => 'App.Item' }
    after = before.merge('force_full_objects' => true)
    apply(raw, [:root_source, before, after])
    expect(view['DataSource']['ForceFullObjects']).to be(true)
    expect { apply(raw, [:root_source, before, after]) }.to unsupported
    snapshot = { data_source: before, widgets: [], title: '', appearance_class: '', appearance_style: '',
                 allowed_module_roles: [], presentation: {} }
    changes = Mxrb::RubyApp::PageEdits::Comparison.new('App.Home', snapshot, snapshot.merge(data_source: after)).changes
    expect(changes).to include([:root_source, before, after])
    expect do
      Mxrb::RubyApp::PageEdits::Comparison.new('App.Home', snapshot,
                                               snapshot.merge(presentation: { 'future' => 1 })).changes
    end.to unsupported
  end

  it 'handles legacy layout slots and reports impossible nested insertions or missing order targets' do
    argument = { 'Parameter' => 'App.Shell.Main', 'Widget' => nil }
    raw = page(FormCall: { 'Layout' => 'App.Shell', 'Arguments' => [2, argument] })
    apply(raw, [:children, { name: 'App.Shell', type: 'layout' }, %w[regions Main], [], [entry('Inserted')]])
    expect(argument['Widget']['Name']).to eq('Inserted')
    grid = element('Grid', 'LayoutGrid', Rows: [{ 'Columns' => [{ 'Widgets' => [2] }] }])
    raw = page(Widgets: [2, grid])
    apply(raw, [:children, { name: 'Grid' }, ['options', 'rows', 0, 'columns', 0, 'widgets'], [], [entry('Cell')]])
    expect(grid['Rows'].first['Columns'].first['Widgets'].last['Name']).to eq('Cell')
    empty = page(Widgets: [2, element('Empty')])
    expect { apply(empty, [:children, { name: 'Empty' }, [], [], []]) }.to unsupported
    expect { apply(page, [:order, ['Missing']]) }.to unsupported
  end

  it 'rejects malformed localized edits instead of dropping them' do
    raw = page(Widgets: [2, element('Text', 'DynamicText')])
    expect { apply(raw, [:translations_property, 'Text', 'caption_translations', {}, { 'pt_BR' => 'Title' }]) }
      .to unsupported
  end
  it 'changes a layout binding using its public declaration and legacy native reference field' do
    snapshot = { data_source: nil, title: '', appearance_class: '', appearance_style: '',
                 allowed_module_roles: [], presentation: {},
                 widgets: [{ 'type' => 'layout', 'name' => 'Shell', 'options' => { 'layout' => 'App.Old' } }] }
    after = Marshal.load(Marshal.dump(snapshot))
    after[:widgets].first['options']['layout'] = 'App.New'
    changes = Mxrb::RubyApp::PageEdits::Comparison.new('App.Home', snapshot, after).changes
    expect(changes).to include([:layout, 'App.Old', 'App.New'])
    registered = Mxrb::RubyApp::Registry.snapshot
    begin
      Mxrb::RubyApp::Presentation.layout('App.New') { placeholder 'Main', parameter: 'Main' }
      raw = page(FormCall: { 'Layout' => 'App.Old', 'Arguments' => [2] })
      apply(raw, *changes)
      expect(raw.dig('FormCall', 'Layout')).to eq('App.New')
    ensure
      Mxrb::RubyApp::Registry.restore!(registered)
    end
  end
  it 'moves an existing widget into a new parent without losing identity, opaque fields or simultaneous text edits' do
    content = { '$Type' => 'Texts$Text', 'Items' => [3, { 'LanguageCode' => 'en_US', 'Text' => 'Old' }] }
    child = element('Moved', 'DynamicText', Content: { '$Type' => 'Forms$ClientTemplate', 'Template' => content },
                                            Opaque: 'keep')
    raw = page(Name: 'Moved', Widgets: [2, child])
    before = { data_source: nil, title: '', appearance_class: '', appearance_style: '',
               allowed_module_roles: [], presentation: {},
               widgets: [{ 'type' => 'text', 'name' => 'Moved', 'options' => { 'caption' => 'Old' } }] }
    after = before.merge(widgets: [{ 'type' => 'container', 'name' => 'Wrapper', 'children' => [
                           { 'type' => 'text', 'name' => 'Moved', 'options' => { 'caption' => 'New' } }
                         ] }])
    changes = Mxrb::RubyApp::PageEdits::Comparison.new('App.Home', before, after).changes
    apply(raw, *changes)
    moved = raw['Widgets'].last['Widgets'].grep(Hash).first
    expect(moved).to equal(child)
    expect(moved['Opaque']).to eq('keep')
    expect(content['Items'].last['Text']).to eq('New')
    expect(raw['Name']).to eq('Moved')
  end

  it 'replaces a widget of another type in place and keeps the widgets stored beneath it' do
    kept = element('Kept', 'DynamicText', Opaque: 'native')
    old = element('Box', 'DynamicText')
    sibling = element('Sibling', 'DynamicText')
    raw = page(Widgets: [2, sibling, old])
    replacement = { 'type' => 'container', 'name' => 'Box', 'children' => [entry('Kept'), entry('Fresh')] }
    document = Mxrb::RubyApp::PageEdits::Document.new('App.Home', raw)
    document.instance_variable_set(:@original_widgets, 'Kept' => [kept])
    document.send(:replace, 'Box', replacement)

    box = raw['Widgets'].last
    expect(raw['Widgets'][1]).to equal(sibling)
    expect(box).to include('Name' => 'Box', '$Type' => 'Forms$DivContainer')
    expect(box['Widgets'].grep(Hash).map { _1['Name'] }).to eq(%w[Kept Fresh])
    expect(box['Widgets'][1]).to equal(kept)
  end

  it 'replaces the widget in a singular slot through the public change list' do
    holder = element('Holder', Widget: element('Inner', 'DynamicText'))
    raw = page(Widgets: [2, holder])
    apply(raw, [:replace, 'Inner', { 'type' => 'button', 'name' => 'Inner', 'options' => { 'caption' => 'Go' } }])

    expect(holder['Widget']).to include('Name' => 'Inner', '$Type' => 'Forms$ActionButton')
  end

  it 'refuses to replace a referenced, missing or unsupported widget' do
    target = element('List', 'DynamicText')
    listener = element('Detail', 'DataView', DataSource: { 'ListenTarget' => 'List' })
    button = { 'type' => 'button', 'name' => 'List', 'options' => { 'caption' => 'Go' } }

    expect { apply(page(Widgets: [2, target, listener]), [:replace, 'List', button]) }
      .to raise_error(Mxrb::RubyApp::PageEdits::UnsupportedEdit, /List is referenced by another element/)
    qualified = element('Detail', 'DataView', DataSource: { 'ListenTarget' => 'App.Home.List' })
    expect { apply(page(Widgets: [2, target, qualified]), [:replace, 'List', button]) }.to unsupported
    expect { apply(page, [:replace, 'List', button]) }.to unsupported
    unknown = { 'type' => 'no_such_widget', 'name' => 'List' }
    expect { apply(page(Widgets: [2, element('List', 'DynamicText')]), [:replace, 'List', unknown]) }.to unsupported
  end

  it 'rejects moving an ambiguous stored name into a new parent' do
    raw = page(Widgets: [2, element('Same'), element('Same')])
    parent = { 'type' => 'container', 'name' => 'Wrapper', 'children' => [entry('Same')] }
    expect { apply(raw, [:children, nil, [], [], [parent]]) }.to unsupported
  end
end
