# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable Metrics/BlockLength
RSpec.describe 'Creating shared presentation resources through exported Ruby' do
  %w[5.21.4 6.10.8 7.5.0 7.17.0 9.6.1.29396 10.24.0.73019 11.12.1].each do |version|
    it "keeps newly created layout and snippet content in Mendix #{version}" do
      Dir.mktmpdir do |root|
        source = File.join(root, 'source/Shared.mpr')
        Mxrb.define(source) do
          mendix_version version
          self.module(:App) { page(:Home) { text :Title, caption: 'Home' } }
        end
        app = File.join(root, 'ruby')
        Mxrb::Exporter.new(source, app, mode: :ruby).export!
        File.open(File.join(app, 'app/presentation/app.rb'), 'a') do |file|
          file.puts <<~RUBY
            Mxrb::RubyApp::Presentation.snippet "App.AddedSnippet" do
              text "First", caption: "First shared text"
              text "Second", caption: "Second shared text"
            end
            Mxrb::RubyApp::Presentation.layout "App.AddedLayout" do
              text "Banner", caption: "Layout banner"
              placeholder "Main", parameter: "Main"
            end
          RUBY
        end
        built = Mxrb::RubyApp.compile(app, File.join(root, 'built/Shared.mpr'))
        Mxrb.open(built) do |project|
          documents = project.modules.first.presentation_documents.to_h { [_1[:name], _1[:doc]] }
          snippet = documents.fetch('AddedSnippet')
          layout = documents.fetch('AddedLayout')
          expect(JSON.generate(snippet)).to include('First shared text', 'Second shared text')
          expect(JSON.generate(layout)).to include('Layout banner', 'Main')
          if version.to_i < 9
            expect(layout.fetch('FormCall')).to include('$Type' => 'Forms$LayoutCall', 'Form' => '', 'Arguments' => [2])
          end
          if version.to_i < 6
            expect(layout).to include('MainPlaceholder' => 'App.AddedLayout.Main',
                                      'AcceptButtonPlaceholder' => '', 'CancelButtonPlaceholder' => '')
            expect(layout).not_to have_key('MainPlaceholderName')
          end
          if Gem::Version.new(version) < Gem::Version.new('7.17')
            expect(snippet.fetch('Widget')).to be_a(Hash)
            expect(layout.fetch('Widget')).to be_a(Hash)
            expect(layout).not_to have_key('Content')
          elsif version.to_i < 9
            expect(layout.fetch('Widgets').grep(Hash)).not_to be_empty
            expect(layout).not_to have_key('Content')
          else
            expect(layout.dig('Content', 'Widgets').grep(Hash)).not_to be_empty
          end
        end
        again = File.join(root, 'again')
        Mxrb::Exporter.new(built, again, mode: :ruby).export!
        second = Mxrb::RubyApp.compile(again, File.join(root, 'second/Shared.mpr'))
        expect(Mxrb.compare(built, second)).to be_identical
      end
    end
  end
end
# rubocop:enable Metrics/BlockLength
