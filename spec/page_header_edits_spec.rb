# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'Editing the title, layout and window of an exported page' do # rubocop:disable Metrics/BlockLength
  around do |example|
    Dir.mktmpdir('mxrb-page-header-') do |directory|
      @directory = directory
      example.run
    end
  end

  let(:model) do
    File.join(@directory, 'App.mpr').tap do |path|
      Mxrb.define(path) do
        mendix_version '9.24.0'
        self.module(:App) do
          entity(:Item) { string :Name }
          page(:Window) do
            title 'Old'
            popup!
            data_view(:details, from: context(entity: 'App.Item', kind: :current)) { text :note, caption: 'x' }
          end
          page(:Full) do
            title 'Old'
            data_view(:details, from: context(entity: 'App.Item', kind: :current)) { text :note, caption: 'x' }
          end
        end
      end
    end
  end

  let(:ruby) do
    File.join(@directory, 'ruby').tap { Mxrb::Exporter.new(model, _1, mode: :mendix).export!(parallel: false) }
  end

  def rebuild(page, from, to)
    path = File.join(ruby, "modules/App/presentation/pages/#{page}.rb")
    source = File.read(path)
    expect(source).to match(from)
    File.write(path, source.sub(from, to))
    stored_page(generate, page.capitalize)
  end

  def generate
    target = File.join(@directory, 'rebuilt', 'App.mpr')
    previous = ENV.fetch('MXRB_OUTPUT_PATH', nil)
    ENV['MXRB_OUTPUT_PATH'] = target
    load File.join(ruby, 'project.rb')
    target
  ensure
    ENV['MXRB_OUTPUT_PATH'] = previous
  end

  def stored_page(path, name)
    Mxrb.open(path) { |project| project.modules.flat_map(&:pages).find { _1.name == name }.raw_document }
  end

  def argument(page) = page.dig('FormCall', 'Arguments').last.fetch('Parameter')

  it 'applies the title and keeps the rest of the page' do
    before = stored_page(model, 'Full')
    page = rebuild('full', 'title "Old"', 'title "New"')

    expect(page.dig('Title', 'Items').last).to include('Text' => 'New')
    expect(page.except('Title')).to eq(before.except('Title'))
  end

  it 'applies another layout and places the content in it' do
    page = rebuild('full', /layout ".*"/, 'layout "App.ModalPopupLayout"')

    expect(page.dig('FormCall', 'Form')).to eq('App.ModalPopupLayout')
    expect(argument(page)).to eq('App.ModalPopupLayout.Main')
  end

  it 'builds again over a model that already has an earlier edit' do
    rebuild('full', /layout ".*"\n  title "Old"/, "layout \"App.ModalPopupLayout\"\n  title \"New\"")
    page = rebuild('full', 'title "New"', 'title "Newer"')

    expect(page.dig('Title', 'Items').last).to include('Text' => 'Newer')
    expect(argument(page)).to eq('App.ModalPopupLayout.Main')
  end

  it 'refuses a layout the project does not have' do
    expect { rebuild('full', /layout ".*"/, 'layout "App.Nope"') }
      .to raise_error(Mxrb::ValidationError, 'page Full: layout App.Nope does not exist')
  end

  it 'applies the size of the window, and lets go of it without popup!' do
    expect(rebuild('window', /popup! width: 600/, 'popup! width: 321'))
      .to include('PopupWidth' => 321, 'PopupHeight' => 400)
    expect(rebuild('window', /  popup!.*\n/, '')).to include('PopupWidth' => 0, 'PopupHeight' => 0)
  end

  it 'keeps the stored window under a popup! without options, as older exports wrote it' do
    expect(rebuild('window', /popup!.*/, 'popup!')).to include('PopupWidth' => 600, 'PopupHeight' => 400)
  end

  it 'refuses what the stored content does not take from Ruby' do
    expect { rebuild('full', '  title "Old"', "  title \"Old\"\n  parameter :Item, entity: 'App.Item'") }
      .to raise_error(Mxrb::ValidationError, /parameter cannot be declared on an exported page/)
  end

  it 'refuses an unknown popup option' do
    expect { Mxrb::Dsl::PageBuilder.new(:Page).popup!(depth: 1) }
      .to raise_error(ArgumentError, 'unknown popup option depth')
  end

  describe Mxrb::Writer::PageHeader do # rubocop:disable Metrics/BlockLength
    def apply(stored, declared, edits: [])
      described_class.new(stored, declared, edits:).apply!(Marshal.load(Marshal.dump(stored)))
    end

    it 'changes only the translation the export shows' do
      items = [3, { 'LanguageCode' => 'en_US', 'Text' => 'Old' }, { 'LanguageCode' => 'nl_NL', 'Text' => 'Oud' }]

      expect(apply({ 'Title' => { 'Items' => items } }, { title: 'New' }).dig('Title', 'Items'))
        .to eq([3, { 'LanguageCode' => 'en_US', 'Text' => 'New' }, items.last])
    end

    it 'adds the first translation of a page without a title' do
      [{}, { 'Title' => {} }, { 'Title' => { 'Items' => [3] } }].each do |stored|
        expect(apply(stored, { title: 'New' }).dig('Title', 'Items'))
          .to match([3, a_hash_including('LanguageCode' => 'en_US', 'Text' => 'New')])
      end
    end

    it 'keeps the placeholder names of versions that store them without the layout' do
      edits = []
      call = { 'Form' => 'App.Old', 'Arguments' => [2, { 'ParameterName' => 'Main' }] }
      stored = { 'Name' => 'Home', 'FormCall' => call }

      expect(apply(stored, { layout: 'App.New' }, edits:).fetch('FormCall'))
        .to eq('Form' => 'App.New', 'Arguments' => [2, { 'ParameterName' => 'Main' }])
      expect(edits).to eq([['Home', 'App.New', ['Main']]])
    end

    it 'refuses a layout without the placeholders the page fills' do
      layout = { 'Widgets' => [2, { '$Type' => 'Forms$Placeholder', 'Name' => 'Center' }] }

      expect { described_class.verify_layouts!([['Home', 'App.New', ['Main']]], { 'App.New' => layout }) }
        .to raise_error(Mxrb::ValidationError, /App.New has no placeholder Main.*it has Center/)
    end

    it 'restores the header of the exported page where both have one' do
      call = { 'Form' => 'A.New', 'Arguments' => [2, { 'Parameter' => 'A.New.Main' }, { 'Parameter' => 'A.New.Side' }] }
      before = { 'Form' => 'A.Old', 'Arguments' => [2, { 'Parameter' => 'A.Old.Main' }] }
      exported = { 'Title' => 'Old', 'FormCall' => before }

      expect(described_class.restore({ 'Title' => 'New', 'FormCall' => call }, exported))
        .to eq('Title' => 'Old', 'FormCall' => {
                 'Form' => 'A.Old', 'Arguments' => [2, { 'Parameter' => 'A.Old.Main' }, { 'Parameter' => 'A.New.Side' }]
               })
      expect(described_class.restore({ 'FormCall' => call }, {})).to eq('FormCall' => call)
      expect(described_class.restore({ 'FormCall' => call }, nil)).to eq('FormCall' => call)
    end

    it 'refuses a window option the version does not store' do
      expect { apply({ 'Name' => 'Home', 'PopupWidth' => 0 }, { popup: { close_action: 'cancel' } }) }
        .to raise_error(Mxrb::ValidationError, /page Home: this Mendix version has no popup! close_action/)
    end
  end

  it 'takes a declared title over the one of the form structure, and leaves its window alone' do
    builder = Mxrb::Dsl::PageBuilder.new(:Page)
    builder.title('New')
    builder.form_structure('$Type' => 'Forms$Page', 'PopupWidth' => 10)
    writer = Mxrb::Writer.new('/tmp/unused.mpr', version: '9.24.0', modules: [])

    expect(writer.send(:page_doc, builder.to_h).fetch('__mxrb_page_header')).to eq(title: 'New')
    builder.popup!(width: 20)
    expect(writer.send(:page_doc, builder.to_h).fetch('__mxrb_page_header')).to eq(title: 'New', popup: { width: 20 })
  end
end
