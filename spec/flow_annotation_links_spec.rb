# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'Annotations linked to loops and merges' do # rubocop:disable Metrics/BlockLength
  around do |example|
    Dir.mktmpdir('mxrb-annotation-links-') do |directory|
      @directory = directory
      example.run
    end
  end

  let(:codec) { Mxrb::IO::BsonCodec }
  let(:exporter) { Mxrb::Exporter.new('input.mpr', @directory) }

  let(:model) do # rubocop:disable Metrics/BlockLength
    path = File.join(@directory, 'App.mpr')
    Mxrb.define(path) do
      mendix_version '10.24.18'
      self.module(:App) do
        entity(:Order) { string :Number }
        microflow(:Looped) do
          annotation 'First step'
          as_node :note
          retrieve_objects 'App.Order', as: :Orders
          loop_over :Orders, as: :Order do
            log_message 'one', node: "'App'"
            as_node :first
            log_message 'two', node: "'App'"
          end
          annotation_flow from: :note, to: :first
          return_value 'true'
        end
        microflow(:Merged) do
          annotation 'Both paths'
          decision('true') do
            on(true) { log_message 'yes', node: "'App'" }
            on(false) { log_message 'no', node: "'App'" }
          end
          log_message 'after', node: "'App'"
          return_value 'true'
        end
      end
    end
    link_note_to_merge(path)
    path
  end

  def link_note_to_merge(path) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
    mpr = Mxrb::IO::MprFile.open(path, readonly: false)
    raw = mpr.all_units.find { mpr.parse_contents(_1)['Name'] == 'Merged' }
    document = mpr.parse_contents(raw)
    ids = codec.parse_array(document.dig('ObjectCollection', 'Objects'))[:items].to_h { [_1['$Type'], _1['$ID']] }
    flows = codec.parse_array(document['Flows'])[:items]
    flows << { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$AnnotationFlow',
               'OriginPointer' => ids.fetch('Microflows$Annotation'),
               'DestinationPointer' => ids.fetch('Microflows$ExclusiveMerge') }
    document['Flows'] = codec.build_array(flows)
    mpr.transaction { mpr.update_unit(raw.fetch('UnitID'), document) }
  ensure
    mpr&.close
  end

  def rebuild_without_originals
    ruby = File.join(@directory, 'ruby')
    Mxrb::Exporter.new(model, ruby, mode: :mendix).export!(parallel: false)
    FileUtils.rm(File.join(ruby, '.mxrb', 'native_units.json'))
    previous = ENV.fetch('MXRB_OUTPUT_PATH', nil)
    ENV['MXRB_OUTPUT_PATH'] = File.join(@directory, 'rebuilt', 'App.mpr')
    load File.join(ruby, 'project.rb')
    ENV.fetch('MXRB_OUTPUT_PATH')
  ensure
    ENV['MXRB_OUTPUT_PATH'] = previous
  end

  def linked_messages(path) # rubocop:disable Metrics/AbcSize
    Mxrb.open(path) do |project|
      project.modules.find { _1.name == 'App' }.microflows.to_h do |flow|
        nodes = exporter.send(:nested_flow_objects, flow.objects).to_h { [_1['$ID'], _1] }
        link = flow.flows.find { _1['$Type'] == 'Microflows$AnnotationFlow' }
        [flow.name, nodes.fetch(link['DestinationPointer']).dig('Action', 'MessageTemplate', 'Text')]
      end
    end
  end

  it 'keeps the flow and its notes through a rebuild from the exported Ruby alone' do
    rebuilt = rebuild_without_originals

    expect(linked_messages(rebuilt)).to eq('Looped' => 'one', 'Merged' => 'after')
    sizes = [model, rebuilt].map do |path|
      Mxrb.open(path) do |project|
        project.modules.find { _1.name == 'App' }.microflows.to_h do |flow|
          [flow.name, exporter.send(:nested_flow_objects, flow.objects).size]
        end
      end
    end
    expect(sizes.last).to eq(sizes.first)
  end

  it 'refuses a note on a merge that leads to no node' do
    merges = %w[a b].map { { '$ID' => _1, '$Type' => 'Microflows$ExclusiveMerge' } }
    note = { '$ID' => 'n', '$Type' => 'Microflows$Annotation' }
    link = { '$Type' => 'Microflows$AnnotationFlow', 'OriginPointer' => 'n', 'DestinationPointer' => 'a' }
    circle = [%w[a b], %w[b a]].map do |from, to|
      { '$Type' => 'Microflows$SequenceFlow', 'OriginPointer' => from, 'DestinationPointer' => to }
    end

    [[link], [link, *circle]].each do |flows|
      expect { exporter.send(:annotation_flow_endpoint_refs, [note, *merges], flows) }
        .to raise_error(Mxrb::SerializationError, /unsupported annotation flow endpoint/)
    end
  end
end
