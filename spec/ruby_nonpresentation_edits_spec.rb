# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable Metrics/BlockLength, Metrics/MethodLength, Metrics/AbcSize
RSpec.describe 'Exported Ruby edits outside presentation' do
  def fixture(path)
    Mxrb.define(path) do
      mendix_version '11.12.1'
      self.module(:Audit) do
        entity(:Customer) { string :Name, length: 50 }
        entity(:Order) do
          string :Number
          association 'Audit.Customer', name: :Order_Customer, cardinality: :many_to_one,
                                        storage_format: :Column
        end
        rule(:Check) do
          return_type :boolean
          return_value 'true'
        end
        microflow(:Notify) { show_message 'Original server message' }
        nanoflow(:NotifyClient) { show_message 'Original client message' }
        page(:Home) { text :Title, caption: 'Audit home' }
        page(:Alternate) { text :Title, caption: 'Alternate home' }
      end
      navigation { profile :Responsive, home_page: 'Audit.Home' }
    end
  end

  def replace_native(value, key, before, after)
    case value
    when Hash
      count = value[key] == before ? 1 : 0
      value[key] = after if count.positive?
      count + value.values.sum { replace_native(_1, key, before, after) }
    when Array then value.sum { replace_native(_1, key, before, after) }
    else 0
    end
  end

  def expected_edit(path, edit)
    type, name, key, before, after = edit
    Mxrb.open(path, readonly: false) do |project|
      candidates = project.all_units.filter_map do |unit|
        doc = project.parse_bson(unit)
        [unit.fetch('UnitID'), doc] if doc['$Type'] == type && (name.nil? || doc['Name'] == name)
      end
      expect(candidates.size).to eq(1)
      id, document = candidates.first
      expect(replace_native(document, key, before, after)).to eq(1)
      project.mpr.update_unit(id, document)
    end
  end

  def reexport(root, built)
    again = File.join(root, 'again')
    Mxrb::Exporter.new(built, again, mode: :ruby).export!
    rebuilt = Mxrb::RubyApp.compile(again, File.join(root, 'second/Audit.mpr'))
    expect(Mxrb.compare(built, rebuilt)).to be_identical
  end

  [
    ['domain length', 'models/audit/customer.rb', 'length: 50', 'length: 80',
     ['DomainModels$DomainModel', nil, 'Length', 50, 80]],
    ['association storage', 'models/audit/order.rb', 'storage_format: :Column', 'storage_format: :Table',
     ['DomainModels$DomainModel', nil, 'StorageFormat', 'Column', 'Table']],
    ['rule result', 'services/audit/check.rb', 'return_value "true"', 'return_value "false"',
     ['Microflows$Rule', 'Check', 'ReturnValue', 'true', 'false']],
    ['microflow message', 'services/audit/notify.rb', 'Original server message', 'Edited server message',
     ['Microflows$Microflow', 'Notify', 'Text', 'Original server message', 'Edited server message']],
    ['nanoflow message', 'services/audit/notify_client_nanoflow.rb', 'Original client message', 'Edited client message',
     ['Microflows$Nanoflow', 'NotifyClient', 'Text', 'Original client message', 'Edited client message']]
  ].each do |label, file, from, to, native_edit|
    it "applies #{label} exactly and retains it after a second conversion" do
      Dir.mktmpdir do |root|
        source = File.join(root, 'source/Audit.mpr')
        fixture(source)
        FileUtils.cp_r(File.dirname(source), File.join(root, 'expected'))
        expected = File.join(root, 'expected/Audit.mpr')
        expected_edit(expected, native_edit)
        app = File.join(root, 'ruby')
        Mxrb::Exporter.new(source, app, mode: :ruby).export!
        path = File.join(app, 'app', file)
        code = File.read(path)
        expect(code.scan(from).size).to eq(1)
        File.write(path, code.sub(from, to))
        built = Mxrb::RubyApp.compile(app, File.join(root, 'built/Audit.mpr'))
        expect(Mxrb.compare(expected, built)).to be_identical
        reexport(root, built)
      end
    end
  end

  it 'applies navigation declared on an exported page without rewriting its widgets' do
    Dir.mktmpdir do |root|
      source = File.join(root, 'source/Audit.mpr')
      fixture(source)
      app = File.join(root, 'ruby')
      Mxrb::Exporter.new(source, app, mode: :ruby).export!
      page = File.join(app, 'app/pages/audit/alternate_page.rb')
      File.open(page, 'a') { _1.puts "\nAudit::AlternatePage.navigation(caption: 'Alternate', home: true)" }
      built = Mxrb::RubyApp.compile(app, File.join(root, 'built/Audit.mpr'))
      Mxrb.open(built) do |project|
        profile = project.navigation.profiles.first
        expect(profile.home_page).to eq('Audit.Alternate')
        expect(profile.menu_items)
          .to include(a_hash_including(page: 'Audit.Alternate', caption: { 'en_US' => 'Alternate' }))
      end
      before = Mxrb.open(source) { _1.modules.first.pages.to_h { |item| [item.name, item.raw_document] } }
      after = Mxrb.open(built) { _1.modules.first.pages.to_h { |item| [item.name, item.raw_document] } }
      expect(after).to eq(before)
      reexport(root, built)
    end
  end
end
# rubocop:enable Metrics/BlockLength, Metrics/MethodLength, Metrics/AbcSize
