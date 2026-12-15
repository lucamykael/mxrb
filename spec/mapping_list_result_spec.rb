# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'An import mapping that returns a list' do # rubocop:disable Metrics/BlockLength
  def define(path) # rubocop:disable Metrics/MethodLength
    Mxrb.define(path) do
      mendix_version '10.24.18'
      self.module(:App) do
        entity(:Order) { string :Number }
        microflow(:Read) do
          parameter :Text, type: :string
          import_xml :Text, mapping: 'App.IM_Order', as: :Orders, result_entity: 'App.Order', result_list: true,
                            content_type: :json
          import_xml :Text, mapping: 'App.IM_Order', as: :First, result_entity: 'App.Order', content_type: :json
          call_rest method: :get, location: 'https://example.test/orders', result_mapping: 'App.IM_Order',
                    as: :Remote, result_entity: 'App.Order', result_list: true
          call_rest method: :get, location: 'https://example.test/order', result_mapping: 'App.IM_Order',
                    as: :RemoteFirst, result_entity: 'App.Order'
        end
      end
    end
  end

  def results(path)
    Mxrb.open(path) do |project|
      flow = project.modules.find { _1.name == 'App' }.microflows.first
      flow.objects.filter_map { _1.dig('Action', 'ResultHandling') }.to_h do |result|
        [result['ResultVariableName'], result['VariableType'].values_at('$Type', 'Entity')]
      end
    end
  end

  it 'keeps the type of its result through a rebuild from the exported Ruby alone' do
    Dir.mktmpdir('mxrb-mapping-list-') do |directory|
      model = File.join(directory, 'App.mpr')
      define(model)
      list = ['DataTypes$ListType', 'App.Order']
      object = ['DataTypes$ObjectType', 'App.Order']
      expected = { 'Orders' => list, 'First' => object, 'Remote' => list, 'RemoteFirst' => object }
      expect(results(model)).to eq(expected)

      ruby = File.join(directory, 'ruby')
      Mxrb::Exporter.new(model, ruby, mode: :mendix).export!(parallel: false)
      source = File.read(Dir[File.join(ruby, 'modules/App/**/read*.rb')].first)
      expect(source.scan('result_list: true').size).to eq(2)

      FileUtils.rm(File.join(ruby, '.mxrb', 'native_units.json'))
      previous = ENV.fetch('MXRB_OUTPUT_PATH', nil)
      ENV['MXRB_OUTPUT_PATH'] = File.join(directory, 'rebuilt', 'App.mpr')
      load File.join(ruby, 'project.rb')
      expect(results(ENV.fetch('MXRB_OUTPUT_PATH'))).to eq(expected)
    ensure
      ENV['MXRB_OUTPUT_PATH'] = previous
    end
  end
end
