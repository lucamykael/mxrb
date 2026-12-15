# frozen_string_literal: true

require_relative 'access_members'

module Mxrb
  class Writer
    # An exported access rule states its rights twice: in `read:`/`write:` and,
    # exactly, in `default_rights:`/`members:`. What the export stored tells
    # which of the two was edited.
    class AccessEdit
      DOCUMENT_TYPES = %w[DomainModels$DomainModel Security$ProjectSecurity].freeze

      MEMBER_COLLECTIONS = %w[
        Attributes attributes Associations associations CrossAssociations crossAssociations
      ].freeze

      # The stored access rules of the exported documents, by id, each with the
      # attributes of its entity and the associations of its module.
      def self.exported_rules(native_units)
        rules = native_units.select { DOCUMENT_TYPES.include?(_1['type']) }.flat_map { collect(_1.fetch('doc'), []) }
        rules.to_h do |rule, members|
          [IO::BsonCodec.extract_id(rule['$ID']).to_s, Model::Entity.parse_access_rule(rule).merge(known: members)]
        end
      end

      def self.collect(value, members)
        case value
        when Hash
          return [[value, members]] if value['$Type'] == 'DomainModels$AccessRule'

          named = value.values_at(*MEMBER_COLLECTIONS).flatten.grep(Hash)
          members |= named.map { (_1['Name'] || _1['name']).to_s }
          value.each_value.flat_map { collect(_1, members) }
        when Array then value.flat_map { collect(_1, members) }
        else []
        end
      end
      private_class_method :collect

      def initialize(rule, exported:, members:)
        @rule = rule
        @exported = exported
        @members = members
        @declared = { read: axis(rule[:read]), write: axis(rule[:write]) }
      end

      # The rule with the rights its declaration asks for in `members:`.
      def resolve
        return @rule unless @rule[:members] && @rule.key?(:read)
        return consistent unless @exported

        @edited = edited_axes
        if exact_rights(@rule) != exact_rights(@exported)
          consistent if @edited.any?
          @edited = {}
        end
        @rule = @members.update(@rule, @exported[:known])
        @edited.empty? ? @rule : apply
      end

      private

      def axis(value)
        value.is_a?(Array) ? value.map(&:to_s).sort : (value || :none).to_sym
      end

      def edited_axes
        stored = Model::AccessReading.axes(@exported[:default_rights], @exported[:members])
        @declared.reject { |name, value| value == stored.fetch(name) }
      end

      def exact_rights(rule)
        [rule[:default_rights].to_s, rule[:members].map { [_1[:name].to_s, _1[:rights].to_s] }.sort]
      end

      def consistent
        return @rule if @declared.values.all?(:none)
        return @rule if Model::AccessReading.axes(@rule[:default_rights], @rule[:members]) == readable_declaration

        refuse 'read:/write: and default_rights:/members: ask for different rights; ' \
               'change one of them, or make both say the same'
      end

      # What can be written can be read, so `write:` alone also asks for that.
      def readable_declaration
        read, write = @declared.values_at(:read, :write)
        return { read: :all, write: } if [read, write].include?(:all)

        names = [read, write].grep(Array).flatten.uniq.sort
        { read: names, write: }
      end

      def apply
        refuse_unknown_members
        result = @rule.merge(default_rights: right(@rule[:default_rights]) { _1 == :all },
                             members: @rule[:members].map { edited_member(_1) })
        return result unless exact_rights(result) == exact_rights(@rule)

        refuse 'what write: names can also be read; take it out of write: as well'
      end

      def edited_member(member)
        name = member[:name].to_s
        rights = right(member[:rights]) { _1 == :all || Array(_1).include?(name) }
        member.merge(rights: @members.storable(name, rights))
      end

      def right(current)
        readable = @edited.key?(:read) ? yield(@edited[:read]) : current.to_s != 'None'
        writable = @edited.key?(:write) ? yield(@edited[:write]) : current.to_s == 'ReadWrite'
        return 'ReadWrite' if writable

        readable ? 'ReadOnly' : 'None'
      end

      def refuse_unknown_members
        unknown = @edited.values.grep(Array).flatten.uniq - @rule[:members].map { _1[:name].to_s }
        refuse "#{unknown.join(', ')} is not a member of the entity" unless unknown.empty?
      end

      def refuse(reason)
        raise ValidationError, "access rule of #{@members.owner} for #{Array(@rule[:roles]).join(', ')}: #{reason}"
      end
    end
  end
end
