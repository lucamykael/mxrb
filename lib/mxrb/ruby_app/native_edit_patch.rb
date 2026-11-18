# frozen_string_literal: true

# rubocop:disable Metrics

module Mxrb
  module RubyApp
    # Apply only the native fields changed by a semantic edit. Generated UUIDs
    # are not changes, and opaque settings in the stored document survive.
    module NativeEditPatch
      module_function

      def comparable(value) = PageEdits.comparable(value)

      def apply(current, before, after, path: '$')
        return current if comparable(before) == comparable(after)

        if [current, before, after].all?(Hash) &&
           current['$Type'] == before['$Type'] && before['$Type'] == after['$Type']
          (before.keys | after.keys).each do |key|
            next if key == '$ID' || comparable(before[key]) == comparable(after[key])

            if after.key?(key)
              current[key] = apply(current[key], before[key], after[key], path: "#{path}.#{key}")
            else
              assert_baseline!(current[key], before[key], "#{path}.#{key}")
              current.delete(key)
            end
          end
          current
        else
          assert_baseline!(current, before, path)
          replacement = Marshal.load(Marshal.dump(after))
          codec = Forms::MprCodec.new
          if replacement.is_a?(Array) && current.is_a?(Array)
            codec.preserve_storage_identities!({ '$Type' => 'Edit$Collection', 'Items' => replacement },
                                               { '$Type' => 'Edit$Collection', 'Items' => current })
            replacement
          else
            codec.preserve_storage_identities!(replacement, current)
          end
        end
      end

      def assert_baseline!(current, before, path)
        return if comparable(current) == comparable(before)

        raise ArgumentError, "#{path} no longer matches the exported Ruby baseline"
      end
    end
  end
end

# rubocop:enable Metrics
