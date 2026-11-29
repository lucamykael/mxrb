# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable Metrics/BlockLength
RSpec.describe 'Presentation editing integrity checks' do
  around do |example|
    Dir.mktmpdir do |root|
      @source = File.join(root, 'source/Contracts.mpr')
      Mxrb.define(@source) do
        mendix_version '11.12.1'
        self.module(:App) { page(:Home) { text 'Title', caption: 'Original' } }
      end
      @app = File.join(root, 'ruby')
      Mxrb::Exporter.new(@source, @app, mode: :ruby).export!
      @manifest = Mxrb::RubyApp::Manifest.load(@app)
      @project = Mxrb::Model::Project.open(@source, readonly: false)
      @edits = Mxrb::RubyApp::PresentationEdits.new(@project, @manifest)
      example.run
    ensure
      @project&.close
      Mxrb::RubyApp::Registry.reset!
    end
  end

  def unsupported = raise_error(Mxrb::RubyApp::PageEdits::UnsupportedEdit)

  it 'validates references when invoked directly for an edited page or layout' do
    file = File.join(@app, 'app/pages/app/home_page.rb')
    File.write(file, File.read(file).sub('caption: "Original"', 'caption: "Changed"'))
    shared = File.join(@app, 'app/presentation/app.rb')
    File.write(shared, File.read(shared).sub('caption: "App"', 'caption: "Changed app"'))
    Mxrb::RubyApp::Registry.reset!
    Mxrb::RubyApp.load_sources(@manifest)
    Mxrb::RubyApp::PageEdits.new(@project, @manifest).apply!
    @edits.apply!
    expect(@project.modules.first.pages.first.widgets.first[:name]).not_to be_nil
    documents = @project.modules.first.presentation_documents
    expect(JSON.generate(documents)).to include('Changed app')
  end

  it 'rejects unknown metadata, kinds and nonexistent owning modules' do
    before = { kind: 'layout', widgets: [] }
    expect { @edits.send(:apply_resource, 'App.Shell', before, before.merge(future: true), nil) }.to unsupported
    expect { @edits.send(:create_resource, 'App.Menu', kind: 'menu', widgets: []) }.to unsupported
    expect { @edits.send(:create_resource, 'Missing.Shell', before) }.to unsupported
    expect { @edits.send(:create_resource, 'App', before) }.to unsupported
    expect { @edits.send(:remove_resource, 'App.Missing', nil) }.to unsupported
  end

  it 'refuses deleting a layout that an existing page still calls' do
    layout = @project.modules.first.presentation_documents.find { _1[:name] == 'ApplicationLayout' }
    expect { @edits.send(:remove_resource, 'App.ApplicationLayout', layout) }.to unsupported
    expect(@project.modules.first.presentation_documents.map { _1[:name] }).to include('ApplicationLayout')
  end

  it 'refuses deleting a resource with attached unit data' do
    id = @project.mpr.insert_unit(container_uuid: @project.modules.first.id, containment_name: 'Documents',
                                  contents_doc: { '$Type' => 'Forms$Snippet', 'Name' => 'Parent' })
    @project.mpr.insert_unit(container_uuid: id, containment_name: 'Children',
                             contents_doc: { '$Type' => 'Forms$Snippet', 'Name' => 'Nested' })
    expect { @edits.send(:remove_resource, 'App.Parent', { id: }) }.to unsupported
  end

  it 'changes a layout mode without replacing its document' do
    @edits.send(:create_resource, 'App.Popup', kind: 'layout', widgets: [], mode: 'popup')
    @project.refresh!
    layout = @project.modules.first.presentation_documents.find { _1[:name] == 'Popup' }
    before = { kind: 'layout', widgets: [], mode: 'popup' }
    @edits.send(:apply_resource, 'App.Popup', before, before.merge(mode: 'modal'), layout)
    @project.refresh!
    changed = @project.modules.first.presentation_documents.find { _1[:name] == 'Popup' }
    expect(changed.fetch(:doc).dig('Content', 'LayoutType')).to eq('ModalPopup')
  end
end
# rubocop:enable Metrics/BlockLength
