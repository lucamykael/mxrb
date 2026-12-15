# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'Edits of exported access rules' do # rubocop:disable Metrics/BlockLength
  around do |example|
    Dir.mktmpdir('mxrb-access-edits-') do |directory|
      @directory = directory
      example.run
    end
  end

  def define(path, &rules) # rubocop:disable Metrics/MethodLength
    Mxrb.define(path) do
      mendix_version '10.24.18'
      security do
        user_role :User, module_roles: ['App.User']
        file_document_access_rule 'System.User', read: :all, write: %i[Name]
        image_access_rule 'System.User', write: :all
      end
      self.module(:App) do
        module_role :User
        entity :Customer do
          string :Name
        end
        entity :Order do
          string :Number
          string :Note
          string :Secret
          association 'App.Customer', name: :Order_Customer
          instance_eval(&rules)
        end
      end
    end
    path
  end

  let(:rules) { proc { access_rule 'App.User', read: %i[Number Note], write: %i[Note] } }
  let(:model) { define(File.join(@directory, 'App.mpr'), &rules) }
  let(:ruby) do
    File.join(@directory, 'ruby').tap { Mxrb::Exporter.new(model, _1, mode: :mendix).export!(parallel: false) }
  end
  let(:order) { File.join(ruby, 'modules/App/domain/entities/order.rb') }
  let(:security) { File.join(ruby, 'app/security/security.rb') }

  def edit(file, from, to)
    from = Regexp.new(Regexp.escape(from)) if from.is_a?(String)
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

  def rule(path)
    Mxrb.open(path) do |project|
      entity = project.modules.find { _1.name == 'App' }.entities.find { _1.name == 'Order' }
      entity.access_rules.first
    end
  end

  def rights(path)
    stored = rule(path)
    [stored[:default_rights], stored[:members].to_h { [_1[:name], _1[:rights]] }]
  end

  def project_rights(path, key)
    Mxrb.open(path) do |project|
      document = project.all_units.map { project.parse_bson(_1) }.find { _1['$Type'] == 'Security$ProjectSecurity' }
      stored = Mxrb::Model::Entity.parse_access_rule(
        Mxrb::IO::BsonCodec.parse_array(document.dig(key, 'AccessRules'))[:items].first
      )
      [stored[:default_rights], stored[:members].to_h { [_1[:name], _1[:rights]] }]
    end
  end

  it 'applies read: and write: to the stored members and keeps their identity' do
    before = rule(model)
    edit(order, 'read: [:Number, :Note], write: [:Note]', 'read: [:Number, :Note, :Secret], write: [:Number]')

    default, members = rights(rebuild)
    expect(default).to eq('None')
    expect(members).to include('Number' => 'ReadWrite', 'Note' => 'ReadOnly', 'Secret' => 'ReadOnly')
    after = rule(File.join(@directory, 'rebuilt', 'App.mpr'))
    expect(after[:members].map { _1[:id] }).to eq(before[:members].map { _1[:id] })

    expect(rights(rebuild)).to eq([default, members])
  end

  it 'changes the default rights with :all and the rights of every member' do
    edit(order, ', write: [:Note]', ', write: :all')
    expect(rights(rebuild)).to match(['ReadWrite', include('Number' => 'ReadWrite', 'Secret' => 'ReadWrite')])
  end

  it 'takes rights away when read: and write: are removed' do
    edit(order, 'read: [:Number, :Note], write: [:Note], ', '')
    default, members = rights(rebuild)
    expect([default, members.values.uniq]).to eq(['None', ['None']])
  end

  it 'still applies members: when read: and write: were left alone' do
    edit(order, ':rights => "None"', ':rights => "ReadOnly"')
    expect(rights(rebuild).last.values).to eq(%w[ReadOnly ReadWrite ReadOnly None])
  end

  it 'accepts both when they agree and refuses them when they do not' do
    edit(order, ':rights => "ReadWrite"', ':rights => "ReadOnly"')
    edit(order, ', write: [:Note]', '')
    expect(rights(rebuild).last).to include('Note' => 'ReadOnly')

    edit(order, 'read: [:Number, :Note]', 'read: :all')
    expect { rebuild }.to raise_error(Mxrb::ValidationError, /App\.Order for App\.User.*make both say the same/)
  end

  it 'refuses a name the entity does not have and a read: that write: overrules' do
    edit(order, 'write: [:Note]', 'write: [:Note, :Missing]')
    expect { rebuild }.to raise_error(Mxrb::ValidationError, /Missing is not a member of the entity/)

    edit(order, 'read: [:Number, :Note], write: [:Note, :Missing]', 'read: [:Number], write: [:Note]')
    expect { rebuild }.to raise_error(Mxrb::ValidationError, /take it out of write: as well/)
  end

  it 'gives rights to a new attribute and to a new association' do
    added = "  string :Added\n  association 'App.Customer', name: :Order_Payer\n"
    edit(order, '  string :Secret', "#{added}  string :Secret")
    edit(order, 'read: [:Number, :Note]', 'read: [:Number, :Note, :Added, :Order_Payer]')
    expect(rights(rebuild).last).to include('Added' => 'ReadOnly', 'Order_Payer' => 'ReadOnly')
  end

  it 'lists new members with the default rights and drops removed ones' do
    edit(order, 'default_rights: "None"', 'default_rights: "ReadWrite"')
    attributes = "  autonumber :Serial\n  string :Label, calculated: 'App.Calc'\n  string :Added\n"
    edit(order, /^  string :Secret.*\n/, attributes)
    edit(order, /^  association .*\n/, "  association 'App.Customer', name: :Order_Payer\n")
    default, members = rights(rebuild)
    expect(default).to eq('ReadWrite')
    expect(members).to eq(
      'Number' => 'ReadOnly', 'Note' => 'ReadWrite', 'Serial' => 'ReadOnly', 'Label' => 'ReadOnly',
      'Added' => 'ReadWrite', 'Order_Payer' => 'ReadWrite'
    )
  end

  it 'never lets a hand-written rule write a number Mendix generates' do
    path = define(File.join(@directory, 'Own.mpr')) do
      autonumber :Serial
      access_rule 'App.User', write: :all
    end
    expect(rights(path).last).to include('Number' => 'ReadWrite', 'Serial' => 'ReadOnly')
  end

  it 'refuses a hand-written rule that contradicts its own members' do
    members = [{ name: 'Note', rights: 'ReadWrite' }]
    path = File.join(@directory, 'Own.mpr')
    expect do
      define(path) { access_rule 'App.User', write: %i[Note], default_rights: 'None', members: }
    end.not_to raise_error
    expect do
      define(path) { access_rule 'App.User', write: :all, default_rights: 'None', members: }
    end.to raise_error(Mxrb::ValidationError, /ask for different rights/)
  end

  it 'applies read: and write: of the file and image rules of the project' do
    expect(project_rights(model, 'FileDocumentAccess')).to eq(['ReadOnly', { 'Name' => 'ReadWrite' }])
    expect(project_rights(model, 'ImageAccess')).to eq(['ReadWrite', {}])

    edit(security, 'read: :all, write: [:Name]', 'read: :all')
    edit(security, 'read: :all, write: :all', 'read: :all')
    target = rebuild
    expect(project_rights(target, 'FileDocumentAccess')).to eq(['ReadOnly', { 'Name' => 'ReadOnly' }])
    expect(project_rights(target, 'ImageAccess')).to eq(['ReadOnly', {}])
  end

  it 'reads the names of a project rule and refuses options it does not know' do
    builder = Mxrb::Dsl::SecurityBuilder.new
    rule = builder.file_document_access_rule('System.User', read: %i[Size]).last
    expect(rule).to include(default_rights: 'None', members: [{ name: 'Size', rights: 'ReadOnly' }])
    expect { builder.image_access_rule('System.User', reads: :all) }
      .to raise_error(ArgumentError, 'unknown access rule option: reads')
  end
end
