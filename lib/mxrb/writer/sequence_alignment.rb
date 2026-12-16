# frozen_string_literal: true

module Mxrb
  class Writer
    # The in-order pairing of two sequences with the highest sum of weights. The block
    # says how alike two items are, up to 1, or nil when they must not be paired.
    class SequenceAlignment
      def initialize(left, right, &likeness)
        @left = left
        @right = right
        @likeness = likeness
        @best = table
        @paired = table
      end

      def pairs # rubocop:disable Metrics/AbcSize,Metrics/MethodLength
        fill
        result = []
        row = @left.size
        column = @right.size
        while row.positive? && column.positive?
          if @paired[row][column] == @best[row][column] && @best[row][column].positive?
            result.unshift([@left[row -= 1], @right[column -= 1]])
          else
            @best[row - 1][column] == @best[row][column] ? row -= 1 : column -= 1
          end
        end
        result
      end

      private

      def table = Array.new(@left.size + 1) { Array.new(@right.size + 1, 0) }

      def fill # rubocop:disable Metrics/AbcSize
        @left.each_with_index do |one, row|
          @right.each_with_index do |other, column|
            likeness = @likeness.call(one, other)
            weight = likeness ? weight(row, column, likeness) : 0
            @paired[row + 1][column + 1] = weight
            @best[row + 1][column + 1] = [weight, @best[row][column + 1], @best[row + 1][column]].max
          end
        end
      end

      # The same item weighs more than two that are only alike, so swapped items are not
      # taken for changed ones. Neighbours that stay neighbours weigh a little more.
      def weight(row, column, likeness)
        neighbours = @paired[row][column].positive? ? @paired[row][column] + 1 : 0
        [@best[row][column], neighbours].max + 1 + (8 * likeness) + (likeness == 1 ? 12 : 0)
      end
    end
  end
end
