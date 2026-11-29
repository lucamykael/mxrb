# frozen_string_literal: true

require 'spec_helper'

# Native expectations are independent of the writer used by the edit adapter.
# rubocop:disable Metrics/BlockLength
RSpec.describe 'Marketplace property value edits' do
  def native(type, **fields)
    { '$ID' => SecureRandom.uuid, '$Type' => type }.merge(fields.transform_keys(&:to_s))
  end

  def owner(kind, fields)
    definition = native('CustomWidgets$WidgetPropertyType', PropertyKey: 'value', ValueType: { 'Type' => kind })
    value = native('CustomWidgets$WidgetValue', **fields, Opaque: 'preserved')
    property = native('CustomWidgets$WidgetProperty', TypePointer: definition['$ID'], Value: value)
    native('CustomWidgets$CustomWidget', Name: 'Sample',
                                         Type: { 'ObjectType' => { 'PropertyTypes' => [2, definition] } },
                                         Object: { 'Properties' => [2, property] })
  end

  [
    ['String', 'before', 'after', 'PrimitiveValue'],
    ['Boolean', false, true, 'PrimitiveValue'],
    ['Integer', 3, 7, 'PrimitiveValue'],
    ['Decimal', 1.25, 2.5, 'PrimitiveValue'],
    ['Enumeration', 'one', 'two', 'PrimitiveValue'],
    ['Expression', '$Item/Name', '$Item/Description', 'Expression'],
    ['Selection', 'Single', 'Multi', 'Selection'],
    ['Image', 'App.Images.Before', 'App.Images.After', 'Image'],
    ['Form', 'App.Before', 'App.After', 'Form'],
    ['EntityConstraint', "[Name = 'before']", "[Name = 'after']", 'XPathConstraint'],
    ['Microflow', 'App.Before', 'App.After', 'Microflow'],
    ['Nanoflow', 'App.Before', 'App.After', 'Nanoflow']
  ].each do |kind, before, after, field|
    it "writes #{kind} to its native field, preserving unrelated settings and schema" do
      document = owner(kind, field => before.to_s)
      expected = Marshal.load(Marshal.dump(document))
      expected.dig('Object', 'Properties').last.fetch('Value')[field] = after.to_s
      adapter = Mxrb::RubyApp::PageEditBindings.new('App.Home', version: '11.12.1')
      adapter.properties(document, { 'value' => before }, { 'value' => after })
      expect(document).to eq(expected)
      expect { adapter.properties(document, { 'value' => before }, { 'value' => after }) }
        .to raise_error(ArgumentError, /baseline/)
    end
  end

  it 'edits a projected attribute string without writing it into PrimitiveValue' do
    reference = native('DomainModels$AttributeRef', Attribute: 'App.Item.Name', EntityRef: nil)
    document = owner('Attribute', 'AttributeRef' => reference, 'PrimitiveValue' => '')
    expected = Marshal.load(Marshal.dump(document))
    expected.dig('Object', 'Properties').last.dig('Value', 'AttributeRef')['Attribute'] = 'App.Item.Description'
    Mxrb::RubyApp::PageEditBindings.new('App.Home', version: '11.12.1')
                                   .properties(document, { 'value' => 'App.Item.Name' },
                                               { 'value' => 'App.Item.Description' })
    expect(document).to eq(expected)
  end

  it 'qualifies nested actions and preserves unedited empty translations' do
    catalog = Mxrb::Pluggable::Catalog.new
    schema = Mxrb::Pluggable.widget_type('example.Chart', catalog:) do
      properties do
        property :series, :object do
          list!
          properties do
            property :attribute, :attribute
            property :caption, :text_template
            property :run, :action
          end
        end
      end
    end
    node = Mxrb::Pluggable::Node.new(schema, catalog:)
    forms = Mxrb::Forms::MprCodec.new(pluggable_catalog: catalog)
    document = Mxrb::Pluggable::MprCodec.new(forms_codec: forms, catalog:).encode(node)
    writer = Mxrb::Writer.new('.', version: '11.12.1', modules: [])
    document['Object'] = writer.send(:custom_widget_object_doc, document.dig('Type', 'ObjectType'))
    property = writer.send(:custom_widget_properties, document).fetch('series')
    before = { objects: [{ attribute: 'App.Item.Name', caption: '',
                           run: { action: { kind: 'microflow', handler: 'Before', arguments: {} } } }] }
    writer.send(:configure_custom_widget_value!, property, before, module_name: 'App')
    original = Marshal.load(Marshal.dump(document))
    after = Marshal.load(Marshal.dump(before))
    after[:objects].first[:run][:action][:handler] = 'After'
    adapter = Mxrb::RubyApp::PageEditBindings.new('App.Home', version: '11.12.1')
    adapter.properties(document, { 'series' => before }, { 'series' => after })
    expected = Marshal.load(Marshal.dump(original))
    nested = writer.send(:custom_widget_properties, expected).fetch('series').dig('Value', 'Objects').last
    action = nested.fetch('Properties').last.dig('Value', 'Action', 'MicroflowSettings')
    action['Microflow'] = 'App.After'
    expect(document).to eq(expected)
  end
end
# rubocop:enable Metrics/BlockLength
