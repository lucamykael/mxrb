# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'Edits of the parameters and return type of an exported flow' do # rubocop:disable Metrics/BlockLength
  around do |example|
    Dir.mktmpdir('mxrb-parameter-edits-') do |directory|
      @directory = directory
      example.run
    end
  end

  let(:model) do
    path = File.join(@directory, 'App.mpr')
    Mxrb.define(path) do
      mendix_version '10.24.18'
      self.module(:App) do
        entity(:Order) { string :Number }
        %i[microflow nanoflow].each do |kind|
          public_send(kind, :"Open_#{kind}") do
            parameter :Name, type: :string
            parameter :Orders, type: list_of('App.Order')
            return_type :string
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
      expect(source).to match(from.is_a?(Regexp) ? from : Regexp.escape(from))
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

  def stored(path)
    Mxrb.open(path) do |project|
      mod = project.modules.find { _1.name == 'App' }
      (mod.microflows + mod.nanoflows).map do |flow|
        flow.parameters.to_h { [_1['Name'], _1['VariableType'].values_at('$Type', 'Entity').compact] }
      end
    end
  end

  def stored_returns(path)
    Mxrb.open(path) do |project|
      mod = project.modules.find { _1.name == 'App' }
      (mod.microflows + mod.nanoflows).map { _1.return_type_document.slice('$ID', '$Type', 'Entity') }
    end
  end

  let(:original) { { 'Name' => ['DataTypes$StringType'], 'Orders' => ['DataTypes$ListType', 'App.Order'] } }

  [false, true].each do |activities| # rubocop:disable Metrics/BlockLength
    context activities ? 'with edited activities' : 'with unchanged activities' do
      before { edit_flows("'a'", "'b'") if activities }

      it 'adds a parameter' do
        edit_flows(/^(\s*)parameter :Name.*\n/, "\\0\\1parameter :Count, type: :integer\n")
        added = original.merge('Count' => ['DataTypes$IntegerType'])
        expect(stored(rebuild)).to eq([added, added])
      end

      it 'changes the type of a parameter' do
        edit_flows('type: :string', 'type: :decimal')
        edit_flows('list_of(', 'object_of(')
        changed = { 'Name' => ['DataTypes$DecimalType'], 'Orders' => ['DataTypes$ObjectType', 'App.Order'] }
        expect(stored(rebuild)).to eq([changed, changed])
      end

      it 'removes a parameter' do
        edit_flows(/^\s*parameter :Name.*\n/, '')
        expect(stored(rebuild)).to eq([original.except('Name')] * 2)
      end

      it 'changes and removes the return type' do
        ids = stored_returns(model).map { _1.fetch('$ID') }
        edit_flows('return_type(:string)', "return_type(list_of('App.Order'))")
        expect(stored_returns(rebuild)).to match(
          ids.map { include('$Type' => 'DataTypes$ListType', 'Entity' => 'App.Order') }
        )

        edit_flows(/^\s*return_type.*\n/, '')
        expect(stored_returns(rebuild).map { _1.fetch('$Type') }).to eq(['DataTypes$VoidType'] * 2)
      end
    end
  end

  it 'keeps the parameters a definition without export metadata does not mention' do
    Mxrb.define(model) do
      mendix_version '10.24.18'
      self.module(:App) do
        microflow(:Open_microflow) { parameter :Count, type: :integer }
      end
    end
    expect(stored(model).first).to eq(original.merge('Count' => ['DataTypes$IntegerType']))
  end

  describe 'stored forms' do # rubocop:disable Metrics/BlockLength
    let(:writer) { Mxrb::Writer.allocate }
    let(:codec) { Mxrb::IO::BsonCodec }

    it 'removes the connections of a removed parameter with it' do
      objects = [{ '$ID' => 'p', '$Type' => 'Microflows$MicroflowParameter', 'Name' => 'Old' },
                 { '$ID' => 'n', '$Type' => 'Microflows$Annotation' },
                 { '$ID' => 'a', '$Type' => 'Microflows$ActionActivity' }]
      flows = %w[p a].map { { '$ID' => "to-#{_1}", 'OriginPointer' => 'n', 'DestinationPointer' => _1 } }
      flow = { 'ObjectCollection' => { 'Objects' => codec.build_array(objects) }, 'Flows' => codec.build_array(flows) }

      kept = writer.send(:without_removed_parameters, flow, { '__mxrb_parameters_removed' => ['Old'] })

      expect(codec.parse_array(kept.dig('ObjectCollection', 'Objects'))[:items].map { _1['$ID'] }).to eq(%w[n a])
      expect(codec.parse_array(kept['Flows'])[:items].map { _1['$ID'] }).to eq(%w[to-a])
      expect(codec.parse_array(flow['Flows'])[:items].size).to eq(2)
    end

    it 'keeps the return type of a flow whose Ruby does not mention it' do
      stored = { 'MicroflowReturnType' => { '$Type' => 'DataTypes$StringType' } }
      void = { 'MicroflowReturnType' => { '$Type' => 'DataTypes$VoidType' } }
      writer.send(:apply_declared_return_type, stored, void)
      expect(stored.dig('MicroflowReturnType', '$Type')).to eq('DataTypes$StringType')
    end

    it 'does not take the reading of a type Ruby has no word for as an edit' do
      binary = { '$Type' => 'DataTypes$BinaryType' }
      read = writer.send(:microflow_data_type_doc, :binary, 'App')

      expect(writer.send(:flow_type_changed?, read, binary)).to be(false)
      expect(writer.send(:flow_type_changed?, { '$Type' => 'DataTypes$StringType' }, binary)).to be(true)
      expect(writer.send(:flow_type_changed?, read, 'Binary')).to be(false)
    end
  end
end
