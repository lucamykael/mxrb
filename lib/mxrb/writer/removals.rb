# frozen_string_literal: true

module Mxrb
  class Writer
    # What an exported project had and its Ruby no longer declares. It leaves the
    # model, unless something that stays still uses it.
    class Removals
      # Texts for people: naming something there is not using it.
      TEXT_KEYS = %w[Documentation JavaDocumentation Caption Text].freeze
      MEMBER_TYPES = /\ADomainModels\$(?:EntityImpl|Entity|Association|CrossAssociation)\z/
      LISTED_USES = 5

      def initialize(native_units, modules)
        @names = native_units.group_by { _1['module'] }.except(nil).flat_map do |module_name, units|
          removed_names(module_name, units, modules.find { _1.fetch(:name).to_s == module_name })
        end
      end

      def add(name) = @names << name

      # Raises when a unit of the project still names something that was removed.
      def verify!(mpr, module_names)
        return if @names.empty?

        present, uses = scan(mpr, module_names)
        used = uses.except(*present)
        return if used.empty?

        raise ValidationError, used.sort.map { |name, users| "#{name} #{complaint(users.uniq)}" }.join("\n")
      end

      private

      def removed_names(module_name, units, mod)
        names = mod ? removed_from(mod, units) : exported_names(units)
        # The attributes of a removed entity go with its name.
        names.reject { _1.include?('.') && names.include?(_1.split('.').first) }.map { "#{module_name}.#{_1}" }
      end

      def removed_from(mod, units)
        exported_domain(units) - declared_names(mod) +
          mod.fetch(:removed_documents, []).map { _1.fetch(:name).to_s }
      end

      def exported_names(units)
        documents = units.select { _1['containment'] == 'Documents' }.map { _1['name'] }
        security = units.select { _1['type'] == 'Security$ModuleSecurity' }
        roles = security.flat_map { items(_1.fetch('doc'), 'ModuleRoles') }
        exported_domain(units) + documents + roles.map { name_of(_1) }
      end

      def exported_domain(units)
        units.select { _1['type'] == 'DomainModels$DomainModel' }.flat_map { domain_names(_1.fetch('doc')) }
      end

      def declared_names(mod)
        mod.fetch(:entities).flat_map do |entity|
          name = entity.fetch(:name).to_s
          [name, *entity.fetch(:attributes).map { "#{name}.#{_1.fetch(:name)}" },
           *entity.fetch(:associations).map { _1.fetch(:name).to_s }]
        end
      end

      def domain_names(doc)
        entities = items(doc, 'entities', 'Entities').flat_map do |entity|
          name = name_of(entity)
          [name, *items(entity, 'attributes', 'Attributes').map { "#{name}.#{name_of(_1)}" }]
        end
        associations = items(doc, 'associations', 'Associations', 'crossAssociations', 'CrossAssociations')
        entities + associations.map { name_of(_1) }
      end

      def items(doc, *keys) = doc.values_at(*keys).flatten.grep(Hash)
      def name_of(doc) = (doc['Name'] || doc['name']).to_s

      def scan(mpr, module_names)
        @pattern = name_pattern
        uses = Hash.new { |found, name| found[name] = [] }
        present = mpr.all_units.flat_map do |raw|
          doc = mpr.parse_contents(raw)
          owner = module_names[raw.fetch('UnitID')]
          collect_uses(doc, owner, label(doc, owner), uses)
          unit_names(doc).map { "#{owner}.#{_1}" }
        end
        [present, uses]
      end

      def name_pattern = /(?<![\w.])(?:#{Regexp.union(@names.sort_by { -_1.size })})(?!\w)/

      def unit_names(doc)
        doc['$Type'] == 'DomainModels$DomainModel' ? domain_names(doc) : [name_of(doc)]
      end

      def collect_uses(value, owner, user, uses)
        case value
        when Hash
          user = label(value, owner) if value['$Type'].to_s.match?(MEMBER_TYPES)
          value.except(*TEXT_KEYS).each_value { collect_uses(_1, owner, user, uses) }
        when Array then value.each { collect_uses(_1, owner, user, uses) }
        when String then value.scan(@pattern) { uses[_1] << user }
        end
      end

      def label(doc, owner)
        kind = doc['$Type'].to_s.split('$').last.delete_suffix('Impl').gsub(/(?<=[a-z\d])(?=[A-Z])/, ' ').downcase
        [kind, [owner, name_of(doc)].reject { _1.to_s.empty? }.join('.')].join(' ').strip
      end

      def complaint(users)
        more = users.size - LISTED_USES
        listed = users.first(LISTED_USES).join(', ') + (more.positive? ? " and #{more} more" : '')
        "is no longer declared in Ruby but is still used by #{listed}; " \
          'change what uses it, or rename it with `mxrb rename`'
      end
    end
  end
end
