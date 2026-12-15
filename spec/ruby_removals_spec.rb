# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'Removing what an exported project declares in Ruby' do # rubocop:disable Metrics/BlockLength
  around do |example|
    Dir.mktmpdir('mxrb-removals-') do |directory|
      @directory = directory
      example.run
    end
  end

  let(:model) do # rubocop:disable Metrics/BlockLength
    File.join(@directory, 'App.mpr').tap do |path|
      Mxrb.define(path) do
        mendix_version '10.24.18'
        self.module(:App) do
          module_role :User
          enumeration(:Status) { value :Open, caption: 'Open' }
          constant :Limit, type: :integer, value: '3'
          entity(:Customer) { string :Name }
          entity(:Order) do
            string :Number
            enum :State, enumeration: 'App.Status'
            association 'App.Customer', name: :Order_Customer
          end
          entity(:Draft) { string :Title }
          microflow(:Run) { call_microflow 'App.Step' }
          microflow(:Step) { create_variable :Text, type: :string, value: "'step'" }
          microflow(:Alone) { create_variable :Text, type: :string, value: "'alone'" }
          nanoflow(:Client) { create_variable :Text, type: :string, value: "'client'" }
          folder 'Flows/Used', :Run, :Step
          folder 'Flows/Alone', :Alone
        end
        self.module(:Extra) do
          microflow(:Helper) { call_microflow 'App.Step' }
        end
      end
    end
  end

  let(:ruby) do
    File.join(@directory, 'ruby').tap { Mxrb::Exporter.new(model, _1, mode: :mendix).export!(parallel: false) }
  end

  # Deletes the file that declares an artifact and the line that loads it.
  def remove(file, keep_line: false)
    path = Dir[File.join(ruby, 'modules/**', file)].fetch(0)
    File.delete(path)
    return if keep_line

    Dir[File.join(ruby, 'modules/**/*.rb')].each do |source|
      lines = File.readlines(source)
      File.write(source, lines.reject { _1.include?(%("#{file}")) }.join)
    end
  end

  def edit(file, from, to)
    path = Dir[File.join(ruby, file)].fetch(0)
    source = File.read(path)
    expect(source).to match(from)
    File.write(path, source.sub(from, to))
  end

  def rebuild
    project = File.join(ruby, 'project.rb')
    target = File.join(@directory, 'rebuilt', 'App.mpr')
    previous = ENV.fetch('MXRB_OUTPUT_PATH', nil)
    ENV['MXRB_OUTPUT_PATH'] = target
    load project
    target
  ensure
    ENV['MXRB_OUTPUT_PATH'] = previous
  end

  def names(path)
    Mxrb.open(path) do |project|
      project.modules.flat_map do |mod|
        artifacts = %i[entities associations microflows nanoflows].flat_map { mod.public_send(_1) }
        [mod.name, *artifacts.map(&:name), *(mod.enumerations + mod.constants).map { _1['Name'] }]
      end
    end
  end

  it 'keeps everything when nothing was removed' do
    expect(names(rebuild)).to match_array(names(model))
  end

  it 'takes documents nothing uses out of the model, also from their folder' do
    %w[alone.rb client.rb limit.rb].each { remove(_1) }
    expect(names(model) - names(rebuild)).to contain_exactly('Alone', 'Client', 'Limit')
  end

  it 'names what still uses a removed document' do
    remove('step.rb')
    expect { rebuild }.to raise_error(
      Mxrb::ValidationError,
      /App\.Step is no longer declared in Ruby .* used by microflow App\.Run, microflow Extra\.Helper; .*rename/
    )
    expect(File).not_to exist(File.join(@directory, 'rebuilt', 'App.mpr'))

    remove('run.rb')
    edit('project.rb', /^.*"Extra".*\n/, '')
    expect(names(model) - names(rebuild)).to contain_exactly('Step', 'Run', 'Extra', 'Helper')
  end

  it 'does not leave the old copy of a flow renamed in Ruby' do
    edit('modules/App/**/alone.rb', 'microflow :Alone', 'microflow :Single')
    expect(names(rebuild)).to include('Single').and(satisfy { !_1.include?('Alone') })

    edit('modules/App/**/step.rb', 'microflow :Step', 'microflow :Task')
    expect { rebuild }.to raise_error(Mxrb::ValidationError, /App\.Step is no longer declared/)
  end

  it 'removes entities and associations, and refuses an enumeration still in use' do
    edit('modules/App/**/order.rb', /^  association.*\n/, '')
    remove('draft.rb')
    expect(names(model) - names(rebuild)).to contain_exactly('Order_Customer', 'Draft')

    remove('status.rb')
    expect { rebuild }.to raise_error(Mxrb::ValidationError, /App\.Status .* used by entity App\.Order;/)
  end

  it 'drops the associations of a removed entity' do
    remove('order.rb')
    expect(names(model) - names(rebuild)).to contain_exactly('Order_Customer', 'Order')
  end

  it 'refuses to remove a module whose roles and documents are in use' do
    edit('project.rb', /^.*"App".*\n/, '')
    expect { rebuild }.to raise_error(Mxrb::ValidationError, /App\.Step .* microflow Extra\.Helper/)
  end

  it 'says which line still loads a deleted file' do
    remove('alone.rb', keep_line: true)
    expect { rebuild }.to raise_error(
      Mxrb::ValidationError, /alone\.rb does not exist; .*delete the line that loads it: .*application\.rb:\d+/
    )
  end

  it 'removes nothing for an export that did not list its documents' do
    metadata = File.join(ruby, '.mxrb/semantic_metadata.json')
    values = JSON.parse(File.read(metadata))
    values['modules'].each_value { |mod| mod.delete_if { |key, _| key != 'flows' } }
    File.write(metadata, JSON.generate(values))
    remove('alone.rb')
    edit('modules/App/**/order.rb', /^  association.*\n/, '')
    edit('modules/App/module.rb', /^.*folder.*Alone.*\n/, '')
    expect(names(rebuild)).to match_array(names(model))
  end

  it 'refuses to guess which of two documents with one name was removed' do
    mod = Mxrb::Dsl::ModuleBuilder.new(:App, exported: { 'documents' => { 'Forms$Snippet' => %w[Note Note] } })
    mod.native_document(:Note, type: 'Forms$Snippet', deep_structure: {})
    expect { mod.to_h }.to raise_error(Mxrb::ValidationError, /several documents named Note/)
  end

  it 'lists the first uses of a name and ignores texts and longer names' do
    removals = Mxrb::Writer::Removals.new([], [])
    removals.add('App.Old')
    units = (1..7).map { { 'UnitID' => _1.to_s } }
    documents = units.to_h do |unit|
      [unit, { '$Type' => 'Microflows$Microflow', 'Name' => "Use#{unit['UnitID']}", 'Call' => ['App.Old'] }]
    end
    texts = { 'UnitID' => 'text' }
    documents[texts] = { '$Type' => 'Forms$Page', 'Name' => 'T', 'Documentation' => 'App.Old', 'Page' => 'App.Older' }
    mpr = double(all_units: units + [texts])
    allow(mpr).to receive(:parse_contents) { documents.fetch(_1) }
    modules = Hash.new('App')

    expect { removals.verify!(mpr, modules) }.to raise_error(
      Mxrb::ValidationError, /App\.Use1, .*App\.Use5 and 2 more;/
    )
    allow(mpr).to receive(:all_units).and_return([texts])
    expect { removals.verify!(mpr, modules) }.not_to raise_error
  end
end
