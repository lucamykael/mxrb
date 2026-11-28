# frozen_string_literal: true

require_relative 'fixture'

RubyBusinessEditsFixture.generate(ENV.fetch('MXRB_OUTPUT_PATH'))
