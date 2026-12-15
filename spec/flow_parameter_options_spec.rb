# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'Options of a flow parameter' do # rubocop:disable Metrics/BlockLength
  let(:declared) { { 'IsRequired' => false, 'DefaultValue' => 'false', 'Documentation' => 'Opened to read' } }
  let(:options) { ', required: false, default_value: "false", documentation: "Opened to read"' }

  around do |example|
    Dir.mktmpdir('mxrb-parameters-') do |directory|
      @directory = directory
      example.run
    end
  end

  let(:model) do
    path = File.join(@directory, 'App.mpr')
    Mxrb.define(path) do
      mendix_version '10.24.18'
      self.module(:App) do
        %i[microflow nanoflow].each do |kind|
          public_send(kind, :"Open_#{kind}") do
            parameter :Name, type: :string
            parameter :FromView, type: :boolean, required: false, default_value: 'false',
                                 documentation: 'Opened to read'
            create_variable :State, type: :string, value: "'a'"
          end
        end
      end
    end
    path
  end

  let(:ruby) do
    File.join(@directory, 'ruby').tap { Mxrb::Exporter.new(model, _1, mode: :mendix).export!(parallel: false) }
  end

  def edit_flows(from, to)
    files = Dir[File.join(ruby, 'modules/App/**/open_*flow.rb')]
    expect(files.size).to eq(2)
    files.each do |file|
      source = File.read(file)
      expect(source).to include(from)
      File.write(file, source.sub(from, to))
    end
  end

  def rebuild
    target = File.join(@directory, 'rebuilt', 'App.mpr')
    previous = ENV.fetch('MXRB_OUTPUT_PATH', nil)
    ENV['MXRB_OUTPUT_PATH'] = target
    load File.join(ruby, 'project.rb')
    target
  ensure
    ENV['MXRB_OUTPUT_PATH'] = previous
  end

  def stored(path, name = 'FromView')
    Mxrb.open(path) do |project|
      mod = project.modules.find { _1.name == 'App' }
      (mod.microflows + mod.nanoflows).map do |flow|
        flow.parameters.find { _1['Name'] == name }.slice('IsRequired', 'DefaultValue', 'Documentation')
      end
    end
  end

  it 'stores what Ruby declares and the Studio Pro defaults otherwise' do
    expect(stored(model)).to eq([declared, declared])
    expect(stored(model, 'Name'))
      .to all(eq('IsRequired' => true, 'DefaultValue' => '', 'Documentation' => ''))
  end

  it 'rebuilds them from the exported Ruby alone' do
    edit_flows(options, options)
    FileUtils.rm(File.join(ruby, '.mxrb', 'native_units.json'))
    expect(stored(rebuild)).to eq([declared, declared])
  end

  it 'keeps those of the original when an edited flow does not declare them' do
    edit_flows(options, '')
    edit_flows("'a'", "'b'")
    expect(stored(rebuild)).to eq([declared, declared])
  end

  it 'applies an edit of the options alone' do
    edit_flows(options, ', required: true, default_value: "", documentation: "Always given"')
    expect(stored(rebuild))
      .to all(eq('IsRequired' => true, 'DefaultValue' => '', 'Documentation' => 'Always given'))
  end
end
