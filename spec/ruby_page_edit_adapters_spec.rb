# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Native page edit adapters' do # rubocop:disable Metrics/BlockLength
  let(:bindings) { Mxrb::RubyApp::PageEditBindings.new('App.Home', version: '11.12.1') }
  let(:patch) { Mxrb::RubyApp::NativeEditPatch }

  def native(type, **fields)
    { '$ID' => SecureRandom.uuid, '$Type' => type }.merge(fields.transform_keys(&:to_s))
  end

  def text(value, language = 'en_US')
    native('Texts$Text', Items: [3, native('Texts$Translation', LanguageCode: language, Text: value)])
  end

  def template(value)
    native('Forms$ClientTemplate', Template: text(value), Fallback: text(''), Parameters: [2])
  end

  it 'patches only changed fields, keeps opaque settings and identities, and removes explicit fields' do
    before = native('Forms$Thing', Name: 'one', Optional: true, Settings: native('Forms$Settings', Count: 1))
    current = Marshal.load(Marshal.dump(before))
    current['Opaque'] = 'preserve'
    after = Marshal.load(Marshal.dump(before))
    after['$ID'] = SecureRandom.uuid
    after.delete('Optional')
    after['Settings']['Count'] = 2
    result = patch.apply(current, before, after)
    expect(result).to equal(current)
    expect(result['$ID']).to eq(before['$ID'])
    expect(result['Opaque']).to eq('preserve')
    expect(result).not_to have_key('Optional')
    expect(result['Settings']).to eq(before['Settings'].merge('Count' => 2))
    expect { patch.apply('stale', 'old', 'new') }.to raise_error(ArgumentError, /baseline/)
    expect(patch.apply(nil, nil, 'created')).to eq('created')
  end

  it 'reconciles identities across changed native lists' do
    before = [2, native('Forms$Item', Name: 'first'), native('Forms$Item', Name: 'second')]
    after = [2, native('Forms$Item', Name: 'second'), native('Forms$Item', Name: 'first')]
    result = patch.apply(before, before, after)
    # A collection is a complete replacement; nested elements still use their stored identities.
    expect(result.map { _1.is_a?(Hash) ? _1['Name'] : _1 }).to eq([2, 'second', 'first'])
    expect(result.drop(1).map { _1['$ID'] }).to eq(before.drop(1).reverse.map { _1['$ID'] })
  end

  it 'patches stable object collections without dropping opaque fields or accepting stale edited values' do
    before = [2, native('CustomWidgets$WidgetObject', Value: 'before', Unprojected: 'default')]
    current = Marshal.load(Marshal.dump(before))
    current.last['Unprojected'] = 'native value'
    current.last['Opaque'] = { 'Keep' => true }
    after = Marshal.load(Marshal.dump(before))
    after.last['Value'] = 'after'
    expected = Marshal.load(Marshal.dump(current))
    expected.last['Value'] = 'after'
    expect(patch.apply(current, before, after)).to eq(expected)
    expect { patch.apply(current, before, after) }.to raise_error(ArgumentError, /baseline/)
    expect(patch.stable_collection?([{}], [{}], [{}])).to be(true)
    expect(patch.stable_collection?([2], [2], [2, {}])).to be(false)
  end

  it 'changes both attribute aliases and refuses stale or missing bindings' do
    owner = native('Forms$TextBox', AttributePath: 'App.Item.Name',
                                    AttributeRef: native('DomainModels$AttributeRef', Attribute: 'App.Item.Name'))
    id = owner['AttributeRef']['$ID']
    bindings.attribute(owner, 'App.Item.Name', 'App.Item.Description')
    expect(owner['AttributePath']).to eq('App.Item.Description')
    expect(owner['AttributeRef']).to include('$ID' => id, 'Attribute' => 'App.Item.Description')
    [[nil, 'new'], ['old', ''], ['old', nil]].each do |before, after|
      expect { bindings.attribute(owner, before, after) }.to raise_error(ArgumentError)
    end
    expect { bindings.attribute(owner, 'stale', 'App.Item.Name') }.to raise_error(ArgumentError)
    expect { bindings.attribute({}, 'old', 'new') }.to raise_error(ArgumentError)
  end

  it 'adds and removes an event on an existing native action field' do
    owner = native('Forms$TextBox', OnChangeAction: native('Forms$NoAction', DisabledDuringExecution: false))
    event = { 'event' => 'on_change', 'kind' => 'nanoflow', 'handler' => 'Changed' }
    bindings.events(owner, [], [event])
    expect(owner['OnChangeAction']).to include('$Type' => 'Forms$CallNanoflowClientAction', 'Nanoflow' => 'App.Changed')
    bindings.events(owner, [event], [])
    expect(owner['OnChangeAction']['$Type']).to eq('Forms$NoAction')
    expect { bindings.events(owner, [], [event, event]) }.to raise_error(ArgumentError, /duplicate/)
    expect { bindings.events({}, [], [event]) }.to raise_error(ArgumentError, /not present/)
    expect(bindings.events(owner, [], [])).to eq([])
  end

  it 'keeps unprojected action settings while changing a qualified handler' do
    event = { 'event' => 'on_click', 'kind' => 'microflow', 'handler' => 'App.Before' }
    settings = native('Forms$MicroflowSettings', Microflow: 'App.Before', FormValidations: 'None', Opaque: 'kept')
    owner = native('Forms$ActionButton', Action: native('Forms$MicroflowAction', MicroflowSettings: settings))
    bindings.events(owner, [event], [event.merge('handler' => 'App.After')])
    expect(owner['Action']['MicroflowSettings']).to eq(settings.merge('Microflow' => 'App.After'))
    expect { bindings.source(owner, {}, {}) }.to raise_error(ArgumentError, /DataView/)
  end

  it 'updates a source variable without replacing other native widget settings' do
    owner = native('Forms$TextBox', SourceVariable: native('Forms$PageVariable', LocalVariable: 'Draft'))
    before = { 'kind' => 'local_variable', 'name' => 'Draft' }
    bindings.source_variable(owner, before, before.merge('name' => 'Other'))
    expect(owner['SourceVariable']['LocalVariable']).to eq('Other')
    expect { bindings.source_variable({}, nil, nil) }.to raise_error(ArgumentError)
  end

  it 'updates embedded Marketplace values without replacing the embedded schema' do
    type = native('CustomWidgets$WidgetPropertyType', PropertyKey: 'enabled', ValueType: { 'Type' => 'Boolean' })
    value = native('CustomWidgets$WidgetValue', PrimitiveValue: 'false', Opaque: 'keep')
    property = native('CustomWidgets$WidgetProperty', TypePointer: type['$ID'], Value: value)
    owner = native('CustomWidgets$CustomWidget', Name: 'Counter', Type: {
                     'ObjectType' => { 'PropertyTypes' => [2, type] }
                   }, Object: { 'Properties' => [2, property] })
    bindings.properties(owner, { 'enabled' => false }, { 'enabled' => true })
    expect(value).to include('PrimitiveValue' => 'true', 'Opaque' => 'keep')
    expect(owner.dig('Type', 'ObjectType', 'PropertyTypes').last).to equal(type)
    bindings.properties(owner, { 'enabled' => true }, { 'enabled' => true })
    expect { bindings.properties({}, {}, {}) }.to raise_error(ArgumentError)
  end

  it 'creates an accessibility container only after a visible caption is cleared' do
    owner = native('Forms$TextBox', ScreenReaderLabel: nil, LabelTemplate: template('Visible'))
    texts = Mxrb::RubyApp::PageEditTexts
    expect { texts.apply(owner, 'text_box', 'aria_label', '', 'Accessible', language: 'pt_BR') }
      .to raise_error(ArgumentError, /visible caption/)
    owner['LabelTemplate'] = template('')
    texts.apply(owner, 'text_box', 'aria_label', '', 'Accessible', language: 'pt_BR')
    expect(owner['LabelTemplate']).to be_nil
    expect(owner.dig('ScreenReaderLabel', 'Template', 'Items').last)
      .to include('LanguageCode' => 'pt_BR', 'Text' => 'Accessible')
    legacy = native('Forms$TextArea', Placeholder: nil)
    texts.apply(legacy, 'text_area', 'placeholder', '', 'Hint', language: 'en_US')
    expect(legacy.dig('Placeholder', '$Type')).to eq('Texts$Text')
    expect { texts.apply(legacy.merge('Placeholder' => nil), 'text_area', 'placeholder', '', 'Hint', language: nil) }
      .to raise_error(ArgumentError, /default language/)
  end

  it 'edits, creates and removes secondary translations without changing the primary or fallback' do
    owner = native('Forms$DynamicText', Content: template('Name'))
    translation = native('Texts$Translation', LanguageCode: 'pt_BR', Text: 'Nome')
    owner['Content']['Template']['Items'] << translation
    texts = Mxrb::RubyApp::PageEditTranslations
    texts.apply(owner, 'caption_translations', { 'pt_BR' => 'Nome' }, { 'pt_BR' => 'Descrição', 'de_DE' => 'Name' })
    expect(translation['Text']).to eq('Descrição')
    expect(owner.dig('Content', 'Template', 'Items')[1]['Text']).to eq('Name')
    expect(owner.dig('Content', 'Fallback', 'Items')[1]['Text']).to eq('')
    texts.apply(owner, 'caption_translations', { 'de_DE' => 'Name' }, {})
    expect(owner.dig('Content', 'Template', 'Items').size).to eq(3)
    texts.apply(owner, 'caption_translations', { 'pt_BR' => 'Descrição' }, { 'pt_BR' => 'Descrição' })
    expect { texts.apply(owner, 'caption_translations', {}, { 'en_US' => 'Changed' }) }.to raise_error(ArgumentError)
    expect { texts.apply(owner, 'caption_translations', {}, { 'pt_BR' => nil }) }.to raise_error(ArgumentError)
    expect { texts.apply({}, 'caption_translations', {}, { 'pt_BR' => 'Nome' }) }.to raise_error(ArgumentError)
    owner['Content']['Template']['Items'] << translation.dup
    expect { texts.apply(owner, 'caption_translations', { 'pt_BR' => 'Descrição' }, {}) }
      .to raise_error(ArgumentError, /duplicate/)
  end

  it 'edits parameters and variables, preserving unchanged identities and rejecting invalid contracts' do
    contracts = Mxrb::RubyApp::PageEditContracts
    owner = native('Forms$Page', Parameters: [3], Variables: [2], Autofocus: 'Off')
    parameter = { 'name' => 'Item', 'type' => { 'kind' => 'object', 'entity' => 'App.Item' }, 'required' => false,
                  'default' => '' }
    contracts.contract(owner, 'parameters', [], [parameter])
    id = owner['Parameters'].last['$ID']
    contracts.contract(owner, 'parameters', [parameter], [parameter.merge('required' => true)])
    expect(owner['Parameters'].last).to include('$ID' => id, 'IsRequired' => true)
    variable = { 'name' => 'Draft', 'type' => { 'kind' => 'string' }, 'default' => "''" }
    contracts.contract(owner, 'variables', [], [variable])
    expect(owner['Variables'].last).to include('$Type' => 'Forms$LocalVariable', 'Name' => 'Draft')
    contracts.contract(owner, 'autofocus', 'Off', 'DesktopOnly')
    expect(owner['Autofocus']).to eq('DesktopOnly')
    expect { contracts.contract({}, 'autofocus', nil, 'Off') }.to raise_error(ArgumentError)
    expect { contracts.collection(owner, 'unknown', [], []) }.to raise_error(ArgumentError)
    expect { contracts.collection(owner, 'parameters', nil, []) }.to raise_error(ArgumentError)
    expect { contracts.collection(owner, 'parameters', [], [parameter, parameter]) }.to raise_error(ArgumentError)
    expect { contracts.collection({}, 'parameters', [], []) }.to raise_error(ArgumentError)
    expect { contracts.value_document(parameter, 'parameters', snippet: true) }.to raise_error(ArgumentError)
    expect(contracts.value_document(parameter.merge('required' => true), 'parameters', snippet: true))
      .to include('$Type' => 'Forms$SnippetParameter')
  end
  it 'edits caption parameters while retaining native formatting and appends expression parameters' do
    attribute = native('DomainModels$AttributeRef', Attribute: 'App.Item.Name')
    formatting = native('Forms$FormattingInfo', DecimalPrecision: 7)
    parameter = native('Forms$ClientTemplateParameter', Expression: '', AttributeRef: attribute,
                                                        FormattingInfo: formatting, SourceVariable: nil)
    caption = template('Value {1}')
    caption['Parameters'] << parameter
    owner = native('Forms$DynamicText', Content: caption)
    bindings.parameters(owner, ['$currentObject/Name'], ['$currentObject/Description', "'extra'"])
    values = caption['Parameters'].grep(Hash)
    expect(values.first).to include('$ID' => parameter['$ID'], 'FormattingInfo' => parameter['FormattingInfo'])
    expect(values.first.dig('AttributeRef', 'Attribute')).to eq('App.Item.Description')
    expect(values.last['Expression']).to eq("'extra'")
    bindings.parameters(owner, ['$currentObject/Description', "'extra'"], [])
    expect(caption['Parameters']).to eq([2])
    expect { bindings.parameters(owner, [], nil) }.to raise_error(ArgumentError, /array/)
    expect { bindings.parameters({}, [], []) }.to raise_error(ArgumentError, /template/)
  end

  it 'retargets snippets and edits their arguments across native storage aliases' do
    %w[FormCall SnippetCall SnippetSettings].each do |field|
      target = field == 'FormCall' ? 'Form' : 'Snippet'
      mapping = native('Forms$SnippetParameterMapping', Parameter: 'App.Before.Label', Argument: "'old'", Variable: nil)
      call = native('Forms$SnippetCall', **{ target => 'App.Before', 'ParameterMappings' => [2, mapping] })
      owner = native('Forms$SnippetCallWidget', **{ field => call })
      bindings.snippet(owner, 'App.Before', 'App.After')
      expect(call[target]).to eq('App.After')
      expect(mapping['Parameter']).to eq('App.After.Label')
      bindings.arguments(owner, { 'Label' => "'old'" }, { 'Label' => "'new'" })
      expect(call['ParameterMappings'].last).to include('$ID' => mapping['$ID'], 'Argument' => "'new'")
      call['ParameterMappings'] << { 'Parameter' => 'Unqualified' }
      bindings.snippet(owner, 'App.After', 'App.Final')
      expect(call['ParameterMappings'].last['Parameter']).to eq('Unqualified')
    end
  end

  it 'keeps an unchanged event when another event is changed' do
    event = { 'event' => 'on_click', 'kind' => 'action', 'handler' => 'close_page' }
    owner = native('Forms$ActionButton', Action: native('Forms$ClosePageClientAction', NumberOfPagesToClose: '1'))
    before = Marshal.load(Marshal.dump(owner))
    bindings.events(owner, [event], [event])
    expect(owner).to eq(before)
    expect(patch.apply(owner, { 'same' => true }, { 'same' => true })).to equal(owner)
  end
  it 'updates a popup close target and initializes explicitly empty contract containers' do
    contracts = Mxrb::RubyApp::PageEditContracts
    owner = native('Forms$Page', PopupCloseAction: 'Old', Parameters: nil, Variables: nil)
    contracts.apply(owner, 'close_action', 'Old', 'New')
    expect(owner['PopupCloseAction']).to eq('New')
    expect { contracts.apply(owner, 'close_action', 'New', nil) }.to raise_error(ArgumentError)
    expect { contracts.popup_changes({}, { 'width' => 200 }) }.to raise_error(ArgumentError)
    expect(contracts.popup_changes({ 'mode' => 'modal' }, { 'mode' => 'popup' }))
      .to eq([[:popup_mode, 'modal', 'popup']])
    contracts.collection(owner, 'parameters', [], [])
    contracts.collection(owner, 'variables', [], [])
    expect(owner).to include('Parameters' => [3], 'Variables' => [2])
  end

  it 'creates localized captions on new widgets without adding legacy caption aliases' do
    writer = Mxrb::Writer.new('.', version: '11.12.1', modules: [])
    document = writer.send(:editable_widget_doc, {
                             type: :button, name: 'Go', options: { caption: 'Go',
                                                                   caption_translations: { 'pt_BR' => 'Ir' } }
                           }, module_name: 'App')
    expect(document).not_to have_key('Caption')
    expect(document.dig('CaptionTemplate', 'Template',
                        'Items').last).to include('LanguageCode' => 'pt_BR', 'Text' => 'Ir')
    legacy = Mxrb::Writer.new('.', version: '7.5.0', modules: [])
    document = legacy.send(:editable_widget_doc, { type: :text, name: 'Title', options: { caption: 'Title' } },
                           module_name: 'App')
    expect(document['Name']).to eq('Title')
  end
  it 'edits and creates container click actions using the native OnClickAction field' do
    event = { 'event' => 'on_click', 'kind' => 'microflow', 'handler' => 'Open' }
    owner = native('Forms$DivContainer', OnClickAction: native('Forms$NoAction', DisabledDuringExecution: true))
    bindings.events(owner, [], [event])
    expect(owner.dig('OnClickAction', 'MicroflowSettings', 'Microflow')).to eq('App.Open')
    expect(owner).not_to have_key('Action')
    writer = Mxrb::Writer.new('.', version: '11.12.1', modules: [])
    widget = { type: :container, name: 'Box', events: [event.transform_keys(&:to_sym)] }
    created = writer.send(:editable_widget_doc, widget, module_name: 'App')
    expect(created.dig('OnClickAction', 'MicroflowSettings', 'Microflow')).to eq('App.Open')
    expect(created).not_to have_key('Action')
    expect(widget[:events].first[:handler]).to eq('Open')
  end
  it 'keeps qualified handlers and built-in actions when inserting nested widgets' do
    writer = Mxrb::Writer.new('.', version: '11.12.1', modules: [])
    document = writer.send(:editable_widget_doc, {
                             type: :container, name: 'Box', children: [
                               { type: :button, name: 'Open',
                                 events: [{ event: :on_click, kind: :microflow, handler: 'Other.Open' }] },
                               { type: :button, name: 'Close',
                                 events: [{ event: :on_click, kind: :action, handler: 'close_page' }] }
                             ]
                           }, module_name: 'App')
    first, last = document.fetch('Widgets').grep(Hash)
    expect(first.dig('Action', 'MicroflowSettings', 'Microflow')).to eq('Other.Open')
    expect(last.dig('Action', '$Type')).to eq('Forms$ClosePageClientAction')
  end
end
