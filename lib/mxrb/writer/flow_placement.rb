# frozen_string_literal: true

require_relative 'flow_lines'

module Mxrb
  class Writer
    # Gives the new steps of an edited flow a place in its stored diagram. Steps that were
    # there keep their place, or move together to make room.
    class FlowPlacement # rubocop:disable Metrics/ClassLength
      include FlowGeometry

      # `fresh` are the steps without a place of their own, `new_flows` the lines without one.
      def initialize(objects, flows, fresh, new_flows)
        @objects = objects
        @flows = flows.reject { _1['$Type'] == 'Microflows$AnnotationFlow' }
        @fresh = Set.new.compare_by_identity.merge(fresh)
        @new_flows = new_flows
        @headings = {}.compare_by_identity
      end

      def apply! = place(@objects)

      private

      def place(objects)
        steps = objects.reject { FlowAlignment::AUXILIARY.include?(_1['$Type']) }
        steps.each { grow_loop(_1, objects) if _1.key?('ObjectCollection') }
        return if steps.all? { fresh?(_1) }

        @by_id = steps.to_h { [_1['$ID'], _1] }
        place_steps(objects, steps.select { fresh?(_1) })
        lines = FlowLines.new(steps)
        @new_flows.each { lines.draw!(_1) }
      end

      # A step goes after the ones that lead to it; a retry leads back to its start.
      def place_steps(objects, pending)
        until pending.empty?
          step = pending.find { |candidate| before(candidate).none? { pending.include?(_1) } } || pending.first
          pending.delete(step)
          place_step(step, objects - pending)
        end
      end

      def fresh?(object) = @fresh.include?(object)
      def before(step) = neighbours(step, 'DestinationPointer', 'OriginPointer')
      def after(step) = neighbours(step, 'OriginPointer', 'DestinationPointer')

      def neighbours(step, near, far)
        @flows.select { _1[near] == step['$ID'] }.filter_map { @by_id[_1[far]] }
      end

      def place_step(step, placed)
        origins = before(step)
        follower = stored_follower(step)
        axis, sign = @headings[step] = heading_of(step, origins.first, follower)
        if origins.any?
          place_after(step, origins, follower, axis, sign)
          make_room(step, follower, placed, axis, sign) if follower
        elsif follower
          place_before(step, follower, axis, sign)
        end
        avoid_others(step, placed, 1 - axis)
      end

      def heading_of(step, origin, follower)
        return [0, 1] unless origin
        return heading(origin, follower) if follower

        error_path?(step) ? [1, 1] : @headings.fetch(origin, [0, 1])
      end

      def error_path?(step)
        @flows.any? { _1['DestinationPointer'] == step['$ID'] && _1['IsErrorHandler'] == true }
      end

      def place_after(step, origins, follower, axis, sign) # rubocop:disable Metrics/AbcSize
        origin = origins.max_by { sign * center(_1)[axis] }
        row = origins.size > 1 && after(step).include?(follower) ? follower : origin
        move(step, axis, center(origin)[axis] + (sign * distance(origin, step, axis)))
        move(step, 1 - axis, center(row)[1 - axis])
      end

      def place_before(step, follower, axis, sign)
        move(step, axis, center(follower)[axis] - (sign * distance(step, follower, axis)))
        move(step, 1 - axis, center(follower)[1 - axis])
      end

      # The first stored step that comes after a new one.
      def stored_follower(step)
        queue = after(step)
        seen = Set[step['$ID']]
        until queue.empty?
          candidate = queue.shift
          return candidate unless fresh?(candidate)

          queue.concat(after(candidate)) if seen.add?(candidate['$ID'])
        end
      end

      # Moves the follower and everything beyond it away from the new step.
      def make_room(step, follower, placed, axis, sign) # rubocop:disable Metrics/AbcSize
        limit = sign * center(follower)[axis]
        missing = distance(step, follower, axis) - (limit - (sign * center(step)[axis]))
        return unless missing.positive?

        chain = new_chain(step)
        beyond = placed.reject { chain.include?(_1) || sign * center(_1)[axis] < limit }
        beyond.each { move(_1, axis, center(_1)[axis] + (sign * missing)) }
      end

      def new_chain(step, chain = [])
        return chain if chain.include?(step)

        before(step).select { fresh?(_1) }.reduce(chain << step) { |found, origin| new_chain(origin, found) }
      end

      def avoid_others(step, placed, axis)
        while (other = placed.find { !_1.equal?(step) && overlap?(step, _1) })
          move(step, axis, center(other)[axis] + distance(other, step, axis))
        end
      end

      # A loop grows with its steps, and what stood beside it makes way.
      def grow_loop(loop_step, siblings)
        inner = FlowAlignment.items(loop_step['ObjectCollection']['Objects'])
        before = extent(inner)
        place(inner)
        extent(inner).zip(before).each_with_index do |(needed, previous), axis|
          grow(loop_step, axis, needed + GAP, siblings) if fresh?(loop_step) || needed > previous
        end
      end

      def extent(objects) = [0, 1].map { |axis| objects.map { far_edge(_1, axis) }.max.to_i }

      def grow(loop_step, axis, size, siblings) # rubocop:disable Metrics/AbcSize
        extra = size - pair_of(loop_step['Size'])[axis]
        return unless extra.positive?

        edge = far_edge(loop_step, axis)
        loop_step['Size'] = pair_of(loop_step['Size']).tap { _1[axis] = size }.join(';')
        move(loop_step, axis, center(loop_step)[axis] + (extra / 2))
        make_way(loop_step, axis, edge, extra, siblings) unless fresh?(loop_step)
      end

      def make_way(loop_step, axis, edge, extra, siblings)
        return if siblings.none? { !_1.equal?(loop_step) && overlap?(loop_step, _1) }

        siblings.select { near_edge(_1, axis) >= edge }.each { move(_1, axis, center(_1)[axis] + extra) }
      end
    end
  end
end
