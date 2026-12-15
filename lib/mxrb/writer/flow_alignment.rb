# frozen_string_literal: true

require_relative 'sequence_alignment'

module Mxrb
  class Writer
    # Finds which activity of the stored flow each activity of an edited one is. Both are
    # read in the order the flow runs, and the pairing that keeps the most alike pairs in
    # that order wins, so adding, removing or changing one step leaves the others paired.
    class FlowAlignment
      AUXILIARY = %w[Microflows$Annotation Microflows$MicroflowParameter].freeze
      # What people see in the diagram, and what the writer pairs on its own.
      IGNORED = %w[
        $ID $Type RelativeMiddlePoint Size Caption AutoGenerateCaption BackgroundColor Documentation
        ErrorHandlingType Disabled ObjectCollection
      ].freeze
      # Fewer values than this say nothing about where a moved step came from.
      TELLING_VALUES = 3
      BLANK = Rational(9, 10)

      Pair = Data.define(:generated, :original, :moved)

      def self.items(list)
        list = Array(list)
        list.first.is_a?(Integer) ? list.drop(1) : list
      end

      def initialize(generated, original, generated_flows, original_flows)
        @objects = [generated, original]
        flows = [generated_flows, original_flows].map do |list|
          list.reject { _1['$Type'] == 'Microflows$AnnotationFlow' }
        end
        @leaving = flows.map { |list| list.sort_by { branch_order(_1) }.group_by { _1['OriginPointer'] } }
        @arriving = flows.map { |list| list.map { _1['DestinationPointer'] }.tally }
      end

      def pairs
        @pairs = []
        align(*@objects)
        @pairs + moved_pairs
      end

      private

      def branch_order(flow)
        value = self.class.items(flow['CaseValues']).first || flow['NewCaseValue'] || {}
        [flow['IsErrorHandler'] == true ? 1 : 0, value['Value'].to_s]
      end

      def align(*collections)
        sequences = collections.each_with_index.map { |objects, side| running_order(objects, side) }
        SequenceAlignment.new(*sequences) { |one, other| likeness(one, other) }.pairs.each do |one, other|
          @pairs << Pair.new(one, other, false)
          align(children(one), children(other)) if one.key?('ObjectCollection')
        end
      end

      def children(object) = self.class.items(object.dig('ObjectCollection', 'Objects'))

      def running_order(objects, side) # rubocop:disable Metrics/AbcSize
        steps = objects.reject { AUXILIARY.include?(_1['$Type']) }
        by_id = steps.to_h { [_1['$ID'], _1] }
        pending = steps.partition { !@arriving[side].key?(_1['$ID']) }.flatten(1)
        result = Set.new.compare_by_identity
        until pending.empty?
          step = pending.shift
          next unless result.add?(step)

          pending.unshift(*Array(@leaving[side][step['$ID']]).filter_map { by_id[_1['DestinationPointer']] })
        end
        result.to_a
      end

      # nil for steps of another kind, otherwise the share of equal values.
      def likeness(generated, original)
        return 1 if [generated, original].map { IO::BsonCodec.extract_id(_1['$ID']) }.uniq.one?
        return unless kind(generated, 0) == kind(original, 1)

        equal, total = compare(generated.except(*IGNORED), original)
        # A merge or an end says little: it must not outweigh a step with content.
        total.zero? ? BLANK : Rational(equal, total)
      end

      # A merge that a single path reaches is only there to bend a line.
      def kind(object, side)
        bend = object['$Type'] == 'Microflows$ExclusiveMerge' && @arriving[side][object['$ID']] == 1
        [object['$Type'], object.dig('Action', '$Type'), bend]
      end

      def compare(generated, original)
        case [generated, original]
        in [Hash, Hash] then compare_fields(generated, original)
        in [Array, Array] then compare_lists(*[generated, original].map { self.class.items(_1) })
        else [generated == original || generated.to_s == original.to_s ? 1 : 0, 1]
        end
      end

      # A value the stored step does not have says nothing: the writer adds them.
      def compare_fields(generated, original)
        total((generated.keys & original.keys - ['$ID']).map { compare(generated[_1], original[_1]) })
      end

      def compare_lists(generated, original)
        total(Array.new([generated.size, original.size].max) { compare(generated[_1], original[_1]) })
      end

      def total(results) = [results.sum(&:first), results.sum(&:last)]

      # A step that changed place keeps what people wrote on it, not where it was.
      def moved_pairs
        taken = Set.new.compare_by_identity.merge(@pairs.flat_map { [_1.generated, _1.original] })
        generated, original = @objects.map { |objects| telling_steps(objects).reject { taken.include?(_1) } }
        generated.filter_map do |step|
          index = original.index { likeness(step, _1) == 1 }
          Pair.new(step, original.delete_at(index), true) if index
        end
      end

      def telling_steps(objects)
        steps = objects.flat_map { |object| [object, *telling_steps(children(object))] }
        steps.select { _1.key?('Action') && compare(_1['Action'], _1['Action']).last >= TELLING_VALUES }
      end
    end
  end
end
