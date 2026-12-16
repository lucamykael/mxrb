# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

# rubocop:disable Metrics/BlockLength
RSpec.describe 'exporting a page changed after Ruby declared it' do
  let(:changes) { { 'Old label' => 'New label', 'Old button' => 'New button', 'App.Run' => 'App.Other' } }

  let(:home) do
    proc do
      title 'Home'
      text 'Label', caption: 'Old label'
      button 'Go', caption: 'Old button'
      on_click target: 'Go', microflow: 'App.Run'
    end
  end

  let(:form) do
    proc do
      title 'Form'
      data_source microflow: 'App.Load'
      container(:fields) { text_box :reference, attribute: :Reference, caption: 'Old label' }
    end
  end

  let(:flows) do
    proc do
      entity(:Order) { string :Reference }
      microflow(:Run) { end_flow }
      microflow(:Other) { end_flow }
      microflow(:Load) do
        parameter :Order, type: object_of('App.Order')
        return_type object_of('App.Order')
        return_value :Order
      end
    end
  end

  def define(path, version, page)
    shared = flows
    Mxrb.define(path) do
      mendix_version version
      self.module(:App) do
        instance_eval(&shared)
        page(:Home, &page)
      end
    end
    path
  end

  def replace(value, changes)
    case value
    when Hash then value.transform_values { replace(_1, changes) }
    when Array then value.map { replace(_1, changes) }
    when String then changes.fetch(value, value)
    else value
    end
  end

  def change_page(path, changes)
    Mxrb.open(path, readonly: false) do |project|
      unit = project.all_units.find { project.parse_bson(_1)['$Type'] == 'Forms$Page' }
      project.mpr.update_unit(unit.fetch('UnitID'), replace(project.parse_bson(unit), changes))
    end
  end

  def export(path, directory)
    root = File.join(directory, 'ruby')
    Mxrb::Exporter.new(path, root).export!
    Dir.glob(File.join(root, 'modules', '**', 'pages', 'home.rb')).first
  end

  def rebuild(directory)
    rebuilt = File.join(directory, 'Rebuilt.mpr')
    stub_const('ENV', ENV.to_h.merge('MXRB_OUTPUT_PATH' => rebuilt))
    load File.join(directory, 'ruby', 'project.rb')
    rebuilt
  end

  def widgets(path) = Mxrb.open(path) { _1.modules.flat_map(&:pages).first.widgets }

  %w[7.5.0 9.6.1 10.24.18 11.12.1].each do |version|
    it "shows the stored widgets of a page in #{version}" do
      Dir.mktmpdir('mxrb-page-') do |directory|
        source = define(File.join(directory, 'Source.mpr'), version, home)
        change_page(source, changes)
        text = File.read(export(source, directory))

        expect(text).to include('New label', 'New button')
        expect(text).not_to include('Old')
        expect(widgets(rebuild(directory))).to eq(widgets(source))
      end
    end
  end

  %w[9.6.1 10.24.18 11.12.1].each do |version|
    it "keeps the stored widgets when another one is edited in #{version}" do
      Dir.mktmpdir('mxrb-page-') do |directory|
        source = define(File.join(directory, 'Source.mpr'), version, home)
        change_page(source, changes)
        file = export(source, directory)
        File.write(file, File.read(file).sub('New button', 'Edited'))

        expect(widgets(rebuild(directory))).to eq(replace(widgets(source), 'New button' => 'Edited'))
      end
    end
  end

  it 'keeps the declaration of pages that did not change' do
    { home => 'on_click target: :Go, microflow: :"App.Run"',
      form => 'text_box :reference, attribute: :Reference, caption: "Old label"' }.each do |page, declaration|
      Dir.mktmpdir('mxrb-page-') do |directory|
        source = define(File.join(directory, 'Source.mpr'), '9.6.1', page)

        expect(File.read(export(source, directory))).to include(declaration)
      end
    end
  end
end
# rubocop:enable Metrics/BlockLength
