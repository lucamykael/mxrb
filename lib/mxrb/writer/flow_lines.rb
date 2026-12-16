# frozen_string_literal: true

require_relative 'flow_geometry'

module Mxrb
  class Writer
    # Draws the new lines of an edited flow between the sides that face each other.
    class FlowLines
      include FlowGeometry

      # Connection points of a step: top, right, bottom and left.
      SIDES = { [1, -1] => [0, 2], [0, 1] => [1, 3], [1, 1] => [2, 0], [0, -1] => [3, 1] }.freeze
      OUTWARDS = ['0;-30', '30;0', '0;30', '-30;0'].freeze

      def initialize(steps)
        @steps = steps
        @by_id = steps.to_h { [_1['$ID'], _1] }
      end

      def draw!(flow) # rubocop:disable Metrics/AbcSize
        ends = flow.values_at('OriginPointer', 'DestinationPointer').map { @by_id[_1] }
        return if flow['IsErrorHandler'] == true || !ends.all?

        axis, sign = heading(*ends)
        obstacle = @steps.find { |step| ends.none? { _1.equal?(step) } && between?(ends, step) }
        return go_round(flow, axis, half(obstacle, 1 - axis).ceil + GAP) if obstacle

        curve(flow, SIDES.fetch([axis, sign]), flow['Line'] ? ['0;0'] * 4 : OUTWARDS)
      end

      private

      # Whether a straight line in a row or a column would run behind another step.
      def between?(ends, step) # rubocop:disable Metrics/AbcSize
        points = ends.map { center(_1) }.transpose
        return false if points.none? { _1.uniq.one? }

        points.each_with_index.all? do |values, axis|
          center(step)[axis].between?(values.min - half(step, axis), values.max + half(step, axis))
        end
      end

      # Out and in at the bottom of a row, or at the right of a column.
      def go_round(flow, axis, depth)
        side, vector = axis.zero? ? [2, "0;#{depth}"] : [1, "#{depth};0"]
        curve(flow, [side, side], [vector] * 4)
      end

      def curve(flow, sides, vectors)
        flow['OriginConnectionIndex'], flow['DestinationConnectionIndex'] = sides
        holder = flow['Line'] || flow
        name = flow['Line'] ? 'ControlVector' : 'BezierVector'
        %w[Origin Destination].zip(sides) { |point, side| holder["#{point}#{name}"] = vectors.fetch(side) }
      end
    end
  end
end
