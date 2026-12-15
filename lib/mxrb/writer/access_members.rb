# frozen_string_literal: true

module Mxrb
  class Writer
    # What the Ruby declares for the entity of an access rule: `associations` are
    # those the entity has rights for, `module_associations` every one of the
    # module, `read_only` the attributes that nobody can write.
    AccessMembers = Data.define(:owner, :attributes, :associations, :module_associations, :read_only) do
      def initialize(owner:, **names)
        names = { attributes: [], associations: [], module_associations: [], read_only: [] }.merge(names)
        super(owner:, **names.transform_values { |values| values.map(&:to_s) })
      end

      # An attribute or association that Ruby adds gets the default rights of the
      # rule, and one it removes leaves the rule: Mendix does not build an entity
      # whose rules do not list exactly its members.
      def update(rule, known)
        kept = rule[:members] - removed_members(rule[:members], known)
        names = declared - known - kept.map { _1[:name].to_s }
        rule.merge(members: kept + names.map { added_member(_1, rule[:default_rights].to_s) })
      end

      def storable(name, rights) = rights == 'ReadWrite' && read_only.include?(name) ? 'ReadOnly' : rights

      private

      def declared = attributes | associations

      def removed_members(members, known)
        module_name = owner.split('.').first
        references = (known - declared - module_associations).flat_map { ["#{owner}.#{_1}", "#{module_name}.#{_1}"] }
        members.select { references.include?(_1[:reference].to_s) }
      end

      def added_member(name, rights)
        { name:, reference: '', rights: storable(name, rights),
          kind: associations.include?(name) ? :association : :attribute }
      end
    end
  end
end
