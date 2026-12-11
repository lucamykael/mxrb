# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Mxrb::RubyApp::PageEditConsistency do # rubocop:disable Metrics/BlockLength
  def template(text, parameters: [2])
    { '$Type' => 'Forms$ClientTemplate', 'Parameters' => parameters,
      'Template' => { 'Items' => [3, { 'Text' => text }] } }
  end

  def input(fields = {})
    { '$Type' => 'Forms$TextBox', 'Name' => 'Name', 'MaxLengthCode' => -1,
      'AttributeRef' => { 'Attribute' => 'App.Item.Name' }, 'LabelTemplate' => nil,
      'ScreenReaderLabel' => nil }.merge(fields)
  end

  def page(widget) = { '$Type' => 'Forms$Page', 'Widgets' => [3, { 'Name' => 'Body', 'Widgets' => [3, widget] }] }

  def enforce(before, after, lengths = { 'App.Item.Name' => 20 })
    described_class.enforce!('App.Home', page(before), document = page(after), lengths)
    document.dig('Widgets', 1, 'Widgets', 1)
  end

  it 'refuses a max_length beyond the characters the attribute stores' do
    expect { enforce(input, input('MaxLengthCode' => 21)) }
      .to raise_error(Mxrb::RubyApp::PageEdits::UnsupportedEdit,
                      'App.Home: Name max_length 21 exceeds the 20 characters of App.Item.Name')
    legacy = input('MaxLengthCode' => 21, 'AttributePath' => 'App.Item.Name').except('AttributeRef')
    expect { enforce(input, legacy) }.to raise_error(/exceeds the 20 characters/)
  end

  it 'accepts a max_length the attribute can store' do
    expect(enforce(input, input('MaxLengthCode' => 20))).to include('MaxLengthCode' => 20)
    expect(enforce(input, input('MaxLengthCode' => 500), {})).to include('MaxLengthCode' => 500)
    expect(enforce(input, input('MaxLengthCode' => '21'))).to include('MaxLengthCode' => '21')
    unbound = input('MaxLengthCode' => 21, 'AttributeRef' => nil)
    expect(enforce(input, unbound)).to include('MaxLengthCode' => 21)
  end

  it 'leaves an input alone when the edit did not touch it' do
    stored = input('MaxLengthCode' => 99, 'LabelTemplate' => template('Name'),
                   'ScreenReaderLabel' => template('Accessible'))

    expect(enforce(stored, Marshal.load(Marshal.dump(stored)))).to eq(stored)
  end

  it 'refuses a visible caption together with an accessibility label' do
    labelled = input('ScreenReaderLabel' => template('Accessible'))
    message = 'App.Home: Name cannot have a visible caption and an accessibility label'

    expect { enforce(labelled, labelled.merge('LabelTemplate' => template('Name'))) }
      .to raise_error(Mxrb::RubyApp::PageEdits::UnsupportedEdit, message)
    parameterized = template('', parameters: [2, { '$Type' => 'Forms$ClientTemplateParameter' }])
    expect { enforce(labelled, labelled.merge('LabelTemplate' => parameterized)) }.to raise_error(message)
  end

  it 'stores no caption container on a new input with an accessibility label' do
    added = input('Name' => 'Added', 'LabelTemplate' => template(''), 'ScreenReaderLabel' => template('Accessible'))

    expect(enforce(input, added)).to include('LabelTemplate' => nil)
  end

  it 'keeps a caption when the accessibility label is empty or absent' do
    caption = template('Name')

    expect(enforce(input, input('LabelTemplate' => caption))).to include('LabelTemplate' => caption)
    empty = input('LabelTemplate' => caption, 'ScreenReaderLabel' => template(''))
    expect(enforce(input, empty)).to include('LabelTemplate' => caption)
    plain = input('LabelTemplate' => caption, 'ScreenReaderLabel' => 'text')
    expect(enforce(input, plain)).to include('LabelTemplate' => caption)
  end

  it 'reads only limited string attributes from the project' do
    Dir.mktmpdir do |root|
      path = File.join(root, 'Shop.mpr')
      Mxrb.define(path) do
        mendix_version '11.12.1'
        self.module(:App) do
          entity(:Item) do
            string :Name, length: 20
            string :Notes, length: 0
            integer :Count
          end
        end
      end

      Mxrb.open(path) { expect(described_class.string_lengths(_1)).to eq('App.Item.Name' => 20) }
    end
  end
end
