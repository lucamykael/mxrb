# frozen_string_literal: true

module Mxrb
  module Dsl
    # Reads a Ruby source that another one loads with `evaluate`.
    module SourceFile
      LIBRARY = File.expand_path('../..', __dir__)
      private_constant :LIBRARY

      def self.read(path)
        File.read(path)
      rescue Errno::ENOENT
        line = caller_locations.find { !_1.path.start_with?(LIBRARY) }
        raise ValidationError, "#{path} does not exist; to remove what it declared from the model, " \
                               "also delete the line that loads it: #{line.path}:#{line.lineno}"
      end
    end
  end
end
