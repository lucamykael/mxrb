# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'a generation that fails' do # rubocop:disable Metrics/BlockLength
  def define(path, version: '11.12.1', target: nil)
    Mxrb.define(path) do
      mendix_version version
      self.module(:App) do
        microflow(:Flow) do
          create_variable :State, type: :string, value: "'ready'"
          continue_at target if target
        end
      end
    end
  end

  def files(directory)
    Dir.glob('**/*', base: directory).select { File.file?(File.join(directory, _1)) }
       .to_h { [_1, File.binread(File.join(directory, _1))] }
  end

  it 'leaves no project behind' do
    Dir.mktmpdir('mxrb-failed-') do |directory|
      %w[9.6.1 11.12.1].each do |version|
        path = File.join(directory, version, 'App.mpr')

        expect { define(path, version:, target: :nowhere) }.to raise_error(Mxrb::ValidationError, /unknown flow node/)
        expect(Dir.children(File.dirname(path))).to eq([])
      end
    end
  end

  it 'keeps an output that was already there' do
    Dir.mktmpdir('mxrb-failed-') do |directory|
      path = File.join(directory, 'App.mpr')
      define(path)

      expect { define(path, target: :nowhere) }.to raise_error(Mxrb::ValidationError, /unknown flow node/)
      expect(Mxrb.open(path) { |project| project.modules.map(&:name) }).to include('App')
    end
  end

  it 'keeps every file of a v2 package that was already there' do
    Dir.mktmpdir('mxrb-failed-') do |directory|
      path = File.join(directory, 'App.mpr')
      define(path)
      Mxrb::IO::MprFile.open(path).then do |mpr|
        mpr.migrate_storage_format!(:v2)
        mpr.close
      end
      before = files(directory)
      expect(before.keys).to include('App.mpr', a_string_ending_with('.mxunit'))

      expect { define(path, target: :nowhere) }.to raise_error(Mxrb::ValidationError, /unknown flow node/)
      expect(files(directory)).to eq(before)
    end
  end
end
