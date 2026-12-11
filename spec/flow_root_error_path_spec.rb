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

  def root_graph(version: '11.12.1', &flow) # rubocop:disable Metrics/MethodLength, Metrics/AbcSize
    Dir.mktmpdir('mxrb-root-error-') do |directory|
      path = File.join(directory, 'Source.mpr')
      Mxrb.define(path) do
        mendix_version version
        self.module(:App) do
          microflow(:Fail) { error_event }
          microflow(:Root, &flow)
        end
      end
      Mxrb.open(path) do |project|
        flow = project.modules.find { _1.name == 'App' }.microflows.find { _1.name == 'Root' }
        document = project.mpr.parse_contents(project.mpr.unit(flow.id))
        objects = document.dig('ObjectCollection', 'Objects').grep(Hash)
        types = objects.to_h { [_1['$ID'], _1['$Type'].split('$').last] }
        edges = document.fetch('Flows').grep(Hash).map { [types[_1['OriginPointer']], types[_1['DestinationPointer']]] }
        [objects, edges]
      end
    end
  end

  it 'builds decisions, notes and nested error paths inside a root error path' do
    objects, edges = root_graph do
      parameter :Input, type: :string
      call_microflow 'App.Fail'
      rescue_all do
        annotation 'Why this fails'
        log_message 'failed', level: :error
        call_microflow 'App.Fail'
        rescue_all { error_event }
        decision("$Input = 'a'") do
          on(true) { change_variable :Input, to: "'b'" }
          on(false) { error_event }
        end
      end
    end

    expect(objects.map { _1['$Type'].split('$').last }).to include('ExclusiveSplit', 'Annotation', 'ExclusiveMerge')
    expect(objects.count { _1['$Type'] == 'Microflows$ActionActivity' && _1['Action'].nil? }).to eq(0)
    expect(edges).to include(%w[ActionActivity ExclusiveSplit], %w[ExclusiveMerge EndEvent])
    expect(edges.count { _1 == %w[ActionActivity ErrorEvent] }).to eq(1)
  end

  it 'keeps a custom error path without rollback from Mendix 7 on' do
    handling = lambda do |version|
      objects, = root_graph(version:) do
        call_microflow 'App.Fail'
        rescue_all { error_event }
      end
      objects.filter_map { _1.dig('Action', 'ErrorHandlingType') }.first
    end

    expect(handling.call('7.5.0')).to eq('CustomWithoutRollBack')
    expect(handling.call('6.10.8')).to eq('Custom')
  end
end
