# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'layer dependency lint rule' do # rubocop:disable Metrics/BlockLength
  def analyze # rubocop:disable Metrics/MethodLength, Metrics/AbcSize
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'layers.mpr')
      Mxrb.define(path) do
        mendix_version '10.18.0'
        self.module(:Shop) do
          entity(:Order) { before_commit microflow: 'Shop.INT_Push' }
          entity(:Audit) { before_commit microflow: 'Shop.Check' }
          page :Home
          microflow(:Check) do
            call_microflow 'Shop.INT_Push'
            show_page 'Shop.Home'
          end
          microflow(:INT_Push) {}
          microflow(:API_Open) do
            show_page 'Shop.Home'
            show_page 'Shop.Home'
          end
          nanoflow(:Direct) { call_microflow 'Shop.INT_Push' }
          nanoflow(:Indirect) { call_microflow 'Shop.Check' }
        end
      end
      Mxrb.open(path) { |project| yield project.analyze, project.semantic_index }
    end
  end

  it 'reports the dependencies the architecture forbids, once per pair of artifacts' do
    analyze do |report, _index|
      found = report.diagnostics.select { _1.rule == :forbidden_layer_dependency }

      expect(found.map(&:message)).to contain_exactly(
        'domain entity Shop.Order depends on infrastructure microflow Shop.INT_Push',
        'presentation nanoflow Shop.Direct depends on infrastructure microflow Shop.INT_Push',
        'infrastructure microflow Shop.API_Open depends on presentation page Shop.Home'
      )
      expect(found.map(&:severity).uniq).to eq([:warning])
      direct = found.find { _1.artifacts.first.name == 'Direct' }
      expect(direct.artifacts.map(&:qualified_name)).to eq(%w[Shop.Direct Shop.INT_Push])
      expect(direct.metadata).to eq(from: :presentation, to: :infrastructure)
      expect(report).to be_valid
    end
  end

  it 'places each artifact in the layer its exported file belongs to' do
    layers = Mxrb::Semantic::Layers
    artifact = lambda do |kind, name, type = nil|
      Mxrb::Semantic::Artifact.new(id: name, qualified_name: "Shop.#{name}", kind:, module_name: 'Shop',
                                   name:, unit_id: nil, path: [], metadata: { bson_type: type })
    end

    expect(layers.classify(artifact.call(:attribute, 'Total'))).to eq(:domain)
    expect(layers.classify(artifact.call(:enumeration, 'Status', 'Enumerations$Enumeration'))).to eq(:domain)
    expect(layers.classify(artifact.call(:snippet, 'Header', 'Forms$Snippet'))).to eq(:presentation)
    expect(layers.classify(artifact.call(:java_action, 'Hash', 'JavaActions$JavaAction'))).to eq(:application)
    expect(layers.classify(artifact.call(:microflow, 'DS_Orders'))).to eq(:application)
    expect(layers.classify(artifact.call(:microflow, 'API_Orders'))).to eq(:infrastructure)
    service = artifact.call(:consumed_o_data_service, 'Erp', 'Rest$ConsumedODataService')
    expect(layers.classify(service)).to eq(:infrastructure)
    expect(layers.classify(artifact.call(:module, 'Shop'))).to be_nil
    expect(layers.forbidden?(artifact.call(:entity, 'Remote'), service)).to be(false)
    expect(layers.forbidden?(artifact.call(:module, 'Shop'), service)).to be(false)
    expect(layers.forbidden?(artifact.call(:page, 'Home'), service)).to be(true)
  end
end
