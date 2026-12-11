# frozen_string_literal: true

module Mxrb
  module RubyApp
    # Studio Pro consistency rules that a structural comparison cannot see.
    # Only the inputs an edit touched are checked, so an input that was already
    # inconsistent in the baseline does not block unrelated edits.
    module PageEditConsistency
      FIELDS = %w[MaxLengthCode AttributeRef AttributePath LabelTemplate ScreenReaderLabel].freeze

      module_function

      def enforce!(page, before, after, lengths)
        stored = inputs(before)
        inputs(after).each do |name, input|
          next if stored[name]&.slice(*FIELDS) == input.slice(*FIELDS)

          check_max_length(page, name, input, lengths)
          check_labels(page, name, input)
        end
      end

      # Limited string attributes by qualified name.
      def string_lengths(project)
        project.modules.flat_map do |mod|
          mod.entities.flat_map do |entity|
            entity.attributes.filter_map do |attribute|
              length = attribute.length.to_i
              ["#{mod.name}.#{entity.name}.#{attribute.name}", length] if attribute.type == :string && length.positive?
            end
          end
        end.to_h
      end

      def inputs(node, found = {})
        case node
        when Hash
          found[node['Name']] = node if node['Name'].is_a?(String) && FIELDS.any? { node.key?(_1) }
          node.each_value { inputs(_1, found) }
        when Array then node.each { inputs(_1, found) }
        end
        found
      end

      def check_max_length(page, name, input, lengths)
        limit = input['MaxLengthCode']
        attribute = input['AttributePath'] || input.dig('AttributeRef', 'Attribute')
        length = lengths[attribute]
        return unless limit.is_a?(Integer) && length && limit > length

        raise PageEdits::UnsupportedEdit,
              "#{page}: #{name} max_length #{limit} exceeds the #{length} characters of #{attribute}"
      end

      # An input with an accessibility label stores no visible caption container.
      def check_labels(page, name, input)
        return unless text?(input['ScreenReaderLabel']) && input['LabelTemplate']

        if visible?(input['LabelTemplate'])
          raise PageEdits::UnsupportedEdit,
                "#{page}: #{name} cannot have a visible caption and an accessibility label"
        end

        input['LabelTemplate'] = nil
      end

      def text?(template)
        template.is_a?(Hash) && Array(template.dig('Template', 'Items')).grep(Hash).any? { !_1['Text'].to_s.empty? }
      end

      def visible?(template) = text?(template) || Array(template['Parameters']).grep(Hash).any?
    end
  end
end
