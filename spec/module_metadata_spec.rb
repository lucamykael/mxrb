# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'module metadata declared in Ruby' do # rubocop:disable Metrics/BlockLength
  def module_documents(path)
    Mxrb.open(path) do |project|
      project.modules.to_h { [_1.name, project.mpr.parse_contents(project.mpr.unit(_1.id))] }
    end
  end

  def define(path) # rubocop:disable Metrics/MethodLength
    Mxrb.define(path) do
      mendix_version '11.12.1'
      self.module(:Theme) do
        sort_index 7
        theme_module
        marketplace package_id: 117_187, guid: 'guid-1', version: '4.1.3', version_guid: 'guid-2'
      end
      self.module(:Local) { marketplace }
      self.module(:Plain) { entity(:Thing) { string :Name } }
    end
    path
  end

  it 'writes the position, the theme flag and the Marketplace origin of a module' do
    Dir.mktmpdir('mxrb-module-') do |directory|
      documents = module_documents(define(File.join(directory, 'Source.mpr')))

      expect(documents.fetch('Theme')).to include(
        'NewSortIndex' => 7.0, 'IsThemeModule' => true, 'FromAppStore' => true,
        'AppStorePackageIdString' => '117187', 'AppStoreGuid' => 'guid-1',
        'AppStoreVersion' => '4.1.3', 'AppStoreVersionGuid' => 'guid-2'
      )
      expect(documents.fetch('Local')).to include('FromAppStore' => true, 'AppStoreGuid' => '')
      expect(documents.fetch('Plain')).to include('FromAppStore' => false)
    end
  end

  it 'exports the metadata and rebuilds it without the native baseline' do
    Dir.mktmpdir('mxrb-module-') do |directory|
      source = define(File.join(directory, 'Source.mpr'))
      root = File.join(directory, 'ruby')
      Mxrb::Exporter.new(source, root).export!
      theme = File.read(File.join(root, 'modules', 'Theme', 'module.rb'))

      expect(theme).to include(
        "  sort_index 7.0\n  theme_module\n  marketplace package_id: \"117187\", guid: \"guid-1\", " \
        'version: "4.1.3", version_guid: "guid-2"'
      )
      expect(File.read(File.join(root, 'modules', 'Local', 'module.rb'))).to include("  marketplace\n")
      expect(File.read(File.join(root, 'modules', 'Plain', 'module.rb'))).not_to include('marketplace', 'theme_module')

      File.delete(File.join(root, '.mxrb', 'native_units.json'))
      rebuilt = File.join(directory, 'Rebuilt.mpr')
      system({ 'MXRB_OUTPUT_PATH' => rebuilt }, RbConfig.ruby, '-Ilib', File.join(root, 'project.rb'), exception: true)
      keys = %w[NewSortIndex IsThemeModule FromAppStore AppStorePackageIdString AppStoreGuid AppStoreVersion
                AppStoreVersionGuid]
      expect(module_documents(rebuilt).transform_values { _1.slice(*keys) })
        .to eq(module_documents(source).transform_values { _1.slice(*keys) })
    end
  end

  it 'writes no position for a module stored without one' do
    exporter = Mxrb::Exporter.new('input.mpr', Dir.mktmpdir)
    mpr = instance_double(Mxrb::IO::MprFile, unit: {}, parse_contents: { 'Name' => 'Old', 'SortIndex' => 3 })
    mod = instance_double(Mxrb::Model::Module, mpr: mpr, id: 'id')

    expect(exporter.send(:module_metadata_lines, mod)).to eq([])
  end
end
