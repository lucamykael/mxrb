# frozen_string_literal: true

# rubocop:disable Metrics/BlockLength, Metrics/MethodLength

require 'spec_helper'

RSpec.describe 'Ruby page binding edits' do # rubocop:disable Metrics/BlockLength
  def named(value, name)
    return value if value.is_a?(Hash) && value['Name'] == name

    children = value.is_a?(Hash) ? value.values : Array(value)
    children.filter_map { named(_1, name) if _1.is_a?(Hash) || _1.is_a?(Array) }.first
  end

  def fixture(path)
    Mxrb.define(path) do
      mendix_version '11.12.1'
      self.module(:App) do
        entity(:Item) do
          string :Name
          string :Description
        end
        page(:Home) do
          data_view :Details, from: context(entity: 'App.Item') do
            body do
              text_box :Name, attribute: 'App.Item.Name', caption: 'Name'
              text :Heading, caption: 'Details'
              button(:Close, caption: 'Close') { on_click action: :close_page }
            end
          end
        end
      end
    end
  end

  def change(path)
    Mxrb.open(path, readonly: false) do |project|
      page = project.modules.find { _1.name == 'App' }.pages.first
      raw = page.raw_document
      yield raw
      project.mpr.update_unit(page.id, raw)
    end
  end

  [
    ['attribute', 'attribute: "App.Item.Name"', 'attribute: "App.Item.Description"', lambda { |raw|
      input = named(raw, 'Name')
      input['AttributePath'] = 'App.Item.Description'
      input.fetch('AttributeRef')['Attribute'] = 'App.Item.Description'
    }],
    ['action', 'action: "close_page"', 'action: "cancel_changes"', lambda { |raw|
      named(raw, 'Close')['Action'] = { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$CancelChangesClientAction',
                                        'DisabledDuringExecution' => true, 'ClosePage' => true }
    }],
    [
      'source', 'from: context(entity: "App.Item")',
      'from: context(entity: "App.Item", force_full_objects: true)',
      ->(raw) { named(raw, 'Details').fetch('DataSource')['ForceFullObjects'] = true }
    ]
  ].each do |label, from, to, edit|
    it "carries a changed #{label} through compilation and another export" do
      Dir.mktmpdir do |root|
        source = File.join(root, 'source/Shop.mpr')
        fixture(source)
        FileUtils.cp_r(File.dirname(source), File.join(root, 'expected'))
        expected = File.join(root, 'expected/Shop.mpr')
        change(expected) { |raw| instance_exec(raw, &edit) }
        app = File.join(root, 'ruby')
        Mxrb::Exporter.new(source, app, mode: :ruby).export!
        page = File.join(app, 'app/pages/app/home_page.rb')
        code = File.read(page)
        expect(code.scan(from).size).to eq(1)
        File.write(page, code.sub(from, to))
        built = Mxrb::RubyApp.compile(app, File.join(root, 'built/Shop.mpr'))
        expect(Mxrb.compare(expected, built)).to be_identical
        again = File.join(root, 'again')
        Mxrb::Exporter.new(built, again, mode: :ruby).export!
        rebuilt = Mxrb::RubyApp.compile(again, File.join(root, 'rebuilt/Shop.mpr'))
        expect(Mxrb.compare(built, rebuilt)).to be_identical
      end
    end
  end

  it 'edits secondary title and widget translations through public Ruby and preserves them on re-export' do
    Dir.mktmpdir do |root|
      source = File.join(root, 'source/Shop.mpr')
      fixture(source)
      change(source) do |raw|
        title = raw.fetch('Title').fetch('Items')
        title << { '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Translation', 'LanguageCode' => 'pt_BR',
                   'Text' => 'Início' }
        heading = named(raw, 'Heading').fetch('Content').fetch('Template').fetch('Items')
        heading << { '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Translation', 'LanguageCode' => 'pt_BR',
                     'Text' => 'Detalhes' }
      end
      FileUtils.cp_r(File.dirname(source), File.join(root, 'expected'))
      expected = File.join(root, 'expected/Shop.mpr')
      change(expected) do |raw|
        raw.fetch('Title').fetch('Items').last['Text'] = 'Principal'
        named(raw, 'Heading').fetch('Content').fetch('Template').fetch('Items').last['Text'] = 'Descrição'
      end
      app = File.join(root, 'ruby')
      Mxrb::Exporter.new(source, app, mode: :ruby).export!
      path = File.join(app, 'app/pages/app/home_page.rb')
      code = File.read(path)
      expect(code).to include('title_translations:', 'caption_translations:', 'Detalhes')
      expect(Mxrb::PublicSourceAudit.new(app)).to be_clean
      File.write(path, code.sub('Início', 'Principal').sub('Detalhes', 'Descrição'))
      built = Mxrb::RubyApp.compile(app, File.join(root, 'built/Shop.mpr'))
      expect(Mxrb.compare(expected, built)).to be_identical
      again = File.join(root, 'again')
      Mxrb::Exporter.new(built, again, mode: :ruby).export!
      rebuilt = Mxrb::RubyApp.compile(again, File.join(root, 'rebuilt/Shop.mpr'))
      expect(Mxrb.compare(built, rebuilt)).to be_identical
    end
  end

  it 'preserves redundant native binding and label aliases in a DataView with a single input' do
    Dir.mktmpdir do |root|
      source = File.join(root, 'source/Shop.mpr')
      fixture(source)
      change(source) { |raw| named(raw, 'Details')['Widgets'] = [2, named(raw, 'Name')] }
      app = File.join(root, 'ruby')
      Mxrb::Exporter.new(source, app, mode: :ruby).export!
      built = Mxrb::RubyApp.compile(app, File.join(root, 'built/Shop.mpr'))
      expect(Mxrb.compare(source, built)).to be_identical
    end
  end
end

# rubocop:enable Metrics/BlockLength, Metrics/MethodLength
