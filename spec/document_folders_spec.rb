# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'document folders declared in Ruby' do # rubocop:disable Metrics/BlockLength
  def define(path, &folders) # rubocop:disable Metrics/MethodLength
    Mxrb.define(path) do
      mendix_version '11.12.1'
      self.module(:Sales) do
        entity(:Order) { string :Number }
        microflow(:Approve) { end_flow }
        microflow(:Reject) { end_flow }
        microflow(:Audit) { end_flow }
        instance_eval(&folders)
      end
    end
    path
  end

  # Folder path of every document and folder of the module, by name.
  def placement(path, parent = nil, prefix = [], mpr = nil) # rubocop:disable Metrics/AbcSize
    return Mxrb.open(path) { |project| placement(path, project.modules.first.id, [], project.mpr) } unless mpr

    mpr.children_of(parent).each_with_object({}) do |raw, found|
      name = mpr.parse_contents(raw)['Name'].to_s
      found[name] = prefix.join('/') if %w[Documents Folders].include?(raw['ContainmentName'])
      found.merge!(placement(path, raw.fetch('UnitID'), [*prefix, name], mpr)) if raw['ContainmentName'] == 'Folders'
    end
  end

  let(:folders) do
    proc do
      folder 'Decisions/Final', :Approve
      folder 'Decisions/Final', :Reject, :Approve
      folder 'Archive'
      folder ['Archive', 'In/Out'], :Audit
    end
  end

  it 'creates the folders and places each named document in its own' do
    Dir.mktmpdir('mxrb-folders-') do |directory|
      placed = placement(define(File.join(directory, 'Source.mpr'), &folders))

      expect(placed).to include(
        'Decisions' => '', 'Final' => 'Decisions', 'Archive' => '',
        'Approve' => 'Decisions/Final', 'Reject' => 'Decisions/Final', 'Audit' => 'Archive/In/Out',
        'In/Out' => 'Archive'
      )
    end
  end

  it 'exports the folders, rebuilds them without the baseline and moves a document when its line changes' do
    Dir.mktmpdir('mxrb-folders-') do |directory|
      source = define(File.join(directory, 'Source.mpr'), &folders)
      root = File.join(directory, 'ruby')
      Mxrb::Exporter.new(source, root).export!
      module_file = File.join(root, 'modules', 'Sales', 'module.rb')
      text = File.read(module_file)
      expect(text).to include('folder "Decisions/Final", :Approve', 'folder "Decisions/Final", :Reject',
                              "folder \"Archive\"\n", "folder \"Decisions\"\n",
                              'folder ["Archive", "In/Out"], :Audit')

      File.write(module_file, text.sub('folder "Decisions/Final", :Reject', 'folder "Archive", :Reject'))
      moved = File.join(directory, 'Moved.mpr')
      system({ 'MXRB_OUTPUT_PATH' => moved }, RbConfig.ruby, '-Ilib', File.join(root, 'project.rb'), exception: true)
      expect(placement(moved)).to include('Reject' => 'Archive', 'Approve' => 'Decisions/Final')

      File.write(module_file, text)
      File.delete(File.join(root, '.mxrb', 'native_units.json'))
      rebuilt = File.join(directory, 'Rebuilt.mpr')
      system({ 'MXRB_OUTPUT_PATH' => rebuilt }, RbConfig.ruby, '-Ilib', File.join(root, 'project.rb'), exception: true)
      expect(placement(rebuilt)).to eq(placement(source))
    end
  end

  it 'refuses a malformed path and a document the module does not have' do
    Dir.mktmpdir('mxrb-folders-') do |directory|
      path = File.join(directory, 'Source.mpr')

      expect { define(path) { folder '' } }.to raise_error(ArgumentError, /invalid folder path/)
      expect { define(path) { folder 'A//B', :Approve } }.to raise_error(ArgumentError, /invalid folder path/)
      expect { define(path) { folder [], :Approve } }.to raise_error(ArgumentError, /invalid folder path/)
      expect { define(path) { folder 'A', :Missing } }
        .to raise_error(Mxrb::ValidationError, /folder A names a document the module does not have: Missing/)
    end
  end

  it 'tells two documents that share a name apart by kind' do
    Dir.mktmpdir('mxrb-folders-') do |directory|
      shared = proc do
        constant :Approve, type: :string, value: 'yes'
        folder 'Flows', microflow: :Approve
        folder 'Settings', constant: %i[Approve]
      end
      source = define(File.join(directory, 'Source.mpr'), &shared)
      root = File.join(directory, 'ruby')
      Mxrb::Exporter.new(source, root).export!

      expect(File.read(File.join(root, 'modules', 'Sales', 'module.rb')))
        .to include('folder "Flows", microflow: :Approve', 'folder "Settings", constant: :Approve')
      expect { define(File.join(directory, 'Vague.mpr')) { constant(:Audit, type: :string) && folder('A', :Audit) } }
        .to raise_error(Mxrb::ValidationError, /folder A: Audit names more than one document; say which \(.*constant/)
      expect { define(File.join(directory, 'Missing.mpr')) { folder 'A', page: :Audit } }
        .to raise_error(Mxrb::ValidationError, /does not have: page Audit/)
    end
  end

  it 'gives each declared folder one of the documents that share a name and a kind' do
    writer = Mxrb::Writer.allocate
    moves = []
    mpr = instance_double(Mxrb::IO::MprFile)
    allow(mpr).to receive(:relocate_unit) { |id, container_uuid:, **| moves << [id, container_uuid] }
    unit = ->(id, container) { { 'UnitID' => id, 'ContainerID' => container } }

    writer.send(:place_folder_members, mpr, [unit.call('one', 'root'), unit.call('two', 'root')], %w[a])
    writer.send(:place_folder_members, mpr, [unit.call('three', 'b'), unit.call('four', 'root')], %w[a b])
    writer.send(:place_folder_members, mpr, [unit.call('five', 'a'), unit.call('six', 'a')], %w[a])

    expect(moves).to eq([%w[one a], %w[two a], %w[four a]])
  end
end
