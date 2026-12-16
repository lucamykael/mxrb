# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'paths of a flow that continue at a shared node' do
  def define(path, &flow)
    shared = library
    Mxrb.define(path) do
      mendix_version '11.12.1'
      self.module(:App) do
        instance_exec(&shared)
        microflow(:Shared, &flow)
      end
    end
    path
  end

  let(:library) do
    proc do
      entity(:Item) { string :Name }
      entity(:SpecialItem) { generalizes 'App.Item' }
      microflow(:Fail) { error_event }
      microflow(:Check) do
        parameter :Value, type: :string
        decision("$Value = 'boom'") do
          on(true) { error_event }
          on(false) { end_flow }
        end
      end
    end
  end

  def graph(path, name = 'Shared')
    Mxrb.open(path) do |project|
      flow = project.modules.find { _1.name == 'App' }.microflows.find { _1.name == name }
      document = project.mpr.parse_contents(project.mpr.unit(flow.id))
      objects = document.dig('ObjectCollection', 'Objects').grep(Hash)
      [objects, document.fetch('Flows').grep(Hash)]
    end
  end

  def shape(path)
    objects, flows = graph(path)
    label = objects.to_h do |object|
      [object['$ID'], [object['$Type'].split('$').last, object.dig('Action', 'VariableName')].compact.join(':')]
    end
    flows.map { [label[_1['OriginPointer']], label[_1['DestinationPointer']], _1['IsErrorHandler'] == true] }.sort
  end

  let(:branching) do
    proc do
      parameter :Input, type: :string
      return_type :string
      decision("$Input = 'a'") do
        on(true) do
          create_variable :Result, type: :string, value: "$Input + '!'"
          as_node :tail
          return_value :Result
        end
        on(false) do
          decision("$Input = 'b'") do
            on(true) { continue_at :tail }
            on(false) do
              change_variable :Input, to: "'c'"
              continue_at :tail
            end
          end
        end
      end
    end
  end

  it 'writes one node behind a merge for every path that continues at it' do
    Dir.mktmpdir('mxrb-join-') do |directory|
      source = define(File.join(directory, 'Source.mpr'), &branching)
      objects, flows = graph(source)
      merge = objects.find { _1['$Type'] == 'Microflows$ExclusiveMerge' }

      expect(objects.count { _1.dig('Action', 'VariableName') == 'Result' }).to eq(1)
      expect(flows.count { _1['DestinationPointer'] == merge['$ID'] }).to eq(3)
      expect(Mxrb.validate(source)).to be_valid
    end
  end

  # Both arms of the outer decision end inside the decisions they hold.
  let(:early_or_tail) do
    proc do
      create_variable :Left, type: :string, value: "'l'"
      decision('$Left = $Input') do
        on(true) { return_value "'early'" }
        on(false) do
          create_variable :Result, type: :string, value: "'tail'"
          as_node :tail
          return_value :Result
        end
      end
    end
  end

  let(:late_or_tail) do
    proc do
      create_variable :Right, type: :string, value: "'r'"
      decision('$Right = $Input') do
        on(true) { return_value "'late'" }
        on(false) { continue_at :tail }
      end
    end
  end

  let(:ends_inside_decision) do
    first = early_or_tail
    second = late_or_tail
    proc do
      parameter :Input, type: :string
      return_type :string
      decision("$Input = 'a'") do
        on(true, &first)
        on(false, &second)
      end
    end
  end

  let(:ends_inside_type_decision) do
    first = early_or_tail
    second = late_or_tail
    proc do
      parameter :Input, type: :string
      return_type :string
      create_object 'App.Item', as: :Item
      type_decision :Item do
        on_type('App.SpecialItem', &first)
        otherwise(&second)
      end
    end
  end

  %i[ends_inside_decision ends_inside_type_decision].each do |flow|
    it "rebuilds a flow that #{flow.to_s.tr('_', ' ')} with a shared node" do
      Dir.mktmpdir('mxrb-join-') do |directory|
        source = define(File.join(directory, 'Source.mpr'), &public_send(flow))
        root = File.join(directory, 'ruby')
        Mxrb::Exporter.new(source, root).export!
        file = Dir.glob(File.join(root, 'modules', '**', '*.rb')).find { File.read(_1).include?('continue_at') }
        rebuilt = File.join(directory, 'Rebuilt.mpr')
        stub_const('ENV', ENV.to_h.merge('MXRB_OUTPUT_PATH' => rebuilt))
        File.write(file, File.read(file).sub("'tail'", "'edited'"))
        load File.join(root, 'project.rb')

        expect(File.read(file).scan('continue_at').size).to eq(1)
        expect(graph(rebuilt).first.filter_map { _1.dig('Action', 'InitialValue') }).to include("'edited'")
        expect(shape(rebuilt)).to eq(shape(source))
      end
    end
  end

  let(:converging) do
    proc do
      parameter :Input, type: :string
      return_type :string
      decision("$Input = 'a'") do
        on(true) { return_value "'early'" }
        on(false) do
          call_microflow 'App.Check', pass: { 'App.Check.Value' => '$Input' }
          rescue_all { continue_at :tail }
          decision("$Input = 'b'") do
            on(true) { return_value "'plain'" }
            on(false) do
              create_variable :Result, type: :string, value: "$Input + '!'"
              as_node :tail
              return_value :Result
            end
          end
        end
      end
    end
  end

  it 'exports the shared node once, runs every path and rebuilds the same graph after an edit' do
    Dir.mktmpdir('mxrb-join-') do |directory|
      source = define(File.join(directory, 'Source.mpr'), &converging)
      root = File.join(directory, 'ruby')
      Mxrb::Exporter.new(source, root, mode: :ruby).export!
      file = Dir.glob(File.join(root, 'app', 'services', '**', '*.rb')).find { File.read(_1).include?('continue_at') }
      text = File.read(file)

      expect(text.scan('create_variable :Result').size).to eq(1)
      expect(text).to include('continue_at "join_1"', 'as_node "join_1"')
      application = Mxrb::RubyApp::Application.new(root)
      results = %w[a b z boom].map { application.call_service('App.Shared', { 'Input' => _1 }) }
      application.close
      expect(results).to eq(%w[early plain z! boom!])

      File.write(file, text.sub("'plain'", "'edited'"))
      edited = Mxrb::RubyApp.compile(root, File.join(directory, 'Edited.mpr'))
      expect(shape(edited)).to eq(shape(source))
    end
  end

  it 'lets an error path continue at a node of the main path, first or after its own steps' do # rubocop:disable Metrics/BlockLength
    Dir.mktmpdir('mxrb-join-') do |directory|
      source = define(File.join(directory, 'Source.mpr')) do
        parameter :Input, type: :string
        return_type :string
        decision("$Input = 'a'") do
          on(true) do
            call_microflow 'App.Fail'
            rescue_all { continue_at :tail }
            call_microflow 'App.Fail'
            rescue_all do
              change_variable :Input, to: "'handled'"
              continue_at :tail
            end
            change_variable :Input, to: "'main'"
            create_variable :Result, type: :string, value: '$Input'
            as_node :tail
            return_value :Result
          end
          on(false) { return_value :Input }
        end
      end
      objects, flows = graph(source)
      merge = objects.find { _1['$Type'] == 'Microflows$ExclusiveMerge' }
      arrivals = flows.select { _1['DestinationPointer'] == merge['$ID'] }

      expect(arrivals.map { _1['IsErrorHandler'] == true }).to contain_exactly(true, false, false)
      expect(objects.count { _1.dig('Action', 'VariableName') == 'Result' }).to eq(1)
    end
  end

  it 'joins the error path declared at the flow root' do
    Dir.mktmpdir('mxrb-join-') do |directory|
      direct = define(File.join(directory, 'Direct.mpr')) do
        create_variable :Result, type: :string, value: "'x'"
        as_node :tail
        call_microflow 'App.Fail'
        rescue_all { continue_at :tail }
      end
      stepped = define(File.join(directory, 'Stepped.mpr')) do
        create_variable :Result, type: :string, value: "'x'"
        as_node :tail
        call_microflow 'App.Fail'
        rescue_all do
          change_variable :Result, to: "'y'"
          continue_at :tail
        end
      end

      expect(shape(direct)).to include(['ActionActivity', 'ExclusiveMerge', true])
      expect(shape(stepped)).to include(['ActionActivity', 'ExclusiveMerge', false])
      expect(shape(stepped).count(&:last)).to eq(1)
    end
  end

  it 'refuses a path that continues at a node nobody declared' do
    Dir.mktmpdir('mxrb-join-') do |directory|
      expect do
        define(File.join(directory, 'Source.mpr')) do
          create_variable :Result, type: :string, value: "'x'"
          continue_at :nowhere
        end
      end.to raise_error(Mxrb::ValidationError, /continue_at references an unknown flow node: nowhere/)
    end
  end

  it 'refuses an empty reference and a loop body that starts by continuing elsewhere' do
    Dir.mktmpdir('mxrb-join-') do |directory|
      expect { define(File.join(directory, 'Empty.mpr')) { continue_at '' } }
        .to raise_error(ArgumentError, /cannot be empty/)
      expect do
        define(File.join(directory, 'Source.mpr')) do
          create_list 'System.User', as: :Users
          loop_over :Users, as: :User do
            continue_at :inside
            delete :User
            as_node :inside
          end
        end
      end.to raise_error(Mxrb::ValidationError, /continue_at needs a preceding step/)
    end
  end

  it 'finds no shared node behind a merge that leads nowhere or back to itself' do
    exporter = Mxrb::Exporter.new('input.mpr', Dir.mktmpdir)
    merge = { '$ID' => 'merge', '$Type' => 'Microflows$ExclusiveMerge' }

    expect(exporter.send(:join_target, 'merge', {}, { 'merge' => merge })).to be_nil
    expect(exporter.send(:join_target, 'merge', { 'merge' => [{ to: 'merge' }] }, { 'merge' => merge })).to be_nil
  end
end
