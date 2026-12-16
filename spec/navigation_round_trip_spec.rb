# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

# rubocop:disable Metrics/BlockLength
RSpec.describe 'navigation through a project.rb round trip' do
  def writer(version)
    Mxrb::Writer.allocate.tap { _1.instance_variable_set(:@definition, { version: }) }
  end

  def menu_item(version, previous: nil, **item)
    writer(version).send(:navigation_menu_item_doc, { caption: { 'en_US' => 'Item' }, **item }, previous:)
  end

  def stored_item(fields)
    profile = Mxrb::Model::NavigationProfile.new(
      'Menu' => { 'Items' => [2, { '$Type' => 'Menus$MenuItem', **fields }] }
    )
    profile.menu_items.first
  end

  def text(value = 'Title')
    { '$Type' => 'Texts$Text', 'Items' => [2, { 'LanguageCode' => 'en_US', 'Text' => value }] }
  end

  describe 'reading a stored menu item' do
    it 'names a popup and a disabled button' do
      item = stored_item('Action' => { 'DisabledDuringExecution' => true,
                                       'FormSettings' => { 'Form' => 'App.Home', 'Location' => 'Popup' } })

      expect(item).to include(page: 'App.Home', location: 'Popup', disabled_during_execution: true)
    end

    it 'distinguishes an empty title from no title' do
      empty = { '$Type' => 'Microflows$TextTemplate', 'Text' => { '$Type' => 'Texts$Text', 'Items' => [2] } }

      expect(stored_item('Action' => { 'FormSettings' => { 'Form' => 'A.B', 'TitleOverride' => empty } }))
        .to include(title: {})
      expect(stored_item('Action' => { 'FormSettings' => { 'Form' => 'A.B', 'TitleOverride' => nil } }))
        .not_to include(:title)
    end

    it 'reads a title stored as a template, as a text or under its legacy name' do
      template = { 'Text' => text }

      [{ 'TitleOverride' => template }, { 'TitleOverride' => text }, { 'FormTitle' => text }].each do |settings|
        expect(stored_item('Action' => { 'FormSettings' => settings }))
          .to include(title: { 'en_US' => 'Title' })
      end
    end

    it 'leaves the default settings of a microflow out' do
      item = stored_item('Action' => { 'MicroflowSettings' => {
                           'Microflow' => 'App.Run', 'FormValidations' => 'All', 'ProgressBar' => 'None',
                           'Asynchronous' => false, 'UseAllPages' => false,
                           'ConfirmationInfo' => nil, 'ProgressMessage' => nil
                         } })

      expect(item.keys).to contain_exactly(:caption, :microflow, :items)
    end

    it 'names the settings of a microflow that differ from the default' do
      item = stored_item('Action' => { 'MicroflowSettings' => {
                           'Microflow' => 'App.Run', 'FormValidations' => 'None', 'ProgressBar' => 'Blocking',
                           'Asynchronous' => true, 'UseAllPages' => true, 'ProgressMessage' => text('Wait'),
                           'ConfirmationInfo' => { 'Question' => text('Sure?'), 'ProceedButtonCaption' => text('Yes'),
                                                   'CancelButtonCaption' => text('No') }
                         } })

      expect(item).to include(
        form_validations: 'None', progress_bar: 'Blocking', asynchronous: true, use_all_pages: true,
        progress_message: { 'en_US' => 'Wait' },
        confirmation: { question: { 'en_US' => 'Sure?' }, proceed: { 'en_US' => 'Yes' }, cancel: { 'en_US' => 'No' } }
      )
    end

    it 'reads every kind of icon' do
      expect(stored_item('Icon' => { '$Type' => 'Forms$GlyphIcon', 'Code' => 57_377 })[:icon]).to eq(57_377)
      expect(stored_item('Icon' => { '$Type' => 'Forms$IconCollectionIcon', 'Image' => 'A.B.c' })[:icon])
        .to eq(collection: 'A.B.c')
      expect(stored_item('Icon' => { '$Type' => 'Forms$ImageIcon', 'Image' => 'A.B.c' })[:icon]).to eq(image: 'A.B.c')
    end
  end

  describe 'writing a menu item' do
    it 'stores a popup and a disabled button' do
      action = menu_item('7.5.0', page: 'App.Home', location: 'Popup', disabled_during_execution: true).fetch('Action')

      expect(action).to include('DisabledDuringExecution' => true)
      expect(action.fetch('FormSettings')).to include('Form' => 'App.Home', 'Location' => 'Popup')
    end

    it 'stores no location unless one is declared' do
      expect(menu_item('11.12.1', page: 'App.Home').dig('Action', 'FormSettings')).not_to include('Location')
    end

    it 'stores a title as each version expects it' do
      modern = menu_item('11.12.1', page: 'A.B', title: {}).dig('Action', 'FormSettings', 'TitleOverride')
      recent = menu_item('10.24.18', page: 'A.B', title: { 'en_US' => 'T' }).dig('Action', 'FormSettings')
      middle = menu_item('9.6.1', page: 'A.B', title: { 'en_US' => 'T' }).dig('Action', 'FormSettings')
      legacy = menu_item('7.5.0', page: 'A.B', title: { 'en_US' => 'T' }).dig('Action', 'FormSettings')

      expect(modern).to include('$Type' => 'Microflows$TextTemplate')
      expect(recent.dig('TitleOverride', 'Text', 'Items', 1)).to include('LanguageCode' => 'en_US', 'Text' => 'T')
      expect(middle.dig('TitleOverride', '$Type')).to eq('Texts$Text')
      expect(legacy.dig('FormTitle', '$Type')).to eq('Texts$Text')
      expect(legacy).not_to include('TitleOverride')
    end

    it 'keeps what a declaration leaves out of the stored item' do
      prior = { 'DisabledDuringExecution' => true,
                'FormSettings' => { 'Location' => 'Popup', 'TitleOverride' => { 'Kept' => true } } }
      action = menu_item('11.12.1', page: 'A.B', previous: { 'Action' => prior }).fetch('Action')

      expect(action).to include('DisabledDuringExecution' => true)
      expect(action.fetch('FormSettings')).to include('Location' => 'Popup', 'TitleOverride' => { 'Kept' => true })
    end

    it 'keeps the stored fields of an item that Ruby does not describe' do
      item = menu_item('5.21.4', previous: { 'Documentation' => '', 'Icon' => { 'Code' => 1 } })

      expect(item).to include('Documentation' => '', 'Icon' => nil)
    end

    it 'lets a declaration replace the stored values' do
      prior = { 'DisabledDuringExecution' => true, 'FormSettings' => { 'Location' => 'Popup' } }
      action = menu_item('7.5.0', page: 'A.B', location: 'Content', disabled_during_execution: false,
                                  previous: { 'Action' => prior }).fetch('Action')

      expect(action).to include('DisabledDuringExecution' => false)
      expect(action.fetch('FormSettings')).to include('Location' => 'Content')
    end

    it 'stores the defaults of a microflow' do
      action = menu_item('7.5.0', microflow: 'App.Run').fetch('Action')

      expect(action.fetch('MicroflowSettings')).to include(
        'Microflow' => 'App.Run', 'FormValidations' => 'All', 'ProgressBar' => 'None', 'Asynchronous' => false
      )
      expect(action).not_to include('DisabledDuringExecution')
    end

    it 'stores the declared settings of a microflow' do
      action = menu_item(
        '7.5.0', microflow: 'App.Run', form_validations: 'None', progress_bar: 'Blocking', asynchronous: true,
                 use_all_pages: true, disabled_during_execution: true, progress_message: { 'en_US' => 'Wait' },
                 confirmation: { question: { 'en_US' => 'Sure?' }, proceed: { 'en_US' => 'Yes' },
                                 cancel: { 'en_US' => 'No' } }
      ).fetch('Action')
      settings = action.fetch('MicroflowSettings')

      expect(action).to include('DisabledDuringExecution' => true)
      expect(settings).to include('FormValidations' => 'None', 'ProgressBar' => 'Blocking',
                                  'Asynchronous' => true, 'UseAllPages' => true)
      expect(settings.dig('ProgressMessage', '$Type')).to eq('Texts$Text')
      expect(settings.dig('ConfirmationInfo', '$Type')).to eq('Forms$ConfirmationInfo')
    end

    it 'keeps the stored settings of a microflow' do
      prior = { 'MicroflowSettings' => { 'ProgressBar' => 'Blocking', 'OutputMappings' => [3] } }
      settings = menu_item('7.5.0', microflow: 'App.Run', previous: { 'Action' => prior })
                 .dig('Action', 'MicroflowSettings')

      expect(settings).to include('ProgressBar' => 'Blocking', 'OutputMappings' => [3], 'Microflow' => 'App.Run')
    end

    it 'stores an image icon' do
      expect(menu_item('5.21.4', icon: { image: 'A.Images.c' }).fetch('Icon'))
        .to include('$Type' => 'Forms$ImageIcon', 'Image' => 'A.Images.c')
    end

    it 'keeps the identity of a stored image icon' do
      item = menu_item('5.21.4', icon: { image: 'A.Images.c' }, previous: { 'Icon' => { '$ID' => 'kept' } })

      expect(item.fetch('Icon')).to include('$ID' => 'kept')
    end
  end

  describe 'the application title of a profile' do
    def profile(previous)
      writer('7.5.0').send(:navigation_profile_doc, { name: 'Responsive', app_title: { 'en_US' => 'New' } }, previous:)
    end

    it 'stays under the name the stored profile uses' do
      document = profile('ApplicationTitle' => 'Old')

      expect(document).to include('ApplicationTitle' => 'New')
      expect(document).not_to include('AppTitle')
    end

    it 'is a translatable text otherwise' do
      expect(profile({}).dig('AppTitle', '$Type')).to eq('Texts$Text')
    end
  end

  it 'rejects an option a menu item does not have' do
    expect { Mxrb::Dsl::NavigationMenuItemBuilder.new('Home', popup: true) }
      .to raise_error(ArgumentError, /unknown navigation item option :popup/)
  end

  it 'declares the options on nested items too' do
    builder = Mxrb::Dsl::NavigationMenuItemBuilder.new('Parent')
    builder.item('Child', page: 'App.Home', location: 'Popup')

    expect(builder.to_h.fetch(:items).first).to include(location: 'Popup', page: 'App.Home')
  end

  context 'with a whole project' do
    def define(name, dir, location: nil)
      path = File.join(dir, name, 'app.mpr')
      FileUtils.mkdir_p(File.dirname(path))
      define_project(path, location ? { location: } : {})
    end

    def define_project(path, options)
      Mxrb.define(path) do
        mendix_version '11.12.1'
        self.module(:App) { page(:Home) { text 'message', caption: 'Text' } }
        navigation do
          profile :Responsive, home_page: 'App.Home' do
            item 'Home', page: 'App.Home', title: {}, disabled_during_execution: true,
                         icon: { collection: 'App.Icons.home' }, **options
          end
        end
      end && path
    end

    it 'exports the options of a menu item to Ruby and reads them back' do
      Dir.mktmpdir do |dir|
        source = define('source', dir)
        exported = File.join(dir, 'ruby')
        Mxrb::Exporter.new(source, exported, mode: :mendix).export!

        expect(File.read(File.join(exported, 'app', 'navigation', 'navigation.rb')))
          .to include('title: {}', 'disabled_during_execution: true', 'icon: {collection: "App.Icons.home"}')
      end
    end

    it 'rebuilds the options of a menu item without a difference' do
      Dir.mktmpdir do |dir|
        source = define('source', dir, location: 'Popup')
        exported = File.join(dir, 'ruby')
        rebuilt = File.join(dir, 'rebuilt', 'app.mpr')
        FileUtils.mkdir_p(File.dirname(rebuilt))
        Mxrb::Exporter.new(source, exported, mode: :mendix).export!
        begin
          ENV['MXRB_OUTPUT_PATH'] = rebuilt
          load File.join(exported, 'project.rb')
        ensure
          ENV.delete('MXRB_OUTPUT_PATH')
        end

        expect(Mxrb.compare(source, rebuilt).differences).to be_empty
      end
    end

    it 'reports a menu item changed in the stored navigation document' do
      Dir.mktmpdir do |dir|
        left = define('left', dir)
        right = define('right', dir, location: 'Popup')

        expect(Mxrb.compare(left, right).differences.join("\n")).to match(/navigation\.document\..*Location/)
        expect(Mxrb.compare(left, left).differences).to be_empty
      end
    end
  end

  describe 'a sort item stored by a generator' do
    let(:codec) { Mxrb::Forms::MprCodec.new }

    def sort_item(fields)
      { '$ID' => 'ignored', '$Type' => 'Forms$GridSortItem', 'AttributeRef' => nil, **fields }
    end

    it 'does not take its direction from SortDirection' do
      node = codec.decode(sort_item('SortDirection' => 'Descending'))

      expect(codec.encode(node)).not_to include('SortOrder' => 'Descending')
    end

    it 'keeps the direction of SortOrder' do
      expect(codec.encode(codec.decode(sort_item('SortOrder' => 'Descending')))).to include('SortOrder' => 'Descending')
    end

    it 'has no other name for the field' do
      property = Mxrb::Forms::Catalog.for('11.12.1').fetch_type('GridSortItem').fetch_property('sortDirection')

      expect(Mxrb::Forms::StorageNaming.candidates(property)).to eq(%w[SortOrder])
    end
  end

  describe 'the actions of menu items' do
    let(:targets) do
      proc do
        page(:Home) { title 'Home' }
        page(:Other) { title 'Other' }
        microflow(:Run) { end_flow }
        nanoflow(:Show) { end_flow }
        nanoflow(:Hide) { end_flow }
      end
    end

    def build(path, targets, &items)
      Mxrb.define(path) do
        mendix_version '11.12.1'
        self.module(:App, &targets)
        self.module(:App) { menu(:Main, &items) }
        navigation { profile(:Responsive, kind: 'Responsive', home_page: 'App.Home', &items) }
      end
      path
    end

    let(:items) do
      proc do
        item 'Show', nanoflow: 'App.Show', disabled_during_execution: true, progress_bar: 'Blocking',
                     progress_message: { 'en_US' => 'Wait' }
        item 'Home', page: 'App.Home', close_pages: 2, disabled_during_execution: true, title: { 'en_US' => 'T' }
        item({ 'pt_BR' => 'Rodar' }, microflow: 'App.Run')
        item('More', disabled_during_execution: true) { item 'Nested', nanoflow: 'App.Hide' }
        item 'Leave'
      end
    end

    def stored_items(path)
      Mxrb.open(path) do |project|
        documents = project.all_units.map { project.parse_bson(_1) }
        menu = documents.find { _1['$Type'] == 'Menus$MenuDocument' }['ItemCollection']
        navigation = documents.find { _1['$Type'] == 'Navigation$NavigationDocument' }
        [menu, navigation.fetch('Profiles').grep(Hash).first.fetch('Menu')].map { _1.fetch('Items').grep(Hash) }
      end
    end

    def rebuild(source, directory)
      root = File.join(directory, 'ruby')
      Mxrb::Exporter.new(source, root).export!
      Dir.glob(File.join(root, '**', '{main,navigation}.rb')).each do |file|
        File.write(file, yield(File.read(file))) if block_given?
      end
      rebuilt = File.join(directory, 'Rebuilt.mpr')
      stub_const('ENV', ENV.to_h.merge('MXRB_OUTPUT_PATH' => rebuilt))
      load File.join(root, 'project.rb')
      rebuilt
    end

    it 'rebuilds every action as it was stored' do
      Dir.mktmpdir('mxrb-menu-') do |directory|
        source = build(File.join(directory, 'Source.mpr'), targets, &items)
        # An action Ruby does not describe, and the mappings of a nanoflow.
        Mxrb.open(source, readonly: false) do |project|
          project.all_units.each do |unit|
            document = project.parse_bson(unit)
            menu = document['ItemCollection'] || document['Profiles']&.grep(Hash)&.first&.fetch('Menu')
            next unless menu

            stored = menu.fetch('Items').grep(Hash)
            stored.first['Action']['ParameterMappings'] = [2, { '$ID' => SecureRandom.uuid, 'Argument' => '1' }]
            stored.last['Action'] = { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$SignOutClientAction' } if
              document['Profiles']
            project.mpr.update_unit(unit.fetch('UnitID'), document)
          end
        end

        rebuilt = rebuild(source, directory)

        expect(stored_items(rebuilt)).to eq(stored_items(source))
        expect(Mxrb.compare(source, rebuilt)).to be_identical
      end
    end

    it 'applies edits of one item and leaves the others alone' do
      Dir.mktmpdir('mxrb-menu-') do |directory|
        source = build(File.join(directory, 'Source.mpr'), targets, &items)
        rebuilt = rebuild(source, directory) do |text|
          text.gsub('nanoflow: "App.Show"', 'nanoflow: "App.Hide"')
              .sub(/^( *)item "Show"/, "\\1item \"New\"\n\\1item \"Show\"")
              .sub('microflow: "App.Run"', 'page: "App.Other"')
        end

        stored_items(rebuilt).zip(stored_items(source)).each do |after, before|
          expect(after.map { _1.dig('Action', '$Type').split('$').last })
            .to eq(%w[NoAction CallNanoflowClientAction FormAction FormAction NoAction NoAction])
          expect(after[1].fetch('Action')).to eq(before[0].fetch('Action').merge('Nanoflow' => 'App.Hide'))
          expect(after[2]).to eq(before[1])
          expect(after[3].dig('Action', 'FormSettings', 'Form')).to eq('App.Other')
          expect(after.last(2)).to eq(before.last(2))
        end
      end
    end

    it 'exports the navigation as it is stored now, with the menu only Ruby names' do
      Dir.mktmpdir('mxrb-menu-') do |directory|
        path = File.join(directory, 'Source.mpr')
        Mxrb.define(path) do
          mendix_version '11.12.1'
          self.module(:App) { page(:Home) { title 'Home' } }
          navigation do
            profile(:Responsive, kind: 'Responsive', home_page: 'App.Home', menu: 'App.Main') do
              item 'Home', page: 'App.Home'
            end
          end
        end
        Mxrb.open(path, readonly: false) do |project|
          unit = project.all_units.find { project.parse_bson(_1)['$Type'] == 'Navigation$NavigationDocument' }
          document = project.parse_bson(unit)
          profile = document.fetch('Profiles').grep(Hash).first
          profile['HomePage']['Page'] = 'App.Changed'
          profile['Menu']['Items'].grep(Hash).first['Action']['FormSettings']['Form'] = 'App.Moved'
          project.mpr.update_unit(unit.fetch('UnitID'), document)
        end

        Mxrb::Exporter.new(path, File.join(directory, 'ruby')).export!

        expect(File.read(File.join(directory, 'ruby', 'app', 'navigation', 'navigation.rb')))
          .to include('home_page: "App.Changed"', 'menu: "App.Main"', 'item "Home", page: "App.Moved"')
      end
    end

    it 'does nothing when an item loses its target and keeps an action Ruby does not describe' do
      page = { '$Type' => 'Forms$FormAction', 'FormSettings' => { 'Form' => 'App.Home' } }
      other = { '$ID' => 'kept', '$Type' => 'Forms$SignOutClientAction', 'DisabledDuringExecution' => true }

      expect(menu_item('11.12.1', previous: { 'Action' => page }).dig('Action', '$Type')).to eq('Forms$NoAction')
      expect(menu_item('11.12.1', previous: { 'Action' => other }).fetch('Action')).to eq(other)
    end
  end
end
# rubocop:enable Metrics/BlockLength
