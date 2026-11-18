# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require 'mxrb'

# Build the fixture by editing exported application sources, then rebuild it.
# The native matrix checks this edited model and a second unedited round-trip.
# rubocop:disable Metrics/MethodLength
module RubyPageContractEditsFixture
  module_function

  def replace!(path, before, after)
    code = File.read(path)
    raise "expected one source match in #{File.basename(path)}" unless code.scan(before).size == 1

    File.write(path, code.sub(before, after))
  end

  def edit(app)
    editor = File.join(app, 'app/pages/contracts/editor_page.rb')
    replace!(editor, 'name: "Caption"', 'name: "Label"')
    replace!(editor, 'default: "$Caption"', 'default: "$Label"')
    replace!(editor, 'name: "Draft"', 'name: "EditedDraft"')
    replace!(editor, 'page_variable("Draft"', 'page_variable("EditedDraft"')
    replace!(editor, 'argument "Caption", "$Draft"', 'argument "Caption", "$EditedDraft"')
    replace!(editor, "'Default caption'", "'Updated default'")
    replace!(editor, 'autofocus: "Off"', 'autofocus: "AllPlatforms"')
    home = File.join(app, 'app/pages/contracts/home_page.rb')
    replace!(home, 'argument "Caption"', 'argument "Label"')
    replace!(home, 'region "Main" do', "region \"Main\" do\n          snippet \"Shared\", from: \"Contracts.Details\"")
    File.open(home, 'a') { _1.puts "\nContracts::HomePage.rename_widget('RunAsync', to: 'RunNotify')" }
    File.open(File.join(app, 'app/presentation/contracts.rb'), 'a') do |file|
      file.puts <<~SOURCE
        Mxrb::RubyApp::Presentation.snippet "Contracts.Details" do
          text "SharedTitle", caption: "Editable shared content"
          button "OpenFromSnippet", caption: "Open shared editor" do
            on_click page: "Editor" do
              argument "Label", "'Shared caption'"
            end
          end
        end
        Mxrb::RubyApp::Presentation.layout "Contracts.Alternate" do
          placeholder "Main", parameter: "Main"
        end
      SOURCE
    end
  end

  def generate(output)
    Dir.mktmpdir('mxrb-contract-edits-') do |root|
      source = File.join(root, 'source/Contracts.mpr')
      ENV['MXRB_OUTPUT_PATH'] = source
      load File.expand_path('../ruby_page_contracts/project.rb', __dir__)
      app = File.join(root, 'ruby')
      Mxrb::Exporter.new(source, app, mode: :ruby).export!
      edit(app)
      Mxrb::RubyApp.compile(app, output)
    end
  ensure
    ENV['MXRB_OUTPUT_PATH'] = output
  end
end

RubyPageContractEditsFixture.generate(ENV.fetch('MXRB_OUTPUT_PATH'))

# rubocop:enable Metrics/MethodLength
