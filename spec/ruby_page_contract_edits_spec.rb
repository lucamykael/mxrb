# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable Metrics/BlockLength
RSpec.describe 'Editing exported page contracts' do
  around do |example|
    Dir.mktmpdir do |root|
      @root = root
      @source = File.join(root, 'source/Contracts.mpr')
      previous = ENV['MXRB_OUTPUT_PATH']
      begin
        ENV['MXRB_OUTPUT_PATH'] = @source
        load File.expand_path('fixtures/ruby_page_contracts/project.rb', __dir__)
      ensure
        ENV['MXRB_OUTPUT_PATH'] = previous
      end
      @app = File.join(root, 'ruby')
      Mxrb::Exporter.new(@source, @app, mode: :ruby).export!
      example.run
    end
  end

  def edit(page)
    path = File.join(@app, "app/pages/contracts/#{page}_page.rb")
    File.write(path, yield(File.read(path)))
  end

  def compile = Mxrb::RubyApp.compile(@app, File.join(@root, 'built/Contracts.mpr'))

  def document(path, name)
    Mxrb.open(path) do |project|
      mod = project.modules.find { _1.name == 'Contracts' }
      mod.pages.find { _1.name == name }.raw_document
    end
  end

  it 'renames a parameter and variable together with their callers and preserves the next cycle' do
    edit('editor') do |source|
      source.sub('name: "Caption"', 'name: "Label"').gsub('$Caption', '$Label')
            .sub('name: "Draft"', 'name: "EditedDraft"').sub('page_variable("Draft"', 'page_variable("EditedDraft"')
            .gsub('$Draft', '$EditedDraft').sub("'Default caption'", "'Updated default'")
            .sub('autofocus: "Off"', 'autofocus: "AllPlatforms"')
    end
    edit('home') { _1.sub('argument "Caption"', 'argument "Label"') }
    built = compile
    raw = document(built, 'Editor')
    expect(raw['Parameters'].grep(Hash).map { _1['Name'] }).to eq(['Label'])
    expect(raw['Variables'].grep(Hash).first).to include('Name' => 'EditedDraft', 'DefaultValue' => '$Label')
    expect(raw['Autofocus']).to eq('AllPlatforms')
    expect(JSON.generate(document(built, 'Home'))).to include('Contracts.Editor.Label')
    again = File.join(@root, 'again')
    Mxrb::Exporter.new(built, again, mode: :ruby).export!
    rebuilt = Mxrb::RubyApp.compile(again, File.join(@root, 'second/Contracts.mpr'))
    expect(Mxrb.compare(built, rebuilt)).to be_identical
  end

  it 'rejects a renamed parameter while a caller still refers to the old name' do
    edit('editor') { _1.sub('name: "Caption"', 'name: "Label"').gsub('$Caption', '$Label') }
    expect { compile }.to raise_error(Mxrb::RubyApp::PageEdits::UnsupportedEdit, /update callers and bindings/)
    expect(document(@source, 'Editor')['Parameters'].grep(Hash).first['Name']).to eq('Caption')
  end

  it 'rejects removing a variable while a local input still uses it' do
    edit('editor') { _1.sub('name: "Draft"', 'name: "EditedDraft"').gsub('$Draft', '$EditedDraft') }
    expect { compile }.to raise_error(Mxrb::RubyApp::PageEdits::UnsupportedEdit, /Editor.Draft/)
  end

  it 'adds a snippet call with the same typed syntax used by native page declarations' do
    presentation = File.join(@app, 'app/presentation/contracts.rb')
    File.open(presentation, 'a') do |file|
      file.puts '\n' unless File.read(presentation).end_with?("\n")
      file.puts 'Mxrb::RubyApp::Presentation.snippet("Contracts.Details") { text "Heading", caption: "Details" }'
    end
    edit('home') do |source|
      source.sub('region "Main" do', "region \"Main\" do\n" \
        '          snippet "Shared", from: "Contracts.Details", class_name: "shared-block"')
    end
    built = compile
    raw = document(built, 'Home')
    expect(JSON.generate(raw)).to include('"Form":"Contracts.Details"')
    expect(JSON.generate(raw)).to include('"Class":"shared-block"')
    again = File.join(@root, 'again')
    Mxrb::Exporter.new(built, again, mode: :ruby).export!
    rebuilt = Mxrb::RubyApp.compile(again, File.join(@root, 'second/Contracts.mpr'))
    expect(Mxrb.compare(built, rebuilt)).to be_identical
  end
  it 'updates a snippet caller in the same compilation as a renamed page parameter' do
    path = File.join(@app, 'app/presentation/contracts.rb')
    File.open(path, 'a') do |file|
      file.puts <<~SOURCE
        Mxrb::RubyApp::Presentation.snippet "Contracts.Caller" do
          button "OpenEditor", caption: "Open" do
            on_click page: "Editor" do
              argument "Caption", "'Shared caller'"
            end
          end
        end
      SOURCE
    end
    first = compile
    @app = File.join(@root, 'again')
    Mxrb::Exporter.new(first, @app, mode: :ruby).export!
    edit('editor') { _1.sub('name: "Caption"', 'name: "Label"').gsub('$Caption', '$Label') }
    edit('home') { _1.sub('argument "Caption"', 'argument "Label"') }
    path = File.join(@app, 'app/presentation/contracts.rb')
    File.write(path, File.read(path).sub('argument "Caption"', 'argument "Label"'))
    built = Mxrb::RubyApp.compile(@app, File.join(@root, 'updated/Contracts.mpr'))
    Mxrb.open(built) do |project|
      caller = project.modules.find { _1.name == 'Contracts' }.presentation_documents.find { _1[:name] == 'Caller' }
      expect(JSON.generate(caller.fetch(:doc))).to include('Contracts.Editor.Label')
    end
  end
  it 'removes an unreferenced snippet variable after another export' do
    path = File.join(@app, 'app/presentation/contracts.rb')
    File.open(path, 'a') do |file|
      file.puts <<~SOURCE
        Mxrb::RubyApp::Presentation.snippet "Contracts.State", variables: [
          { name: "Draft", type: { kind: "string" }, default: "''" }
        ] do
          text "Title", caption: "State"
        end
      SOURCE
    end
    first = compile
    @app = File.join(@root, 'again')
    Mxrb::Exporter.new(first, @app, mode: :ruby).export!
    path = File.join(@app, 'app/presentation/contracts.rb')
    code = File.read(path)
    updated = code.sub(/variables:\s*\[.*?\]/m, 'variables: []')
    expect(updated).not_to eq(code)
    code = updated
    File.write(path, code)
    built = Mxrb::RubyApp.compile(@app, File.join(@root, 'updated/Contracts.mpr'))
    Mxrb.open(built) do |project|
      snippet = project.modules.find { _1.name == 'Contracts' }.presentation_documents.find { _1[:name] == 'State' }
      expect(snippet.fetch(:doc).fetch('Variables').grep(Hash)).to be_empty
    end
  end
end
# rubocop:enable Metrics/BlockLength
