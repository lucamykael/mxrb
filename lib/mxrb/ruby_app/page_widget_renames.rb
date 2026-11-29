# frozen_string_literal: true

# rubocop:disable Metrics

module Mxrb
  module RubyApp
    # Renames a public widget and its semantic references as one operation.
    module PageWidgetRenames
      module_function

      def semantic(value, before, after, require_widget: false)
        count = 0
        occupied = false
        transform = lambda do |item|
          case item
          when Hash
            widget = item.key?('type') && item.key?('name')
            occupied ||= widget && item['name'] == after
            count += 1 if widget && item['name'] == before
            item.to_h do |key, child|
              reference = (key.to_s == 'name' && (widget || item['kind'] == 'widget')) ||
                          %w[target close_action].include?(key.to_s)
              [key, reference && child == before ? after : transform.call(child)]
            end
          when Array then item.map { transform.call(_1) }
          else item
          end
        end
        result = transform.call(value)
        if require_widget && (count != 1 || occupied)
          raise ArgumentError, 'rename requires one existing widget and an unused destination name'
        end

        result
      end
    end
  end
end

# rubocop:enable Metrics
