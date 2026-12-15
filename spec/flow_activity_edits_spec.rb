# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'Edits of the options of an exported activity' do # rubocop:disable Metrics/BlockLength
  around do |example|
    Dir.mktmpdir('mxrb-activity-edits-') do |directory|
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
        microflow(:Work) do
          parameter :Text, type: :string
          log_message 'one', node: "'App'"
          log_message 'two', node: "'App'"
          disabled
          commit :Order
          continue_on_error
          import_xml :Text, mapping: 'App.IM', as: :Read, result_entity: 'App.Order', content_type: :json,
                            error: :continue
        end
      end
    end
    path
  end

  let(:ruby) do
    File.join(@directory, 'ruby').tap { Mxrb::Exporter.new(model, _1, mode: :mendix).export!(parallel: false) }
  end

  def edit(from, to)
    file = Dir[File.join(ruby, 'modules/App/**/work*.rb')].first
    source = File.read(file)
    expect(source).to match(from)
    File.write(file, source.sub(from, to))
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

  # [disabled, error handling] of: log one, log two, commit, import
  def states(path)
    Mxrb.open(path) do |project|
      flow = project.modules.find { _1.name == 'App' }.microflows.first
      flow.objects.select { _1['Action'] }.map { [_1['Disabled'] == true, _1.dig('Action', 'ErrorHandlingType')] }
    end
  end

  let(:original) { [[false, 'Rollback'], [true, 'Rollback'], [false, 'Continue'], [false, 'Continue']] }

  it 'applies what is added to an activity' do
    edit(/^(\s*)log_message "one".*\n/, "\\0\\1disabled\n\\1continue_on_error\n")
    expect(states(rebuild)).to eq([[true, 'Continue'], *original.drop(1)])
  end

  it 'applies what is taken out of an activity' do
    edit(/^\s*disabled\n/, '')
    edit(/^\s*continue_on_error\n/, '')
    edit(/, error: :continue/, '')
    expect(states(rebuild)).to eq([[false, 'Rollback']] * 4)
  end

  it 'keeps what an export that did not write these options leaves out' do
    ruby
    metadata = Dir[File.join(ruby, '.mxrb', '**', '*')].select { File.file?(_1) }
                                                       .select { File.read(_1).include?('activity_options') }
    expect(metadata.size).to eq(1)
    File.write(metadata.first, File.read(metadata.first).gsub('activity_options', 'unknown'))
    edit(/^\s*disabled\n/, '')
    edit(/^\s*continue_on_error\n/, '')
    expect(states(rebuild)).to eq(original)
  end

  it 'keeps an activity without stored error handling as it is' do
    writer = Mxrb::Writer.allocate
    generated = { 'Action' => { '$Type' => 'A', 'ErrorHandlingType' => 'Rollback' } }
    writer.send(:preserve_flow_object_metadata, generated, { '$ID' => 'x', 'Action' => { '$Type' => 'A' } })
    expect(generated).to eq('$ID' => 'x', 'Action' => { '$Type' => 'A' })
  end
end
