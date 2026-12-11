# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'an activity that continues on error' do # rubocop:disable Metrics/BlockLength
  def define(path) # rubocop:disable Metrics/MethodLength
    Mxrb.define(path) do
      mendix_version '11.12.1'
      self.module(:App) do
        microflow(:Fail) { error_event }
        microflow(:Tolerant) do
          return_type :string
          create_variable :State, type: :string, value: "'before'"
          call_microflow 'App.Fail'
          continue_on_error
          change_variable :State, to: "'after'"
          return_value :State
        end
      end
    end
    path
  end

  def handling(path) # rubocop:disable Metrics/AbcSize
    Mxrb.open(path) do |project|
      flow = project.modules.find { _1.name == 'App' }.microflows.find { _1.name == 'Tolerant' }
      document = project.mpr.parse_contents(project.mpr.unit(flow.id))
      document.dig('ObjectCollection', 'Objects').grep(Hash)
              .find { _1.dig('Action', '$Type') == 'Microflows$MicroflowCallAction' }.dig('Action', 'ErrorHandlingType')
    end
  end

  it 'keeps the handling through the export, the Ruby runtime and a rebuild after an edit' do
    Dir.mktmpdir('mxrb-continue-') do |directory|
      source = define(File.join(directory, 'Source.mpr'))
      expect(handling(source)).to eq('Continue')

      root = File.join(directory, 'ruby')
      Mxrb::Exporter.new(source, root, mode: :ruby).export!
      file = Dir.glob(File.join(root, 'app', 'services', '**', '*.rb')).find { File.read(_1).include?('Tolerant') }
      text = File.read(file)
      expect(text.scan('continue_on_error').size).to eq(1)

      application = Mxrb::RubyApp::Application.new(root)
      expect(application.call_service('App.Tolerant', {})).to eq('after')
      application.close

      File.write(file, text.sub("'after'", "'edited'"))
      expect(handling(Mxrb::RubyApp.compile(root, File.join(directory, 'Edited.mpr')))).to eq('Continue')
    end
  end

  it 'does not repeat the handling for an activity that declares it in its own line' do
    exporter = Mxrb::Exporter.new('input.mpr', Dir.mktmpdir)
    activity = { 'Action' => { 'ErrorHandlingType' => 'Continue' } }

    expect(exporter.send(:continues_on_error?, activity, 'download_file :File, error: :continue')).to be(false)
    expect(exporter.send(:continues_on_error?, activity, 'call_microflow "App.Fail"')).to be(true)
    expect(exporter.send(:continues_on_error?, { 'Action' => {} }, 'call_microflow "App.Fail"')).to be(false)
  end

  it 'refuses the declaration without an activity before it' do
    Dir.mktmpdir('mxrb-continue-') do |directory|
      path = File.join(directory, 'Source.mpr')
      define_flow = lambda do |&flow|
        Mxrb.define(path) do
          mendix_version '11.12.1'
          self.module(:App) { microflow(:Flow, &flow) }
        end
      end

      expect { define_flow.call { continue_on_error } }.to raise_error(ArgumentError, /requires a preceding activity/)
      expect do
        define_flow.call do
          decision('true') { on(true) { error_event } }
          continue_on_error
        end
      end.to raise_error(ArgumentError, /requires a preceding activity/)
    end
  end
end
