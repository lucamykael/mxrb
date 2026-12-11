# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'error paths declared at the root of a flow' do # rubocop:disable Metrics/BlockLength
  def error_origins(&flow) # rubocop:disable Metrics/MethodLength
    Dir.mktmpdir('mxrb-root-error-') do |directory|
      path = File.join(directory, 'Source.mpr')
      Mxrb.define(path) do
        mendix_version '11.12.1'
        self.module(:App) do
          microflow(:Fail) { error_event }
          microflow(:Root, &flow)
        end
      end
      origins(path)
    end
  end

  def origins(path) # rubocop:disable Metrics/AbcSize
    Mxrb.open(path) do |project|
      flow = project.modules.find { _1.name == 'App' }.microflows.find { _1.name == 'Root' }
      document = project.mpr.parse_contents(project.mpr.unit(flow.id))
      names = document.dig('ObjectCollection', 'Objects').grep(Hash).to_h { [_1['$ID'], name(_1)] }
      document.fetch('Flows').grep(Hash).select { _1['IsErrorHandler'] == true }
              .map { [names[_1['OriginPointer']], names[_1['DestinationPointer']]] }
    end
  end

  def name(object)
    action = object['Action'] || {}
    action['MicroflowCall']&.fetch('Microflow') || action['Value'] || object['$Type'].split('$').last
  end

  it 'starts each error path at the step declared right before it' do
    result = error_origins do
      create_variable :State, type: :string, value: "'new'"
      call_microflow 'App.Fail'
      rescue_all { change_variable :State, to: "'first'" }
      call_microflow 'App.Root'
      rescue_all(rollback: true) { change_variable :State, to: "'second'" }
      change_variable :State, to: "'done'"
    end

    expect(result).to contain_exactly(['App.Fail', "'first'"], ['App.Root', "'second'"])
  end

  it 'keeps an error path declared before every step on the last step' do
    result = error_origins do
      rescue_all { change_variable :State, to: "'handled'" }
      rescue_all { change_variable :State, to: "'ignored'" }
      create_variable :State, type: :string, value: "'new'"
      call_microflow 'App.Fail'
      rescue_all { change_variable :State, to: "'own'" }
      rescue_all { change_variable :State, to: "'repeated'" }
      change_variable :State, to: "'done'"
    end

    expect(result).to contain_exactly(['App.Fail', "'own'"], ["'done'", "'handled'"])
  end

  it 'keeps a flow that declares only an error path' do
    result = error_origins { rescue_all { error_event } }

    expect(result).to eq([%w[StartEvent ErrorEvent]])
  end
end
