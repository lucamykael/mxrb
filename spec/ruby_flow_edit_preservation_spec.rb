# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable Metrics/BlockLength
RSpec.describe 'Flow edits preserve native diagram storage' do
  def read_flow(path)
    Mxrb.open(path) do |project|
      flow = project.modules.first.nanoflows.first
      JSON.parse(JSON.generate(project.mpr.parse_contents(project.mpr.unit(flow.id))))
    end
  end

  def change_flow(path)
    Mxrb.open(path, readonly: false) do |project|
      flow = project.modules.first.nanoflows.first
      raw = project.mpr.parse_contents(project.mpr.unit(flow.id))
      yield raw
      project.mpr.update_unit(flow.id, raw)
    end
  end

  def replace_text(value, before, after)
    case value
    when Hash
      value.each { |key, item| item == before ? value[key] = after : replace_text(item, before, after) }
    when Array then value.each { replace_text(_1, before, after) }
    end
  end

  it 'changes one message without changing native order, edge geometry, identities or omitted defaults' do
    Dir.mktmpdir do |root|
      source = File.join(root, 'source/Flows.mpr')
      Mxrb.define(source) do
        mendix_version '10.24.18.103793'
        self.module(:App) do
          nanoflow(:Notify) do
            show_message 'Original message'
            show_message 'Unchanged message'
          end
        end
      end
      change_flow(source) do |raw|
        raw['ObjectCollection']['Objects'] = [3, *raw['ObjectCollection']['Objects'].grep(Hash).reverse]
        edges = raw['Flows'].grep(Hash).reverse
        edges.each do |edge|
          edge['CaseValues'] = [2]
          edge['Line']['OriginControlVector'] = '15;10'
          edge['Line']['DestinationControlVector'] = '-30;5'
        end
        raw['Flows'] = [3, *edges]
        raw['ReturnVariableName'] = ''
        raw.delete('UseListParameterByReference')
      end
      expected = read_flow(source)
      replace_text(expected, 'Original message', 'Changed message')
      app = File.join(root, 'ruby')
      Mxrb::Exporter.new(source, app, mode: :ruby).export!
      path = File.join(app, 'app/services/app/notify_nanoflow.rb')
      code = File.read(path)
      expect(code.scan('Original message').size).to eq(1)
      File.write(path, code.sub('Original message', 'Changed message'))
      built = Mxrb::RubyApp.compile(app, File.join(root, 'built/Flows.mpr'))
      expect(read_flow(built)).to eq(expected)
      again = File.join(root, 'again')
      Mxrb::Exporter.new(built, again, mode: :ruby).export!
      second = Mxrb::RubyApp.compile(again, File.join(root, 'second/Flows.mpr'))
      expect(read_flow(second)).to eq(expected)
    end
  end
end
# rubocop:enable Metrics/BlockLength
