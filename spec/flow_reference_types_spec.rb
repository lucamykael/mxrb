# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'references a rebuild has to keep' do # rubocop:disable Metrics/BlockLength
  def define(path, version) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
    Mxrb.define(path) do
      mendix_version version
      self.module(:App) do
        enumeration(:Status) { value :Open, caption: 'Open' }
        entity(:Order) { string :Number }
        page(:Detail) do
          button :Save, caption: 'Save' do
            on_click microflow: :Typed, pass: { 'Order' => { kind: :page_parameter, name: 'Order' } }
          end
          button :Refresh, caption: 'Refresh' do
            on_click nanoflow: 'App.Reload'
          end
        end
        nanoflow(:Reload)
        microflow(:Typed) do
          parameter :Order, type: object_of('App.Order')
          create_variable :State, type: enum_of('App.Status'), value: 'App.Status.Open'
          create_variable :Current, type: object_of('App.Order'), value: '$Order'
          create_variable :Others, type: list_of('App.Order'), value: 'empty'
          create_variable :Label, type: :string, value: "''"
          create_variable :Untyped, value: "''"
          show_page 'App.Detail', title: { 'en_US' => 'Order' }, object: :Order
        end
      end
    end
    path
  end

  def document(path, kind, name)
    Mxrb.open(path) do |project|
      found = project.modules.find { _1.name == 'App' }.public_send(kind).find { _1.name == name }
      project.mpr.parse_contents(project.mpr.unit(found.id))
    end
  end

  def actions(path)
    document(path, :microflows, 'Typed').dig('ObjectCollection', 'Objects').grep(Hash).filter_map { _1['Action'] }
  end

  def variable_types(path)
    actions(path).select { _1['$Type'] == 'Microflows$CreateVariableAction' }.to_h do |action|
      [action['VariableName'], action.fetch('VariableType', {}).except('$ID')]
    end
  end

  def nodes(value, type, found = [])
    case value
    when Hash
      found << value if value['$Type'] == type
      value.each_value { nodes(_1, type, found) }
    when Array then value.each { nodes(_1, type, found) }
    end
    found
  end

  def rebuild(root, target)
    previous = ENV.fetch('MXRB_OUTPUT_PATH', nil)
    ENV['MXRB_OUTPUT_PATH'] = target
    load File.join(root, 'project.rb')
    target
  ensure
    ENV['MXRB_OUTPUT_PATH'] = previous
  end

  let(:expected_types) do
    {
      'State' => { '$Type' => 'DataTypes$EnumerationType', 'Enumeration' => 'App.Status' },
      'Current' => { '$Type' => 'DataTypes$ObjectType', 'Entity' => 'App.Order' },
      'Others' => { '$Type' => 'DataTypes$ListType', 'Entity' => 'App.Order' },
      'Label' => { '$Type' => 'DataTypes$StringType' }, 'Untyped' => {}
    }
  end

  it 'keeps the enumeration or entity of a created variable, with and without the original' do
    Dir.mktmpdir('mxrb-types-') do |directory|
      source = define(File.join(directory, 'Source.mpr'), '11.12.1')
      expect(variable_types(source)).to eq(expected_types)

      root = File.join(directory, 'ruby')
      Mxrb::Exporter.new(source, root).export!
      exported = Dir[File.join(root, 'modules/App/**/*.rb')].map { File.read(_1) }.join
      expect(exported).to include('create_variable :State, type: enum_of("App.Status")',
                                  'create_variable :Current, type: object_of("App.Order")',
                                  'create_variable :Others, type: list_of("App.Order")',
                                  'create_variable :Label, type: :String', "create_variable :Untyped, value: \"''\"")
      expect(Mxrb.compare(source, rebuild(root, File.join(directory, 'Same.mpr')))).to be_identical

      FileUtils.rm_f(File.join(root, '.mxrb/native_units.json'))
      expect(variable_types(rebuild(root, File.join(directory, 'Alone.mpr')))).to eq(expected_types)
    end
  end

  it 'stores the settings of a shown page as Mendix 10.24 reads them, and as before on earlier versions' do
    Dir.mktmpdir('mxrb-show-page-') do |directory|
      shown = lambda do |version|
        actions(define(File.join(directory, "#{version}.mpr"), version))
          .find { _1['$Type'] == 'Microflows$ShowFormAction' }
      end

      %w[10.24.0 11.12.1].each do |version|
        action = shown.call(version)
        expect(action.dig('FormSettings', 'TitleOverride', '$Type')).to eq('Microflows$TextTemplate')
        expect(action['FormSettings']).to include('ParameterMappings')
        expect(action).not_to include('FormObjectVariable')
      end
      earlier = shown.call('10.18.0')
      expect(earlier.dig('FormSettings', 'TitleOverride', '$Type')).to eq('Texts$Text')
      expect(earlier).to include('FormObjectVariable' => 'Order')
    end
  end

  it 'takes a page action named without its module as one of the module of the page' do
    Dir.mktmpdir('mxrb-handlers-') do |directory|
      page = document(define(File.join(directory, 'Source.mpr'), '10.24.0'), :pages, 'Detail')

      expect(nodes(page, 'Forms$MicroflowSettings').map { _1['Microflow'] }).to eq(%w[App.Typed])
      expect(nodes(page, 'Forms$MicroflowParameterMapping').map { _1['Parameter'] }).to eq(%w[App.Typed.Order])
      expect(nodes(page, 'Forms$CallNanoflowClientAction').map { _1['Nanoflow'] }).to eq(%w[App.Reload])
    end
  end
end
