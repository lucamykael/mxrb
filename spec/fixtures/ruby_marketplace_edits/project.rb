# frozen_string_literal: true

require 'mxrb'
require 'tmpdir'

# Independent native expectation: all documents must match, not just the
# projected properties selected by the browser scenario.
# rubocop:disable Metrics/MethodLength, Metrics/AbcSize
module RubyMarketplaceEditsFixture
  module_function

  def properties(object, type)
    keys = type.fetch('PropertyTypes').grep(Hash).to_h { [_1.fetch('$ID'), _1.fetch('PropertyKey')] }
    object.fetch('Properties').grep(Hash).to_h { [keys.fetch(_1.fetch('TypePointer')), _1.fetch('Value')] }
  end

  def edit_native(value)
    case value
    when Hash
      if value['$Type'] == 'CustomWidgets$CustomWidget'
        root = properties(value.fetch('Object'), value.dig('Type', 'ObjectType'))
        root.fetch('showLegend')['PrimitiveValue'] = 'false'
        root.fetch('height')['PrimitiveValue'] = '50'
        root.fetch('barmode')['PrimitiveValue'] = 'group'
        schema = value.dig('Type', 'ObjectType', 'PropertyTypes').grep(Hash)
                      .find { _1['PropertyKey'] == 'series' }.dig('ValueType', 'ObjectType')
        series = properties(root.fetch('series').fetch('Objects').grep(Hash).fetch(0), schema)
        series.fetch('dynamicDataSource').fetch('DataSource')['XPathConstraint'] = "[Region != 'South']"
        series.fetch('dynamicName').dig('TextTemplate', 'Template', 'Items').grep(Hash).fetch(0)['Text'] = 'Edited {1}'
        action = series.fetch('dynamicOnClickAction').dig('Action', 'MicroflowSettings')
        action['Microflow'] = 'Interactions.AddPoint'
        action['ParameterMappings'] = [action.fetch('ParameterMappings').first]
      else
        value.each_value { edit_native(_1) }
      end
    when Array then value.each { edit_native(_1) }
    end
  end

  def verify!(source, built, root)
    expected_root = File.join(root, 'expected')
    FileUtils.cp_r(File.dirname(source), expected_root)
    expected = File.join(expected_root, File.basename(source))
    Mxrb.open(expected, readonly: false) do |project|
      project.modules.flat_map(&:pages).each do |page|
        raw = page.raw_document
        edit_native(raw)
        project.mpr.update_unit(page.id, raw)
      end
    end
    result = Mxrb.compare(expected, built)
    raise "Marketplace edit differs from native expectation: #{result.differences}" unless result.identical?
  end
end
# rubocop:enable Metrics/MethodLength, Metrics/AbcSize

# Exercise actual Charts schemas through the public property DSL.
destination = ENV.fetch('MXRB_OUTPUT_PATH')
Dir.mktmpdir('mxrb-marketplace-edits-') do |root|
  source = File.join(root, 'source/Charts.mpr')
  ENV['MXRB_OUTPUT_PATH'] = source
  load File.expand_path('../frontend_browser/marketplace_chart_interactions_project.rb', __dir__)
  app = File.join(root, 'ruby')
  Mxrb::Exporter.new(source, app, mode: :ruby).export!
  path = File.join(app, 'app/pages/interactions/home_page.rb')
  code = File.read(path)
  {
    'set "showLegend", true' => 'set "showLegend", false',
    'set "height", 75' => 'set "height", 50',
    'set "barmode", "stack"' => 'set "barmode", "group"',
    'caption("Region {1}"' => 'caption("Edited {1}"',
    'xpath: ""' => 'xpath: "[Region != \'South\']"',
    'handler: "SelectPoint", arguments: [["Point", "$currentObject"]]' => 'handler: "AddPoint", arguments: []'
  }.each do |before, after|
    raise "expected two source matches: #{before}" unless code.scan(before).size == 2

    code = code.gsub(before, after)
  end
  File.write(path, code)
  Mxrb::RubyApp.compile(app, destination)
  RubyMarketplaceEditsFixture.verify!(source, destination, root)
ensure
  ENV['MXRB_OUTPUT_PATH'] = destination
end
