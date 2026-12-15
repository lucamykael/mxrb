# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'Mendix 10 pages in the typed form' do # rubocop:disable Metrics/BlockLength
  around do |example|
    Dir.mktmpdir('mxrb-typed-pages-') do |directory|
      @directory = directory
      example.run
    end
  end

  def define(public_page: false)
    path = File.join(@directory, 'App.mpr')
    Mxrb.define(path) do
      mendix_version '10.24.18'
      self.module(:App) do
        microflow(:Load)
        page(:Home, public: public_page) { data_source microflow: :Load }
      end
    end
    path
  end

  def export(model)
    target = File.join(@directory, 'ruby')
    Mxrb::Exporter.new(model, target, mode: :mendix).export!(parallel: false)
    target
  end

  def rebuild(ruby)
    target = File.join(@directory, 'rebuilt', 'App.mpr')
    FileUtils.mkdir_p(File.dirname(target))
    previous = ENV.fetch('MXRB_OUTPUT_PATH', nil)
    ENV['MXRB_OUTPUT_PATH'] = target
    load File.join(ruby, 'project.rb')
    target
  ensure
    ENV['MXRB_OUTPUT_PATH'] = previous
  end

  def page_file(ruby) = Dir[File.join(ruby, 'modules/App/**/home.rb')].fetch(0)

  def page(path)
    Mxrb.open(path) { |project| project.modules.flat_map(&:pages).find { _1.name == 'Home' }.raw_document }
  end

  it 'rebuilds a page from its Ruby alone and applies an edit made in it' do
    model = define
    ruby = export(model)
    source = File.read(page_file(ruby))
    expect(source).to include('form do', 'microflow "App.Load"')
    expect(Mxrb.compare(model, rebuild(ruby))).to be_identical

    FileUtils.rm_rf(File.join(@directory, 'rebuilt'))
    FileUtils.rm(File.join(ruby, '.mxrb', 'native_units.json'))
    File.write(page_file(ruby), source.sub('popup_width 0', 'popup_width 640'))
    rebuilt = page(rebuild(ruby))
    expect(rebuilt['PopupWidth']).to eq(640)
    expect(rebuilt.to_s).to include('App.Load')
  end

  it 'keeps the page DSL for a document the typed model cannot read' do
    model = define(public_page: true)
    expect(page(model)['ExportLevel']).to eq('Public')

    ruby = export(model)
    expect(File.read(page_file(ruby))).to include('public: true', 'data_source microflow: :Load')
    expect(Mxrb.compare(model, rebuild(ruby))).to be_identical
  end

  it 'stores the page of a specialization under the name its Mendix version uses' do
    node = Mxrb::Forms::Node.build('PageForSpecialization') { entity 'App.Item' }
    types = ['10.24.18', '11.12.1'].map { Mxrb::Forms::MprCodec.new(mendix_version: _1).encode(node)['$Type'] }
    expect(types).to eq(%w[Forms$FormForSpecialization Forms$PageForSpecialization])
  end
end
