# frozen_string_literal: true

# rubocop:disable Metrics

module Mxrb
  module RubyApp
    # Contract removals are safe only after callers and bindings have been edited.
    module PresentationReferences
      FIELDS = %w[Parameter PageParameter SnippetParameter LocalVariable].freeze

      module_function

      def removed(before, after)
        %w[Parameters Variables].flat_map do |field|
          old = PresentationContracts.items(before[field]).map { _1.fetch('Name') }
          current = PresentationContracts.items(after[field]).map { _1.fetch('Name') }
          (old - current).map { [field, _1] }
        end
      end

      def validate!(project, changes)
        return if changes.empty?

        project.mpr.all_units.each do |unit|
          raw = project.mpr.parse_contents(unit)
          changes.each do |name, owner_id, members|
            members.map(&:last).each do |member|
              next unless referenced?(raw, "#{name}.#{member}", unit.fetch('UnitID') == owner_id ? member : nil)

              raise PageEdits::UnsupportedEdit,
                    "#{name}.#{member}: update callers and bindings before removing or renaming this value"
            end
          end
        end
      end

      def referenced?(value, qualified, local)
        case value
        when Hash
          value.any? do |field, child|
            (FIELDS.include?(field) && (child == qualified || (local && child == local))) ||
              (local && %w[Expression DefaultValue].include?(field) && child.is_a?(String) &&
                child.match?(/\$#{Regexp.escape(local)}\b/)) || referenced?(child, qualified, local)
          end
        when Array then value.any? { referenced?(_1, qualified, local) }
        else false
        end
      end
    end
  end
end

# rubocop:enable Metrics
