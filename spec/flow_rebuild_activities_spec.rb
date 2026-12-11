# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'activities a rebuild from Ruby alone has to keep' do # rubocop:disable Metrics/BlockLength
  def define(path) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
    Mxrb.define(path) do # rubocop:disable Metrics/BlockLength
      mendix_version '11.12.1'
      self.module(:App) do # rubocop:disable Metrics/BlockLength
        entity(:Order) do
          string :Number
          boolean :Paid
        end
        microflow(:Fail) { error_event }
        microflow(:Page) do
          parameter :Orders, type: list_of('App.Order')
          return_type :boolean
          list_operation :list_range, :Orders, as: :Part, limit: '10', offset: '$Skip'
          list_operation :list_range, :Orders, as: :Head, limit: '1'
          aggregate :Orders, function: :all, as: :AllPaid, expression: '$currentObject/Paid'
          aggregate :Orders, function: :reduce, as: :Numbers, expression: '$currentResult + $currentObject/Number',
                             initial: "''", returns: :string
          aggregate :Orders, function: :reduce, as: :Last, expression: '$currentObject', initial: 'empty',
                             returns: object_of('App.Order')
          aggregate :Orders, function: :count, as: :Total
          return_value '$AllPaid'
        end
        microflow(:Skipping) do
          return_type :string
          create_variable :State, type: :string, value: "'before'"
          call_microflow 'App.Fail'
          disabled
          return_value '$State'
        end
        microflow(:Retry) do
          return_type :boolean
          create_variable :Retried, type: :boolean, value: 'false'
          call_microflow 'App.Fail'
          as_node :attempt
          rescue_all do
            decision '$Retried' do
              on(true) { return_value 'false' }
              on(false) do
                change_variable :Retried, to: 'true'
                continue_at :attempt
              end
            end
          end
          return_value 'true'
        end
      end
    end
    path
  end

  def flow(path, name)
    Mxrb.open(path) do |project|
      found = project.modules.find { _1.name == 'App' }.microflows.find { _1.name == name }
      project.mpr.parse_contents(project.mpr.unit(found.id))
    end
  end

  def objects(path, name) = flow(path, name).dig('ObjectCollection', 'Objects').grep(Hash)

  def actions(path, name, type)
    objects(path, name).filter_map { _1['Action'] }.select { _1['$Type'] == "Microflows$#{type}" }
  end

  def edges(path, name) # rubocop:disable Metrics/AbcSize
    document = flow(path, name)
    kinds = objects(path, name).to_h do |object|
      [Mxrb::IO::BsonCodec.extract_id(object['$ID']),
       (object.dig('Action', '$Type') || object['$Type']).split('$').last]
    end
    document['Flows'].grep(Hash).map do |edge|
      ends = %w[OriginPointer DestinationPointer].map { kinds.fetch(Mxrb::IO::BsonCodec.extract_id(edge[_1])) }
      [*ends, edge['IsErrorHandler'] == true]
    end.sort_by(&:to_s)
  end

  def stored(path) # rubocop:disable Metrics/AbcSize,Metrics/MethodLength
    {
      ranges: actions(path, 'Page', 'ListOperationsAction').map do |action|
        action.dig('NewOperation', 'CustomRange').slice('LimitExpression', 'OffsetExpression').values
      end,
      aggregates: actions(path, 'Page', 'AggregateAction').map do |action|
        [action['AggregateFunction'], action['UseExpression'], action['Expression'],
         action['ReduceInitialValueExpression'], action.dig('ReduceReturnDataType', '$Type')]
      end,
      disabled: objects(path, 'Skipping').select { _1['Disabled'] == true }.map { _1.dig('Action', '$Type') },
      retry: edges(path, 'Retry')
    }
  end

  def rebuild(root, target)
    previous = ENV.fetch('MXRB_OUTPUT_PATH', nil)
    ENV['MXRB_OUTPUT_PATH'] = target
    load File.join(root, 'project.rb')
    target
  ensure
    ENV['MXRB_OUTPUT_PATH'] = previous
  end

  let(:expected) do
    {
      ranges: [['10', '$Skip'], ['1', '']],
      aggregates: [['All', true, '$currentObject/Paid', nil, nil],
                   ['Reduce', true, '$currentResult + $currentObject/Number', "''", 'DataTypes$StringType'],
                   ['Reduce', true, '$currentObject', 'empty', 'DataTypes$ObjectType'],
                   ['Count', nil, nil, nil, nil]],
      disabled: ['Microflows$MicroflowCallAction'],
      retry: [%w[ChangeVariableAction ExclusiveMerge] << false, %w[CreateVariableAction ExclusiveMerge] << false,
              %w[ExclusiveMerge MicroflowCallAction] << false, %w[ExclusiveSplit ChangeVariableAction] << false,
              %w[ExclusiveSplit EndEvent] << false, %w[MicroflowCallAction EndEvent] << false,
              %w[MicroflowCallAction ExclusiveSplit] << true, %w[StartEvent CreateVariableAction] << false]
    }
  end

  it 'exports and rebuilds a list range, an aggregate expression, a disabled activity and a retry loop' do
    Dir.mktmpdir('mxrb-activities-') do |directory|
      source = define(File.join(directory, 'Source.mpr'))
      expect(stored(source)).to eq(expected)

      root = File.join(directory, 'ruby')
      Mxrb::Exporter.new(source, root).export!
      exported = Dir[File.join(root, 'modules/App/**/*.rb')].map { File.read(_1) }.join
      expect(exported).to include(
        'list_operation :list_range, :Orders, limit: "10", offset: "$Skip", as: :Part',
        'list_operation :list_range, :Orders, limit: "1", as: :Head',
        'aggregate :Orders, function: :all, as: :AllPaid, expression: "$currentObject/Paid"',
        %(expression: "$currentResult + $currentObject/Number", initial: "''", returns: :String),
        'expression: "$currentObject", initial: "empty", returns: object_of("App.Order")',
        "aggregate :Orders, function: :count, as: :Total\n", "disabled\n", 'as_node "join_1"', 'continue_at "join_1"'
      )
      expect(Mxrb.compare(source, rebuild(root, File.join(directory, 'Same.mpr')))).to be_identical

      FileUtils.rm_f(File.join(root, '.mxrb/native_units.json'))
      expect(stored(rebuild(root, File.join(directory, 'Alone.mpr')))).to eq(expected)
    end
  end

  it 'skips a disabled activity in the Ruby runtime' do
    Dir.mktmpdir('mxrb-activities-') do |directory|
      root = File.join(directory, 'ruby')
      Mxrb::Exporter.new(define(File.join(directory, 'Source.mpr')), root, mode: :ruby).export!
      application = Mxrb::RubyApp::Application.new(root)

      expect(application.call_service('App.Skipping', {})).to eq('before')
      application.close
    end
  end

  it 'refuses a range on another list operation and a disabled step without an activity' do
    Dir.mktmpdir('mxrb-activities-') do |directory|
      define_flow = lambda do |&body|
        Mxrb.define(File.join(directory, 'Source.mpr')) do
          mendix_version '11.12.1'
          self.module(:App) { microflow(:Flow, &body) }
        end
      end

      expect { define_flow.call { list_operation :head, :Orders, as: :First, limit: '1' } }
        .to raise_error(ArgumentError, /apply only to the list_range/)
      expect { define_flow.call { list_operation :list_range, :Orders, as: :Part, amount: '1' } }
        .to raise_error(ArgumentError, /apply only to the list_range/)
      expect { define_flow.call { disabled } }.to raise_error(ArgumentError, /disabled requires a preceding activity/)
      expect do
        define_flow.call do
          decision('true') { on(true) { end_flow } }
          disabled
        end
      end.to raise_error(ArgumentError, /disabled requires a preceding activity/)
    end
  end
end
