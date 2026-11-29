# frozen_string_literal: true

require 'spec_helper'
require_relative 'fixtures/ruby_business_edits/fixture'
require_relative 'fixtures/native_latest_http_response/stub'

RSpec.describe 'Edited business contracts' do # rubocop:disable Metrics/BlockLength
  it 'executes persisted associations, a changed rule and a real HTTP call, also after re-export' do
    stub = LatestHttpResponseStub.start
    Dir.mktmpdir do |root|
      source = File.join(root, 'source/Audit.mpr')
      RubyBusinessEditsFixture.seed(source)
      app = File.join(root, 'ruby')
      Mxrb::Exporter.new(source, app, mode: :ruby).export!
      RubyBusinessEditsFixture.edit(app)
      built = Mxrb::RubyApp.compile(app, File.join(root, 'built/Audit.mpr'))
      again = File.join(root, 'again')
      Mxrb::Exporter.new(built, again, mode: :ruby).export!
      second = Mxrb::RubyApp.compile(again, File.join(root, 'second/Audit.mpr'))
      expect(Mxrb.compare(built, second)).to be_identical
      [app, again].each do |directory|
        application = Mxrb::RubyApp::Application.new(directory)
        begin
          expect(application.call_service('Audit.Persist', {})).to eq('accepted-edited|65')
          expect(application.call_service('Audit.FetchRemote', {})).to eq('edited=payload')
        ensure
          application.close
        end
      end
    end
  ensure
    stub&.close
  end
end
