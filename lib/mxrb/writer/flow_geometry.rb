# frozen_string_literal: true

module Mxrb
  class Writer
    # Where the steps of a flow stand in its diagram. Axis 0 runs to the right, 1 downwards.
    module FlowGeometry
      GAP = 40

      private

      def center(object) = pair_of(object['RelativeMiddlePoint'])
      def half(object, axis) = pair_of(object['Size'])[axis] / 2.0
      def far_edge(object, axis) = center(object)[axis] + half(object, axis)
      def near_edge(object, axis) = center(object)[axis] - half(object, axis)

      # From the middle of one step to the middle of the next.
      def distance(one, other, axis) = (half(one, axis) + GAP + half(other, axis)).ceil

      def pair_of(text) = text.to_s.split(';').map(&:to_i).then { _1.size == 2 ? _1 : [0, 0] }

      def move(object, axis, value)
        point = center(object)
        point[axis] = value.to_i
        object['RelativeMiddlePoint'] = point.join(';')
      end

      def overlap?(one, other)
        [0, 1].all? { |axis| (center(one)[axis] - center(other)[axis]).abs < half(one, axis) + half(other, axis) }
      end

      # The axis and the way from one step to another: to the right when they coincide.
      def heading(origin, target)
        across, down = center(target).zip(center(origin)).map { |one, other| one - other }
        axis = down.abs > across.abs ? 1 : 0
        [axis, [across, down][axis].negative? ? -1 : 1]
      end
    end
  end
end
