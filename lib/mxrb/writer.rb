# frozen_string_literal: true

require_relative 'caption'

require 'base64'
require 'digest'
require 'fileutils'
require 'json'
require 'securerandom'
require 'sqlite3'
require 'time'
require_relative 'model/navigation'
require_relative 'writer/access_edit'
require_relative 'writer/flow_alignment'
require_relative 'writer/flow_placement'
require_relative 'writer/page_header'
require_relative 'writer/page_overlay'
require_relative 'writer/removals'
require_relative 'writer/data_sources'
require_relative 'forms/mpr_codec'
require_relative 'settings/mpr_codec'
require_relative 'ruby_app/presentation_contracts'

module Mxrb
  # Applies a DSL definition to a new or existing MPR. Names are used as the
  # stable key, making repeated `mxrb generate` runs idempotent.
  class Writer
    include DataSources

    ATTRIBUTE_DEFAULTS = { boolean: false }.freeze
    CONVENTIONAL_DOCUMENT_FOLDERS = {
      'Microflows$Microflow' => 'Flows',
      'Microflows$Nanoflow' => 'Flows',
      'ExportMappings$ExportMapping' => 'Export_Mappings',
      'ImportMappings$ImportMapping' => 'Import_Mappings',
      'JsonStructures$JsonStructure' => 'Json_Structures'
    }.freeze
    GLYPH_ICON_CODES = {
      'home' => 57_377, 'pets' => 57_349, 'heart' => 57_349,
      'calendar' => 57_609, 'calendar_today' => 57_609,
      'user' => 57_352, 'search' => 57_347, 'settings' => 57_369,
      'trash' => 57_376, 'file' => 57_378, 'time' => 57_379,
      'shopping_cart' => 57_622, 'tasks' => 57_655, 'checklist' => 57_655
    }.freeze

    LEGACY_NAVIGATION_PROFILES = {
      'Desktop' => 'DesktopProfile',
      'Tablet' => 'TabletProfile',
      'Phone' => 'PhoneProfile',
      'OfflinePhone' => 'OfflinePhoneProfile',
      'HybridPhone' => 'HybridPhoneProfile6',
      'HybridTablet' => 'HybridTabletProfile6'
    }.freeze

    RUBY_NATIVE_LIFECYCLE_EVENTS = %i[
      before_commit after_commit before_delete after_delete
    ].freeze

    FLOW_PARAMETER_FIELDS = {
      required: 'IsRequired', default_value: 'DefaultValue', documentation: 'Documentation'
    }.freeze

    HANDLED_ERROR_TYPES = %w[Continue Custom CustomWithoutRollBack].freeze

    # Set by synchronization to an earlier generation of the same project: a
    # new output starts as a copy of it (see #reusable).
    REUSE_OUTPUT = 'MXRB_REUSE_OUTPUT'

    def initialize(path, definition, reuse = ENV.fetch(REUSE_OUTPUT, nil))
      @path = File.expand_path(path)
      @definition = definition
      @progress = Progress::NullTask.instance
      @reuse = reuse.to_s.empty? ? nil : reuse
      @reusable = {}
    end

    # The navigation a declaration stores in a new model.
    def self.stored_navigation(version, declaration)
      writer = new('', { version: })
      Model::Navigation.new(writer.send(:modern_navigation_doc, {}, declaration))
    end

    # The page a definition stores in a new model.
    def self.stored_page(definition, page, module_name)
      document = new('', definition).send(:page_doc, page, module_name)
      Model::Page.allocate.tap { _1.decode(document) }
    end

    def write!
      mpr = nil
      validate_native_output_filename!
      native_units = prepared_native_units
      @exported_access_rules = AccessEdit.exported_rules(native_units)
      asset_manifest = project_asset_manifest
      total = 4 + native_units.count { _1['containment'] != 'Modules' } +
              @definition.fetch(:modules).size + Array(asset_manifest&.fetch('files', [])).size
      created = [@path, File.join(File.dirname(@path), 'mprcontents')].reject { File.exist?(_1) }
      Progress.with("Generating #{File.basename(@path)}", total:) do |progress|
        @progress = progress
        seed_output! if @reuse && !File.exist?(@path)
        create_project! unless File.exist?(@path)
        progress.advance(detail: 'project container')
        mpr = IO::MprFile.open(@path, apply_studio_compatibility: false)
        mpr.ensure_v2_contract!
        @digests = generation_digests(native_units)
        @reusable = reusable(mpr, @digests)
        if @reuse && @reusable.empty?
          # Another context: nothing of the earlier generation is kept.
          mpr.close
          discard_output!
          create_project!
          mpr = IO::MprFile.open(@path, apply_studio_compatibility: false)
          mpr.ensure_v2_contract!
        end
        mpr.transaction do
          # Existing projects must use the target schema while their units are
          # rewritten. Updating metadata after the write leaves unchanged
          # documents encoded with the source version's BSON representation.
          mpr.update_version!(@definition.fetch(:version))
          apply(mpr, native_units)
          if studio_compatibility_required?
            mpr.apply_studio_compatibility!
          else
            project_onto_stored_fields(mpr, native_units)
          end
          write_native_compatibility(mpr, native_units)
          mpr.write_architecture_definition(@definition)
          mpr.write_ruby_app_sources(ruby_app_source_files) if @definition[:ruby_app_sources_path]
          mpr.write_generation_digests(@digests)
        end
        progress.advance(detail: 'model transaction')
        materialize_project_assets(asset_manifest)
        materialize_design_system
        progress.advance(detail: 'design system')
      end
      self
    rescue StandardError
      # A generation that fails leaves no project behind: what it had written so
      # far opens as a valid, nearly empty project. An output that was already
      # there is kept as the rolled-back transaction left it.
      mpr&.close
      mpr = nil
      FileUtils.rm_rf(created) if created
      raise
    ensure
      @progress = Progress::NullTask.instance
      mpr&.close
    end

    # Native documents and pages are most of a generation's time. When the
    # output already holds a generation of this project in the same context
    # (version, project-level definition, native baseline, module order),
    # those whose definition did not change are already written as this
    # generation would write them, and are kept. Everything else is written.
    def reusable(mpr, digests)
      return {} unless @reuse

      previous = mpr.generation_digests
      return {} unless digests['context'] && previous && previous['context'] == digests['context']

      previous.fetch('modules')
    end

    # The context holds what every module's output depends on, including the
    # native baseline outside modules; each module adds its own baseline, so
    # an applied edit (which refreshes the baseline of its module) leaves the
    # other modules reusable.
    def seed_output!
      FileUtils.mkdir_p(File.dirname(@path))
      FileUtils.cp(@reuse, @path)
      contents = File.join(File.dirname(@reuse), 'mprcontents')
      FileUtils.cp_r(contents, File.dirname(@path)) if File.directory?(contents)
    end

    def discard_output!
      FileUtils.rm_f(@path)
      FileUtils.rm_rf(File.join(File.dirname(@path), 'mprcontents'))
    end

    # A module whose native steps run again starts empty, as in a new
    # output, so documents its Ruby no longer declares do not survive.
    def reset_module(mpr, module_id)
      mpr.children_of(module_id).each do |child|
        reset_module(mpr, child.fetch('UnitID'))
        mpr.delete_unit(child.fetch('UnitID'))
      end
    end

    def generation_digests(native_units)
      by_module = native_units.group_by { _1['module'] }
      context = [@definition.except(:modules), by_module.fetch(nil, []),
                 @definition.fetch(:modules).map { _1.fetch(:name).to_s }]
      modules = @definition.fetch(:modules).to_h do |mod|
        name = mod.fetch(:name).to_s
        [name, { 'native' => definition_digest([native_inputs(mod), by_module.fetch(name, [])]),
                 'pages' => mod.fetch(:pages).to_h { [_1.fetch(:name).to_s, definition_digest(_1)] } }]
      end
      { 'context' => definition_digest(context), 'modules' => modules }
    end

    # What the native steps of a module write, and which of their units the
    # Ruby documents then replace: adding or removing a Ruby document leaves
    # the native baseline (or not) under it.
    def native_inputs(mod)
      declared = %i[pages microflows nanoflows rules menus enumerations constants scheduled_events entities]
                 .to_h { |kind| [kind, Array(mod[kind]).map { _1.fetch(:name).to_s }] }
      members = Array(mod[:entities]).flat_map { |entity| [*entity[:attributes], *entity[:associations]].map { _1[:name].to_s } }
      mod.slice(:native_documents, :managed_native_document_types, :menus).merge(declared:, members:)
    end

    # nil when the value holds an object without a canonical form or JSON
    # (NaN): that part is then always written.
    def definition_digest(value)
      Digest::SHA256.hexdigest(JSON.generate(canonical(value)))
    rescue Uncanonical, JSON::GeneratorError
      nil
    end

    class Uncanonical < StandardError; end

    # Plain data for digests. Typed forms, pluggable widget and settings
    # objects have no JSON form (theirs would be their inspect string, an
    # address that changes per run), so they digest as their stable content.
    def canonical(value)
      case value
      when Hash then value.to_h { [canonical(_1), canonical(_2)] }
      when Array then value.map { canonical(_1) }
      when String then value.valid_encoding? ? value : { 'bytes' => Digest::SHA256.hexdigest(value) }
      when Symbol, Numeric, true, false, nil then value
      when Forms::Node
        { 'forms' => value.schema_type.name,
          'assignments' => value.assignments.map { [_1.property.name, canonical(_1.value)] } }
      when Pluggable::Node
        { 'widget' => value.widget_type.id, 'object' => canonical(value.object),
          'outer' => canonical(value.instance_variable_get(:@outer)) }
      when Pluggable::ObjectNode
        { 'assignments' => value.assignments.map do
          [_1.property.key, canonical(_1.value), canonical(_1.source_variable)]
        end }
      when BSON::Binary then { 'binary' => Digest::SHA256.hexdigest(value.data), 'type' => value.type }
      when Settings::Node then { 'node' => value.storage_type, 'fields' => canonical(value.fields) }
      when Settings::BinaryAsset
        { 'binary' => Digest::SHA256.hexdigest(value.bytes), 'subtype' => value.subtype, 'path' => value.path }
      when Data then { 'data' => value.class.name, 'members' => canonical(value.to_h) }
      else raise Uncanonical, value.class.name
      end
    end

    def reused?(mod, *part)
      key = [mod.fetch(:name).to_s, *part]
      previous = @reusable.dig(*key)
      !previous.nil? && previous == @digests.fetch('modules').dig(*key)
    end

    # Incrementally applies Ruby-first pages and flows to an existing module.
    # Unlike #write!, this deliberately does not rewrite the domain model,
    # security, settings, or unrelated native documents.
    def synchronize_ruby_documents!(mpr, module_name:, pages: [], microflows: [], nanoflows: [],
                                    rules: [], navigation_items: [])
      root_id = mpr.root_unit.fetch('UnitID')
      raw_module = find_named(mpr, 'Modules', root_id, module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      definition = {
        name: module_name.to_s, pages: Array(pages), microflows: Array(microflows),
        nanoflows: Array(nanoflows), rules: Array(rules), menus: [], enumerations: [], constants: [],
        scheduled_events: []
      }
      mpr.transaction do
        write_documents(mpr, raw_module.fetch('UnitID'), definition)
        synchronize_ruby_navigation!(mpr, root_id, navigation_items)
      end
      self
    end

    # Applies the authoritative association declarations of Ruby Record classes
    # without rewriting entities or opaque domain-model metadata.
    def synchronize_ruby_associations!(mpr, module_name:, entities:)
      root_id = mpr.root_unit.fetch('UnitID')
      raw_module = find_named(mpr, 'Modules', root_id, module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      module_id = raw_module.fetch('UnitID')
      raw_domain = mpr.units_by_containment('DomainModel').find { _1['ContainerID'] == module_id }
      raise ValidationError, "Mendix module #{module_name} has no domain model" unless raw_domain

      synchronize_ruby_domain_associations!(mpr, raw_domain, module_name.to_s, Array(entities))
      self
    end

    # Incrementally applies authoritative Ruby enumeration declarations while
    # retaining native fields, localization structures, and stable ids.
    def synchronize_ruby_enumerations!(mpr, module_name:, enumerations:)
      root_id = mpr.root_unit.fetch('UnitID')
      raw_module = find_named(mpr, 'Modules', root_id, module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      declarations = Array(enumerations)
      validate_ruby_enumerations!(module_name, declarations)
      module_id = raw_module.fetch('UnitID')
      existing = collect_documents(mpr, module_id).filter_map do |raw|
        document = mpr.parse_contents(raw)
        [raw, document] if document['$Type'] == 'Enumerations$Enumeration'
      end
      by_id = existing.to_h { |raw, doc| [IO::BsonCodec.extract_id(doc['$ID']) || raw['UnitID'], [raw, doc]] }
      by_name = existing.to_h { |raw, doc| [doc['Name'].to_s, [raw, doc]] }

      mpr.transaction do
        declarations.each do |declaration|
          id = declaration[:id].to_s
          named = by_name[declaration.fetch(:name).to_s]
          validate_ruby_identity!(id, by_id, named, "enumeration #{module_name}.#{declaration.fetch(:name)}")
          pair = (!id.empty? && by_id[id]) || named
          raw, previous = pair
          document = ruby_enumeration_doc(declaration, previous:)
          if raw
            mpr.update_unit(raw.fetch('UnitID'), document)
          else
            unit_id = id.empty? ? nil : id
            mpr.insert_unit(
              container_uuid: module_id, containment_name: 'Documents',
              contents_doc: document, unit_uuid: unit_id
            )
          end
        end
      end
      self
    end

    # Validates the complete collection before any native write. Only named
    # scalar properties are accepted; unknown baseline fields remain private.
    def plan_ruby_regular_expressions(mpr, module_name:, expressions:, remove_ids: [])
      raw_module = find_named(mpr, 'Modules', mpr.root_unit.fetch('UnitID'), module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      module_id = raw_module.fetch('UnitID')
      existing = collect_documents(mpr, module_id).filter_map do |raw|
        document = mpr.parse_contents(raw)
        [raw, document] if document['$Type'] == RubyApp::RegularExpression::TYPE
      end
      by_id = existing.to_h { |raw, doc| [IO::BsonCodec.extract_id(doc['$ID']) || raw['UnitID'], [raw, doc]] }
      by_name = existing.group_by { |_raw, doc| doc['Name'].to_s }
      declarations = Array(expressions)
      names = declarations.map { _1.fetch(:name).to_s }
      ids = declarations.map { _1[:id].to_s }.reject(&:empty?)
      if names.any?(&:empty?) || names.uniq.size != names.size || ids.uniq.size != ids.size
        raise ValidationError, 'duplicate or empty regular-expression declarations'
      end

      changes = declarations.map do |declaration|
        id = declaration[:id].to_s
        validate_ruby_uuid!(id, 'regular expression')
        matches = by_name.fetch(declaration.fetch(:name).to_s, [])
        raise ValidationError, 'ambiguous native regular-expression name' if matches.size > 1

        named = matches.first
        pair = by_id[id]
        if !id.empty? && !pair && (mpr.unit(id) || mpr.all_units.any? do |unit|
          regular_expression_identity_in_use?(mpr.parse_contents(unit), id)
        end)
          raise ValidationError, 'regular-expression identity conflicts with a native identity, family or module'
        end
        if !id.empty? && named && named != pair
          raise ValidationError, 'regular-expression identity conflicts with its native name'
        end

        pair ||= named if id.empty?
        properties = declaration.fetch(:properties)
        properties.each do |key, value|
          valid = RubyApp::RegularExpression::FIELDS.value?(key) &&
                  (value.nil? || (key == 'Excluded' ? [true, false].include?(value) : value.is_a?(String)))
          raise ValidationError, 'invalid regular-expression property type' unless valid
        end
        absent = Array(declaration[:absent_properties])
        unless (absent - RubyApp::RegularExpression::FIELDS.values).empty? && (absent & properties.keys).empty?
          raise ValidationError, 'invalid regular-expression presence metadata'
        end
        if !pair && !properties['Expression'].is_a?(String)
          raise ValidationError, 'a new regular expression requires its expression String'
        end

        [declaration, *pair]
      end
      removed = Array(remove_ids).map do |id|
        pair = by_id[id.to_s]
        raise ValidationError, 'removed regular-expression identity is outside its collection' unless pair
        if changes.any? { |_declaration, raw, _doc| raw == pair.first }
          raise ValidationError, 'regular expression cannot be both retained and removed'
        end

        pair.first.fetch('UnitID')
      end
      { module_id:, changes:, removed: }
    end

    def synchronize_ruby_regular_expressions!(mpr, module_name:, expressions:, remove_ids: [])
      plan = plan_ruby_regular_expressions(mpr, module_name:, expressions:, remove_ids:)
      mpr.transaction do
        plan.fetch(:changes).each do |declaration, raw, previous|
          id = declaration[:id].to_s
          id = SecureRandom.uuid if id.empty?
          document = previous || {
            '$ID' => id, '$Type' => RubyApp::RegularExpression::TYPE,
            'Documentation' => '', 'Excluded' => false, 'ExportLevel' => 'Hidden'
          }
          document = document.reject { |key, _value| Array(declaration[:absent_properties]).include?(key) }
                             .merge(declaration.fetch(:properties)).merge('Name' => declaration.fetch(:name).to_s)
          if raw
            mpr.update_unit(raw.fetch('UnitID'), document)
          else
            mpr.insert_unit(container_uuid: plan.fetch(:module_id), containment_name: 'Documents',
                            contents_doc: document, unit_uuid: id)
          end
        end
        plan.fetch(:removed).each { mpr.delete_unit(_1) }
      end
      self
    end

    def regular_expression_identity_in_use?(value, identifier)
      case value
      when Hash
        IO::BsonCodec.extract_id(value['$ID']).to_s == identifier ||
          value.values.any? { regular_expression_identity_in_use?(_1, identifier) }
      when Array then value.any? { regular_expression_identity_in_use?(_1, identifier) }
      else false
      end
    end
    private :regular_expression_identity_in_use?

    # Incrementally applies Ruby constant declarations without revealing or
    # replacing private defaults unless the declaration supplies a new value.
    def synchronize_ruby_constants!(mpr, module_name:, constants:)
      root_id = mpr.root_unit.fetch('UnitID')
      raw_module = find_named(mpr, 'Modules', root_id, module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      declarations = Array(constants)
      validate_ruby_constants!(module_name, declarations)
      module_id = raw_module.fetch('UnitID')
      existing = collect_documents(mpr, module_id).filter_map do |raw|
        document = mpr.parse_contents(raw)
        [raw, document] if document['$Type'] == 'Constants$Constant'
      end
      by_id = existing.to_h { |raw, doc| [IO::BsonCodec.extract_id(doc['$ID']) || raw['UnitID'], [raw, doc]] }
      by_name = existing.to_h { |raw, doc| [doc['Name'].to_s, [raw, doc]] }
      legacy = existing.any? { |_raw, doc| doc.key?('DataType') && !doc.key?('Type') } ||
               mpr.mendix_version.to_s.split('.').first.to_i < 7

      mpr.transaction do
        declarations.each do |declaration|
          id = declaration[:id].to_s
          named = by_name[declaration.fetch(:name).to_s]
          validate_ruby_identity!(id, by_id, named, "constant #{module_name}.#{declaration.fetch(:name)}")
          pair = (!id.empty? && by_id[id]) || named
          raw, previous = pair
          document = ruby_constant_doc(declaration, previous:, legacy:)
          if raw
            mpr.update_unit(raw.fetch('UnitID'), document)
          else
            unit_id = id.empty? ? nil : id
            mpr.insert_unit(
              container_uuid: module_id, containment_name: 'Documents',
              contents_doc: document, unit_uuid: unit_id
            )
          end
        end
      end
      self
    end

    # Applies authoritative entity access rules directly to the embedded
    # domain model while retaining rule/member IDs and unsupported metadata.
    def synchronize_ruby_entity_access!(mpr, module_name:, entities:)
      root_id = mpr.root_unit.fetch('UnitID')
      raw_module = find_named(mpr, 'Modules', root_id, module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      module_id = raw_module.fetch('UnitID')
      raw_domain = mpr.units_by_containment('DomainModel').find { _1['ContainerID'] == module_id }
      raise ValidationError, "Mendix module #{module_name} has no domain model" unless raw_domain

      domain = mpr.parse_contents(raw_domain)
      entities_key = native_key(domain, 'entities', 'Entities')
      payload = IO::BsonCodec.parse_array(domain[entities_key])
      existing = payload.fetch(:items).to_h do |entity|
        [(entity['name'] || entity['Name']).to_s, entity]
      end
      Array(entities).each do |declaration|
        rules = declaration[:access_rules]
        next if rules.nil?

        name = declaration.fetch(:name).to_s
        entity = existing[name]
        raise ValidationError, "entity #{module_name}.#{name} does not exist" unless entity

        rules_key = native_key(entity, 'accessRules', 'AccessRules')
        entity[rules_key] = ruby_access_rule_docs(
          Array(rules), entity[rules_key], module_name.to_s, name
        )
      end
      domain[entities_key] = IO::BsonCodec.build_array(
        payload.fetch(:items), marker: payload.fetch(:marker)
      )
      mpr.transaction { mpr.update_unit(raw_domain.fetch('UnitID'), domain) }
      self
    end

    # Applies authoritative indexes and system-member flags without replacing
    # the surrounding entity/generalization documents.
    def synchronize_ruby_entity_structures!(mpr, module_name:, entities:)
      root_id = mpr.root_unit.fetch('UnitID')
      raw_module = find_named(mpr, 'Modules', root_id, module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      module_id = raw_module.fetch('UnitID')
      raw_domain = mpr.units_by_containment('DomainModel').find { _1['ContainerID'] == module_id }
      raise ValidationError, "Mendix module #{module_name} has no domain model" unless raw_domain

      domain = mpr.parse_contents(raw_domain)
      entities_key = native_key(domain, 'entities', 'Entities')
      payload = IO::BsonCodec.parse_array(domain[entities_key])
      existing = payload.fetch(:items).to_h do |entity|
        [(entity['name'] || entity['Name']).to_s, entity]
      end
      declarations = Array(entities)
      declarations.each do |declaration|
        name = declaration.fetch(:name).to_s
        entity = existing[name]
        raise ValidationError, "entity #{module_name}.#{name} does not exist" unless entity

        unless declaration[:indexes].nil?
          synchronize_ruby_indexes!(entity, declaration[:indexes], module_name.to_s, name)
        end
        synchronize_ruby_system_members!(entity, declaration[:system_members]) \
          unless declaration[:system_members].nil?
        synchronize_ruby_generalization!(entity, declaration[:generalization]) \
          unless declaration[:generalization].nil?
        unless declaration[:oql_view].nil?
          synchronize_ruby_oql_view!(entity, declaration[:oql_view], module_name.to_s, name)
          synchronize_ruby_oql_member_values!(entity)
        end
      end
      domain[entities_key] = IO::BsonCodec.build_array(
        payload.fetch(:items), marker: payload.fetch(:marker)
      )
      mpr.transaction do
        mpr.update_unit(raw_domain.fetch('UnitID'), domain)
        synchronize_ruby_oql_documents!(mpr, module_id, module_name.to_s, declarations)
      end
      self
    end

    # Applies authoritative native validation rules and Mendix lifecycle
    # handlers while keeping unrelated entity metadata opaque.
    def synchronize_ruby_entity_behaviors!(mpr, module_name:, entities:)
      root_id = mpr.root_unit.fetch('UnitID')
      raw_module = find_named(mpr, 'Modules', root_id, module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      module_id = raw_module.fetch('UnitID')
      raw_domain = mpr.units_by_containment('DomainModel').find { _1['ContainerID'] == module_id }
      raise ValidationError, "Mendix module #{module_name} has no domain model" unless raw_domain

      domain = mpr.parse_contents(raw_domain)
      entities_key = native_key(domain, 'entities', 'Entities')
      payload = IO::BsonCodec.parse_array(domain[entities_key])
      existing = payload.fetch(:items).to_h do |entity|
        [(entity['name'] || entity['Name']).to_s, entity]
      end
      Array(entities).each do |declaration|
        name = declaration.fetch(:name).to_s
        entity = existing[name]
        raise ValidationError, "entity #{module_name}.#{name} does not exist" unless entity

        unless declaration[:lifecycle].nil?
          key = native_existing_key(entity, 'eventHandlers', 'EventHandlers') || 'EventHandlers'
          entity[key] = ruby_lifecycle_docs(declaration[:lifecycle], entity[key], module_name, name)
        end
        next if declaration[:validation_rules].nil?

        key = native_existing_key(entity, 'validationRules', 'ValidationRules') || 'ValidationRules'
        attributes_key = native_existing_key(entity, 'attributes', 'Attributes') || 'Attributes'
        attribute_names = IO::BsonCodec.parse_array(entity[attributes_key]).fetch(:items).map do |attribute|
          (attribute['name'] || attribute['Name']).to_s
        end
        entity[key] = ruby_validation_rule_docs(
          declaration[:validation_rules], entity[key], module_name, name, attribute_names
        )
      end
      domain[entities_key] = IO::BsonCodec.build_array(
        payload.fetch(:items), marker: payload.fetch(:marker)
      )
      mpr.transaction { mpr.update_unit(raw_domain.fetch('UnitID'), domain) }
      self
    end

    # Applies an authoritative module-role collection while preserving
    # unsupported role entries and native document metadata.
    def synchronize_ruby_module_security!(mpr, module_name:, security:)
      root_id = mpr.root_unit.fetch('UnitID')
      raw_module = find_named(mpr, 'Modules', root_id, module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      module_id = raw_module.fetch('UnitID')
      raw = mpr.children_of(module_id).find { _1['ContainmentName'] == 'ModuleSecurity' }
      return self if raw.nil? && security[:id].to_s.empty? && Array(security[:roles]).empty?

      previous = raw ? mpr.parse_contents(raw) : {}
      document = ruby_module_security_doc(security, previous, module_name.to_s)
      mpr.transaction do
        if raw
          mpr.update_unit(raw.fetch('UnitID'), document)
        else
          mpr.insert_unit(
            container_uuid: module_id, containment_name: 'ModuleSecurity',
            contents_doc: document, unit_uuid: document.fetch('$ID')
          )
        end
      end
      self
    end

    # Applies the editable project-security surface without exposing stored
    # passwords or replacing native access containers and unknown properties.
    def synchronize_ruby_project_security!(mpr, security:)
      root_id = mpr.root_unit.fetch('UnitID')
      raw = mpr.children_of(root_id).find do |unit|
        unit['ContainmentName'] == 'ProjectDocuments' &&
          mpr.parse_contents(unit)['$Type'] == 'Security$ProjectSecurity'
      end
      previous = raw ? mpr.parse_contents(raw) : {}
      document = ruby_project_security_doc(security, previous)
      mpr.transaction do
        if raw
          mpr.update_unit(raw.fetch('UnitID'), document)
        else
          mpr.insert_unit(
            container_uuid: root_id, containment_name: 'ProjectDocuments',
            contents_doc: document, unit_uuid: document.fetch('$ID')
          )
        end
      end
      self
    end

    # Applies the authoritative scheduled-event collection for one module.
    def synchronize_ruby_scheduled_events!(mpr, module_name:, events:)
      root_id = mpr.root_unit.fetch('UnitID')
      raw_module = find_named(mpr, 'Modules', root_id, module_name.to_s)
      raise ValidationError, "Mendix module #{module_name} does not exist" unless raw_module

      declarations = Array(events)
      validate_ruby_scheduled_events!(module_name, declarations)
      module_id = raw_module.fetch('UnitID')
      existing = collect_documents(mpr, module_id).filter_map do |raw|
        document = mpr.parse_contents(raw)
        [raw, document] if document['$Type'] == 'ScheduledEvents$ScheduledEvent'
      end
      by_id = existing.to_h do |raw, document|
        [IO::BsonCodec.extract_id(document['$ID']) || raw['UnitID'], [raw, document]]
      end
      by_name = existing.to_h { |raw, document| [document['Name'].to_s, [raw, document]] }
      retained = []
      mpr.transaction do
        declarations.each do |declaration|
          id = declaration[:id].to_s
          named = by_name[declaration.fetch(:name).to_s]
          validate_ruby_identity!(
            id, by_id, named,
            "scheduled event #{module_name}.#{declaration.fetch(:name)}"
          )
          raw, previous = (!id.empty? && by_id[id]) || named
          document = ruby_scheduled_event_doc(declaration, previous, module_name.to_s)
          if raw
            retained << raw.fetch('UnitID')
            mpr.update_unit(raw.fetch('UnitID'), document)
          else
            retained << mpr.insert_unit(
              container_uuid: module_id, containment_name: 'Documents',
              contents_doc: document, unit_uuid: document.fetch('$ID')
            )
          end
        end
        existing.each do |raw,|
          mpr.delete_unit(raw.fetch('UnitID')) unless retained.include?(raw.fetch('UnitID'))
        end
      end
      self
    end

    # Canonical editor-shape serializers shared by incremental semantic plans.
    def build_domain_entity_document(entity, module_name:, previous: nil, index: 0)
      entity_doc(entity, module_name, previous, index)
    end

    def build_domain_attribute_document(attribute, previous: nil)
      attribute_doc(attribute, previous)
    end

    private

    ACCESS_RIGHTS = %i[None ReadOnly ReadWrite].freeze
    ACCESS_MEMBER_KINDS = %i[attribute association].freeze
    SYSTEM_INDEX_MEMBERS = %w[CreatedDate ChangedDate].freeze
    ZERO_UUID = '00000000-0000-0000-0000-000000000000'

    def ruby_access_rule_docs(declarations, previous, module_name, entity_name)
      validate_ruby_access_rules!(declarations, module_name, entity_name)
      payload = IO::BsonCodec.parse_array(previous)
      supported, opaque = payload.fetch(:items).partition do |rule|
        rule.is_a?(Hash) && rule['$Type'] == 'DomainModels$AccessRule'
      end
      by_id = supported.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_signature = supported.group_by { access_rule_signature(_1) }
      rules = declarations.map do |declaration|
        id = declaration[:id].to_s
        signature_match = Array(by_signature[access_rule_declaration_signature(declaration)]).then do |matches|
          matches.one? ? matches.first : nil
        end
        validate_ruby_nested_identity!(id, by_id, signature_match, 'access rule')
        current = (!id.empty? && by_id[id]) || signature_match
        ruby_access_rule_doc(declaration, current, module_name, entity_name)
      end
      IO::BsonCodec.build_array(rules + opaque, marker: payload.fetch(:marker))
    end

    def synchronize_ruby_indexes!(entity, declarations, module_name, entity_name)
      attributes_key = native_key(entity, 'attributes', 'Attributes')
      attributes = IO::BsonCodec.parse_array(entity[attributes_key])[:items]
      attribute_ids = attributes.to_h do |attribute|
        [(attribute['name'] || attribute['Name']).to_s,
         IO::BsonCodec.extract_id(attribute['$ID'])]
      end
      indexes_key = native_key(entity, 'indexes', 'Indexes')
      entity[indexes_key] = ruby_index_docs(
        Array(declarations), entity[indexes_key], attribute_ids, module_name, entity_name
      )
    end

    def ruby_index_docs(declarations, previous, attribute_ids, module_name, entity_name)
      validate_ruby_indexes!(declarations, attribute_ids, module_name, entity_name)
      payload = IO::BsonCodec.parse_array(previous)
      supported, opaque = payload.fetch(:items).partition do |index|
        index.is_a?(Hash) && index['$Type'] == 'DomainModels$EntityIndex'
      end
      names_by_id = attribute_ids.to_h { |name, id| [id, name] }
      by_id = supported.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_signature = supported.group_by { ruby_index_signature(_1, names_by_id) }
      indexes = declarations.map do |declaration|
        id = declaration[:id].to_s
        matches = Array(by_signature[ruby_index_declaration_signature(declaration)])
        semantic_match = matches.one? ? matches.first : nil
        validate_ruby_nested_identity!(id, by_id, semantic_match, 'index')
        current = (!id.empty? && by_id[id]) || semantic_match
        ruby_index_doc(declaration, current, attribute_ids)
      end
      IO::BsonCodec.build_array(indexes + opaque, marker: payload.fetch(:marker))
    end

    def validate_ruby_indexes!(declarations, attribute_ids, module_name, entity_name)
      ids = declarations.map { _1[:id].to_s }.reject(&:empty?)
      signatures = declarations.map { ruby_index_declaration_signature(_1) }
      if ids.uniq.size != ids.size || signatures.uniq.size != signatures.size
        raise ValidationError, "duplicate indexes for #{module_name}.#{entity_name}"
      end

      declarations.each do |index|
        validate_ruby_uuid!(index[:id], "index for #{module_name}.#{entity_name}")
        validate_ruby_uuid!(index[:guid], "index GUID for #{module_name}.#{entity_name}")
        members = Array(index[:members])
        raise ValidationError, "empty index for #{module_name}.#{entity_name}" if members.empty?

        member_ids = members.map { _1[:id].to_s }.reject(&:empty?)
        raise ValidationError, "duplicate index members for #{module_name}.#{entity_name}" \
          unless member_ids.uniq.size == member_ids.size

        members.each do |member|
          validate_ruby_uuid!(member[:id], "index member for #{module_name}.#{entity_name}")
          name = member.fetch(:name).to_s
          type = canonical_index_member_type(member.fetch(:type, :Normal))
          if type != 'Normal'
            raise ValidationError, "unknown indexed system member #{module_name}.#{entity_name}.#{name}" \
              unless ruby_system_index_member?(member)

            next
          end

          raise ValidationError, "unknown indexed attribute #{module_name}.#{entity_name}.#{name}" \
            unless attribute_ids.key?(name)
        end
      end
    end

    def ruby_index_doc(declaration, current, attribute_ids)
      previous = current || {}
      id = declaration[:id].to_s
      id = IO::BsonCodec.extract_id(previous['$ID']) || SecureRandom.uuid if id.empty?
      guid = declaration[:guid].to_s
      guid = IO::BsonCodec.extract_id(previous['GUID']) || id if guid.empty?
      members_payload = IO::BsonCodec.parse_array(previous['Attributes'])
      previous_members = members_payload.fetch(:items)
      by_id = previous_members.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_name = previous_members.to_h do |member|
        [ruby_index_member_signature(member, attribute_ids.invert), member]
      end
      members = Array(declaration[:members]).map do |member|
        member_id = member[:id].to_s
        prior = (!member_id.empty? && by_id[member_id]) ||
                by_name[ruby_index_member_declaration_signature(member)]
        ruby_index_member_doc(member, prior, attribute_ids)
      end
      previous.merge(
        '$ID' => id, '$Type' => previous['$Type'] || 'DomainModels$EntityIndex',
        'GUID' => binary_uuid(guid),
        'Attributes' => IO::BsonCodec.build_array(members, marker: members_payload.fetch(:marker)),
        'IncludeInOffline' => declaration.fetch(:include_offline, false) == true
      )
    end

    def ruby_index_member_doc(declaration, current, attribute_ids)
      previous = current || {}
      id = declaration[:id].to_s
      id = IO::BsonCodec.extract_id(previous['$ID']) || SecureRandom.uuid if id.empty?
      previous.merge(
        '$ID' => id, '$Type' => previous['$Type'] || 'DomainModels$IndexedAttribute',
        'Type' => canonical_index_member_type(declaration.fetch(:type, :Normal)),
        'AttributePointer' => binary_uuid(ruby_index_member_pointer(declaration, attribute_ids)),
        'AssociationPointer' => previous.fetch(
          'AssociationPointer', binary_uuid(ZERO_UUID)
        ),
        'Ascending' => declaration.fetch(:ascending, true) == true
      )
    end

    def ruby_index_signature(index, names_by_id)
      members = IO::BsonCodec.parse_array(index['Attributes'])[:items]
      members.map { ruby_index_member_signature(_1, names_by_id) }
    end

    def ruby_index_declaration_signature(index)
      Array(index[:members]).map { ruby_index_member_declaration_signature(_1) }
    end

    def ruby_index_member_signature(member, names_by_id)
      type = member.fetch('Type', 'Normal').to_s
      name = type == 'Normal' ? names_by_id[IO::BsonCodec.extract_id(member['AttributePointer'])] : type
      [name, type]
    end

    def ruby_index_member_declaration_signature(member)
      [member.fetch(:name).to_s, canonical_index_member_type(member.fetch(:type, :Normal))]
    end

    def canonical_index_member_type(value)
      {
        'normal' => 'Normal', 'created_date' => 'CreatedDate', 'changed_date' => 'ChangedDate'
      }.fetch(value.to_s, value.to_s)
    end

    def ruby_system_index_member?(member)
      name, type = ruby_index_member_declaration_signature(member)
      type != 'Normal' && SYSTEM_INDEX_MEMBERS.include?(name) && name == type
    end

    def ruby_index_member_pointer(member, attribute_ids)
      name, type = ruby_index_member_declaration_signature(member)
      return attribute_ids.fetch(name) if type == 'Normal'
      return ZERO_UUID if ruby_system_index_member?(member)

      raise ValidationError, "unknown indexed system member #{name}"
    end

    def synchronize_ruby_system_members!(entity, declaration)
      key = native_existing_key(
        entity, 'generalization', 'Generalization', 'maybeGeneralization', 'MaybeGeneralization'
      ) || 'MaybeGeneralization'
      generalization = entity[key]
      unless generalization.is_a?(Hash) && generalization['$Type'].to_s.end_with?('NoGeneralization')
        raise ValidationError, 'system members require an entity without generalization'
      end

      fields = {
        owner: %w[hasOwner HasOwnerAttr], created_date: %w[hasCreatedDate HasCreatedDateAttr],
        changed_date: %w[hasChangedDate HasChangedDateAttr],
        changed_by: %w[hasChangedBy HasChangedByAttr]
      }
      fields.each do |name, variants|
        field = native_existing_key(generalization, *variants) || variants.last
        generalization[field] = declaration.fetch(name, false) == true
      end
    end

    def synchronize_ruby_generalization!(entity, target)
      declaration = target.respond_to?(:to_h) ? target.to_h.transform_keys(&:to_sym) : { target: }
      target = declaration.fetch(:target).to_s
      raise ValidationError, 'generalization target cannot be empty' if target.empty?

      validate_ruby_uuid!(declaration[:id], "generalization for #{target}")

      key = native_existing_key(
        entity, 'generalization', 'Generalization', 'maybeGeneralization', 'MaybeGeneralization'
      ) || 'MaybeGeneralization'
      previous = entity[key].is_a?(Hash) ? entity[key] : {}
      reference_key = native_existing_key(previous, 'generalization', 'Generalization') || 'Generalization'
      type = previous['$Type'].to_s
      declared_id = declaration[:id].to_s
      document = previous.merge(
        '$ID' => declared_id.empty? ? (previous['$ID'] || SecureRandom.uuid) : declared_id,
        '$Type' => if type.end_with?('Generalization') && !type.end_with?('NoGeneralization')
                     type
                   else
                     'DomainModels$Generalization'
                   end,
        reference_key => target
      )
      if target.start_with?('System.') && type.end_with?('NoGeneralization')
        {
          'Persistable' => true, 'HasCreatedDateAttr' => true,
          'HasChangedDateAttr' => true, 'HasOwnerAttr' => true,
          'HasChangedByAttr' => true
        }.each do |name, value|
          field = native_existing_key(document, name.sub(/Attr\z/, ''), name) || name
          document[field] = value
        end
      end
      entity[key] = document
    end

    def synchronize_ruby_oql_view!(entity, declaration, module_name, entity_name)
      validate_ruby_uuid!(declaration[:source_id], "OQL source for #{module_name}.#{entity_name}")
      validate_ruby_uuid!(declaration[:document_id], "OQL document for #{module_name}.#{entity_name}")
      source = declaration[:source].to_s
      query = declaration[:query]
      if source.empty? && query.to_s.empty?
        raise ValidationError, "OQL view #{module_name}.#{entity_name} requires source or query"
      end

      # Keep a resolvable document for Studio Pro 11, while Mendix 10 still
      # reads the query directly from the entity's source.
      source = "#{module_name}.#{entity_name}" if source.empty? && !query.nil?
      declared_id = declaration[:source_id].to_s

      key = native_existing_key(entity, 'source', 'Source') || 'Source'
      previous = entity[key].is_a?(Hash) ? entity[key] : {}
      previous_id = IO::BsonCodec.extract_id(previous['$ID'])
      if !declared_id.empty? && previous_id && declared_id != previous_id
        raise ValidationError, "OQL source id does not match #{module_name}.#{entity_name}"
      end

      source_key = native_existing_key(previous, 'sourceDocument', 'SourceDocument') ||
                   'SourceDocument'
      normalized = previous.merge(
        '$ID' => declared_id.empty? ? (previous_id || SecureRandom.uuid) : declared_id,
        '$Type' => 'DomainModels$OqlViewEntitySource', source_key => source
      )
      synchronize_oql_source_query!(normalized, query)
      entity[key] = normalized
      %w[oqlQuery OqlQuery OQLQuery].each { entity.delete(_1) }

      # The matching ViewEntitySourceDocument is synchronized separately.
    end

    def synchronize_oql_source_query!(source, query)
      query = source['Oql'] if query.nil?
      %w[oql Oql OQL].each { source.delete(_1) }
      source['Oql'] = query if @definition[:version].to_s.to_i == 10 && !query.nil?
    end

    def synchronize_ruby_oql_member_values!(entity)
      attributes_key = native_existing_key(entity, 'attributes', 'Attributes') || 'Attributes'
      payload = IO::BsonCodec.parse_array(entity[attributes_key])
      payload.fetch(:items).each do |attribute|
        name = (attribute['name'] || attribute['Name']).to_s
        next if name.empty?

        value_key = native_existing_key(attribute, 'value', 'Value') || 'Value'
        previous = attribute[value_key].is_a?(Hash) ? attribute[value_key] : {}
        reference_key = native_existing_key(previous, 'reference', 'Reference') || 'Reference'
        value = previous.merge(
          '$ID' => previous['$ID'] || SecureRandom.uuid,
          '$Type' => 'DomainModels$OqlViewValue',
          reference_key => name
        )
        value.delete('DefaultValue')
        value.delete('defaultValue')
        attribute[value_key] = value
      end
      entity[attributes_key] = IO::BsonCodec.build_array(
        payload.fetch(:items), marker: payload.fetch(:marker)
      )
    end

    def synchronize_ruby_oql_documents!(mpr, module_id, module_name, entities)
      declarations = entities.filter_map do |entity|
        view = entity[:oql_view]
        next if view.nil? || view[:query].nil?

        entity_name = entity.fetch(:name).to_s
        source = view[:source].to_s
        source = "#{module_name}.#{entity_name}" if source.empty?
        [entity_name, view.merge(source:)]
      end
      return if declarations.empty?

      existing = collect_documents(mpr, module_id).filter_map do |raw|
        document = mpr.parse_contents(raw)
        [raw, document] if document['$Type'] == 'DomainModels$ViewEntitySourceDocument'
      end
      by_id = existing.to_h do |raw, document|
        [IO::BsonCodec.extract_id(document['$ID']) || raw['UnitID'], [raw, document]]
      end
      by_name = existing.to_h { |raw, document| [document['Name'].to_s, [raw, document]] }
      declarations.each do |entity_name, view|
        name = view.fetch(:source).to_s.split('.').last
        id = view[:document_id].to_s
        named = by_name[name]
        validate_ruby_identity!(id, by_id, named, "OQL document #{module_name}.#{name}")
        raw, previous = (!id.empty? && by_id[id]) || named
        document = (previous || {}).merge(
          '$ID' => id.empty? ? (previous&.dig('$ID') || SecureRandom.uuid) : id,
          '$Type' => 'DomainModels$ViewEntitySourceDocument',
          'Name' => name, 'Oql' => view.fetch(:query).to_s
        )
        if raw
          mpr.update_unit(raw.fetch('UnitID'), document)
        else
          mpr.insert_unit(
            container_uuid: module_id, containment_name: 'Documents',
            contents_doc: document, unit_uuid: id.empty? ? nil : id
          )
        end
      rescue KeyError
        raise ValidationError, "OQL view #{module_name}.#{entity_name} has an invalid declaration"
      end
    end

    def ruby_lifecycle_docs(declarations, previous, module_name, entity_name)
      payload = IO::BsonCodec.parse_array(previous)
      supported, opaque = payload.fetch(:items).partition do |handler|
        handler.is_a?(Hash) && handler['$Type'] == 'DomainModels$EventHandler'
      end
      by_id = supported.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_event = supported.group_by { lifecycle_signature(_1) }
      declarations = Array(declarations)
      ids = declarations.map { _1[:id].to_s }.reject(&:empty?)
      events = declarations.map { _1.fetch(:event).to_sym }
      if ids.uniq.size != ids.size || events.uniq.size != events.size
        raise ValidationError, "duplicate lifecycle handlers for #{module_name}.#{entity_name}"
      end

      handlers = declarations.map do |declaration|
        event = declaration.fetch(:event).to_sym
        unless RUBY_NATIVE_LIFECYCLE_EVENTS.include?(event)
          raise ValidationError, "unsupported native lifecycle event #{event}"
        end

        handler = declaration.fetch(:handler).to_s
        raise ValidationError, "lifecycle handler for #{module_name}.#{entity_name} is empty" \
          if handler.empty?

        id = declaration[:id].to_s
        validate_ruby_uuid!(id, "lifecycle handler for #{module_name}.#{entity_name}")
        matches = Array(by_event[event])
        semantic_match = matches.one? ? matches.first : nil
        validate_ruby_nested_identity!(id, by_id, semantic_match, "lifecycle handler #{event}")
        current = (!id.empty? && by_id[id]) || semantic_match
        ruby_lifecycle_doc(declaration, current, "#{module_name}.#{entity_name}")
      end
      IO::BsonCodec.build_array(handlers + opaque, marker: payload.fetch(:marker))
    end

    def ruby_module_security_doc(declaration, previous, module_name)
      current = previous || {}
      id = ruby_existing_or_stable_id(
        declaration[:id], current['$ID'], "module security #{module_name}",
        'module-security', module_name
      )
      payload = IO::BsonCodec.parse_array(current['ModuleRoles'])
      supported, opaque = payload.fetch(:items).partition do |role|
        role.is_a?(Hash) && role['$Type'] == 'Security$ModuleRole'
      end
      by_id = supported.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_name = supported.group_by { _1['Name'].to_s }
      declarations = Array(declaration[:roles])
      validate_ruby_security_declarations!(declarations, "module roles in #{module_name}")
      roles = declarations.map do |role|
        role_id = role[:id].to_s
        matches = Array(by_name[role.fetch(:name).to_s])
        semantic_match = matches.one? ? matches.first : nil
        validate_ruby_nested_identity!(role_id, by_id, semantic_match, "module role #{role.fetch(:name)}")
        prior = (!role_id.empty? && by_id[role_id]) || semantic_match || {}
        prior.merge(
          '$ID' => ruby_existing_or_stable_id(
            role_id, prior['$ID'], "module role #{role.fetch(:name)}",
            'module-role', module_name, role.fetch(:name)
          ),
          '$Type' => 'Security$ModuleRole',
          'Name' => role.fetch(:name).to_s,
          'Description' => role.fetch(:description, '').to_s
        )
      end
      current.merge(
        '$ID' => id, '$Type' => 'Security$ModuleSecurity',
        'ModuleRoles' => IO::BsonCodec.build_array(roles + opaque, marker: payload.fetch(:marker))
      )
    end

    def ruby_project_security_doc(declaration, previous)
      fresh = previous.empty?
      current = fresh ? project_security_doc(id: declaration[:id]) : previous
      id = ruby_existing_or_stable_id(
        declaration[:id], fresh ? nil : current['$ID'],
        'project security', 'project-security'
      )
      document = current.merge('$ID' => id, '$Type' => 'Security$ProjectSecurity')
      {
        security_level: 'SecurityLevel',
        check_security: 'CheckSecurity',
        strict_page_url_check: 'StrictPageUrlCheck',
        admin_user_name: 'AdminUserName',
        admin_password: 'AdminPassword',
        admin_user_role: 'AdminUserRole',
        demo_users_enabled: 'EnableDemoUsers',
        guest_access_enabled: 'EnableGuestAccess',
        guest_user_role: 'GuestUserRole',
        sign_in_microflow: 'SignInMicroflow',
        strict_mode: 'StrictMode'
      }.each do |definition_key, native_key|
        next unless declaration.key?(definition_key)

        value = declaration[definition_key]
        document[native_key] = if %i[
          check_security strict_page_url_check demo_users_enabled guest_access_enabled strict_mode
        ].include?(definition_key)
                                 value == true
                               else
                                 value.to_s
                               end
      end
      document['UserRoles'] = ruby_project_user_roles(
        declaration.fetch(:user_roles, []), fresh ? nil : current['UserRoles']
      )
      document['DemoUsers'] = ruby_project_demo_users(
        declaration.fetch(:demo_users, []), fresh ? nil : current['DemoUsers']
      )
      if declaration.key?(:password_policy)
        if declaration[:password_policy]
          document['PasswordPolicySettings'] = ruby_password_policy_doc(
            declaration.fetch(:password_policy), fresh ? nil : current['PasswordPolicySettings'], id
          )
        else
          document.delete('PasswordPolicySettings')
        end
      end
      {
        file_document_access: ['FileDocumentAccess', 'Security$FileDocumentAccessRuleContainer', 'FileDocument'],
        image_access: ['ImageAccess', 'Security$ImageAccessRuleContainer', 'Image']
      }.each do |definition_key, (native_key, type, entity_name)|
        next unless declaration.key?(definition_key)

        document[native_key] = ruby_project_access_container_doc(
          declaration.fetch(definition_key), current[native_key], type, entity_name
        )
      end
      admin_role = document['AdminUserRole'].to_s
      role_names = IO::BsonCodec.parse_array(document['UserRoles']).fetch(:items).filter_map do |role|
        role['Name'].to_s if role.is_a?(Hash) && role['$Type'] == 'Security$UserRole'
      end
      if !admin_role.empty? && !role_names.include?(admin_role)
        raise ValidationError, "project admin user role #{admin_role} is not declared"
      end

      document
    end

    def ruby_project_access_container_doc(declarations, previous, type, entity_name)
      current = previous.is_a?(Hash) ? previous : {}
      current.merge(
        '$ID' => current['$ID'] || SecureRandom.uuid,
        '$Type' => current['$Type'] || type,
        'AccessRules' => ruby_access_rule_docs(
          Array(declarations), current['AccessRules'], 'System', entity_name
        )
      )
    end

    def ruby_project_user_roles(declarations, previous)
      payload = IO::BsonCodec.parse_array(previous)
      supported, opaque = payload.fetch(:items).partition do |role|
        role.is_a?(Hash) && role['$Type'] == 'Security$UserRole'
      end
      by_id = supported.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_name = supported.group_by { _1['Name'].to_s }
      declarations = Array(declarations)
      validate_ruby_security_declarations!(declarations, 'project user roles')
      roles = declarations.map do |role|
        declared_module_roles = Array(role[:module_roles]).map(&:to_s)
        unless role[:exact_module_roles] == true || declared_module_roles.any? { _1.start_with?('System.') }
          declared_module_roles << ruby_default_system_role(role)
        end

        role_id = role[:id].to_s
        matches = Array(by_name[role.fetch(:name).to_s])
        semantic_match = matches.one? ? matches.first : nil
        validate_ruby_nested_identity!(role_id, by_id, semantic_match, "project role #{role.fetch(:name)}")
        prior = (!role_id.empty? && by_id[role_id]) || semantic_match || {}
        id = ruby_existing_or_stable_id(
          role_id, prior['$ID'], "project role #{role.fetch(:name)}",
          'project-role', role.fetch(:name)
        )
        guid = ruby_project_role_guid(role, prior, id)
        manageable = IO::BsonCodec.parse_array(prior['ManageableRoles'] || [1])
        module_roles = IO::BsonCodec.parse_array(prior['ModuleRoles'] || [1])
        prior.merge(
          '$ID' => id, '$Type' => 'Security$UserRole',
          'Name' => role.fetch(:name).to_s,
          'Description' => role.fetch(:description, '').to_s,
          'CheckSecurity' => role.fetch(:check_security, true) == true,
          'GUID' => BSON::Binary.new(IO::BsonCodec.uuid_to_blob(guid)),
          'ManageableRoles' => IO::BsonCodec.build_array(
            Array(role[:manageable_roles]).map(&:to_s), marker: manageable.fetch(:marker)
          ),
          'ManageAllRoles' => role.fetch(:manage_all_roles, false) == true,
          'ManageUsersWithoutRoles' => role.fetch(:manage_users_without_roles, false) == true,
          'ModuleRoles' => IO::BsonCodec.build_array(
            declared_module_roles, marker: module_roles.fetch(:marker)
          )
        )
      end
      IO::BsonCodec.build_array(roles + opaque, marker: payload.fetch(:marker))
    end

    def ruby_default_system_role(role)
      administrator = role.fetch(:manage_all_roles, false) == true ||
                      role.fetch(:name).to_s.casecmp('Administrator').zero?
      administrator ? 'System.Administrator' : 'System.User'
    end

    def ruby_project_role_guid(declaration, previous, role_id)
      declared = declaration[:guid].to_s
      validate_ruby_uuid!(declared, "project role GUID #{declaration.fetch(:name)}")
      prior = IO::BsonCodec.extract_id(previous['GUID'])
      if !declared.empty? && prior && declared != prior
        raise ValidationError,
              "native identity mismatch for project role GUID #{declaration.fetch(:name)}: " \
              "expected #{prior}, received #{declared}"
      end
      declared.empty? ? (prior || ruby_stable_uuid('project-role-guid', role_id)) : declared
    end

    def ruby_project_demo_users(declarations, previous)
      payload = IO::BsonCodec.parse_array(previous)
      supported, opaque = payload.fetch(:items).partition do |user|
        user.is_a?(Hash) && user['$Type'] == 'Security$DemoUserImpl'
      end
      by_id = supported.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_name = supported.group_by { _1['UserName'].to_s }
      declarations = Array(declarations)
      validate_ruby_security_declarations!(declarations, 'demo users')
      users = declarations.map do |user|
        user_id = user[:id].to_s
        matches = Array(by_name[user.fetch(:name).to_s])
        semantic_match = matches.one? ? matches.first : nil
        validate_ruby_nested_identity!(user_id, by_id, semantic_match, "demo user #{user.fetch(:name)}")
        prior = (!user_id.empty? && by_id[user_id]) || semantic_match || {}
        password = user[:password]
        if password.nil? && prior.empty?
          raise ValidationError, "new demo user #{user.fetch(:name)} requires an explicit password"
        end

        prior.merge(
          '$ID' => ruby_existing_or_stable_id(
            user_id, prior['$ID'], "demo user #{user.fetch(:name)}",
            'demo-user', user.fetch(:name)
          ),
          '$Type' => 'Security$DemoUserImpl',
          'UserName' => user.fetch(:name).to_s,
          'Password' => password.nil? ? prior['Password'].to_s : password.to_s,
          'Entity' => user.fetch(:entity).to_s,
          'UserRoles' => IO::BsonCodec.build_array(
            Array(user[:roles]).map(&:to_s),
            marker: IO::BsonCodec.parse_array(prior['UserRoles'] || [1]).fetch(:marker)
          )
        )
      end
      IO::BsonCodec.build_array(users + opaque, marker: payload.fetch(:marker))
    end

    def ruby_password_policy_doc(declaration, previous, security_id)
      current = previous.is_a?(Hash) ? previous : {}
      id = ruby_existing_or_stable_id(
        declaration[:id], current['$ID'], 'password policy',
        'password-policy', security_id
      )
      {
        '$ID' => id, '$Type' => 'Security$PasswordPolicySettings'
      }.merge(
        current.reject { |key, _value| %w[$ID $Type].include?(key) }
      ).merge(declaration.fetch(:properties, {}).to_h.transform_keys(&:to_s))
    end

    def validate_ruby_security_declarations!(declarations, label)
      names = declarations.map { _1.fetch(:name).to_s }
      ids = declarations.map { _1[:id].to_s }.reject(&:empty?)
      duplicates = names.tally.select { |_name, count| count > 1 }.keys +
                   ids.tally.select { |_id, count| count > 1 }.keys
      raise ValidationError, "duplicate #{label}: #{duplicates.join(', ')}" unless duplicates.empty?

      declarations.each do |declaration|
        raise ValidationError, "empty name in #{label}" if declaration.fetch(:name).to_s.empty?

        validate_ruby_uuid!(declaration[:id], "#{label} #{declaration.fetch(:name)}")
      end
    end

    def validate_ruby_scheduled_events!(module_name, declarations)
      validate_ruby_security_declarations!(declarations, "scheduled events in #{module_name}")
      declarations.each do |declaration|
        handler = declaration[:microflow].to_s
        if declaration[:unbound] == true
          if declaration.fetch(:enabled, true) == true || !handler.empty? || declaration[:schedule]
            raise ValidationError,
                  "unbound scheduled event #{module_name}.#{declaration.fetch(:name)} must be disabled"
          end
          next
        end

        raise ValidationError, "scheduled event #{module_name}.#{declaration.fetch(:name)} has no microflow" \
          if handler.empty?

        schedule = declaration[:schedule]
        raise ValidationError, "scheduled event #{module_name}.#{declaration.fetch(:name)} has no schedule" \
          unless schedule.is_a?(Hash)

        type = schedule[:type].to_s
        unless type.start_with?('ScheduledEvents$') && type.end_with?('Schedule')
          raise ValidationError, "unsupported scheduled event schedule #{type.inspect}"
        end

        validate_ruby_uuid!(schedule[:id], "schedule for #{module_name}.#{declaration.fetch(:name)}")
        Integer(declaration.fetch(:interval, 1))
      rescue ArgumentError, TypeError
        raise ValidationError, "invalid interval for scheduled event #{module_name}.#{declaration.fetch(:name)}"
      end
    end

    def ruby_scheduled_event_doc(declaration, previous, module_name)
      current = previous || {}
      id = ruby_existing_or_stable_id(
        declaration[:id], current['$ID'],
        "scheduled event #{module_name}.#{declaration.fetch(:name)}",
        'scheduled-event', module_name, declaration.fetch(:name)
      )
      return ruby_unbound_scheduled_event_doc(declaration, current, id) if declaration[:unbound] == true

      schedule = declaration.fetch(:schedule)
      prior_schedule = current['Schedule'].is_a?(Hash) ? current['Schedule'] : {}
      schedule_id = ruby_existing_or_stable_id(
        schedule[:id], prior_schedule['$ID'],
        "schedule for #{module_name}.#{declaration.fetch(:name)}",
        'scheduled-event-schedule', id
      )
      start_at = declaration[:start_at]
      start_at = current['StartDateTime'] || Time.utc(2000, 1, 1) if start_at.to_s.empty?
      start_at = Time.parse(start_at.to_s).utc unless start_at.is_a?(Time)
      schedule_doc = {
        '$ID' => schedule_id, '$Type' => schedule.fetch(:type).to_s
      }.merge(
        prior_schedule['$Type'] == schedule.fetch(:type).to_s ? prior_schedule.reject do |key, _value|
          %w[$ID $Type].include?(key)
        end : {}
      ).merge(schedule.fetch(:properties, {}).to_h.transform_keys(&:to_s))
      current.merge(
        '$ID' => id, '$Type' => 'ScheduledEvents$ScheduledEvent',
        'Name' => declaration.fetch(:name).to_s,
        'Documentation' => declaration.fetch(:documentation, '').to_s,
        'ExportLevel' => declaration.fetch(:export_level, 'Hidden').to_s,
        'Microflow' => declaration.fetch(:microflow).to_s,
        'StartDateTime' => start_at,
        'TimeZone' => declaration.fetch(:time_zone, 'UTC').to_s,
        'Schedule' => schedule_doc,
        'OnOverlap' => declaration.fetch(:on_overlap, 'SkipNext').to_s,
        'Enabled' => declaration.fetch(:enabled, true) == true,
        'IntervalType' => declaration.fetch(:interval_type, '').to_s,
        'Interval' => Integer(declaration.fetch(:interval, 1))
      )
    rescue ArgumentError
      raise ValidationError,
            "invalid start time for scheduled event #{module_name}.#{declaration.fetch(:name)}"
    end

    def ruby_unbound_scheduled_event_doc(declaration, current, id)
      start_at = declaration[:start_at]
      start_at = current['StartDateTime'] || Time.utc(2000, 1, 1) if start_at.to_s.empty?
      start_at = Time.parse(start_at.to_s).utc unless start_at.is_a?(Time)
      current.merge(
        '$ID' => id, '$Type' => 'ScheduledEvents$ScheduledEvent',
        'Name' => declaration.fetch(:name).to_s,
        'Documentation' => declaration.fetch(:documentation, '').to_s,
        'ExportLevel' => declaration.fetch(:export_level, 'Hidden').to_s,
        'Microflow' => '', 'Schedule' => nil, 'Enabled' => false,
        'StartDateTime' => start_at,
        'TimeZone' => declaration.fetch(:time_zone, 'UTC').to_s,
        'OnOverlap' => declaration.fetch(:on_overlap, 'SkipNext').to_s,
        'IntervalType' => declaration.fetch(:interval_type, '').to_s,
        'Interval' => Integer(declaration.fetch(:interval, 1))
      )
    rescue ArgumentError
      raise ValidationError,
            "invalid start time for scheduled event #{declaration.fetch(:name)}"
    end

    def ruby_existing_or_stable_id(declared, previous, label, *stable_parts)
      id = declared.to_s
      validate_ruby_uuid!(id, label)
      previous_id = IO::BsonCodec.extract_id(previous)
      if !id.empty? && previous_id && id != previous_id
        raise ValidationError,
              "native identity mismatch for #{label}: expected #{previous_id}, received #{id}"
      end
      id.empty? ? (previous_id || ruby_stable_uuid(*stable_parts)) : id
    end

    def lifecycle_signature(handler)
      type = handler['Type'] || handler['Event']
      "#{handler['Moment'].to_s.downcase}_#{type.to_s.downcase}".to_sym
    end

    def ruby_lifecycle_doc(declaration, current, entity_name)
      previous = current || {}
      id = declaration[:id].to_s
      if id.empty?
        id = IO::BsonCodec.extract_id(previous['$ID']) ||
             ruby_stable_uuid('lifecycle', entity_name, declaration.fetch(:event))
      end
      moment, event = declaration.fetch(:event).to_s.split('_', 2)
      type_key = native_existing_key(previous, 'Type', 'Event') || 'Type'
      document = previous.merge(
        '$ID' => id, '$Type' => 'DomainModels$EventHandler',
        'Moment' => moment.capitalize,
        'Microflow' => declaration.fetch(:handler).to_s,
        'PassEventObject' => declaration.fetch(:pass_event_object, true) == true,
        'RaiseErrorOnFalse' => declaration.fetch(:raise_error_on_false, moment == 'before') == true
      )
      document[type_key] = event.capitalize
      document.delete(type_key == 'Type' ? 'Event' : 'Type')
      document
    end

    def ruby_validation_rule_docs(declarations, previous, module_name, entity_name, attributes)
      payload = IO::BsonCodec.parse_array(previous)
      supported, opaque = payload.fetch(:items).partition do |rule|
        rule.is_a?(Hash) && rule['$Type'] == 'DomainModels$ValidationRule'
      end
      by_id = supported.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_signature = supported.group_by { validation_rule_signature(_1) }
      declarations = Array(declarations)
      ids = declarations.map { _1[:id].to_s }.reject(&:empty?)
      signatures = declarations.map { validation_declaration_signature(_1) }
      if ids.uniq.size != ids.size || signatures.uniq.size != signatures.size
        raise ValidationError, "duplicate validation rules for #{module_name}.#{entity_name}"
      end

      rules = declarations.map do |declaration|
        attribute = declaration.fetch(:attribute).to_s
        unless attributes.include?(attribute)
          raise ValidationError, "unknown validation attribute #{module_name}.#{entity_name}.#{attribute}"
        end

        id = declaration[:id].to_s
        validate_ruby_uuid!(id, "validation rule for #{module_name}.#{entity_name}.#{attribute}")
        matches = Array(by_signature[validation_declaration_signature(declaration)])
        semantic_match = matches.one? ? matches.first : nil
        validate_ruby_nested_identity!(id, by_id, semantic_match, "validation rule #{attribute}")
        current = (!id.empty? && by_id[id]) || semantic_match
        ruby_validation_rule_doc(declaration, current, module_name, entity_name)
      end
      IO::BsonCodec.build_array(rules + opaque, marker: payload.fetch(:marker))
    end

    def validation_rule_signature(rule)
      [rule['Attribute'].to_s.split('.').last, rule.dig('RuleInfo', '$Type').to_s]
    end

    def validation_declaration_signature(declaration)
      [declaration.fetch(:attribute).to_s, validation_rule_type(declaration.fetch(:kind))]
    end

    def validation_rule_type(kind)
      value = kind.to_s
      return 'DomainModels$RequiredRuleInfo' if value.casecmp('required').zero?
      return 'DomainModels$UniqueRuleInfo' if value.casecmp('unique').zero?
      return value if value.start_with?('DomainModels$') && value.end_with?('RuleInfo')

      raise ValidationError, "unsupported validation rule kind #{kind.inspect}"
    end

    def ruby_validation_rule_doc(declaration, current, module_name, entity_name)
      previous = current || {}
      id = ruby_nested_document_id(
        declaration[:id], previous['$ID'], "validation rule #{declaration.fetch(:attribute)}",
        fallback: ruby_stable_uuid(
          'validation-rule', module_name, entity_name, declaration.fetch(:attribute),
          validation_rule_type(declaration.fetch(:kind))
        )
      )
      {
        '$ID' => id, '$Type' => 'DomainModels$ValidationRule',
        'Attribute' => "#{module_name}.#{entity_name}.#{declaration.fetch(:attribute)}",
        'Message' => ruby_validation_message_doc(declaration, previous['Message'], id),
        'RuleInfo' => ruby_validation_info_doc(declaration, previous['RuleInfo'], id)
      }
    end

    def ruby_validation_message_doc(declaration, current, rule_id)
      previous = current.is_a?(Hash) ? current : {}
      id = ruby_nested_document_id(
        declaration[:message_id], previous['$ID'], 'validation rule message',
        fallback: ruby_stable_uuid('validation-message', rule_id)
      )
      payload = IO::BsonCodec.parse_array(previous['Items'])
      prior_items = payload.fetch(:items)
      by_id = prior_items.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_language = prior_items.group_by { _1['LanguageCode'].to_s }
      translations = Array(declaration[:translations]).map.with_index do |translation, index|
        translation_id = translation[:id].to_s
        validate_ruby_uuid!(translation_id, 'validation translation')
        matches = Array(by_language[translation.fetch(:language_code).to_s])
        semantic_match = matches.one? ? matches.first : nil
        validate_ruby_nested_identity!(translation_id, by_id, semantic_match, 'validation translation')
        {
          '$ID' => if translation_id.empty?
                     ruby_stable_uuid(
                       'validation-translation', rule_id, translation.fetch(:language_code), index
                     )
                   else
                     translation_id
                   end,
          '$Type' => 'Texts$Translation',
          'LanguageCode' => translation.fetch(:language_code).to_s,
          'Text' => translation.fetch(:text).to_s
        }
      end
      {
        '$ID' => id, '$Type' => 'Texts$Text',
        'Items' => IO::BsonCodec.build_array(translations, marker: payload.fetch(:marker))
      }
    end

    def ruby_validation_info_doc(declaration, current, rule_id)
      previous = current.is_a?(Hash) ? current : {}
      id = ruby_nested_document_id(
        declaration[:rule_info_id], previous['$ID'], 'validation rule info',
        fallback: ruby_stable_uuid('validation-info', rule_id)
      )
      {
        '$ID' => id, '$Type' => validation_rule_type(declaration.fetch(:kind))
      }.merge(declaration.fetch(:rule_info, {}).to_h.transform_keys(&:to_s))
    end

    def ruby_nested_document_id(declared, previous, label, fallback: nil)
      id = declared.to_s
      validate_ruby_uuid!(id, label)
      previous_id = IO::BsonCodec.extract_id(previous)
      if !id.empty? && previous_id && id != previous_id
        raise ValidationError,
              "native identity mismatch for #{label}: expected #{previous_id}, received #{id}"
      end
      id.empty? ? (fallback || previous_id || SecureRandom.uuid) : id
    end

    def ruby_stable_uuid(*parts)
      hex = Digest::SHA256.hexdigest(parts.map(&:to_s).join("\0"))[0, 32]
      hex[12] = '5'
      hex[16] = (8 + (hex[16].to_i(16) % 4)).to_s(16)
      [hex[0, 8], hex[8, 4], hex[12, 4], hex[16, 4], hex[20, 12]].join('-')
    end

    def validate_ruby_access_rules!(declarations, module_name, entity_name)
      ids = declarations.map { _1[:id].to_s }.reject(&:empty?)
      duplicates = ids.tally.select { |_id, count| count > 1 }.keys
      unless duplicates.empty?
        raise ValidationError,
              "duplicate access rule ids for #{module_name}.#{entity_name}: #{duplicates.join(', ')}"
      end

      declarations.each do |rule|
        validate_ruby_uuid!(rule[:id], "access rule for #{module_name}.#{entity_name}")
        raise ValidationError, "access rule for #{module_name}.#{entity_name} has no roles" \
          if Array(rule[:roles]).empty?

        validate_access_right!(rule.fetch(:default_rights, :None), 'default access')
        members = Array(rule[:members])
        member_ids = members.map { _1[:id].to_s }.reject(&:empty?)
        duplicate_member_ids = member_ids.tally.select { |_id, count| count > 1 }.keys
        references = members.map { access_member_declaration_signature(_1, module_name, entity_name) }
        duplicate_references = references.tally.select { |_key, count| count > 1 }.keys
        unless duplicate_member_ids.empty? && duplicate_references.empty?
          raise ValidationError,
                "duplicate access members for #{module_name}.#{entity_name}"
        end
        members.each do |member|
          validate_ruby_uuid!(member[:id], "access member for #{module_name}.#{entity_name}")
          validate_access_right!(member.fetch(:rights), 'member access')
          kind = member.fetch(:kind, :attribute).to_sym
          next if ACCESS_MEMBER_KINDS.include?(kind)

          raise ValidationError, "unsupported access member kind #{kind.inspect}"
        end
      end
    end

    def validate_access_right!(value, label)
      right = value.to_sym
      return if ACCESS_RIGHTS.include?(right)

      raise ValidationError, "unsupported #{label} right #{right.inspect}"
    end

    def validate_ruby_nested_identity!(id, by_id, semantic_match, label)
      return if id.empty? || by_id.key?(id) || semantic_match.nil?

      previous_id = IO::BsonCodec.extract_id(semantic_match['$ID'])
      raise ValidationError,
            "native identity mismatch for #{label}: expected #{previous_id}, received #{id}"
    end

    def ruby_access_rule_doc(declaration, current, module_name, entity_name)
      previous = current || {}
      id = declaration[:id].to_s
      id = IO::BsonCodec.extract_id(previous['$ID']) || SecureRandom.uuid if id.empty?
      roles_key = native_key(previous, 'ModuleRoles', 'AllowedModuleRoles')
      roles_payload = IO::BsonCodec.parse_array(previous[roles_key])
      previous_members = previous['MemberAccesses']
      previous.merge(
        '$ID' => id,
        '$Type' => previous['$Type'] || 'DomainModels$AccessRule',
        'Documentation' => declaration.fetch(:documentation, '').to_s,
        roles_key => IO::BsonCodec.build_array(
          Array(declaration.fetch(:roles)).map(&:to_s), marker: roles_payload.fetch(:marker)
        ),
        'AllowCreate' => declaration.fetch(:create, false) == true,
        'AllowDelete' => declaration.fetch(:delete, false) == true,
        'DefaultMemberAccessRights' => declaration.fetch(:default_rights, :None).to_s,
        'MemberAccesses' => ruby_access_member_docs(
          Array(declaration[:members]), previous_members, module_name, entity_name
        ),
        'XPathConstraint' => declaration.fetch(:xpath, '').to_s
      ).tap do |doc|
        caption = declaration[:xpath_caption]
        doc['XPathConstraintCaption'] = caption.to_s unless caption.nil?
      end
    end

    def ruby_access_member_docs(declarations, previous, module_name, entity_name)
      payload = IO::BsonCodec.parse_array(previous)
      supported, opaque = payload.fetch(:items).partition do |member|
        member.is_a?(Hash) && member['$Type'] == 'DomainModels$MemberAccess'
      end
      by_id = supported.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      by_reference = supported.to_h { [access_member_signature(_1), _1] }
      members = declarations.map do |declaration|
        id = declaration[:id].to_s
        signature = access_member_declaration_signature(declaration, module_name, entity_name)
        semantic_match = by_reference[signature]
        validate_ruby_nested_identity!(id, by_id, semantic_match, "access member #{signature.last}")
        current = (!id.empty? && by_id[id]) || semantic_match
        ruby_access_member_doc(declaration, current, module_name, entity_name)
      end
      IO::BsonCodec.build_array(members + opaque, marker: payload.fetch(:marker))
    end

    def ruby_access_member_doc(declaration, current, module_name, entity_name)
      previous = current || {}
      id = declaration[:id].to_s
      id = IO::BsonCodec.extract_id(previous['$ID']) || SecureRandom.uuid if id.empty?
      kind, reference = access_member_declaration_signature(declaration, module_name, entity_name)
      previous.merge(
        '$ID' => id,
        '$Type' => previous['$Type'] || 'DomainModels$MemberAccess',
        'Association' => kind == :association ? reference : '',
        'Attribute' => kind == :attribute ? reference : '',
        'AccessRights' => declaration.fetch(:rights).to_s
      )
    end

    def access_rule_signature(rule)
      roles = IO::BsonCodec.parse_array(rule['AllowedModuleRoles'] || rule['ModuleRoles'])[:items]
      [roles.map(&:to_s).sort, rule['XPathConstraint'].to_s]
    end

    def access_rule_declaration_signature(rule)
      [Array(rule[:roles]).map(&:to_s).sort, rule.fetch(:xpath, '').to_s]
    end

    def access_member_signature(member)
      association = member['Association'].to_s
      association.empty? ? [:attribute, member['Attribute'].to_s] : [:association, association]
    end

    def access_member_declaration_signature(member, module_name, entity_name)
      kind = member.fetch(:kind, :attribute).to_sym
      reference = member[:reference].to_s
      if reference.empty?
        name = member.fetch(:name).to_s
        reference = kind == :association ? "#{module_name}.#{name}" : "#{module_name}.#{entity_name}.#{name}"
      end
      [kind, reference]
    end

    def validate_ruby_constants!(module_name, declarations)
      duplicate_names = declarations.group_by { _1.fetch(:name).to_s }.select { |_key, values| values.size > 1 }.keys
      ids = declarations.map { _1[:id].to_s }.reject(&:empty?)
      duplicate_ids = ids.tally.select { |_key, count| count > 1 }.keys
      unless duplicate_names.empty? && duplicate_ids.empty?
        details = []
        details << "names #{duplicate_names.join(', ')}" unless duplicate_names.empty?
        details << "ids #{duplicate_ids.join(', ')}" unless duplicate_ids.empty?
        raise ValidationError, "duplicate Ruby constants in #{module_name}: #{details.join('; ')}"
      end

      declarations.each do |declaration|
        validate_ruby_uuid!(declaration[:id], "constant #{module_name}.#{declaration.fetch(:name)}")
        type = declaration.fetch(:type, :string).to_sym
        next if CONSTANT_TYPE_MAP.key?(type)

        raise ValidationError,
              "unsupported Ruby constant type #{type.inspect} for " \
              "#{module_name}.#{declaration.fetch(:name)}"
      end
    end

    def ruby_constant_doc(declaration, previous: nil, legacy: false)
      current = previous || {}
      id = declaration[:id].to_s
      id = IO::BsonCodec.extract_id(current['$ID']) || SecureRandom.uuid if id.empty?
      type = declaration.fetch(:type, :string).to_sym
      default_value = ruby_constant_default(declaration, current)
      document = current.merge(
        '$ID' => id,
        '$Type' => current['$Type'] || 'Constants$Constant',
        'Name' => declaration.fetch(:name).to_s,
        'Documentation' => declaration.fetch(:documentation, '').to_s,
        'Excluded' => declaration.fetch(:excluded, false) == true,
        'DefaultValue' => default_value
      )
      if legacy && !current.key?('Type')
        document['DataType'] = CONSTANT_TYPE_MAP.fetch(type).delete_prefix('DataTypes$').delete_suffix('Type')
      else
        previous_type = current['Type'].is_a?(Hash) ? current['Type'] : {}
        document['Type'] = previous_type.merge(
          '$ID' => IO::BsonCodec.extract_id(previous_type['$ID']) || SecureRandom.uuid,
          '$Type' => CONSTANT_TYPE_MAP.fetch(type)
        )
        document['ExportLevel'] = declaration.fetch(:export_level, 'Hidden').to_s
        document['ExposedToClient'] = declaration.fetch(:exposed_to_client, false) == true
        document.delete('DataType') unless current.key?('DataType')
      end
      document
    end

    def ruby_constant_default(declaration, current)
      supplied = declaration.fetch(:default_supplied, false) == true
      requested_exposure = declaration.fetch(:exposed_to_client, false) == true
      previous_private = !current.empty? && current['ExposedToClient'] != true
      previous_value = current.fetch('DefaultValue', '').to_s
      if requested_exposure && previous_private && !supplied && !previous_value.empty?
        raise ValidationError,
              "cannot expose constant #{declaration.fetch(:name)} without an explicit safe default"
      end
      return declaration[:default_value].to_s if supplied
      return previous_value unless current.empty?

      ''
    end

    def validate_ruby_enumerations!(module_name, declarations)
      duplicate_names = declarations.group_by { _1.fetch(:name).to_s }.select { |_key, values| values.size > 1 }.keys
      ids = declarations.map { _1[:id].to_s }.reject(&:empty?)
      duplicate_ids = ids.tally.select { |_key, count| count > 1 }.keys
      unless duplicate_names.empty? && duplicate_ids.empty?
        details = []
        details << "names #{duplicate_names.join(', ')}" unless duplicate_names.empty?
        details << "ids #{duplicate_ids.join(', ')}" unless duplicate_ids.empty?
        raise ValidationError, "duplicate Ruby enumerations in #{module_name}: #{details.join('; ')}"
      end

      declarations.each do |declaration|
        validate_ruby_uuid!(declaration[:id], "enumeration #{module_name}.#{declaration.fetch(:name)}")
        values = Array(declaration[:values])
        duplicate_values = values.group_by { _1.fetch(:name).to_s }
                                 .select { |_key, entries| entries.size > 1 }.keys
        value_ids = values.map { _1[:id].to_s }.reject(&:empty?)
        duplicate_value_ids = value_ids.tally.select { |_key, count| count > 1 }.keys
        unless duplicate_values.empty? && duplicate_value_ids.empty?
          raise ValidationError,
                "duplicate values in #{module_name}.#{declaration.fetch(:name)}: " \
                "#{(duplicate_values + duplicate_value_ids).join(', ')}"
        end
        values.each do |value|
          validate_ruby_uuid!(value[:id], "enumeration value #{value.fetch(:name)}")
        end
      end
    end

    def validate_ruby_uuid!(value, label)
      id = value.to_s
      return if id.empty? || id.match?(IO::BsonCodec::UUID_PATTERN)

      raise ValidationError, "invalid native id for #{label}: #{id.inspect}"
    end

    def validate_ruby_identity!(id, by_id, named, label)
      return if id.empty? || by_id.key?(id) || named.nil?

      previous_id = IO::BsonCodec.extract_id(named.last['$ID']) || named.first['UnitID']
      raise ValidationError,
            "native identity mismatch for #{label}: expected #{previous_id}, received #{id}"
    end

    def ruby_enumeration_doc(declaration, previous: nil)
      current = previous || {}
      id = declaration[:id].to_s
      id = IO::BsonCodec.extract_id(current['$ID']) || SecureRandom.uuid if id.empty?
      values_payload = IO::BsonCodec.parse_array(current['Values'])
      previous_values = values_payload.fetch(:items)
      by_id = previous_values.to_h do |value|
        [IO::BsonCodec.extract_id(value['$ID']), value]
      end
      by_name = previous_values.to_h { [_1['Name'].to_s, _1] }
      values = Array(declaration[:values]).map do |value|
        value_id = value[:id].to_s
        named = by_name[value.fetch(:name).to_s]
        if !value_id.empty? && !by_id.key?(value_id) && named
          previous_id = IO::BsonCodec.extract_id(named['$ID'])
          raise ValidationError,
                "native identity mismatch for enumeration value #{value.fetch(:name)}: " \
                "expected #{previous_id}, received #{value_id}"
        end
        prior = (!value_id.empty? && by_id[value_id]) || named
        ruby_enumeration_value_doc(value, previous: prior)
      end

      # A new enumeration gets the defaults; a stored one keeps the fields it stores.
      defaults = previous ? {} : { 'Excluded' => false, 'ExportLevel' => 'Hidden' }
      defaults.merge(current).merge(
        '$ID' => id,
        '$Type' => current['$Type'] || 'Enumerations$Enumeration',
        'Name' => declaration.fetch(:name).to_s,
        'Documentation' => declaration.fetch(:documentation, '').to_s,
        'Values' => IO::BsonCodec.build_array(values, marker: values_payload.fetch(:marker))
      )
    end

    def ruby_enumeration_value_doc(declaration, previous: nil)
      current = previous || {}
      id = declaration[:id].to_s
      id = IO::BsonCodec.extract_id(current['$ID']) || SecureRandom.uuid if id.empty?
      current.merge(
        '$ID' => id,
        '$Type' => current['$Type'] || 'Enumerations$EnumerationValue',
        'Name' => declaration.fetch(:name).to_s,
        'Caption' => ruby_enumeration_caption_doc(declaration, current['Caption']),
        'Image' => current.fetch('Image', ''),
        'ExportLevel' => current.fetch('ExportLevel', 'Hidden')
      )
    end

    def ruby_enumeration_caption_doc(declaration, previous)
      current = previous.is_a?(Hash) ? previous : {}
      items_payload = IO::BsonCodec.parse_array(current['Items'])
      previous_items = items_payload.fetch(:items)
      translations = previous_items.select { _1.is_a?(Hash) && !_1['LanguageCode'].to_s.empty? }
                                   .to_h { [_1['LanguageCode'].to_s, _1] }
      opaque_items = previous_items.reject { _1.is_a?(Hash) && !_1['LanguageCode'].to_s.empty? }
      captions = declaration.fetch(:captions, {}).to_h.transform_keys(&:to_s).transform_values(&:to_s)
      localized = captions.map do |language, text|
        prior = translations[language] || {}
        prior.merge(
          '$ID' => IO::BsonCodec.extract_id(prior['$ID']) || SecureRandom.uuid,
          '$Type' => prior['$Type'] || 'Texts$Translation',
          'LanguageCode' => language, 'Text' => text
        )
      end
      current.merge(
        '$ID' => IO::BsonCodec.extract_id(current['$ID']) || SecureRandom.uuid,
        '$Type' => current['$Type'] || 'Texts$Text',
        'Items' => IO::BsonCodec.build_array(localized + opaque_items, marker: items_payload.fetch(:marker))
      )
    end

    def synchronize_ruby_domain_associations!(mpr, raw_domain, module_name, entities)
      doc = mpr.parse_contents(raw_domain)
      entities_key = native_key(doc, 'entities', 'Entities')
      associations_key = native_key(doc, 'associations', 'Associations')
      cross_key = native_key(doc, 'crossAssociations', 'CrossAssociations')
      entity_ids = array_items(doc[entities_key]).to_h do |entity|
        [entity['name'] || entity['Name'], IO::BsonCodec.extract_id(entity['$ID'])]
      end
      owned_ids = entities.filter_map { entity_ids[_1.fetch(:name)] }
      missing = entities.map { _1.fetch(:name) } - entity_ids.keys
      raise ValidationError, "entities missing from #{module_name}: #{missing.join(', ')}" unless missing.empty?

      local = array_items(doc[associations_key])
      cross = array_items(doc[cross_key])
      previous = (local + cross).to_h { [association_native_name(_1), _1] }
      local.reject! { owned_ids.include?(association_parent_id(_1)) }
      cross.reject! { owned_ids.include?(association_parent_id(_1)) }
      declared_names = []

      entities.each do |entity|
        from_id = entity_ids.fetch(entity.fetch(:name))
        Array(entity[:associations]).each do |association|
          name = association.fetch(:name)
          raise ValidationError, "duplicate Ruby association #{module_name}.#{name}" \
            if declared_names.include?(name)

          declared_names << name
          target_module, target_name = association_target(association.fetch(:target), module_name)
          prior = previous[name]
          association = association.merge(id: association[:id].to_s)
          prior = (prior || {}).merge('$ID' => association[:id]) unless association[:id].empty?
          if target_module == module_name
            to_id = entity_ids[target_name]
            raise ValidationError, "unknown association target #{association.fetch(:target).inspect}" unless to_id

            local << association_doc(
              association, from_id:, to_id:, previous: prior, oql_view: !entity[:oql_view].nil?
            )
          else
            cross << cross_association_doc(
              association, from_id:, target: "#{target_module}.#{target_name}", previous: prior,
                           oql_view: !entity[:oql_view].nil?
            )
          end
        end
      end

      doc[associations_key] = IO::BsonCodec.build_array(local)
      doc[cross_key] = IO::BsonCodec.build_array(cross)
      mpr.transaction { mpr.update_unit(raw_domain.fetch('UnitID'), doc) }
    end

    def association_native_name(association)
      association['Name'] || association['name']
    end

    def association_parent_id(association)
      IO::BsonCodec.extract_id(
        association['ParentPointer'] || association['ParentID'] || association['parentId']
      )
    end

    def ruby_app_source_files
      path = @definition.fetch(:ruby_app_sources_path)
      manifest = JSON.parse(File.read(path))
      manifest.fetch('files').map do |file|
        relative = safe_asset_path(file.fetch('path'))
        contents = Base64.strict_decode64(file.fetch('contents'))
        checksum = Digest::SHA256.hexdigest(contents)
        raise SerializationError, "Ruby source checksum mismatch: #{relative}" \
          unless checksum == file.fetch('sha256')

        { path: relative, contents:, sha256: checksum, mode: file.fetch('mode', 0o644) }
      end
    rescue JSON::ParserError, KeyError, ArgumentError => e
      raise SerializationError, "invalid Ruby source manifest: #{e.message}"
    end

    def materialize_design_system
      design_system = @definition[:design_system]
      return unless design_system

      Model::DesignMaterializer.new(File.dirname(@path), design_system).materialize!
    end

    def project_asset_manifest
      assets = @definition[:project_assets]
      return unless assets

      JSON.parse(File.read(assets.fetch(:manifest)))
    end

    def materialize_project_assets(manifest)
      assets = @definition[:project_assets]
      return unless assets && manifest

      source_root = File.realpath(assets.fetch(:root))
      target_root = File.dirname(@path)
      manifest.fetch('files').each do |entry|
        temporary = nil
        relative = safe_asset_path(entry.fetch('path'))
        source = File.join(source_root, relative)
        target = File.join(target_root, relative)
        raise SerializationError, "project asset is missing: #{relative}" unless File.file?(source)
        raise SerializationError, "project asset checksum mismatch: #{relative}" unless
          Digest::SHA256.file(source).hexdigest == entry.fetch('sha256')
        next if File.expand_path(source) == File.expand_path(target)

        FileUtils.mkdir_p(File.dirname(target))
        temporary = "#{target}.mxrb-#{Process.pid}"
        FileUtils.cp(source, temporary)
        FileUtils.mv(temporary, target)
      ensure
        FileUtils.rm_f(temporary) if temporary
        @progress.advance(detail: "asset #{relative}") if defined?(relative) && relative
      end
    end

    def safe_asset_path(value)
      path = Pathname.new(value.to_s)
      clean = path.cleanpath.to_s
      if path.absolute? || clean == '..' || clean.start_with?('../')
        raise SerializationError, "unsafe project asset path: #{value}"
      end

      clean
    end

    def create_project!
      FileUtils.mkdir_p(File.dirname(@path))
      v2 = native_format_version == 'v2'
      db = SQLite3::Database.new(@path)
      if v2
        db.execute(<<~SQL)
          CREATE TABLE _MetaData (
            _FormatVersion INTEGER, _ProductVersion TEXT,
            _BuildVersion TEXT, _SchemaHash TEXT
          )
        SQL
        db.execute(<<~SQL)
          CREATE TABLE Unit (
            UnitID BLOB PRIMARY KEY NOT NULL, ContainerID BLOB,
            ContainmentName TEXT, TreeConflict LONG,
            ContentsHash TEXT, ContentsConflicts TEXT
          )
        SQL
        version = @definition.fetch(:version)
        schema_hash = StudioCompatibility.new(version).schema_hash
        db.execute('INSERT INTO _MetaData VALUES (2, ?, ?, ?)', [version, version, schema_hash])
      else
        db.execute('CREATE TABLE _MetaData (_ProductVersion TEXT, _BuildVersion TEXT, _SchemaHash TEXT)')
        db.execute(<<~SQL)
          CREATE TABLE Unit (
            UnitID BLOB PRIMARY KEY NOT NULL, ContainerID BLOB,
            ContainmentName TEXT, TreeConflict LONG,
            ContentsHash TEXT, ContentsConflicts TEXT, Contents BLOB
          )
        SQL
        version = @definition.fetch(:version)
        schema_hash = StudioCompatibility.new(version).schema_hash
        db.execute('INSERT INTO _MetaData VALUES (?, ?, ?)', [version, version, schema_hash])
      end
      root_id = @definition[:project_id].to_s
      root_id = SecureRandom.uuid if root_id.empty?
      doc = {
        '$ID' => root_id,
        '$Type' => 'Projects$Project',
        'IsSystemProject' => false
      }
      bytes = IO::BsonCodec.serialize(doc)
      blob = IO::BsonCodec.uuid_to_blob(root_id)
      contents_dir = File.join(File.dirname(@path), 'mprcontents')
      FileUtils.mkdir_p(contents_dir) if v2
      if v2
        db.execute(
          "INSERT INTO Unit VALUES (?, ?, '', 0, ?, '')",
          [blob, blob, IO::BsonCodec.contents_hash(bytes)]
        )
      else
        db.execute(
          "INSERT INTO Unit VALUES (?, ?, '', 0, ?, '', ?)",
          [blob, blob, IO::BsonCodec.contents_hash(bytes), bytes]
        )
      end
      IO::MxunitCodec.write_atomic(IO::MxunitCodec.path_for(contents_dir, root_id), bytes) if v2
    ensure
      db&.close
    end

    def native_format_version
      native_manifest&.fetch('format_version', nil)
    end

    def native_manifest
      return @native_manifest if defined?(@native_manifest)

      path = @definition[:native_units_path]
      @native_manifest = if path.to_s.empty? || !File.file?(path)
                           nil
                         else
                           JSON.parse(File.read(path))
                         end
    end

    def validate_native_output_filename!
      manifest = native_manifest
      return unless manifest&.fetch('format_version', nil) == 'v2'

      expected = manifest.fetch('source_filename', '').to_s
      return if expected.empty? || File.basename(@path) == expected

      raise ValidationError,
            "Mendix v2 mprcontents belong to #{expected}; " \
            "refusing incompatible output filename #{File.basename(@path)}"
    end

    def apply(mpr, native_units)
      root = mpr.root_unit
      root_id = root.fetch('UnitID')
      root_doc = mpr.parse_contents(root)
      root_doc = {
        '$ID' => root_doc['$ID'] || root_id,
        '$Type' => 'Projects$Project',
        'IsSystemProject' => false
      }
      mpr.update_unit(root_id, root_doc)
      preflight_page_overlays!(mpr, root_id, native_units)
      apply_native_project_units(mpr, root_id, native_units)
      apply_default_project_units(mpr, root_id)
      write_typed_project_settings(mpr, root_id)
      ensure_project_documents(mpr, root_id)
      write_system_texts(mpr, root_id, @definition[:system_texts]) if @definition[:system_texts]
      @removals = Removals.new(native_units, @definition.fetch(:modules))
      @definition.fetch(:modules).each_with_index do |mod, index|
        raw_module = find_named(mpr, 'Modules', root_id, mod.fetch(:name))
        existing_module = if raw_module
                            mpr.parse_contents(raw_module)
                          else
                            native_module_doc(native_units,
                                              mod.fetch(:name))
                          end
        module_doc = module_doc(mod.fetch(:name), index, previous: existing_module).merge(mod.fetch(:metadata, {}))
        module_id = raw_module&.fetch('UnitID') || mpr.insert_unit(
          container_uuid: root_id,
          containment_name: 'Modules',
          contents_doc: module_doc
        )

        mpr.update_unit(module_id, module_doc) if raw_module
        reset_module(mpr, module_id) if @reuse && raw_module && !reused?(mod, 'native')
        unless reused?(mod, 'native')
          apply_native_module_units(mpr, module_id, mod.fetch(:name), native_units)
          write_native_documents(mpr, module_id, mod)
        end
        write_module_security(mpr, module_id, mod) if mod.key?(:module_roles)
        write_domain_model(mpr, module_id, mod)
        synchronize_ruby_oql_documents!(
          mpr, module_id, mod.fetch(:name).to_s, mod.fetch(:entities)
        )
        write_documents(mpr, module_id, mod)
        remove_documents(mpr, module_id, mod.fetch(:removed_documents, []))
        place_documents_in_folders(mpr, module_id, mod.fetch(:folders, {}), removed: mod.fetch(:removed_documents, []))
        @progress.advance(detail: "module #{mod.fetch(:name)}")
      end
      write_project_security(mpr, root_id, @definition[:security]) if @definition[:security]
      write_project_navigation(mpr, root_id, @definition[:navigation]) if @definition[:navigation]
      @removals.verify!(mpr, unit_modules(mpr, root_id))
      verify_page_layouts!(mpr)
      @progress.advance(detail: 'project security and navigation')
    end

    def remove_documents(mpr, module_id, removed)
      return if removed.empty?

      removed = removed.map { [_1.fetch(:type).to_s, _1.fetch(:name).to_s] }
      collect_documents(mpr, module_id).each do |raw|
        document = mpr.parse_contents(raw)
        mpr.delete_unit(raw.fetch('UnitID')) if removed.include?(document.values_at('$Type', 'Name').map(&:to_s))
      end
    end

    # The name of the module that holds each unit.
    def unit_modules(mpr, root_id)
      names = {}
      mark = lambda do |unit_id, name|
        mpr.children_of(unit_id).each do |raw|
          names[raw.fetch('UnitID')] = name
          mark.call(raw.fetch('UnitID'), name)
        end
      end
      mpr.children_of(root_id).select { _1['ContainmentName'] == 'Modules' }.each do |raw|
        mark.call(raw.fetch('UnitID'), mpr.parse_contents(raw)['Name'])
      end
      names
    end

    # A declared folder is where its documents end up, wherever they were written.
    def place_documents_in_folders(mpr, module_id, folders, removed: [])
      return if folders.empty?

      documents = collect_documents(mpr, module_id).group_by { mpr.parse_contents(_1)['Name'].to_s }
      declared = Hash.new { |paths, member| paths[member] = [] }
      folders.each do |path, members|
        folder_id = ensure_folder_path(mpr, module_id, path)
        members.reject { removed_member?(_1, removed) }.each { declared[_1] << [path, folder_id] }
      end
      declared.each do |(name, kind), targets|
        place_folder_members(mpr, folder_members(mpr, documents.fetch(name, []), targets.first.first, name, kind),
                             targets.map(&:last))
      end
    end

    # A folder may still name a document that was removed.
    def removed_member?((name, kind), removed)
      removed.any? { _1.fetch(:name).to_s == name && (kind.nil? || document_kind('$Type' => _1.fetch(:type)) == kind) }
    end

    # Studio Pro lets a module hold same-named documents, so a name can stand for
    # several. Those already in a declared folder stay; each of the others goes to
    # the first declared folder still without one, or to the last.
    def place_folder_members(mpr, units, folder_ids)
      taken = units.map { _1['ContainerID'] } & folder_ids
      units.reject { folder_ids.include?(_1['ContainerID']) }.each do |raw|
        target = (folder_ids - taken).first || folder_ids.last
        taken << target
        mpr.relocate_unit(raw.fetch('UnitID'), container_uuid: target, containment_name: 'Documents')
      end
    end

    def folder_members(mpr, candidates, path, name, kind)
      kinds = candidates.map { document_kind(mpr.parse_contents(_1)) }
      candidates = candidates.select.with_index { |_raw, index| kinds[index] == kind } if kind
      if candidates.empty?
        label = [kind, name].compact.join(' ')
        raise ValidationError, "folder #{path.join('/')} names a document the module does not have: #{label}"
      end
      return candidates if kind || kinds.uniq.one?

      raise ValidationError,
            "folder #{path.join('/')}: #{name} names more than one document; say which (#{kinds.join(', ')})"
    end

    # "Pages$Page" is a page, "JavaActions$JavaAction" a java_action.
    def document_kind(doc)
      doc['$Type'].to_s.split('$').last.gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
    end

    def ensure_folder_path(mpr, module_id, path)
      path.reduce(module_id) do |parent, name|
        existing = mpr.children_of(parent).find do |raw|
          raw['ContainmentName'] == 'Folders' && mpr.parse_contents(raw)['Name'] == name
        end
        existing&.fetch('UnitID') || mpr.insert_unit(
          container_uuid: parent, containment_name: 'Folders',
          contents_doc: { '$ID' => SecureRandom.uuid, '$Type' => 'Projects$Folder', 'Name' => name }
        )
      end
    end

    def preflight_page_overlays!(mpr, root_id, native_units = [])
      return if mpr.all_units.one?

      exported = native_units.to_h { [_1['unit_id'], _1['doc']] }
      @definition.fetch(:modules).each do |mod|
        mod.fetch(:pages).each do |page|
          next unless page.fetch(:write_mode, :replace).to_sym == :overlay

          baseline = page[:deep_structure] && deep_copy(page.fetch(:deep_structure))
          metadata = page[:overlay_metadata] || baseline&.fetch(PageOverlay::METADATA_KEY, nil)
          raw_module = overlay_module_target(mpr, root_id, mod, metadata)
          raw_page = overlay_page_target(mpr, raw_module, page, metadata)
          # An earlier build may have written another title, layout or window.
          target = PageHeader.restore(mpr.parse_contents(raw_page), exported[raw_page['UnitID']])
          verify_page_overlay_target!(target, page, mod.fetch(:name))
        rescue ValidationError => e
          raise ValidationError,
                "page overlay #{mod.fetch(:name)}.#{page.fetch(:name)}: #{e.message}"
        end
      end
    end

    # A rebuild of the same version writes only the fields its project stores.
    def project_onto_stored_fields(mpr, native_units)
      version = @definition.fetch(:version).to_s
      return if native_units.empty? || !StoredFields.applies_to?(version)

      fields = StoredFields.from(native_units.map { _1.fetch('doc') }, version:)
      mpr.all_units.each do |unit|
        document = mpr.parse_contents(unit)
        mpr.update_unit(unit.fetch('UnitID'), document) if fields.project!(document)
      end
    end

    def studio_compatibility_required?
      source = native_manifest&.fetch('source_version', nil).to_s
      source.empty? || source != @definition.fetch(:version).to_s
    end

    def overlay_module_target(mpr, root_id, mod, metadata)
      expected_name = mod.fetch(:name).to_s
      candidates = mpr.children_of(root_id).select do |unit|
        document = mpr.parse_contents(unit)
        unit['ContainmentName'] == 'Modules' && document['Name'].to_s == expected_name
      end
      unit_id = metadata&.fetch('module_unit_id', nil).to_s
      stable = unit_id.empty? ? nil : mpr.unit(unit_id)
      return candidates.first if candidates.one? &&
                                 (!stable || stable['UnitID'] == candidates.first['UnitID'])

      raise ValidationError, "page overlay module identity changed for #{expected_name}"
    end

    def overlay_page_target(mpr, raw_module, page, metadata)
      expected_name = page.fetch(:name).to_s
      candidates = Array(documents_by_name(mpr, raw_module.fetch('UnitID'))[expected_name]).select do |unit|
        mpr.parse_contents(unit)['$Type'] == 'Forms$Page'
      end
      unit_id = metadata&.fetch('page_unit_id', nil).to_s
      stable = unit_id.empty? ? nil : mpr.unit(unit_id)
      return candidates.first if candidates.one? &&
                                 (!stable || stable['UnitID'] == candidates.first['UnitID'])

      raise ValidationError, "page overlay identity changed for #{expected_name}"
    end

    def verify_page_overlay_target!(target, page, module_name)
      baseline = page[:deep_structure] && deep_copy(page.fetch(:deep_structure))
      metadata = page[:overlay_metadata] || baseline&.delete(PageOverlay::METADATA_KEY)
      widgets = page.fetch(:widgets, [])
      PageOverlay.new(
        baseline:, target:, widgets:, metadata:,
        encoded_widgets: widgets.map { widget_doc(_1, module_name:) }
      ).apply
    end

    def prepared_native_units
      apply_native_unit_overrides(
        load_native_units(@definition[:native_units_path]),
        @definition.fetch(:native_unit_overrides, [])
      )
    end

    def load_native_units(path)
      return [] if path.to_s.empty? || !File.file?(path)

      JSON.parse(File.read(path)).fetch('units', []).map do |unit|
        unit.merge('doc' => IO::BsonCodec.parse(Base64.strict_decode64(unit.fetch('contents'))))
      end
    end

    def apply_native_unit_overrides(native_units, overrides)
      by_id = native_units.to_h { [_1['unit_id'], _1] }
      overrides.each do |override|
        # Architecture definitions are persisted as JSON and restored with
        # symbolized keys. Native BSON documents, however, require string keys
        # such as "$ID" and "$Type". Normalize the complete override tree so a
        # later version transition can safely replay exported project settings.
        attributes = stringify_keys(override)
        unit_id = attributes.fetch('unit_id')
        current = by_id[unit_id]
        replacement = (current || {}).merge(attributes)
        replacement['name'] =
          replacement.fetch('doc')['Name'] || replacement.fetch('doc')['name'] || ''
        replacement['type'] = replacement.fetch('doc')['$Type']
        if current
          current.replace(replacement)
        else
          native_units << replacement
          by_id[unit_id] = replacement
        end
      end
      native_units
    end

    def apply_native_project_units(mpr, root_id, native_units)
      units = native_units.select { _1['module'].nil? && _1['containment'] != 'Modules' }
      apply_native_unit_tree(mpr, root_id, units)
    end

    def ensure_project_documents(mpr, root_id)
      documents = [
        ['ProjectDocuments', modern_navigation_doc({}, profiles: [])],
        ['ProjectDocuments', project_security_doc({})]
      ]
      existing_types = mpr.children_of(root_id).map { mpr.parse_contents(_1)['$Type'] }
      documents.each do |containment, doc|
        next if existing_types.include?(doc.fetch('$Type'))

        mpr.insert_unit(container_uuid: root_id, containment_name: containment, contents_doc: doc)
      end
      security_unit = mpr.children_of(root_id).find do |unit|
        mpr.parse_contents(unit)['$Type'] == 'Security$ProjectSecurity'
      end
      return unless security_unit &&
                    array_items(mpr.parse_contents(security_unit)['UserRoles']).empty?

      write_project_security(mpr, root_id, {})
    end

    def write_typed_project_settings(mpr, root_id)
      model = @definition[:project_settings_model]
      return unless model
      unless (5..11).cover?(@definition.fetch(:version).to_s.split('.').first.to_i)
        raise ValidationError, 'typed project_settings supports Mendix 5 through 11'
      end

      unit = mpr.children_of(root_id).find do |candidate|
        mpr.parse_contents(candidate)['$Type'] == 'Settings$ProjectSettings'
      end
      baseline = mpr.parse_contents(unit) if unit
      document = Settings::MprCodec.new.encode(model, baseline:)
      if unit
        mpr.update_unit(unit.fetch('UnitID'), document)
      else
        mpr.insert_unit(
          container_uuid: root_id, containment_name: 'ProjectDocuments', contents_doc: document,
          unit_uuid: IO::BsonCodec.extract_id(document['$ID'])
        )
      end
    end

    def write_system_texts(mpr, root_id, definition)
      unless @definition.fetch(:version).to_s.split('.').first.to_i == 11
        raise ValidationError, 'typed system_text_collection currently supports Mendix 11 only'
      end

      raw = mpr.children_of(root_id).find do |unit|
        unit['ContainmentName'] == 'ProjectDocuments' &&
          mpr.parse_contents(unit)['$Type'] == SystemTexts::MprCodec::COLLECTION_TYPE
      end
      baseline = raw ? mpr.parse_contents(raw) : nil
      document = SystemTexts::MprCodec.new.encode(definition, baseline:)
      if raw
        mpr.update_unit(raw.fetch('UnitID'), document)
      else
        mpr.insert_unit(
          container_uuid: root_id, containment_name: 'ProjectDocuments', contents_doc: document
        )
      end
    end

    def apply_default_project_units(mpr, root_id)
      path = File.join(__dir__, 'templates', 'project', "#{@definition.fetch(:version)}.json")
      return unless File.file?(path)

      existing = mpr.children_of(root_id).map { mpr.parse_contents(_1)['$Type'] }
      units = load_native_units(path).reject { existing.include?(_1.fetch('type')) }
      units.each do |unit|
        case unit.fetch('type')
        when 'Settings$ProjectSettings'
          sanitize_project_settings!(unit.fetch('doc'))
        when 'Navigation$NavigationDocument'
          sanitize_project_navigation!(unit.fetch('doc'))
        end
      end
      apply_native_unit_tree(mpr, root_id, units)
    end

    def sanitize_project_navigation!(document)
      profiles = array_items(document['Profiles'])
      profiles += LEGACY_NAVIGATION_PROFILES.values.filter_map { document[_1] }
      profiles.each do |profile|
        # Icons stored in a donor project refer to image collections that are
        # not part of a structural project template. The Ruby navigation DSL
        # may set a new icon explicitly after the clean seed is installed.
        profile['AppIcon'] = '' if profile.key?('AppIcon')
      end
      document
    end

    def sanitize_project_settings!(document)
      array_items(document['Settings']).each do |setting|
        case setting['$Type']
        when 'Forms$WebUIProjectSettingsPart'
          setting['EnableNewStringBehavior'] = true
          setting['UseOptimizedClient'] = 'Yes' if @definition.fetch(:version).to_i == 10
          setting['ThemeModuleName'] = '' if setting.key?('ThemeModuleName')
        when 'Settings$ModelSettings'
          # A project template is structural seed data, not an application
          # baseline. Lifecycle callbacks from the donor project must never
          # leak into a standalone Ruby-first project.
          %w[AfterStartupMicroflow BeforeShutdownMicroflow HealthCheckMicroflow].each do |key|
            setting[key] = '' if setting.key?(key)
          end
        when 'Settings$LanguageSettings'
          default = setting['DefaultLanguageCode'].to_s
          array_items(setting['Languages']).each do |language|
            next if language['Code'].to_s == default

            language['CheckCompleteness'] = false
          end
        end
      end
      document
    end

    def native_module_doc(native_units, module_name)
      native_units.find do |unit|
        unit['containment'] == 'Modules' &&
          (unit.dig('doc', 'Name') || unit['name']) == module_name
      end&.fetch('doc', nil)
    end

    def apply_native_module_units(mpr, module_id, module_name, native_units)
      units = native_units.select { _1['module'] == module_name }
      apply_native_unit_tree(mpr, module_id, units)
    end

    def write_native_documents(mpr, module_id, mod)
      retained = []
      mod.fetch(:native_documents, []).each do |document|
        # Native documents are BSON-shaped hashes. Architecture metadata is
        # restored with symbolized JSON keys during a version transition, so
        # normalize the document boundary before matching or writing it.
        typed_forms = document[:forms_model]
        doc = if typed_forms
                forms_codec.encode(typed_forms).merge('Name' => document.fetch(:name).to_s)
              else
                stringify_keys(document.fetch(:doc))
              end
        if doc['$Type'] == 'Forms$Layout' && legacy_layout? && !legacy_layout_stored?(doc)
          doc = legacy_layout_doc(doc, module_name: mod[:name])
        end
        existing = native_document_target(mpr, module_id, document, doc)
        requested_container = document[:container_id]
        target_container = if requested_container && mpr.unit(requested_container)
                             requested_container
                           else
                             conventional_document_container(mpr, module_id, doc)
                           end
        if existing
          current = mpr.parse_contents(existing)
          if typed_forms
            doc = forms_codec.encode(typed_forms, baseline: current)
                             .merge('Name' => document.fetch(:name).to_s)
          end
          base = typed_forms ? doc : current.merge(doc)
          preserved = base.merge(
            '$ID' => current['$ID'] || existing.fetch('UnitID'),
            '$Type' => doc['$Type'] || doc[:'$Type'] || document.fetch(:type)
          )
          mpr.update_unit(existing.fetch('UnitID'), preserved)
          relocate_root_document(mpr, existing, module_id, target_container)
          retained << existing.fetch('UnitID')
          next
        end

        retained << upsert_native_unit(
          mpr, target_container,
          'containment' => document.fetch(:containment), 'doc' => doc
        )
      end

      managed = mod.fetch(:managed_native_document_types, []).map(&:to_s)
      return if managed.empty?

      declared = mod.fetch(:native_documents, []).to_h do |document|
        [[document.fetch(:type).to_s, document.fetch(:name).to_s], true]
      end
      Array(mod[:menus]).each do |menu|
        declared[['Menus$MenuDocument', menu.fetch(:name).to_s]] = true
      end
      collect_documents(mpr, module_id).each do |raw|
        document = mpr.parse_contents(raw)
        next unless managed.include?(document['$Type'].to_s)
        next if retained.include?(raw.fetch('UnitID'))
        next if declared[[document['$Type'].to_s, document['Name'].to_s]]

        @removals.add("#{mod.fetch(:name)}.#{document['Name']}")
        mpr.delete_unit(raw.fetch('UnitID'))
      end
    end

    def legacy_layout?
      @definition.fetch(:version).to_i < 9
    end

    # A layout exported from an older model already has that version's content.
    def legacy_layout_stored?(document) = document.key?('Widget') || document.key?('Widgets')

    def legacy_layout_doc(source, module_name: nil)
      placeholder = {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$Placeholder',
        'Class' => '', 'Name' => 'Main', 'Style' => '', 'TabIndex' => 0
      }
      widgets = source.dig('Content', 'Widgets')
      widgets = widgets ? array_items(widgets) : [placeholder]
      common = {
        '$ID' => source['$ID'] || SecureRandom.uuid, '$Type' => 'Forms$Layout',
        'CanvasHeight' => source.fetch('CanvasHeight', 600),
        'CanvasWidth' => source.fetch('CanvasWidth', 800),
        'Class' => source.dig('Appearance', 'Class').to_s,
        'Documentation' => source.fetch('Documentation', ''), 'Excluded' => false,
        'FormCall' => { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$LayoutCall', 'Form' => '', 'Arguments' => [2] },
        'LayoutType' => source.dig('Content', 'LayoutType') || 'Responsive',
        'Name' => source.fetch('Name'),
        'Style' => source.dig('Appearance', 'Style').to_s
      }
      return common.merge('Widgets' => IO::BsonCodec.build_array(widgets, marker: 2)) \
        unless oldest_layout_contract?

      common = common.merge(
        'AcceptPlaceholderName' => '', 'CancelPlaceholderName' => '',
        'MainPlaceholderName' => 'Main', 'UseMainPlaceholderForPopups' => false,
        'Widget' => legacy_single_widget(widgets.map { legacy_widget_tree(_1) })
      )
      if @definition.fetch(:version).to_i < 6
        common.delete('AcceptPlaceholderName')
        common.delete('CancelPlaceholderName')
        common.delete('MainPlaceholderName')
        common.merge!('AcceptButtonPlaceholder' => '', 'CancelButtonPlaceholder' => '',
                      'MainPlaceholder' => "#{module_name}.#{source.fetch('Name')}.Main")
      end
      common
    end

    def oldest_layout_contract?
      major, minor = @definition.fetch(:version).split('.').map(&:to_i)
      major < 7 || (major == 7 && minor < 17)
    end

    def apply_native_unit_tree(mpr, target_root_id, units)
      if units.any? { _1['unit_id'].to_s.empty? || _1['container_id'].to_s.empty? }
        units.each do |unit|
          upsert_native_unit(mpr, target_root_id, unit)
          @progress.advance(detail: "native unit #{unit['name']}")
        end
        return
      end

      source_ids = units.map { _1.fetch('unit_id') }.to_h { [_1, true] }
      external_parents = units.map { _1.fetch('container_id') }.reject { source_ids.key?(_1) }.uniq
      mapped_containers = external_parents.to_h { [_1, target_root_id] }
      pending = units.dup

      until pending.empty?
        ready, blocked = pending.partition { mapped_containers.key?(_1.fetch('container_id')) }
        raise SerializationError, 'native unit tree contains an unresolved container cycle' if ready.empty?

        ready.each do |unit|
          target_container = mapped_containers.fetch(unit.fetch('container_id'))
          actual_id = upsert_native_unit(mpr, target_container, unit)
          mapped_containers[unit.fetch('unit_id')] = actual_id
          @progress.advance(detail: "native unit #{unit['name']}")
        end
        pending = blocked
      end
    end

    def upsert_native_unit(mpr, container_id, unit)
      doc = unit.fetch('doc')
      name = doc['Name'] || doc['name']
      requested_id = unit['unit_id'].to_s
      requested_id = nil if requested_id.empty?
      stable = mpr.unit(requested_id) if requested_id
      if stable
        stable_doc = mpr.parse_contents(stable)
        stable_name = stable_doc['Name'] || stable_doc['name']
        unless stable_doc['$Type'] == doc['$Type'] &&
               (name.to_s.empty? || stable_name.to_s == name.to_s)
          raise ValidationError,
                "native unit #{requested_id} is #{stable_doc['$Type']} #{stable_name.inspect}, " \
                "expected #{doc['$Type']} #{name.inspect}"
        end
      end
      existing = stable
      candidates = mpr.children_of(container_id)
      unless existing || requested_id
        matches = candidates.select do |raw|
          existing_doc = mpr.parse_contents(raw)
          names_match = name.to_s.empty? ||
                        (existing_doc['Name'] || existing_doc['name']) == name
          names_match && existing_doc['$Type'] == doc['$Type']
        end
        if matches.size > 1 && %w[Microflows$Microflow Microflows$Nanoflow].include?(doc['$Type'])
          raise ValidationError,
                "ambiguous native #{doc['$Type']} #{name.inspect} without a unit id: " \
                "#{matches.size} name matches"
        end
        existing = matches.first
      end
      if existing
        current = mpr.parse_contents(existing)
        preserved = {
          '$ID' => current['$ID'] || existing.fetch('UnitID'),
          '$Type' => doc['$Type']
        }.merge(current).merge(doc)
        preserved['$ID'] = current['$ID'] || existing.fetch('UnitID') unless existing.equal?(stable)
        mpr.update_unit(existing.fetch('UnitID'), preserved)
        existing.fetch('UnitID')
      else
        containment = unit.fetch('containment')
        mpr.insert_unit(
          container_uuid: container_id,
          containment_name: containment,
          contents_doc: doc,
          unit_uuid: requested_id
        )
      end
    end

    def write_native_compatibility(mpr, native_units)
      mismatches = native_units.filter_map do |unit|
        unit_id = unit['unit_id'].to_s
        doc = unit.fetch('doc')
        content_id = IO::BsonCodec.extract_id(doc['$ID']).to_s
        next if unit_id.empty? || content_id.empty? || unit_id == content_id

        raw = mpr.unit(unit_id)
        next unless raw

        written = mpr.parse_contents(raw)
        written_id = IO::BsonCodec.extract_id(written['$ID']).to_s
        next unless written_id == content_id && written['$Type'] == doc['$Type']

        { unit_id: unit_id, content_id: content_id, type: doc['$Type'] }
      end
      mpr.write_legacy_unit_identity_mismatches(mismatches)
    end

    def write_project_security(mpr, root_id, security)
      raw = mpr.children_of(root_id).find do |unit|
        unit['ContainmentName'] == 'ProjectDocuments' &&
          mpr.parse_contents(unit)['$Type'] == 'Security$ProjectSecurity'
      end
      existing = raw ? mpr.parse_contents(raw) : {}
      doc = project_security_doc(security, previous: existing)
      if raw
        # The native manifest remains authoritative for security properties
        # that are not modeled by the Ruby DSL yet. Only replace the editable
        # role collection and explicitly declared security level.
        editable = {
          'UserRoles' => doc.fetch('UserRoles'),
          'AdminUserRole' => doc.fetch('AdminUserRole')
        }
        if existing.key?('UserRoles') && array_items(existing['UserRoles']).empty?
          # Project templates may contain demo users for modules and roles that
          # are intentionally not copied into a new Ruby-first project. Once
          # the empty role set is bootstrapped, those references must be
          # removed as one atomic security repair.
          editable['DemoUsers'] = doc.fetch('DemoUsers')
          editable['EnableDemoUsers'] = security[:demo_users_enabled] == true
          editable['SecurityLevel'] = doc.fetch('SecurityLevel')
        end
        editable['SecurityLevel'] = doc.fetch('SecurityLevel') if security[:security_level]
        {
          check_security: 'CheckSecurity',
          strict_page_url_check: 'StrictPageUrlCheck',
          admin_user_name: 'AdminUserName',
          admin_password: 'AdminPassword',
          demo_users_enabled: 'EnableDemoUsers',
          demo_users: 'DemoUsers',
          guest_access_enabled: 'EnableGuestAccess',
          guest_user_role: 'GuestUserRole',
          sign_in_microflow: 'SignInMicroflow',
          password_policy: 'PasswordPolicySettings',
          file_document_access: 'FileDocumentAccess',
          image_access: 'ImageAccess',
          strict_mode: 'StrictMode'
        }.each do |definition_key, native_key|
          editable[native_key] = doc.fetch(native_key) unless security[definition_key].nil?
        end
        doc = existing.merge(editable)
        doc['$ID'] = existing['$ID'] || raw.fetch('UnitID')
        mpr.update_unit(raw.fetch('UnitID'), doc)
      else
        mpr.insert_unit(container_uuid: root_id, containment_name: 'ProjectDocuments', contents_doc: doc)
      end
    end

    def write_project_navigation(mpr, root_id, navigation)
      raw = mpr.children_of(root_id).find do |unit|
        mpr.parse_contents(unit)['$Type'] == 'Navigation$NavigationDocument'
      end
      existing = raw ? mpr.parse_contents(raw) : {}
      doc = if legacy_navigation?(existing)
              legacy_navigation_doc(existing, navigation)
            else
              modern_navigation_doc(existing, navigation)
            end
      Forms::MprCodec.new.preserve_storage_identities!(doc, existing) unless existing.empty?
      if raw
        mpr.update_unit(raw.fetch('UnitID'), doc)
      else
        mpr.insert_unit(
          container_uuid: root_id, containment_name: 'ProjectDocuments', contents_doc: doc
        )
      end
    end

    def legacy_navigation?(document)
      !document.key?('Profiles') &&
        LEGACY_NAVIGATION_PROFILES.values.any? { document[_1].is_a?(Hash) }
    end

    def legacy_navigation_doc(existing, navigation)
      navigation.fetch(:profiles, []).each_with_object(existing.dup) do |profile, document|
        name = profile.fetch(:name).to_s
        name = 'Desktop' if name == 'Responsive'
        key = LEGACY_NAVIGATION_PROFILES.fetch(name)
        document[key] = legacy_navigation_profile_doc(profile, previous: existing[key])
      end
    end

    def legacy_navigation_profile_doc(profile, previous:)
      previous ||= {}
      role_homes = profile.fetch(:role_homes, {}).map do |role, page|
        { role: role.to_s, page: page.to_s }
      end + profile.fetch(:role_home_details, [])
      title = profile.fetch(:app_title, {})
      title = title.values.first.to_s if title.is_a?(Hash)
      editable = {
        'HomePage' => navigation_home_doc(
          profile[:home_page], profile[:home_microflow], previous: previous['HomePage']
        ),
        'HomeItems' => navigation_array(role_homes, previous['HomeItems']) do |home, prior|
          navigation_role_home_doc(home, previous: prior)
        end,
        'Menu' => navigation_menu_doc(profile.fetch(:items, []), previous: previous['Menu']),
        'Enabled' => profile[:enabled].nil? ? previous.fetch('Enabled', true) : profile[:enabled],
        'ApplicationTitle' => title.to_s.empty? ? previous.fetch('ApplicationTitle', 'Mendix') : title.to_s
      }
      editable['OfflineEnabled6'] = profile[:offline_enabled] unless profile[:offline_enabled].nil?
      editable['Kind'] = profile[:kind].to_s unless profile[:kind].to_s.empty?
      previous.merge(editable)
    end

    def modern_navigation_doc(existing, navigation)
      existing_profiles = array_items(existing['Profiles']).to_h { [_1['Name'].to_s, _1] }
      profiles = navigation.fetch(:profiles, []).map do |profile|
        previous = existing_profiles[profile.fetch(:name).to_s]
        if profile[:kind].to_s == 'Native' || previous&.fetch('$Type', nil) == Model::NativeNavigationProfile::TYPE
          native_navigation_profile_doc(profile, previous:)
        else
          navigation_profile_doc(profile, previous:)
        end
      end
      existing.merge(
        '$ID' => existing['$ID'] || SecureRandom.uuid,
        '$Type' => 'Navigation$NavigationDocument',
        'Profiles' => IO::BsonCodec.build_array(profiles, marker: 2)
      )
    end

    def navigation_profile_doc(profile, previous: nil)
      previous ||= {}
      role_homes = profile.fetch(:role_homes, {}).map do |role, page|
        { role: role.to_s, page: page.to_s }
      end + profile.fetch(:role_home_details, [])
      editable = {
        'Name' => profile.fetch(:name).to_s,
        'HomePage' => navigation_home_doc(
          profile[:home_page], profile[:home_microflow], previous: previous['HomePage']
        ),
        'HomeItems' => navigation_array(role_homes, previous['HomeItems']) do |home, prior|
          navigation_role_home_doc(home, previous: prior)
        end,
        'Menu' => navigation_menu_doc(profile.fetch(:items, []), previous: previous['Menu'])
      }
      if previous.empty?
        editable['OfflineEntityConfigs'] = IO::BsonCodec.build_array([], marker: 3)
        editable['ProgressiveWebAppSettings'] = nil
      end
      # A Ruby source that declares no offline entity leaves the stored configs alone.
      if profile.fetch(:offline_entities, []).any?
        editable['OfflineEntityConfigs'] = offline_entity_configs_doc(profile[:offline_entities],
                                                                      previous['OfflineEntityConfigs'])
      end
      unless profile[:throw_partial_sync_error].nil?
        editable['ThrowPartialSyncError'] = profile[:throw_partial_sync_error]
      end
      if profile[:not_found_page] || profile[:not_found_microflow]
        editable['NotFoundHomepage'] = navigation_not_found_home_doc(
          profile[:not_found_page], profile[:not_found_microflow],
          previous: previous['NotFoundHomepage']
        )
      elsif previous.empty?
        editable['NotFoundHomepage'] = nil
      end
      if !profile[:kind].to_s.empty?
        editable['Kind'] = offline_profile_kind(profile[:kind], profile[:offline])
      elsif profile[:offline]
        editable['Kind'] = 'ResponsiveOffline'
      elsif previous.empty?
        editable['Kind'] = 'Responsive'
      end
      editable['AppIcon'] = profile[:app_icon] unless profile[:app_icon].nil?
      unless profile.fetch(:app_title, {}).empty?
        if previous.key?('ApplicationTitle')
          editable['ApplicationTitle'] = profile.fetch(:app_title).values.first.to_s
        else
          editable['AppTitle'] = translated_text_doc(
            profile.fetch(:app_title), previous: previous['AppTitle']
          )
        end
      end
      if profile[:sign_in_page] || !profile.fetch(:sign_in_title, {}).empty? ||
         profile[:sign_in_location]
        editable['LoginPageSettings'] = navigation_login_settings_doc(
          profile, previous: previous['LoginPageSettings']
        )
      elsif previous.empty?
        editable['LoginPageSettings'] = navigation_login_settings_doc(profile, previous: nil)
      end
      {
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Navigation$NavigationProfile'
      }.merge(previous).merge(editable)
    end

    NATIVE_SETTING_DEFAULTS = Model::NativeNavigationProfile::SETTING_DEFAULTS.to_h do |key, value|
      [Model::NativeNavigationProfile::SETTINGS.fetch(key), value]
    end.freeze
    NATIVE_PROFILE_DEFAULTS = NATIVE_SETTING_DEFAULTS.merge('ThrowPartialSyncError' => true).freeze

    # Native profiles keep their own home page, role homes and bottom bar;
    # the web HomePage, HomeItems and Menu fields do not exist on them.
    def native_navigation_profile_doc(profile, previous: nil)
      previous ||= {}
      settings = profile.fetch(:settings, {}).to_h do |key, value|
        [Model::NativeNavigationProfile::SETTINGS.fetch(key.to_sym), value]
      end
      role_homes = profile.fetch(:role_homes, {}).map { |role, page| { role: role.to_s, page: page.to_s } } +
                   profile.fetch(:role_home_details, [])
      editable = {
        'Name' => profile.fetch(:name).to_s,
        'NativeHomePage' => native_home_doc(profile, previous: previous['NativeHomePage']),
        'RoleBasedNativeHomePages' => navigation_array(role_homes, previous['RoleBasedNativeHomePages']) do |home, prior|
          native_home_doc(home, previous: prior, type: 'Navigation$RoleBasedNativeHomePage')
        end,
        'BottomBarItems' => navigation_array(profile.fetch(:bottom_bar, []), previous['BottomBarItems']) do |item, prior|
          bottom_bar_item_doc(item, previous: prior)
        end
      }
      unless profile[:throw_partial_sync_error].nil?
        editable['ThrowPartialSyncError'] = profile[:throw_partial_sync_error]
      end
      # A Ruby source that declares no offline entity leaves the stored configs alone.
      if profile.fetch(:offline_entities, []).any?
        editable['OfflineEntityConfigs'] = offline_entity_configs_doc(profile[:offline_entities],
                                                                      previous['OfflineEntityConfigs'])
      end
      defaults = previous.empty? ? NATIVE_PROFILE_DEFAULTS.merge('OfflineEntityConfigs' => [3]) : {}
      # A setting left out of the Ruby source returns to its default, but only
      # where the document already has that field for its Mendix version.
      omitted = NATIVE_SETTING_DEFAULTS.select { |field, _| previous.key?(field) }
      { '$ID' => previous['$ID'] || SecureRandom.uuid, '$Type' => Model::NativeNavigationProfile::TYPE }
        .merge(defaults).merge(previous).merge(omitted).merge(settings).merge(editable)
    end

    # The offline entity configs of a profile; an entity keeps its identity
    # across rewrites. Studio Pro stores the list with marker 3.
    def offline_entity_configs_doc(configs, previous)
      prior = array_items(previous).to_h { [_1['Entity'].to_s, _1] }
      documents = configs.map do |config|
        before = prior.fetch(config.fetch(:entity).to_s, {})
        {
          '$ID' => before['$ID'] || SecureRandom.uuid, '$Type' => 'Navigation$OfflineEntityConfig',
          'CompatibilityMode' => config[:compatibility_mode] == true, 'Constraint' => config[:constraint].to_s,
          'Entity' => config.fetch(:entity).to_s, 'SyncMode' => config.fetch(:sync_mode, 'None').to_s
        }
      end
      IO::BsonCodec.build_array(documents, marker: previous.nil? ? 3 : navigation_array_marker(previous))
    end

    def native_home_doc(home, previous: nil, type: 'Navigation$NativeHomePage')
      previous ||= {}
      document = {
        '$ID' => previous['$ID'] || SecureRandom.uuid, '$Type' => previous['$Type'] || type,
        'HomePageNanoflow' => (home[:home_nanoflow] || home[:nanoflow]).to_s,
        'HomePagePage' => (home[:home_page] || home[:page]).to_s
      }
      document['UserRole'] = home.fetch(:role).to_s if type == 'Navigation$RoleBasedNativeHomePage'
      document
    end

    def bottom_bar_item_doc(item, previous: nil)
      previous ||= {}
      {
        '$ID' => previous['$ID'] || SecureRandom.uuid, '$Type' => 'NativePages$BottomBarItem',
        'Caption' => translated_text_doc(normalize_navigation_caption(item.fetch(:caption)), previous: previous['Caption']),
        'Icon' => glyph_icon_doc(item[:icon], previous: previous['Icon']),
        'Page' => item.fetch(:page).to_s
      }
    end

    def navigation_home_doc(page, microflow, previous: nil)
      previous ||= {}
      {
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Navigation$HomePage',
        'Microflow' => microflow.to_s,
        'Page' => page.to_s
      }
    end

    # Studio Pro stores an offline web profile as the kind with an Offline
    # suffix (ResponsiveOffline, TabletOffline, PhoneOffline); MxBuild reads
    # any other value as Responsive.
    def offline_profile_kind(kind, offline)
      kind = kind.to_s
      return kind if !offline || kind == 'Native'
      return 'ResponsiveOffline' if kind == 'Offline'

      kind.end_with?('Offline') ? kind : "#{kind}Offline"
    end

    def navigation_not_found_home_doc(page, microflow, previous: nil)
      navigation_home_doc(page, microflow, previous:).merge(
        '$Type' => 'Navigation$NotFoundHomePage'
      )
    end

    def navigation_login_settings_doc(profile, previous: nil)
      previous ||= {}
      modern = @definition.fetch(:version).to_i >= 8
      editable = {
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Forms$FormSettings',
        'Form' => profile[:sign_in_page].to_s
      }
      if modern
        editable['ParameterMappings'] = IO::BsonCodec.build_array([], marker: 2) \
          if @definition.fetch(:version).to_i >= 10 && !previous.key?('ParameterMappings')
        unless profile.fetch(:sign_in_title, {}).empty?
          editable['TitleOverride'] = navigation_text_template_doc(
            profile.fetch(:sign_in_title, {}), previous: previous['TitleOverride']
          )
        end
        editable['TitleOverride'] = nil if previous.empty? && !editable.key?('TitleOverride')
      else
        editable['Location'] = profile[:sign_in_location] || previous.fetch('Location', 'Popup')
        unless profile.fetch(:sign_in_title, {}).empty?
          editable['FormTitle'] = navigation_text_template_doc(
            profile.fetch(:sign_in_title, {}), previous: previous['FormTitle']
          )
        end
        editable['FormTitle'] = nil if previous.empty? && !editable.key?('FormTitle')
      end
      previous.merge(editable)
    end

    def navigation_text_template_doc(translations, previous: nil)
      previous ||= {}
      {
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Microflows$TextTemplate',
        'Parameters' => previous.fetch('Parameters', IO::BsonCodec.build_array([], marker: 2)),
        'Text' => translated_text_doc(translations, previous: previous['Text'])
      }
    end

    def navigation_role_home_doc(home = nil, previous: nil, **attributes)
      home ||= attributes
      previous ||= {}
      {
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Navigation$RoleBasedHomePage',
        'UserRole' => home.fetch(:role).to_s,
        'Page' => home[:page].to_s,
        'Microflow' => home[:microflow].to_s
      }
    end

    def navigation_menu_doc(items, previous: nil)
      previous ||= {}
      {
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Menus$MenuItemCollection',
        'Items' => navigation_menu_items_doc(items, previous['Items'])
      }
    end

    # An item keeps the stored values of the item with its caption, wherever that
    # one was, or of the item it renames at the same position.
    def navigation_menu_items_doc(items, previous)
      stored = array_items(previous)
      captions = stored.map { Model::NavigationProfile.menu_item(_1).fetch(:caption) }
      matches = items.map do |item|
        index = captions.index(normalize_navigation_caption(item.fetch(:caption)).reject { |_, text| text.empty? })
        captions[index] = nil if index
        index
      end
      documents = items.each_with_index.map do |item, position|
        index = matches[position] || (position unless matches.include?(position))
        navigation_menu_item_doc(item, previous: (stored[index] if index))
      end
      IO::BsonCodec.build_array(documents, marker: navigation_array_marker(previous))
    end

    def navigation_menu_item_doc(item = nil, previous: nil, **attributes)
      item ||= attributes
      previous ||= {}
      # Fields Ruby does not describe, such as the documentation Mendix 5 stores, stay.
      previous.merge(
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Menus$MenuItem',
        'Caption' => translated_text_doc(item.fetch(:caption), previous: previous['Caption']),
        'Action' => navigation_action_doc(item, previous: previous['Action']),
        'Icon' => glyph_icon_doc(item[:icon], previous: previous['Icon']),
        'Items' => navigation_menu_items_doc(item.fetch(:items, []), previous['Items'])
      )
    end

    NAVIGATION_ACTION_TYPES = {
      page: 'Forms$FormAction', microflow: 'Forms$MicroflowAction', nanoflow: 'Forms$CallNanoflowClientAction'
    }.freeze

    def navigation_action_doc(item, previous: nil)
      kind = NAVIGATION_ACTION_TYPES.keys.find { item[_1] }
      return navigation_untargeted_action_doc(item, previous:) unless kind

      # The stored values of another kind of action do not belong to this one.
      previous = nil if previous && ![nil, NAVIGATION_ACTION_TYPES.fetch(kind)].include?(previous['$Type'])
      send(:"navigation_#{kind}_action_doc", item, previous:)
    end

    # An item without a target does nothing, or keeps an action Ruby does not
    # describe, such as signing out.
    def navigation_untargeted_action_doc(item, previous: nil)
      stored = Model::NavigationProfile.menu_item('Action' => previous)
      previous = nil if NAVIGATION_ACTION_TYPES.keys.any? { stored[_1] }
      document = { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$NoAction' }.merge(previous || {})
      document['DisabledDuringExecution'] = item[:disabled_during_execution] if item.key?(:disabled_during_execution)
      document
    end

    def navigation_nanoflow_action_doc(item, previous: nil)
      previous ||= {}
      document = {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$CallNanoflowClientAction', 'ConfirmationInfo' => nil,
        'DisabledDuringExecution' => false, 'ParameterMappings' => IO::BsonCodec.build_array([], marker: 2),
        'ProgressBar' => 'None', 'ProgressMessage' => nil
      }.merge(previous)
      unless previous['Nanoflow'] == item.fetch(:nanoflow)
        document['ParameterMappings'] = IO::BsonCodec.build_array([], marker: 2)
      end
      document['Nanoflow'] = item.fetch(:nanoflow)
      document['DisabledDuringExecution'] = item[:disabled_during_execution] if item.key?(:disabled_during_execution)
      document.merge(navigation_microflow_options(item, previous))
    end

    def glyph_icon_doc(icon, previous: nil)
      return unless icon

      if icon.is_a?(Hash) && icon.key?(:collection)
        return { '$ID' => previous&.fetch('$ID', nil) || SecureRandom.uuid,
                 '$Type' => 'Forms$IconCollectionIcon', 'Image' => icon.fetch(:collection).to_s }
      end
      if icon.is_a?(Hash) && icon.key?(:image)
        return { '$ID' => previous&.fetch('$ID', nil) || SecureRandom.uuid,
                 '$Type' => 'Forms$ImageIcon', 'Image' => icon.fetch(:image).to_s }
      end

      code = icon.is_a?(Integer) ? icon : GLYPH_ICON_CODES[icon.to_s.downcase]
      raise ArgumentError, "unsupported navigation icon #{icon.inspect}" unless code

      previous ||= {}
      { '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => 'Forms$GlyphIcon', 'Code' => code }
    end

    # What the declaration leaves out keeps its stored value: a menu item in Ruby
    # names only what differs from Studio Pro's defaults.
    def navigation_page_action_doc(item, previous: nil)
      previous ||= {}
      prior = previous['FormSettings'] || {}
      document = form_action_doc(item.fetch(:page), previous:)
      document['DisabledDuringExecution'] =
        item.fetch(:disabled_during_execution, previous.fetch('DisabledDuringExecution', false))
      settings = document.fetch('FormSettings')
      document['NumberOfPagesToClose2'] = (item[:close_pages] || previous['NumberOfPagesToClose2']).to_s
      if prior['Form'] == item.fetch(:page)
        preserve_keys(document, previous, %w[PagesForSpecializations])
        preserve_keys(settings, prior, %w[ParameterMappings])
      end
      location = item[:location] || prior['Location']
      settings['Location'] = location if location
      if item.key?(:title)
        settings.delete('TitleOverride') if navigation_title_field == 'FormTitle'
        settings[navigation_title_field] = navigation_title_doc(item.fetch(:title), previous: prior[navigation_title_field])
      elsif prior.key?(navigation_title_field)
        settings[navigation_title_field] = prior.fetch(navigation_title_field)
      end
      document
    end

    def navigation_title_field
      navigation_major_version >= 8 ? 'TitleOverride' : 'FormTitle'
    end

    def navigation_title_doc(translations, previous: nil)
      return navigation_text_template_doc(translations, previous:) if modern_page_settings?

      translated_text_doc(translations, previous:)
    end

    def navigation_major_version = @definition[:version].to_s.split('.').first.to_i

    def navigation_microflow_action_doc(item, previous: nil)
      previous ||= {}
      settings = previous['MicroflowSettings'] || {}
      document = {
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Forms$MicroflowAction',
        'MicroflowSettings' => {
          'Asynchronous' => false, 'ConfirmationInfo' => nil, 'FormValidations' => 'All',
          'ProgressBar' => 'None', 'ProgressMessage' => nil
        }.merge(settings).merge(
          '$ID' => settings['$ID'] || SecureRandom.uuid,
          '$Type' => settings['$Type'] || 'Forms$MicroflowSettings',
          'Microflow' => item.fetch(:microflow)
        ).merge(navigation_microflow_options(item, settings))
      }
      document['DisabledDuringExecution'] = true if item[:disabled_during_execution]
      document
    end

    def navigation_microflow_options(item, settings)
      options = { 'FormValidations' => item[:form_validations], 'ProgressBar' => item[:progress_bar],
                  'Asynchronous' => item[:asynchronous], 'UseAllPages' => item[:use_all_pages] }.compact
      if item[:progress_message]
        options['ProgressMessage'] = translated_text_doc(item[:progress_message], previous: settings['ProgressMessage'])
      end
      options['ConfirmationInfo'] = navigation_confirmation_doc(item[:confirmation]) if item[:confirmation]
      options
    end

    def navigation_confirmation_doc(confirmation)
      { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$ConfirmationInfo',
        'Question' => translated_text_doc(confirmation.fetch(:question)),
        'ProceedButtonCaption' => translated_text_doc(confirmation.fetch(:proceed)),
        'CancelButtonCaption' => translated_text_doc(confirmation.fetch(:cancel)) }
    end

    def translated_text_doc(translations, previous: nil)
      previous ||= {}
      previous_items = array_items(previous['Items']).to_h { [_1['LanguageCode'].to_s, _1] }
      {
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Texts$Text',
        'Items' => IO::BsonCodec.build_array(translations.map do |locale, value|
          prior = previous_items[locale.to_s] || {}
          {
            '$ID' => prior['$ID'] || SecureRandom.uuid,
            '$Type' => prior['$Type'] || 'Texts$Translation',
            'LanguageCode' => locale.to_s,
            'Text' => value.to_s
          }
        end, marker: navigation_array_marker(previous['Items']))
      }
    end

    def navigation_array(values, previous)
      prior_items = array_items(previous)
      generated = values.each_with_index.map { |value, index| yield(value, prior_items[index]) }
      IO::BsonCodec.build_array(generated, marker: navigation_array_marker(previous))
    end

    def navigation_array_marker(value)
      value.nil? ? 2 : IO::BsonCodec.parse_array(value).fetch(:marker)
    end

    def write_module_security(mpr, module_id, mod)
      raw = mpr.children_of(module_id).find { _1['ContainmentName'] == 'ModuleSecurity' }
      return if raw.nil? && mod.fetch(:module_roles, []).empty? && @definition.fetch(:version).to_i >= 10

      doc = module_security_doc(
        mod.fetch(:module_roles, []), legacy: @definition.fetch(:version).to_i < 10
      )
      if raw
        existing = mpr.parse_contents(raw)
        existing_roles = IO::BsonCodec.parse_array(existing['ModuleRoles'])
        generated_roles = IO::BsonCodec.parse_array(doc['ModuleRoles'])
        doc['ModuleRoles'] = IO::BsonCodec.build_array(
          generated_roles.fetch(:items), marker: existing_roles.fetch(:marker)
        )
        doc = existing.merge(doc)
        doc['$ID'] = existing['$ID'] || raw.fetch('UnitID')
        mpr.update_unit(raw.fetch('UnitID'), doc)
      else
        mpr.insert_unit(container_uuid: module_id, containment_name: 'ModuleSecurity', contents_doc: doc)
      end
    end

    def write_domain_model(mpr, module_id, mod)
      raw = mpr.units_by_containment('DomainModel').find { _1['ContainerID'] == module_id }
      existing = raw ? mpr.parse_contents(raw) : {}
      entities_key = native_key(existing, 'entities', 'Entities')
      associations_key = native_key(existing, 'associations', 'Associations')
      cross_associations_key = native_key(existing, 'crossAssociations', 'CrossAssociations')
      annotations_key = native_key(existing, 'annotations', 'Annotations')
      existing_entities = array_items(existing[entities_key]).to_h do |entity|
        [entity['name'] || entity['Name'], entity]
      end
      access_associations = association_access_by_entity(mod)
      module_associations = mod.fetch(:entities).flat_map { |entity| entity.fetch(:associations, []).map { _1[:name] } }
      entities = mod.fetch(:entities).map.with_index do |entity, index|
        entity_doc(
          entity, mod.fetch(:name), existing_entities[entity.fetch(:name)], index,
          access_associations: access_associations.fetch(entity.fetch(:name), []), module_associations:
        )
      end
      entity_ids = entities.to_h do |entity|
        [entity['name'] || entity.fetch('Name'), entity.fetch('$ID')]
      end
      @all_entity_ids ||= {}
      entity_ids.each { |name, id| @all_entity_ids["#{mod.fetch(:name)}.#{name}"] = id }
      existing_associations = array_items(existing[associations_key]).to_h do |association|
        [association['Name'], association]
      end
      existing_cross_associations = array_items(existing[cross_associations_key]).to_h do |association|
        [association['Name'], association]
      end
      associations, cross_associations = [existing_associations, existing_cross_associations].map do |stored|
        stored.except(*mod.fetch(:removed_associations, [])).values.select { connected?(_1, entity_ids.values) }
      end
      mod.fetch(:entities).flat_map do |entity|
        entity.fetch(:associations, []).map do |association|
          target_module, target_name = association_target(association.fetch(:target), mod.fetch(:name))
          if target_module == mod.fetch(:name)
            generated = association_doc(
              association,
              from_id: entity_ids.fetch(entity.fetch(:name)),
              to_id: entity_ids.fetch(target_name) do
                raise ArgumentError, "unknown association target #{association.fetch(:target).inspect}"
              end,
              previous: existing_associations[association.fetch(:name)],
              oql_view: !entity[:oql_view].nil?
            )
            associations = associations.reject { _1['Name'] == generated['Name'] } + [generated]
            cross_associations = cross_associations.reject { _1['Name'] == generated['Name'] }
          else
            generated = cross_association_doc(
              association,
              from_id: entity_ids.fetch(entity.fetch(:name)),
              target: "#{target_module}.#{target_name}",
              previous: existing_cross_associations[association.fetch(:name)],
              oql_view: !entity[:oql_view].nil?
            )
            cross_associations = cross_associations.reject { _1['Name'] == generated['Name'] } + [generated]
            associations = associations.reject { _1['Name'] == generated['Name'] }
          end
        end
      end

      doc = existing.merge(
        '$ID' => raw&.fetch('UnitID', nil) || SecureRandom.uuid,
        '$Type' => 'DomainModels$DomainModel',
        'Documentation' => existing.fetch('Documentation', '')
      )
      doc[entities_key] = IO::BsonCodec.build_array(entities)
      doc[associations_key] = IO::BsonCodec.build_array(associations)
      doc[cross_associations_key] = IO::BsonCodec.build_array(cross_associations)
      doc[annotations_key] ||= IO::BsonCodec.build_array([])

      if raw
        mpr.update_unit(raw.fetch('UnitID'), doc)
      else
        mpr.insert_unit(container_uuid: module_id, containment_name: 'DomainModel', contents_doc: doc)
      end
    end

    # An association goes with the entities it connects.
    def connected?(association, entity_ids)
      ids = entity_ids.map { IO::BsonCodec.extract_id(_1) }
      association.values_at('ParentPointer', 'ChildPointer').compact.all? { ids.include?(IO::BsonCodec.extract_id(_1)) }
    end

    def association_target(target, default_module)
      value = target.to_s
      value.include?('.') ? value.split('.', 2) : [default_module, value]
    end

    def association_access_by_entity(mod)
      module_name = mod.fetch(:name)
      mod.fetch(:entities).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |entity, result|
        entity.fetch(:associations, []).each do |association|
          result[entity.fetch(:name)] << association.fetch(:name)
          next unless association.fetch(:owner, :Default).to_sym == :Both &&
                      association.fetch(:type).to_sym == :Reference

          target_module, target_name = association.fetch(:target).split('.', 2)
          result[target_name] << association.fetch(:name) if target_module == module_name
        end
      end
    end

    def write_documents(mpr, module_id, mod)
      existing = documents_by_name(mpr, module_id)
      validate_flow_identities!(mod.fetch(:microflows), 'Microflows$Microflow')
      validate_flow_identities!(mod.fetch(:nanoflows, []), 'Microflows$Nanoflow')
      validate_flow_identities!(mod.fetch(:rules, []), 'Microflows$Rule')

      mod.fetch(:pages).each do |page|
        # A page is written over its native baseline, so it is kept only with it.
        next if reused?(mod, 'native') && reused?(mod, 'pages', page.fetch(:name).to_s)

        candidates = existing[page.fetch(:name)]
        baseline = page_baseline(mpr, candidates, page)
        upsert_document(
          mpr, module_id, candidates, page_doc(page, mod.fetch(:name), baseline:)
        )
      end
      shared = shared_flow_names(mpr, mod.fetch(:name))
      mod.fetch(:microflows).each do |flow|
        unique_name = unique_flow_name?(mod.fetch(:microflows), flow)
        upsert_document(
          mpr, module_id, existing[flow.fetch(:name)],
          microflow_doc(flow, mod.fetch(:name), identity_by_unit_id: !unique_name,
                                                qualified: shared.include?(flow.fetch(:name).to_s)),
          allow_name_fallback: unique_name
        )
      end
      mod.fetch(:nanoflows, []).each do |flow|
        unique_name = unique_flow_name?(mod.fetch(:nanoflows, []), flow)
        upsert_document(
          mpr, module_id, existing[flow.fetch(:name)],
          nanoflow_doc(flow, mod.fetch(:name), identity_by_unit_id: !unique_name,
                                               qualified: shared.include?(flow.fetch(:name).to_s)),
          allow_name_fallback: unique_name
        )
      end
      mod.fetch(:rules, []).each do |flow|
        unique_name = unique_flow_name?(mod.fetch(:rules, []), flow)
        upsert_document(
          mpr, module_id, existing[flow.fetch(:name)],
          rule_doc(flow, mod.fetch(:name), identity_by_unit_id: !unique_name,
                                           qualified: shared.include?(flow.fetch(:name).to_s)),
          allow_name_fallback: unique_name
        )
      end
      mod.fetch(:menus, []).each do |menu|
        candidates = existing[menu.fetch(:name)]
        upsert_document(mpr, module_id, candidates, menu_doc(menu, menu_baseline(mpr, candidates)))
      end
      mod.fetch(:enumerations, []).each do |enum|
        upsert_document(mpr, module_id, existing[enum.fetch(:name)], enumeration_doc(enum))
      end
      mod.fetch(:constants, []).each do |constant|
        upsert_document(mpr, module_id, existing[constant.fetch(:name)], constant_doc(constant))
      end
      mod.fetch(:scheduled_events, []).each do |event|
        upsert_document(mpr, module_id, existing[event.fetch(:name)], scheduled_event_doc(event))
      end
    end

    def validate_flow_identities!(flows, native_type)
      Array(flows).group_by { _1.fetch(:name).to_s }.each do |name, declarations|
        next if declarations.one?

        ids = declarations.map { _1[:unit_id].to_s }
        if ids.any?(&:empty?) || ids.uniq.size != ids.size
          raise ValidationError,
                "ambiguous #{native_type} #{name.inspect}: duplicate names require distinct unit ids"
        end
      end
    end

    def unique_flow_name?(flows, flow)
      Array(flows).count { _1.fetch(:name).to_s == flow.fetch(:name).to_s } == 1
    end

    FLOW_DOCUMENT_TYPES = %w[Microflows$Microflow Microflows$Nanoflow Microflows$Rule].freeze

    # Flow names that another module also uses. Their stable IDs include the module,
    # because Mendix keys the object collections of every flow by these IDs.
    def shared_flow_names(mpr, module_name)
      @flow_modules ||= flow_modules(mpr)
      @flow_modules.filter_map { |name, modules| name if (modules - [module_name]).any? }
    end

    def flow_modules(mpr)
      result = Hash.new { |hash, key| hash[key] = [] }
      root_id = mpr.root_unit.fetch('UnitID')
      mpr.units_by_containment('Modules').select { _1['ContainerID'] == root_id }.each do |raw_module|
        name = mpr.parse_contents(raw_module)['Name'].to_s
        documents_by_name(mpr, raw_module.fetch('UnitID')).each do |document, raws|
          result[document.to_s] |= [name] if raws.any? { FLOW_DOCUMENT_TYPES.include?(mpr.parse_contents(_1)['$Type']) }
        end
      end
      Array(@definition[:modules]).each do |mod|
        %i[microflows nanoflows rules].flat_map { mod.fetch(_1, []) }.each do |flow|
          result[flow.fetch(:name).to_s] |= [mod.fetch(:name).to_s]
        end
      end
      result
    end

    def upsert_document(mpr, module_id, candidates, doc, allow_name_fallback: true)
      requested_unit_id = doc.delete('__mxrb_unit_id').to_s
      target_container = conventional_document_container(mpr, module_id, doc)
      raw = resolve_document_target(
        mpr, module_id, candidates, doc, requested_unit_id,
        allow_name_fallback:
      )
      if raw
        existing = mpr.parse_contents(raw)
        doc = apply_page_overlay(existing, doc)
        doc = apply_page_header(existing, doc)
        doc = merge_existing_document(existing, doc)
        strip_internal_keys(doc)
        doc['$ID'] = existing['$ID'] || raw.fetch('UnitID')
        doc['$Type'] = existing['$Type'] || doc['$Type']
        mpr.update_unit(raw.fetch('UnitID'), doc)
        relocate_root_document(mpr, raw, module_id, target_container)
      else
        validate_new_pluggable_widget_slots!(doc)
        strip_internal_keys(doc)
        unit_id = requested_unit_id.empty? ? nil : requested_unit_id
        doc['$ID'] = unit_id if unit_id
        mpr.insert_unit(
          container_uuid: target_container, containment_name: 'Documents',
          contents_doc: doc, unit_uuid: unit_id
        )
      end
    end

    def native_document_target(mpr, module_id, declaration, doc)
      unit_id = declaration[:unit_id].to_s
      return mpr.unit(unit_id) unless unit_id.empty?
      return unless mpr.respond_to?(:children_of)

      name = doc['Name'].to_s
      type = doc['$Type'].to_s
      collect_documents(mpr, module_id).find do |raw|
        current = mpr.parse_contents(raw)
        current['Name'].to_s == name && current['$Type'].to_s == type
      end
    end

    def conventional_document_container(mpr, module_id, doc)
      folder_name = CONVENTIONAL_DOCUMENT_FOLDERS[doc['$Type'].to_s]
      return module_id unless folder_name && mpr.respond_to?(:children_of)

      folder = mpr.children_of(module_id).find do |raw|
        next false unless raw['ContainmentName'] == 'Folders'

        candidate = mpr.parse_contents(raw)
        candidate['$Type'] == 'Projects$Folder' && candidate['Name'] == folder_name
      end
      folder&.fetch('UnitID', module_id) || module_id
    end

    def relocate_root_document(mpr, raw, module_id, target_container)
      return if target_container == module_id || raw['ContainerID'] != module_id

      mpr.relocate_unit(
        raw.fetch('UnitID'), container_uuid: target_container, containment_name: 'Documents'
      )
    end

    def resolve_document_target(
      mpr, module_id, candidates, document, requested_unit_id, allow_name_fallback:
    )
      expected_name = document['Name'].to_s
      expected_type = document['$Type'].to_s
      if expected_name.empty? || expected_type.empty?
        return Array(candidates).find do |candidate|
          mpr.parse_contents(candidate)['$Type'] == document['$Type']
        end
      end
      unless requested_unit_id.empty?
        stable = mpr.unit(requested_unit_id)
        if stable
          stable_document = mpr.parse_contents(stable)
          unless stable_document['Name'].to_s == expected_name &&
                 stable_document['$Type'].to_s == expected_type
            raise ValidationError,
                  "document unit #{requested_unit_id} is " \
                  "#{stable_document['$Type']} #{stable_document['Name'].inspect}, expected " \
                  "#{expected_type} #{expected_name.inspect}"
          end
          in_module = collect_documents(mpr, module_id).any? do |candidate|
            candidate.fetch('UnitID').to_s == requested_unit_id
          end
          unless in_module
            raise ValidationError,
                  "document unit #{requested_unit_id} is outside module for #{expected_name}"
          end

          return stable
        end
        return unless allow_name_fallback
      end

      matching = Array(candidates).select do |candidate|
        mpr.parse_contents(candidate)['$Type'].to_s == expected_type
      end
      if matching.size > 1 && %w[
        Microflows$Microflow Microflows$Nanoflow Microflows$Rule
      ].include?(expected_type)
        identity = requested_unit_id.empty? ? 'without a unit id' : "with missing unit id #{requested_unit_id}"
        raise ValidationError,
              "ambiguous #{expected_type} #{expected_name.inspect} #{identity}: " \
              "#{matching.size} name matches"
      end
      matching.first
    end

    def validate_new_pluggable_widget_slots!(document)
      custom_widgets(document).each do |widget|
        options = widget['__mxrb_widget_options']
        validate_available_pluggable_slots!(widget, options) unless
          complete_widget_definition?(widget)
      end
    end

    def apply_page_overlay(existing, generated)
      overlay = generated.delete('__mxrb_page_overlay')
      return generated unless overlay

      result = PageOverlay.new(
        baseline: overlay.fetch(:baseline), target: existing,
        widgets: overlay.fetch(:widgets), encoded_widgets: overlay.fetch(:encoded_widgets),
        metadata: overlay.fetch(:metadata)
      ).apply
      %w[__mxrb_allowed_roles_declared __mxrb_deep_structure_declared __mxrb_page_header].each do |key|
        result[key] = generated[key] if generated.key?(key)
      end
      result
    rescue ValidationError => e
      raise ValidationError, "page overlay #{generated['Name']}: #{e.message}"
    end

    def apply_page_header(existing, document)
      declared = document.delete('__mxrb_page_header')
      return document unless declared

      @page_layout_edits ||= []
      PageHeader.new(existing, declared, edits: @page_layout_edits).apply!(document)
    end

    def verify_page_layouts!(mpr)
      edits = Array(@page_layout_edits)
      return if edits.empty?

      root_id = mpr.root_unit.fetch('UnitID')
      layouts = mpr.units_by_containment('Modules').select { _1['ContainerID'] == root_id }.flat_map do |raw_module|
        module_name = mpr.parse_contents(raw_module)['Name']
        collect_documents(mpr, raw_module.fetch('UnitID')).filter_map do |raw|
          document = mpr.parse_contents(raw)
          ["#{module_name}.#{document['Name']}", document] if document['$Type'].to_s.end_with?('Layout')
        end
      end
      PageHeader.verify_layouts!(edits, layouts.to_h)
    end

    def synchronize_ruby_navigation!(mpr, root_id, declarations)
      Array(declarations).each do |declaration|
        synchronize_ruby_navigation_item!(mpr, root_id, declaration)
      end
    end

    def synchronize_ruby_navigation_item!(mpr, root_id, declaration)
      raw = mpr.children_of(root_id).find do |unit|
        mpr.parse_contents(unit)['$Type'] == 'Navigation$NavigationDocument'
      end
      raise ValidationError, 'Mendix navigation document does not exist' unless raw

      document = mpr.parse_contents(raw)
      profile = ruby_navigation_profile(document, declaration.fetch(:profile).to_s)
      raise ValidationError, "Mendix navigation profile #{declaration.fetch(:profile)} does not exist" unless profile

      if profile['$Type'] == Model::NativeNavigationProfile::TYPE
        synchronize_native_navigation_item!(profile, declaration)
        return mpr.update_unit(raw.fetch('UnitID'), document)
      end

      menu = profile['Menu'] || profile['MenuItemCollection']
      raise ValidationError, "navigation profile #{declaration.fetch(:profile)} has no menu" unless menu

      parsed = IO::BsonCodec.parse_array(menu['Items'])
      items = parsed.fetch(:items)
      generated = navigation_menu_item_doc(
        caption: normalize_navigation_caption(declaration.fetch(:caption)),
        page: declaration.fetch(:page), icon: declaration[:icon], items: []
      )
      index = items.index { ruby_navigation_page(_1) == declaration.fetch(:page).to_s }
      if index
        generated['$ID'] = items[index]['$ID'] if items[index]['$ID']
        items[index] = items[index].merge(generated)
      else
        items << generated
      end
      menu['Items'] = IO::BsonCodec.build_array(items, marker: parsed.fetch(:marker))
      profile['HomePage'] = navigation_home_doc(declaration.fetch(:page), nil) if declaration[:home]
      mpr.update_unit(raw.fetch('UnitID'), document)
    end

    def synchronize_native_navigation_item!(profile, declaration)
      parsed = IO::BsonCodec.parse_array(profile['BottomBarItems'])
      items = parsed.fetch(:items)
      page = declaration.fetch(:page).to_s
      index = items.index { _1['Page'].to_s == page }
      generated = bottom_bar_item_doc(
        { caption: declaration.fetch(:caption), page:, icon: declaration[:icon] },
        previous: index && items[index]
      )
      index ? items[index] = items[index].merge(generated) : items << generated
      profile['BottomBarItems'] = IO::BsonCodec.build_array(items, marker: parsed.fetch(:marker) || 2)
      return unless declaration[:home]

      profile['NativeHomePage'] = native_home_doc({ page: }, previous: profile['NativeHomePage'])
    end

    def ruby_navigation_profile(document, name)
      modern = array_items(document['Profiles']).find { _1['Name'].to_s == name }
      return modern if modern

      key = LEGACY_NAVIGATION_PROFILES[name] || LEGACY_NAVIGATION_PROFILES.fetch('Desktop')
      document[key] if name == 'Desktop' || LEGACY_NAVIGATION_PROFILES[name]
    end

    def ruby_navigation_page(item)
      item.dig('Action', 'FormSettings', 'Form').to_s
    end

    def normalize_navigation_caption(value)
      return value.to_h.transform_keys(&:to_s).transform_values(&:to_s) if value.respond_to?(:to_h)

      { 'en_US' => value.to_s }
    end

    def merge_existing_document(existing, generated)
      hydrate_pluggable_widgets!(generated, existing)
      merged = existing.merge(generated)
      case existing['$Type']
      when 'Constants$Constant'
        previous_type = existing['Type']
        generated_type = generated['Type']
        merged['Type'] = previous_type.merge(generated_type) if
          previous_type.is_a?(Hash) && generated_type.is_a?(Hash)
        merged
      when 'Microflows$Microflow', 'Microflows$Nanoflow', 'Microflows$Rule'
        existing = without_removed_parameters(existing, generated)
        preserve_keys(merged, existing, %w[
                        MicroflowParameterCollection UseListParameterByReference
                      ])
        if generated['__mxrb_preserve_native_body']
          preserve_keys(
            merged, existing, %w[ObjectCollection Flows ReturnVariableName MicroflowReturnType]
          )
          %w[
            MicroflowParameterCollection MicroflowReturnType
            UseListParameterByReference ReturnVariableName
          ].each do |key|
            merged.delete(key) unless existing.key?(key)
          end
          apply_declared_parameters(merged, generated)
          apply_declared_return_type(merged, generated)
        elsif generated['__mxrb_body_declared']
          preserve_keys(merged, existing, %w[MicroflowReturnType]) unless
            generated['__mxrb_return_type_declared']
          old_type = existing['MicroflowReturnType']
          new_type = merged['MicroflowReturnType']
          if old_type.is_a?(Hash) && new_type.is_a?(Hash) && old_type['$Type'] == new_type['$Type']
            preserve_keys(new_type, old_type, %w[$ID])
          end
          preserve_flow_auxiliary_objects(merged, existing)
          preserve_keys(merged, existing, %w[ReturnVariableName]) unless generated['__mxrb_return_variable_declared']
          merged.delete('UseListParameterByReference') unless existing.key?('UseListParameterByReference')
        else
          preserve_keys(merged, existing, %w[ObjectCollection Flows ReturnVariableName])
          preserve_keys(merged, existing, %w[MicroflowReturnType]) unless
            generated['__mxrb_return_type_declared']
          apply_declared_parameters(merged, generated)
        end
        preserve_flow_metadata(merged, existing, generated)
        preserve_allowed_roles(merged, existing, generated)
      when /^Pages\$/
        preserve_keys(merged, existing, %w[Widgets Parameters]) unless generated['__mxrb_deep_structure_declared']
        preserve_allowed_roles(merged, existing, generated)
      when 'Forms$Page'
        unless generated['__mxrb_deep_structure_declared']
          fields = %w[
            AllowedRoles Appearance Autofocus CanvasHeight CanvasWidth
            Excluded MarkAsUsed Parameters PopupCloseAction Variables
          ]
          fields -= Array(generated['__mxrb_presentation_fields'])
          preserve_keys(merged, existing, fields)
        end
        preserve_allowed_roles(merged, existing, generated)
      when 'Menus$MenuDocument'
        Forms::MprCodec.new.preserve_storage_identities!(generated, existing)
        merge_menu_storage(existing, generated)
      else
        merged
      end
    end

    # Ruby owns declared items and fields; native defaults and BSON collection
    # markers survive without restoring removed items or an old action/icon type.
    def merge_menu_storage(previous, current)
      if previous.is_a?(Hash) && current.is_a?(Hash)
        return current unless previous['$Type'] == current['$Type']

        return previous.merge(current) { |_key, old, value| merge_menu_storage(old, value) }
      end
      return current unless previous.is_a?(Array) && current.is_a?(Array)

      old_items = array_items(previous).select { _1.is_a?(Hash) }.to_h do |item|
        [IO::BsonCodec.extract_id(item['$ID']).to_s, item]
      end
      items = array_items(current).map do |item|
        old = item.is_a?(Hash) && old_items[IO::BsonCodec.extract_id(item['$ID']).to_s]
        old ? merge_menu_storage(old, item) : item
      end
      IO::BsonCodec.build_array(items, marker: navigation_array_marker(previous))
    end

    def strip_internal_keys(doc)
      doc.replace(strip_nested_internal_keys(doc))
    end

    def strip_nested_internal_keys(value)
      case value
      when Hash
        value.reject { |key, _| key.to_s.start_with?('__mxrb_') }
             .transform_values { strip_nested_internal_keys(_1) }
      when Array
        value.map { strip_nested_internal_keys(_1) }
      else value
      end
    end

    def hydrate_pluggable_widgets!(generated, existing)
      existing_widgets = custom_widgets(existing).to_h { [_1['Name'], _1] }
      widgets = custom_widgets(generated)
      widgets.each do |widget|
        validate_pluggable_widget_hydration!(widget, existing_widgets[widget['Name']])
      end
      # Keep validation separate so a later invalid widget cannot partially hydrate the batch.
      widgets.each do |widget| # rubocop:disable Style/CombinableLoops
        options = widget.delete('__mxrb_widget_options')
        next if options && complete_widget_definition?(widget)

        baseline = existing_widgets[widget['Name']]
        unless options && compatible_widget_baseline?(widget, baseline)
          validate_available_pluggable_slots!(widget, options)
          next
        end

        widget['Type'] = baseline['Type']
        widget['Object'] = baseline['Object']
        configure_data_grid2!(widget, options) if widget.dig('Type', 'WidgetId') == data_grid2_descriptor[:id]
        configure_combo_box!(widget, options) if widget.dig('Type', 'WidgetId') == combo_box_descriptor[:id]
        configure_pluggable_widget!(widget, options) if options[:__kind].to_sym == :pluggable_widget
      end
    end

    def validate_pluggable_widget_hydration!(widget, baseline)
      options = widget['__mxrb_widget_options']
      return unless options

      source = if complete_widget_definition?(widget)
                 widget
               elsif compatible_widget_baseline?(widget, baseline)
                 baseline
               end
      return validate_available_pluggable_slots!(widget, options) unless source
      return unless options[:__kind].to_s == 'pluggable_widget'

      validate_pluggable_widget_properties!(source, options)
    end

    def configure_pluggable_widget!(widget, options)
      properties = validate_pluggable_widget_properties!(widget, options)
      options.fetch(:properties, {}).each do |key, configured|
        property = properties.fetch(key.to_s)

        configure_custom_widget_value!(
          property, configured,
          context_entity: options[:__context_entity], module_name: options[:__module_name]
        )
      end
      initialize_widget_text_templates!(properties, options.fetch(:properties, {}))
      configure_pluggable_widget_slots!(
        widget, options.fetch(:__slots, []),
        context_entity: options[:__context_entity], module_name: options[:__module_name]
      )
    end

    def validate_pluggable_widget_properties!(widget, options)
      properties = custom_widget_properties(widget)
      unknown = options.fetch(:properties, {}).keys.reject { properties.key?(_1.to_s) }
      unless unknown.empty?
        raise ValidationError,
              "pluggable widget #{widget['Name'].inspect} has unknown properties: " \
              "#{unknown.map(&:inspect).join(', ')}"
      end
      properties
    end

    def configure_custom_widget_value!(property, configured, context_entity: nil, module_name: nil)
      value = property.fetch('Value')
      kind = property.dig('ValueType', 'Type').to_s
      return configure_flow_widget_value!(value, kind, configured) if %w[Microflow Nanoflow].include?(kind)
      return configure_translatable_widget_value!(value, configured) if kind == 'TranslatableString'
      return configure_entity_widget_value!(value, configured) if kind == 'Entity' && configured.is_a?(String)
      return value.merge!('XPathConstraint' => configured) if kind == 'EntityConstraint' && configured.is_a?(String)

      if configured.is_a?(String)
        field = { 'Expression' => 'Expression', 'Selection' => 'Selection', 'Image' => 'Image',
                  'Form' => 'Form' }[kind]
        return value.merge!(field => configured) if field
        return value.merge!('AttributeRef' => attribute_ref_doc(configured)) if kind == 'Attribute'

        configured = { text: configured } if kind == 'TextTemplate'
      end

      unless configured.is_a?(Hash)
        if configured.nil?
          clear_custom_widget_value!(property, value)
        else
          value['PrimitiveValue'] = configured.to_s
        end
        return value
      end
      return value.merge!(stringify_keys(configured)) unless semantic_widget_value?(configured)

      configured = configured.to_h { |key, item| [key.to_sym, item] }
      value['PrimitiveValue'] = configured[:primitive].to_s if configured.key?(:primitive)
      value['Expression'] = configured[:expression].to_s if configured.key?(:expression)
      value['Selection'] = configured[:selection].to_s if configured.key?(:selection)
      if configured.key?(:text)
        value['TextTemplate'] = client_template_doc(
          configured[:text], parameters: configured.fetch(:parameters, []), entity: context_entity,
                             translations: configured.fetch(:translations, {}), fallback: configured.fetch(:fallback, '')
        )
      end
      value['AttributeRef'] = attribute_ref_doc(configured[:attribute]) if configured.key?(:attribute)
      value['EntityRef'] = indirect_entity_ref_doc(configured[:association]) if configured.key?(:association)
      if configured.key?(:action)
        event = configured.fetch(:action).dup
        if module_name && %w[page microflow nanoflow].include?(event[:kind].to_s) && !event.fetch(:handler).include?('.')
          event[:handler] = "#{module_name}.#{event.fetch(:handler)}"
        end
        value['Action'] = client_action_doc(event)
      end
      configure_widget_data_source!(value, configured[:data_source]) if configured.key?(:data_source)
      if configured.key?(:widgets)
        configure_widget_children!(
          value, configured[:widgets], context_entity:, module_name:
        )
      end
      if configured.key?(:objects)
        configure_widget_objects!(
          property, value, configured[:objects], context_entity:, module_name:
        )
      end
      value
    end

    # Microflow and nanoflow properties store the qualified name ('' when cleared).
    def configure_flow_widget_value!(value, kind, configured)
      value[kind] = configured.to_s
      value
    end

    # An entity property holds an entity or a path over associations
    # ("Module.Association/Module.Entity[/...]"); an unchanged path keeps its document.
    def configure_entity_widget_value!(value, path)
      existing = value['EntityRef']
      current = if existing.is_a?(Hash) && existing['$Type'] == 'DomainModels$IndirectEntityRef'
                  array_items(existing['Steps']).flat_map { [_1['Association'], _1['DestinationEntity']] }.join('/')
                else
                  existing&.fetch('Entity', nil)
                end
      return value if current == path

      steps = path.split('/')
      value['EntityRef'] =
        if steps.one?
          { '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$DirectEntityRef', 'Entity' => path }
        else
          {
            '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$IndirectEntityRef',
            'Steps' => IO::BsonCodec.build_array(steps.each_slice(2).map do |association, destination|
              { '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$EntityRefStep',
                'Association' => association, 'DestinationEntity' => destination.to_s }
            end, marker: 2)
          }
        end
      value
    end

    # Translatable strings keep the existing text and translation ids per language.
    def configure_translatable_widget_value!(value, configured)
      translations = configured.is_a?(Hash) ? configured : { 'en_US' => configured.to_s }
      translations = {} if configured.nil?
      existing = value['TranslatableValue'].is_a?(Hash) ? value['TranslatableValue'] : nil
      return value if existing.nil? && translations.empty?

      items = array_items(existing&.fetch('Items', nil)).to_h { [_1['LanguageCode'].to_s, _1] }
      value['TranslatableValue'] = {
        '$ID' => existing&.fetch('$ID', nil) || SecureRandom.uuid, '$Type' => 'Texts$Text',
        'Items' => IO::BsonCodec.build_array(translations.map do |language, text|
          (items[language.to_s] || { '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Translation' })
            .merge('LanguageCode' => language.to_s, 'Text' => text.to_s)
        end)
      }
      value
    end

    def clear_custom_widget_value!(property, value)
      value_type = property.fetch('ValueType')
      return value unless value_type.is_a?(Hash) && !value_type['Type'].to_s.empty?

      default = value_type['DefaultValue'].to_s
      case value_type['Type']
      when 'String', 'Boolean', 'Integer', 'Decimal', 'Number', 'Enumeration'
        value['PrimitiveValue'] = default
      when 'Expression' then value['Expression'] = default
      when 'TextTemplate'
        value['TextTemplate'] = (client_template_doc(default) if value_type['Required'] || !default.empty?)
      when 'Attribute' then value['AttributeRef'] = nil
      when 'Association' then value['EntityRef'] = nil
      when 'DataSource' then value['DataSource'] = nil
      when 'Action' then value['Action'] = no_action_doc(disabled: true)
      when 'Widgets' then value['Widgets'] = IO::BsonCodec.build_array([], marker: 2)
      when 'Object' then value['Objects'] = IO::BsonCodec.build_array([], marker: 2)
      when 'Selection' then value['Selection'] = 'None'
      else
        raise ValidationError,
              "cannot clear pluggable widget value type #{value_type['Type'].inspect}"
      end
      value
    end

    def semantic_widget_value?(value)
      value.is_a?(Hash) && (value.keys.map(&:to_sym) & %i[
        primitive expression selection text attribute association action data_source widgets objects
      ]).any?
    end

    def configure_widget_data_source!(value, configured)
      options = configured.is_a?(Hash) ? configured : { entity: configured }
      options = options.to_h { |key, item| [key.to_sym, item] }
      value['DataSource'] = custom_xpath_source_doc(
        options.fetch(:entity), xpath: options.fetch(:xpath, ''), sort: options.fetch(:sort, [])
      )
    end

    def configure_widget_children!(value, widgets, context_entity: nil, module_name: nil)
      children = (widgets.is_a?(Array) ? widgets : [widgets]).compact.map do |child|
        widget_doc(child, context_entity:, module_name:)
      end
      value['Widgets'] = IO::BsonCodec.build_array(children, marker: 2)
    end

    def configure_widget_objects!(property, value, configurations, context_entity: nil,
                                  module_name: nil)
      object_type = property.dig('ValueType', 'ObjectType')
      baseline_objects = array_items(value['Objects'])
      configurations = Array(configurations)
      if configurations.length < baseline_objects.length
        raise ValidationError,
              'cannot reconcile pluggable widget objects: configuration count ' \
              "#{configurations.length} is smaller than baseline count #{baseline_objects.length}"
      end

      objects = configurations.map.with_index do |configuration, index|
        object, nested = if index < baseline_objects.length
                           reusable_widget_object!(
                             object_type, baseline_objects[index], configuration, index
                           )
                         else
                           new_object = custom_widget_object_doc(object_type)
                           [new_object, widget_object_properties(object_type, new_object)]
                         end
        configuration.each do |key, configured|
          configure_custom_widget_value!(
            nested.fetch(key.to_s), configured, context_entity:, module_name:
          )
        end
        initialize_widget_text_templates!(nested, configuration)
        object
      end
      value['Objects'] = IO::BsonCodec.build_array(objects, marker: 2)
    end

    def initialize_widget_text_templates!(properties, configuration)
      configuration = configuration.transform_keys(&:to_s)
      properties.each do |key, property|
        type = property.fetch('ValueType')
        next unless type['Type'] == 'TextTemplate' && property['Value']['TextTemplate'].nil?
        next if configuration.key?(key) && configuration[key].nil?

        source = type['DataSourceProperty'].to_s
        next unless source.empty? || properties.dig(source, 'Value', 'DataSource')
        next if source.empty? && !default_widget_caption?(type)

        translations = array_items(type['Translations']).map { [_1['LanguageCode'], _1['Text']] }
        property['Value']['TextTemplate'] = empty_client_template_doc.merge(
          'Template' => localized_text_doc(translations)
        )
      end
    end

    def default_widget_caption?(type)
      type['Required'] || !type['DefaultValue'].to_s.empty? || !array_items(type['Translations']).empty?
    end

    def reusable_widget_object!(object_type, object, configuration, index)
      path = [:objects, index]
      validate_pluggable_widget_object!(object_type, object, path)
      nested = widget_object_properties(object_type, object)
      configuration.each_key do |key|
        property = nested[key.to_s]
        unless property && property['$Type'] == 'CustomWidgets$WidgetProperty'
          raise ValidationError,
                "pluggable widget object #{pluggable_slot_path(path)} has an invalid " \
                "WidgetProperty #{key.inspect}"
        end
        validate_pluggable_widget_value!(property, path + [key])
      end
      [object, nested]
    end

    def configure_pluggable_widget_slots!(widget, slots, context_entity: nil, module_name: nil)
      declared_paths = {}
      Array(slots).each do |slot|
        path = Array(slot[:path] || slot['path'])
        signature = path.map(&:to_s)
        if declared_paths.key?(signature)
          raise ValidationError,
                "duplicate pluggable widget slot #{pluggable_slot_path(path)}"
        end
        declared_paths[signature] = true
        property = pluggable_slot_property!(
          widget.dig('Type', 'ObjectType'), widget['Object'], path, path
        )
        type = property.dig('ValueType', 'Type').to_s.downcase
        unless type == 'widgets'
          raise ValidationError,
                "pluggable widget slot #{pluggable_slot_path(path)} is not a widgets property"
        end

        configure_widget_children!(
          property.fetch('Value'), slot[:widgets] || slot['widgets'],
          context_entity:, module_name:
        )
      end
    end

    def pluggable_slot_property!(object_type, object, remaining, full_path)
      raise ValidationError, 'pluggable widget slot path cannot be empty' if remaining.empty?

      validate_pluggable_widget_object!(object_type, object, full_path)

      property_name, *tail = remaining
      property = widget_object_properties(object_type, object)[property_name.to_s]
      unless property
        raise ValidationError,
              "pluggable widget slot #{pluggable_slot_path(full_path)} has no property " \
              "#{property_name.inspect}"
      end
      validate_pluggable_widget_value!(property, full_path)
      return property if tail.empty?

      collection, index, *nested = tail
      unless collection.to_s == 'objects' && !index.nil? && !nested.empty?
        raise ValidationError,
              "pluggable widget slot #{pluggable_slot_path(full_path)} must descend through " \
              ':objects, an index, and a nested property'
      end

      nested_type = property.dig('ValueType', 'ObjectType')
      unless property.dig('ValueType', 'Type').to_s.casecmp('Object').zero? &&
             nested_type.is_a?(Hash)
        raise ValidationError,
              "pluggable widget slot #{pluggable_slot_path(full_path)} property " \
              "#{property_name.inspect} has no ObjectType"
      end
      objects = array_items(property.dig('Value', 'Objects'))
      object_index = Integer(index)
      raise IndexError if object_index.negative?

      nested_object = objects.fetch(object_index)
      unless nested_object.is_a?(Hash) && nested_object['$Type'] == 'CustomWidgets$WidgetObject'
        raise ValidationError,
              "pluggable widget slot #{pluggable_slot_path(full_path)} does not resolve to " \
              'a WidgetObject'
      end

      pluggable_slot_property!(nested_type, nested_object, nested, full_path)
    rescue ArgumentError, TypeError, IndexError
      raise ValidationError,
            "pluggable widget slot #{pluggable_slot_path(full_path)} has no object at " \
            "index #{index.inspect}"
    end

    def validate_pluggable_widget_object!(object_type, object, path)
      type_id = IO::BsonCodec.extract_id(object_type&.fetch('$ID', nil))
      pointer = IO::BsonCodec.extract_id(object&.fetch('TypePointer', nil))
      valid = object_type.is_a?(Hash) && object.is_a?(Hash) &&
              object['$Type'] == 'CustomWidgets$WidgetObject' && type_id && pointer == type_id
      return if valid

      raise ValidationError,
            "pluggable widget slot #{pluggable_slot_path(path)} has an invalid " \
            'ObjectType/WidgetObject pointer'
    end

    def validate_pluggable_widget_value!(property, path)
      value_type = property['ValueType']
      value = property['Value']
      type_id = IO::BsonCodec.extract_id(value_type&.fetch('$ID', nil))
      pointer = IO::BsonCodec.extract_id(value&.fetch('TypePointer', nil))
      return if value_type.is_a?(Hash) && value.is_a?(Hash) && type_id && pointer == type_id

      raise ValidationError,
            "pluggable widget slot #{pluggable_slot_path(path)} has an invalid " \
            'WidgetValue/ValueType pointer'
    end

    def pluggable_slot_path(path)
      Array(path).map(&:inspect).join(' -> ')
    end

    def validate_available_pluggable_slots!(widget, options)
      return if options.nil?

      if options[:__kind].to_s == 'pluggable_widget' && !options.fetch(:properties, {}).empty?
        raise ValidationError,
              "pluggable widget #{widget['Name'].inspect} has declared properties, but its " \
              'ObjectType/WidgetObject definition is unavailable'
      end
      return if Array(options[:__slots]).empty?

      raise ValidationError,
            "pluggable widget #{widget['Name'].inspect} has declared slots, but its " \
            'ObjectType/WidgetObject definition is unavailable'
    end

    def stringify_keys(value)
      case value
      when Hash then value.to_h { |key, item| [key.to_s, stringify_keys(item)] }
      when Array then value.map { stringify_keys(_1) }
      else value
      end
    end

    def custom_widgets(value, found = [])
      case value
      when Hash
        found << value if value['$Type'] == 'CustomWidgets$CustomWidget'
        value.each_value { custom_widgets(_1, found) }
      when Array
        value.each { custom_widgets(_1, found) }
      end
      found
    end

    def compatible_widget_baseline?(generated, baseline)
      return false unless baseline.is_a?(Hash)
      return false unless generated.dig('Type', 'WidgetId') == baseline.dig('Type', 'WidgetId')

      array_items(baseline.dig('Type', 'ObjectType', 'PropertyTypes')).any?
    end

    def complete_widget_definition?(widget)
      array_items(widget.dig('Type', 'ObjectType', 'PropertyTypes')).any?
    end

    def configure_data_grid2!(widget, options)
      properties = custom_widget_properties(widget)
      %w[loadMoreButtonCaption singleSelectionColumnLabel clearSelectionButtonLabel].each do |key|
        properties.dig(key, 'Value')['TextTemplate'] = nil if properties[key]
      end
      if properties['filterSectionTitle']
        properties.dig('filterSectionTitle', 'Value')['TextTemplate'] = empty_client_template_doc
      end
      if options[:source] && properties['datasource']
        properties['datasource']['Value']['DataSource'] = list_source_doc(options[:source])
      elsif options[:entity] && properties['datasource']
        properties['datasource']['Value']['DataSource'] = custom_xpath_source_doc(options[:entity])
      end
      if options[:selection] && properties['itemSelection']
        selection = {
          none: 'None', single: 'Single', multi: 'Multi', multiple: 'Multi'
        }.fetch(options[:selection].to_s.downcase.to_sym) do
          raise ValidationError, 'data grid selection must be none, single, or multi'
        end
        properties.dig('itemSelection', 'Value')['Selection'] = selection
      end
      if properties['filtersPlaceholder'] && options[:filters]
        configured_filters = options[:filters].is_a?(Array) ? options[:filters] : [options[:filters]]
        filters = configured_filters.map { widget_doc(_1) }
        properties.dig('filtersPlaceholder', 'Value')['Widgets'] =
          IO::BsonCodec.build_array(filters, marker: 2)
      end
      configure_data_grid2_filter_list!(properties, options)
      return unless properties['columns'] && options[:columns]

      column_type = properties['columns'].dig('ValueType', 'ObjectType')
      columns = Array(options[:columns]).map do |column|
        data_grid2_column_doc(column_type, column, entity: options[:entity])
      end
      properties['columns']['Value']['Objects'] = IO::BsonCodec.build_array(columns, marker: 2)
    end

    def configure_combo_box!(widget, options)
      properties = custom_widget_properties(widget)
      set_widget_primitive(properties, 'source', 'context')
      widget['LabelTemplate'] = client_template_doc(options[:caption])
      if options[:__kind].to_sym == :drop_down
        set_widget_primitive(properties, 'optionsSourceType', 'enumeration')
        if properties['attributeEnumeration']
          properties.dig('attributeEnumeration', 'Value')['AttributeRef'] =
            attribute_ref_doc(options[:attribute])
        end
      else
        set_widget_primitive(properties, 'optionsSourceType', 'association')
        if properties['attributeAssociation'] && options[:attribute]
          properties.dig('attributeAssociation', 'Value')['EntityRef'] =
            indirect_entity_ref_doc(options[:attribute])
        end
        if properties['optionsSourceAssociationDataSource'] && options[:attribute]
          properties.dig('optionsSourceAssociationDataSource', 'Value')['DataSource'] =
            custom_xpath_source_doc(association_destination(options[:attribute]))
        end
        if properties['optionsSourceAssociationCaptionAttribute'] && options[:display_attribute]
          properties.dig('optionsSourceAssociationCaptionAttribute', 'Value')['AttributeRef'] =
            attribute_ref_doc(options[:display_attribute])
        end
      end
    end

    def set_widget_primitive(properties, key, value)
      properties.dig(key, 'Value')['PrimitiveValue'] = value if properties[key]
    end

    def indirect_entity_ref_doc(association)
      destination = association_destination(association)
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$IndirectEntityRef',
        'Steps' => IO::BsonCodec.build_array([{
                                               '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$EntityRefStep',
                                               'Association' => association.to_s, 'DestinationEntity' => destination
                                             }], marker: 2)
      }
    end

    def association_destination(name)
      @definition.fetch(:modules, []).each do |mod|
        mod.fetch(:entities, []).each do |entity|
          association = entity.fetch(:associations, []).find do |candidate|
            candidate[:name].to_s == name.to_s ||
              "#{mod[:name]}.#{candidate[:name]}" == name.to_s
          end
          return association[:target].to_s if association
        end
      end
      ''
    end

    def custom_widget_properties(widget)
      widget_object_properties(widget.dig('Type', 'ObjectType'), widget['Object'])
    end

    def widget_object_properties(object_type, object)
      types = array_items(object_type&.fetch('PropertyTypes', nil)).to_h do |type|
        [IO::BsonCodec.extract_id(type['$ID']), type]
      end
      array_items(object&.fetch('Properties', nil)).to_h do |property|
        type = types[IO::BsonCodec.extract_id(property['TypePointer'])]
        [type && type['PropertyKey'], property.merge('ValueType' => type && type['ValueType'])]
      end.compact
    end

    def custom_xpath_source_doc(entity, xpath: '', sort: [])
      sort_items = Array(sort).map do |item|
        item = item.to_h { |key, entry| [key.to_sym, entry] } if item.is_a?(Hash)
        attribute, direction = item.is_a?(Array) ? item : item.values_at(:attribute, :direction)
        {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$GridSortItem',
          'AttributeRef' => attribute_ref_doc(attribute), 'SortOrder' => direction.to_s
        }
      end
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'CustomWidgets$CustomWidgetXPathSource',
        'EntityRef' => {
          '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$DirectEntityRef',
          'Entity' => entity.to_s
        },
        'ForceFullObjects' => false,
        'SortBar' => {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$GridSortBar',
          'SortItems' => IO::BsonCodec.build_array(sort_items, marker: 2)
        },
        'SourceVariable' => nil, 'XPathConstraint' => xpath.to_s
      }
    end

    # Attributes searched by the filter widgets in the filters placeholder.
    def configure_data_grid2_filter_list!(properties, options)
      return unless properties['filterList'] && options[:filter_attributes]

      object_type = properties['filterList'].dig('ValueType', 'ObjectType')
      objects = Array(options[:filter_attributes]).map do |attribute|
        attribute = "#{options[:entity]}.#{attribute}" if options[:entity] && !attribute.to_s.include?('.')
        custom_widget_object_doc(object_type, 'filter' => { 'AttributeRef' => attribute_ref_doc(attribute.to_s) })
      end
      properties['filterList']['Value']['Objects'] = IO::BsonCodec.build_array(objects, marker: 2)
    end

    def data_grid2_column_doc(object_type, column, entity: nil)
      attribute = column[:attribute]
      attribute = "#{entity}.#{attribute}" if entity && attribute && !attribute.include?('.')
      filters = column[:filter].is_a?(Array) ? column[:filter] : [column[:filter]].compact
      overrides = {
        'showContentAs' => { 'PrimitiveValue' => 'attribute' },
        'attribute' => { 'AttributeRef' => attribute_ref_doc(attribute) },
        'header' => { 'TextTemplate' => client_template_doc(column[:caption] || column[:name]) },
        'tooltip' => { 'TextTemplate' => empty_client_template_doc },
        'filter' => {
          'Widgets' => IO::BsonCodec.build_array(
            filters.map { widget_doc(_1) }, marker: 2
          )
        }
      }
      custom_widget_object_doc(object_type, overrides)
    end

    def custom_widget_object_doc(object_type, overrides = {})
      properties = array_items(object_type['PropertyTypes']).map do |property_type|
        value = custom_widget_value_doc(property_type.fetch('ValueType'))
        value.merge!(overrides.fetch(property_type['PropertyKey'], {}))
        {
          '$ID' => SecureRandom.uuid, '$Type' => 'CustomWidgets$WidgetProperty',
          'TypePointer' => property_type.fetch('$ID'), 'Value' => value
        }
      end
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'CustomWidgets$WidgetObject',
        'Properties' => IO::BsonCodec.build_array(properties, marker: 2),
        'TypePointer' => object_type.fetch('$ID')
      }
    end

    def custom_widget_value_doc(value_type)
      doc = {
        '$ID' => SecureRandom.uuid, '$Type' => 'CustomWidgets$WidgetValue',
        'Action' => no_action_doc(disabled: true), 'AttributeRef' => nil, 'DataSource' => nil,
        'EntityRef' => nil, 'Expression' => '', 'Form' => '', 'Icon' => nil,
        'Image' => '', 'Microflow' => '', 'Nanoflow' => '',
        'Objects' => IO::BsonCodec.build_array([], marker: 2),
        'PrimitiveValue' => '', 'Selection' => 'None',
        'SourceVariable' => nil, 'TextTemplate' => nil, 'TranslatableValue' => nil,
        'TypePointer' => value_type.fetch('$ID'),
        'Widgets' => IO::BsonCodec.build_array([], marker: 2), 'XPathConstraint' => ''
      }
      default = value_type['DefaultValue'].to_s
      case value_type['Type']
      when 'Expression' then doc['Expression'] = default
      when 'TextTemplate'
        doc['TextTemplate'] = client_template_doc(default) if
          value_type['DataSourceProperty'].to_s.empty? && default_widget_caption?(value_type)
      else doc['PrimitiveValue'] = default
      end
      doc
    end

    def preserve_flow_metadata(merged, existing, generated)
      {
        'AllowConcurrentExecution' => '__mxrb_allow_concurrent_execution_declared',
        'ApplyEntityAccess' => '__mxrb_apply_entity_access_declared',
        'MarkAsUsed' => '__mxrb_mark_as_used_declared',
        'Excluded' => '__mxrb_excluded_declared'
      }.each do |field, declaration|
        next if generated[declaration]

        if existing.key?(field)
          merged[field] = existing[field]
        else
          merged.delete(field)
        end
      end
      merged
    end

    def preserve_allowed_roles(merged, existing, generated)
      return merged if generated['__mxrb_allowed_roles_declared']

      merged['AllowedModuleRoles'] = existing['AllowedModuleRoles'] if existing.key?('AllowedModuleRoles')
      merged
    end

    def preserve_keys(target, source, keys)
      keys.each do |key|
        target[key] = source[key] if source.key?(key)
      end
      target
    end

    def preserve_flow_auxiliary_objects(target, source)
      original_collection = source['ObjectCollection'] || {}
      generated_collection = target['ObjectCollection'] || {}
      original_objects = array_items(original_collection['Objects'])
      generated_objects = array_items(generated_collection['Objects'])
      original_flows = array_items(
        source['Flows'] || original_collection['Flows']
      )
      generated_flows = array_items(
        target['Flows'] || generated_collection['Flows']
      )
      duplicate_parameter_type_ids = duplicate_flow_parameter_type_ids(original_objects)
      annotations_declared = target['__mxrb_annotations_declared'] == true
      annotation_flows_declared = target['__mxrb_annotation_flows_declared'] == true
      id_mapping = {}

      if annotations_declared
        original_annotations = all_flow_objects(original_objects).select do |object|
          object['$Type'] == 'Microflows$Annotation'
        end
        generated_annotations = all_flow_objects(generated_objects).select do |object|
          object['$Type'] == 'Microflows$Annotation'
        end
        remaining_annotations = original_annotations.dup
        generated_annotations.each do |generated|
          generated_id = IO::BsonCodec.extract_id(generated['$ID'])
          original = remaining_annotations.find do |candidate|
            IO::BsonCodec.extract_id(candidate['$ID']) == generated_id
          end || remaining_annotations.first
          next unless original

          remaining_annotations.delete(original)
          id_mapping[generated['$ID']] = original['$ID']
          generated.replace(original.merge(generated).merge('$ID' => original['$ID']))
        end
      end

      original_objects.each_with_index do |object, index|
        next if object['$Type'] == 'Microflows$Annotation' && annotations_declared
        next unless %w[Microflows$Annotation Microflows$MicroflowParameter].include?(object['$Type'])

        generated_parameter = generated_objects.find do |generated|
          object['$Type'] == 'Microflows$MicroflowParameter' &&
            generated['$Type'] == object['$Type'] && generated['Name'] == object['Name']
        end
        if generated_parameter
          preserve_flow_parameter_metadata(
            generated_parameter, object,
            undeclared: undeclared_flow_parameter_fields(target, object['Name']),
            duplicate_type_ids: duplicate_parameter_type_ids
          )
          next
        end

        generated_objects.insert([index, generated_objects.size].min, object)
      end

      pairs = FlowAlignment.new(generated_objects, original_objects, generated_flows, original_flows).pairs
      pairs.each do |pair|
        id_mapping[pair.generated['$ID']] = pair.original['$ID']
        preserve_flow_object_metadata(
          pair.generated, pair.original,
          options_declared: target['__mxrb_activity_options_declared'] == true, moved: pair.moved
        )
      end

      drop_idle_merges!(generated_objects, generated_flows, pairs.map(&:generated))
      generated_flows.each do |flow|
        flow['OriginPointer'] = id_mapping.fetch(flow['OriginPointer'], flow['OriginPointer'])
        flow['DestinationPointer'] = id_mapping.fetch(
          flow['DestinationPointer'], flow['DestinationPointer']
        )
      end
      original_edges = original_flows.to_h { [flow_edge_signature(_1), _1] }
      generated_flows.map! do |flow|
        original_edges.fetch(flow_edge_signature(flow), flow)
      end
      settled = Set.new.compare_by_identity.merge(pairs.reject(&:moved).map(&:generated))
      fresh = all_flow_objects(generated_objects).reject { settled.include?(_1) || flow_auxiliary_object?(_1) }
      new_flows = generated_flows.reject { original_edges.key?(flow_edge_signature(_1)) }
      FlowPlacement.new(generated_objects, generated_flows, fresh, new_flows).apply!
      unless annotation_flows_declared
        annotation_flows = original_flows.select do |flow|
          flow['$Type'] == 'Microflows$AnnotationFlow'
        end
        if annotations_declared
          object_ids = all_flow_objects(generated_objects).to_h { [_1['$ID'], true] }
          annotation_flows.select! do |flow|
            object_ids.key?(flow['OriginPointer']) && object_ids.key?(flow['DestinationPointer'])
          end
        end
        generated_flows.concat(annotation_flows)
      end
      validate_flow_endpoints!(generated_objects, generated_flows)

      generated_objects = preserve_flow_storage_order(generated_objects, original_objects)
      generated_flows = preserve_flow_storage_order(generated_flows, original_flows)
      preserve_keys(generated_collection, original_collection, %w[$ID])
      generated_collection['Objects'] = IO::BsonCodec.build_array(generated_objects)
      target['ObjectCollection'] = generated_collection
      target['Flows'] = IO::BsonCodec.build_array(generated_flows)
      target
    end

    # A new merge that a single path reaches joins nothing: the path goes straight on.
    def drop_idle_merges!(objects, flows, kept)
      objects.select { _1.key?('ObjectCollection') }.each do |loop_step|
        steps = array_items(loop_step['ObjectCollection']['Objects'])
        drop_idle_merges!(steps, flows, kept)
        loop_step['ObjectCollection']['Objects'] = IO::BsonCodec.build_array(steps)
      end
      merges = objects.select { _1['$Type'] == 'Microflows$ExclusiveMerge' }
      merges.reject { |merge| kept.any? { _1.equal?(merge) } }.each do |merge|
        arriving, leaving = %w[DestinationPointer OriginPointer].map do |pointer|
          flows.select { _1[pointer] == merge['$ID'] }
        end
        next unless arriving.one? && leaving.one?

        arriving.first['DestinationPointer'] = leaving.first['DestinationPointer']
        flows.delete(leaving.first)
        objects.delete(merge)
      end
    end

    def preserve_flow_storage_order(current, previous)
      indexed = current.to_h { [_1['$ID'], _1] }
      return current unless current.size == previous.size && previous.all? { indexed.key?(_1['$ID']) }

      previous.map { indexed.fetch(_1['$ID']) }
    end

    def duplicate_flow_parameter_type_ids(objects)
      ids = objects.filter_map do |object|
        next unless object['$Type'] == 'Microflows$MicroflowParameter'

        IO::BsonCodec.extract_id(object.dig('VariableType', '$ID'))
      end
      ids.tally.select { |_id, count| count > 1 }.keys
    end

    def without_removed_parameters(flow, generated)
      names = Array(generated['__mxrb_parameters_removed'])
      removed = flow_parameters_by_name(flow).slice(*names).values.map { _1['$ID'] }
      return flow if removed.empty?

      flow = deep_copy(flow)
      collection = flow.fetch('ObjectCollection')
      collection['Objects'] = IO::BsonCodec.build_array(
        array_items(collection['Objects']).reject { removed.include?(_1['$ID']) }
      )
      [flow, collection].select { _1.key?('Flows') }.each do |holder|
        holder['Flows'] = IO::BsonCodec.build_array(
          array_items(holder['Flows']).reject { removed.intersect?(_1.values_at('OriginPointer', 'DestinationPointer')) }
        )
      end
      flow
    end

    # A flow whose activities did not change keeps its original body; what its
    # Ruby declares about the parameters still applies to it.
    def apply_declared_parameters(merged, generated)
      declared = flow_parameters_by_name(generated)
      return if declared.empty?

      collection = merged['ObjectCollection'] = deep_copy(merged['ObjectCollection'])
      existing = flow_parameters_by_name(merged)
      existing.slice(*declared.keys).each do |name, parameter|
        fields = FLOW_PARAMETER_FIELDS.values - undeclared_flow_parameter_fields(generated, name)
        parameter.merge!(declared.fetch(name).slice(*fields))
        type = declared.dig(name, 'VariableType')
        parameter['VariableType'] = type.merge(parameter['VariableType'].slice('$ID')) if
          flow_type_changed?(type, parameter['VariableType'])
      end
      added = declared.except(*existing.keys).values
      return if added.empty?

      collection['Objects'] = IO::BsonCodec.build_array(array_items(collection['Objects']) + added)
    end

    def apply_declared_return_type(merged, generated)
      return unless generated['__mxrb_return_type_declared']

      type = generated['MicroflowReturnType']
      stored = merged['MicroflowReturnType']
      merged['MicroflowReturnType'] = type.merge(stored.slice('$ID')) if flow_type_changed?(type, stored)
    end

    # A stored type that Ruby has no word for reads back as another one. Only a
    # type that differs from that reading was edited.
    def flow_type_changed?(generated, existing)
      return false unless existing.is_a?(Hash)

      kind = existing.fetch('$Type').delete_prefix('DataTypes$').delete_suffix('Type')
      fields = %w[$Type Entity Enumeration]
      return generated.slice(*fields) != existing.slice(*fields) if %w[Object List Enumeration].include?(kind)

      reading = microflow_data_type_doc(kind.gsub(/(?<=[a-z])(?=[A-Z])/, '_').downcase, '')
      generated['$Type'] != reading['$Type'] || !generated['Entity'].to_s.end_with?(reading['Entity'].to_s)
    end

    def undeclared_flow_parameter_fields(flow, name)
      flow.fetch('__mxrb_parameters_undeclared', {}).fetch(name, FLOW_PARAMETER_FIELDS.values)
    end

    def flow_parameters_by_name(flow)
      array_items((flow['ObjectCollection'] || {})['Objects'])
        .select { _1['$Type'] == 'Microflows$MicroflowParameter' }.to_h { [_1['Name'], _1] }
    end

    def preserve_flow_parameter_metadata(generated, existing, undeclared: [], duplicate_type_ids: [])
      preserve_keys(generated, existing, %w[$ID RelativeMiddlePoint Size HasVariableNameBeenChanged] + undeclared)
      generated_type = generated['VariableType']
      existing_type = existing['VariableType']
      return unless generated_type.is_a?(Hash) && existing_type.is_a?(Hash)
      return unless existing_type.key?('$ID')

      existing_id = IO::BsonCodec.extract_id(existing_type['$ID'])
      return if duplicate_type_ids.include?(existing_id)

      generated_type['$ID'] = existing_type['$ID']
    end

    # What Ruby declares about an activity applies. What it leaves out is kept,
    # unless the export would have written it (`activity_options` in its metadata).
    def activity_error_handling(declared, original, options_declared:)
      return declared if HANDLED_ERROR_TYPES.include?(declared)

      options_declared && HANDLED_ERROR_TYPES.include?(original) ? declared : original
    end

    def preserve_flow_object_metadata(generated, original, options_declared: false, moved: false)
      original_id = original['$ID']
      presentation_keys = %w[
        RelativeMiddlePoint Size Caption AutoGenerateCaption BackgroundColor
        Documentation ErrorHandlingType
      ]
      presentation_keys.delete('RelativeMiddlePoint') if moved
      presentation_keys << 'Disabled' unless generated['Disabled'] == true || options_declared
      if generated['Action'].is_a?(Hash) && original['Action'].is_a?(Hash) &&
         generated['Action']['$Type'] == original['Action']['$Type']
        error_handling = activity_error_handling(
          *[generated, original].map { _1['Action']['ErrorHandlingType'] }, options_declared:
        )
        generated['Action'] = deep_merge_flow_metadata(original['Action'], generated['Action'])
        generated['Action']['ErrorHandlingType'] = error_handling
        generated['Action'].delete('ErrorHandlingType') if error_handling.nil?
      end
      presentation_keys.each do |key|
        if original.key?(key)
          generated[key] = original[key]
        else
          generated.delete(key)
        end
      end
      generated['Disabled'] = false if original.key?('Disabled') && !generated.key?('Disabled')
      generated['$ID'] = original_id
    end

    def deep_merge_flow_metadata(original, generated)
      original.merge(generated) do |key, old_value, new_value|
        next old_value if key == '$ID' && original['$Type'] == generated['$Type']

        if old_value.is_a?(Hash) && new_value.is_a?(Hash)
          deep_merge_flow_metadata(old_value, new_value)
        elsif old_value.is_a?(Array) && new_value.is_a?(Array) &&
              old_value.size == new_value.size
          old_value.zip(new_value).map do |old_item, new_item|
            if old_item.is_a?(Hash) && new_item.is_a?(Hash)
              deep_merge_flow_metadata(old_item, new_item)
            else
              new_item
            end
          end
        elsif new_value.nil?
          old_value
        else
          new_value
        end
      end
    end

    def all_flow_objects(objects)
      objects.flat_map do |object|
        nested = array_items(object.dig('ObjectCollection', 'Objects'))
        [object] + all_flow_objects(nested)
      end
    end

    def validate_flow_endpoints!(objects, flows)
      object_ids = all_flow_objects(objects).map { _1['$ID'] }
      dangling = flows.find do |flow|
        !object_ids.include?(flow['OriginPointer']) ||
          !object_ids.include?(flow['DestinationPointer'])
      end
      return unless dangling

      flow_id = IO::BsonCodec.extract_id(dangling['$ID'])
      raise ValidationError, "generated flow #{flow_id} references a missing object"
    end

    def flow_auxiliary_object?(object)
      %w[Microflows$Annotation Microflows$MicroflowParameter].include?(object['$Type'])
    end

    def flow_edge_signature(flow)
      case_value = array_items(flow['CaseValues']).first || flow['NewCaseValue']
      case_value = nil if case_value && case_value['$Type'] == 'Microflows$NoCase'
      [
        flow['$Type'],
        flow['OriginPointer'], flow['DestinationPointer'],
        flow['IsErrorHandler'] == true,
        case_value&.dig('$Type'), case_value&.dig('Value')
      ]
    end

    def stable_id(*parts)
      hex = Digest::SHA1.hexdigest(parts.join(':'))
      "#{hex[0, 8]}-#{hex[8, 4]}-#{hex[12, 4]}-#{hex[16, 4]}-#{hex[20, 12]}"
    end

    def find_named(mpr, containment, parent_id, name)
      mpr.units_by_containment(containment).find do |raw|
        raw['ContainerID'] == parent_id && mpr.parse_contents(raw)['Name'] == name
      end
    end

    def documents_by_name(mpr, module_id)
      collect_documents(mpr, module_id).group_by do |raw|
        mpr.parse_contents(raw)['Name']
      end
    end

    def collect_documents(mpr, parent_id)
      mpr.children_of(parent_id).flat_map do |raw|
        case raw['ContainmentName']
        when 'Documents'
          [raw]
        when 'Folders'
          collect_documents(mpr, raw.fetch('UnitID'))
        else
          []
        end
      end
    end

    def module_doc(name, index, previous: nil)
      current = previous || {}
      current.merge(
        '$ID' => current['$ID'] || SecureRandom.uuid,
        '$Type' => current['$Type'] || 'Projects$ModuleImpl',
        'AppStoreGuid' => current.fetch('AppStoreGuid', ''),
        'AppStoreVersion' => current.fetch('AppStoreVersion', ''),
        'AppStoreVersionGuid' => current.fetch('AppStoreVersionGuid', ''),
        'FromAppStore' => current.fetch('FromAppStore', false),
        'Name' => name,
        'NewSortIndex' => current.fetch('NewSortIndex', index.to_f)
      ).tap { _1.delete('SortIndex') }
    end

    def entity_doc(entity, module_name, previous, index, access_associations: [], module_associations: [])
      id = previous&.dig('$ID') || SecureRandom.uuid
      attrs_key = native_key(previous, 'attributes', 'Attributes')
      rules_key = native_key(previous, 'accessRules', 'AccessRules')
      events_key = native_key(previous, 'eventHandlers', 'EventHandlers')
      indexes_key = native_key(previous, 'indexes', 'Indexes')
      validation_key = native_key(previous, 'validationRules', 'ValidationRules')
      generalization_key = native_existing_key(
        previous, 'generalization', 'Generalization', 'maybeGeneralization', 'MaybeGeneralization'
      ) || 'MaybeGeneralization'
      previous_attrs = array_items(previous&.dig(attrs_key)).to_h do |attribute|
        [attribute['name'] || attribute['Name'], attribute]
      end
      attrs = entity.fetch(:attributes).map do |attr|
        attribute_doc(
          attr, previous_attrs[attr.fetch(:name)], oql_view: !entity[:oql_view].nil?
        )
      end
      attribute_ids = attrs.to_h { [_1['Name'] || _1.fetch('name'), _1.fetch('$ID')] }
      rules_declared = !entity[:access_rules].nil?
      access_rules = if rules_declared
                       IO::BsonCodec.build_array(
                         entity.fetch(:access_rules).map do |rule|
                           access_rule_doc(
                             rule, module_name, entity.fetch(:name),
                             attributes: entity.fetch(:attributes).map { _1.fetch(:name) },
                             associations: access_associations, module_associations:,
                             read_only: read_only_attributes(entity)
                           )
                         end
                       )
                     else
                       previous&.dig(rules_key) || IO::BsonCodec.build_array([])
                     end
      doc = (previous || {}).merge(
        '$ID' => id, '$Type' => previous&.fetch('$Type', nil) || 'DomainModels$EntityImpl',
        'Name' => entity.fetch(:name), 'Documentation' => entity.fetch(:documentation, ''),
        'GUID' => previous&.dig('GUID') || SecureRandom.uuid,
        'Location' => previous&.dig('Location') || "#{(index % 4) * 220};#{(index / 4) * 160}",
        'Image' => previous&.fetch('Image', '') || ''
      ).merge(remote_entity_fields(previous))
      apply_oql_view!(
        doc, entity.fetch(:oql_view, nil), previous,
        module_name:, entity_name: entity.fetch(:name)
      )
      doc[attrs_key] = IO::BsonCodec.build_array(attrs)
      doc[rules_key] = access_rules
      doc[validation_key] = validation_rules_doc(
        entity, module_name, previous&.dig(validation_key)
      )
      if entity[:indexes].nil?
        doc[indexes_key] ||= IO::BsonCodec.build_array([])
      else
        doc[indexes_key] = entity_index_docs(entity.fetch(:indexes), previous&.dig(indexes_key), attribute_ids)
      end
      if entity[:lifecycle].nil?
        doc[events_key] ||= IO::BsonCodec.build_array([]) if stores_entity_field?(previous, events_key)
      else
        stored = array_items(previous&.dig(events_key)).group_by { lifecycle_signature(_1) }
        doc[events_key] = IO::BsonCodec.build_array(
          entity.fetch(:lifecycle).map { lifecycle_doc(_1, previous: stored[_1.fetch(:event).to_s.to_sym]&.first) }
        )
      end
      if entity[:generalization]
        doc[generalization_key] = generalization_doc(entity.fetch(:generalization))
      elsif entity[:system_members]
        doc[generalization_key] = no_generalization(
          entity.fetch(:persistable, true), **entity.fetch(:system_members)
        )
      elsif previous.nil? || previous.key?(generalization_key)
        doc[generalization_key] ||= no_generalization(entity.fetch(:persistable, true))
      end
      doc
    end

    # Outside the schemas the writer follows, a stored entity keeps its own
    # shape: a project can mix entities written with the legacy remote and
    # event-handler fields and entities without them.
    def stores_entity_field?(previous, key)
      previous.nil? || previous.key?(key) || !StoredFields.applies_to?(@definition.fetch(:version))
    end

    def remote_entity_fields(previous)
      { 'IsRemote' => false, 'RemoteSource' => '' }.each_with_object({}) do |(key, default), fields|
        fields[key] = previous&.dig(key) || default if stores_entity_field?(previous, key)
      end
    end

    def apply_oql_view!(doc, view, previous, module_name:, entity_name:)
      return unless view

      query = view[:query]
      source_reference = view[:source].to_s
      source_reference = "#{module_name}.#{entity_name}" if source_reference.empty? && !query.nil?
      return if source_reference.empty?

      source_key = native_existing_key(previous, 'source', 'Source') || 'Source'
      current_source = previous&.dig(source_key)
      source = (current_source.is_a?(Hash) ? current_source : {}).merge(
        '$ID' => current_source&.fetch('$ID', nil) || SecureRandom.uuid,
        '$Type' => 'DomainModels$OqlViewEntitySource',
        'SourceDocument' => source_reference
      )
      synchronize_oql_source_query!(source, query)
      doc[source_key] = source
      %w[oqlQuery OqlQuery OQLQuery].each { doc.delete(_1) }

      # Mendix 10 needs the inline query as well as the retained document;
      # Mendix 11 resolves the named source document created alongside it.
    end

    def attribute_doc(attr, previous, oql_view: false)
      storage_type = Model::Attribute::TYPE_MAP.fetch(attr.fetch(:type).to_sym)
      type_key = native_existing_key(previous, 'type', 'Type', 'newType', 'NewType') || 'NewType'
      value_key = native_existing_key(previous, 'value', 'Value') || 'Value'
      name_key = native_key(previous, 'name', 'Name')
      documentation_key = native_key(previous, 'documentation', 'Documentation')
      previous_type = previous&.dig(type_key)
      type_doc = if previous_type.is_a?(Hash) && previous_type['$Type'] == storage_type
                   previous_type
                 else
                   { '$ID' => SecureRandom.uuid, '$Type' => storage_type }
                 end
      if attr.key?(:enumeration)
        type_doc = type_doc.reject { |key, _value| %w[enumeration Enumeration].include?(key) }
        type_doc = type_doc.merge('Enumeration' => attr[:enumeration].to_s) if attr[:enumeration]
      end
      string_type = storage_type == Model::Attribute::TYPE_MAP[:string]
      if string_type && (attr.key?(:length) || (!previous_type&.key?('length') && !previous_type&.key?('Length')))
        length_key = native_key(previous_type, 'length', 'Length')
        length = attr[:length] || Model::Attribute::DEFAULT_STRING_LENGTH
        type_doc = type_doc.merge(length_key => Integer(length))
      end
      datetime_type = storage_type == Model::Attribute::TYPE_MAP[:datetime]
      if attr.key?(:localize_date) && (datetime_type || !attr[:localize_date].nil?)
        localize_key = native_key(previous_type, 'localizeDate', 'LocalizeDate')
        type_doc = type_doc.merge(localize_key => (attr[:localize_date] == true))
      end
      previous_value = previous&.dig(value_key)
      value_doc = if oql_view
                    current = previous_value.is_a?(Hash) ? previous_value : {}
                    current = current.merge(
                      '$ID' => current['$ID'] || SecureRandom.uuid,
                      '$Type' => 'DomainModels$OqlViewValue',
                      'Reference' => attr.fetch(:name)
                    )
                    current.delete('DefaultValue')
                    current.delete('defaultValue')
                    current
                  elsif attr[:calculated]
                    calculated_value_doc(previous_value, attr)
                  elsif previous_value && !attr.key?(:default) &&
                        previous_value['$Type'] != 'DomainModels$OqlViewValue'
                    previous_value
                  elsif previous_value.is_a?(Hash) && previous_value['$Type'] == 'DomainModels$StoredValue'
                    updated = previous_value.dup
                    default_key = native_key(previous_value, 'defaultValue', 'DefaultValue')
                    updated[default_key] = attribute_default_expression(attr)
                    updated
                  else
                    {
                      '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$StoredValue',
                      'DefaultValue' => attribute_default_expression(attr)
                    }
                  end
      doc = (previous || {}).merge(
        '$ID' => previous&.dig('$ID') || SecureRandom.uuid,
        '$Type' => 'DomainModels$Attribute',
        'GUID' => previous&.dig('GUID') || SecureRandom.uuid
      )
      doc[name_key] = attr.fetch(:name)
      doc[documentation_key] = attr.fetch(:documentation, '')
      doc[type_key] = type_doc
      doc[value_key] = value_doc
      doc
    end

    # A calculated attribute: the microflow that computes it, passed the object
    # unless pass_entity is false.
    def calculated_value_doc(previous_value, attr)
      calculated = previous_value.is_a?(Hash) && previous_value['$Type'] == 'DomainModels$CalculatedValue'
      {
        '$ID' => (calculated && previous_value['$ID']) || SecureRandom.uuid,
        '$Type' => 'DomainModels$CalculatedValue',
        'Microflow' => attr.fetch(:calculated).to_s,
        'PassEntity' => attr.fetch(:pass_entity, true) == true
      }
    end

    def attribute_default_expression(attr)
      attr.fetch(:default) { ATTRIBUTE_DEFAULTS.fetch(attr.fetch(:type).to_sym, '') }.to_s
    end

    def native_key(hash, lower, upper)
      return upper unless hash
      return lower if hash.key?(lower)
      return upper if hash.key?(upper)

      upper
    end

    def native_existing_key(hash, *keys)
      return nil unless hash

      keys.find { hash.key?(_1) }
    end

    def no_generalization(persistable, owner: false, created_date: false,
                          changed_date: false, changed_by: false)
      { '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$NoGeneralization',
        'Persistable' => persistable, 'HasChangedDateAttr' => changed_date,
        'HasCreatedDateAttr' => created_date, 'HasOwnerAttr' => owner,
        'HasChangedByAttr' => changed_by }
    end

    def generalization_doc(target)
      declaration = target.respond_to?(:to_h) ? target.to_h.transform_keys(&:to_sym) : { target: }
      {
        '$ID' => declaration[:id].to_s.empty? ? SecureRandom.uuid : declaration[:id].to_s,
        '$Type' => 'DomainModels$Generalization',
        'Generalization' => declaration.fetch(:target).to_s
      }
    end

    def validation_rules_doc(entity, module_name, previous)
      existing = array_items(previous)
      declarations = entity.fetch(:attributes).select do |attribute|
        attribute.key?(:required) || attribute.key?(:unique)
      end
      return previous || IO::BsonCodec.build_array([]) if declarations.empty?

      kept = existing.reject do |rule|
        declarations.any? { validation_declaration_matches?(_1, rule) }
      end
      generated = declarations.flat_map do |attribute|
        %i[required unique].filter_map do |kind|
          next unless attribute[kind] == true

          existing.find { validation_rule_matches?(_1, attribute.fetch(:name), kind) } ||
            validation_rule_doc(module_name, entity.fetch(:name), attribute.fetch(:name), kind)
        end
      end
      # Stored rules keep their order, which decides the message a user sees first.
      positions = existing.each_with_index.to_h.compare_by_identity
      rules = (kept + generated).each_with_index.sort_by { |rule, index| [positions.fetch(rule, existing.size), index] }
      IO::BsonCodec.build_array(rules.map(&:first))
    end

    def validation_declaration_matches?(attribute, rule)
      %i[required unique].any? do |kind|
        attribute.key?(kind) && validation_rule_matches?(rule, attribute.fetch(:name), kind)
      end
    end

    def validation_rule_matches?(rule, attribute_name, kind)
      rule['Attribute'].to_s.split('.').last == attribute_name &&
        rule.dig('RuleInfo', '$Type').to_s.end_with?("#{kind.to_s.capitalize}RuleInfo")
    end

    def validation_rule_doc(module_name, entity_name, attribute_name, kind)
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$ValidationRule',
        'Attribute' => "#{module_name}.#{entity_name}.#{attribute_name}",
        'Message' => {
          '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Text',
          'Items' => IO::BsonCodec.build_array([{
                                                 '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Translation',
                                                 'LanguageCode' => 'en_US',
                                                 'Text' => "#{attribute_name} #{kind == :required ? 'is required' : 'must be unique'}"
                                               }])
        },
        'RuleInfo' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => "DomainModels$#{kind.to_s.capitalize}RuleInfo"
        }
      }
    end

    def entity_index_docs(declarations, previous, attribute_ids)
      payload = IO::BsonCodec.parse_array(previous)
      by_id = payload.fetch(:items).to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
      indexes = declarations.map do |index|
        index_doc(index, attribute_ids:, previous: by_id[index[:id].to_s])
      end
      IO::BsonCodec.build_array(indexes, marker: payload.fetch(:marker))
    end

    def index_doc(index, attribute_ids:, previous: nil)
      declarations = index[:members] || index.fetch(:attributes).zip(index.fetch(:ascending)).map do |name, ascending|
        { name:, ascending: }
      end
      members = declarations.map do |member|
        {
          '$ID' => member.fetch(:id, nil).to_s.empty? ? SecureRandom.uuid : member.fetch(:id).to_s,
          '$Type' => 'DomainModels$IndexedAttribute',
          'Type' => canonical_index_member_type(member.fetch(:type, :Normal)),
          'AttributePointer' => binary_uuid(ruby_index_member_pointer(member, attribute_ids)),
          'AssociationPointer' => binary_uuid(ZERO_UUID),
          'Ascending' => member.fetch(:ascending, true) == true
        }
      end
      id = index.fetch(:id, nil).to_s.empty? ? SecureRandom.uuid : index.fetch(:id).to_s
      guid = index.fetch(:guid, nil).to_s.empty? ? id : index.fetch(:guid).to_s
      {
        '$ID' => id, '$Type' => 'DomainModels$EntityIndex',
        'GUID' => binary_uuid(guid),
        'Attributes' => IO::BsonCodec.build_array(
          members, marker: IO::BsonCodec.parse_array(previous&.fetch('Attributes', nil) || [2]).fetch(:marker)
        ),
        'IncludeInOffline' => index.fetch(:include_offline, false)
      }
    end

    def binary_uuid(value)
      return value if value.is_a?(BSON::Binary)

      BSON::Binary.new(IO::BsonCodec.uuid_to_blob(value), :generic)
    end

    def access_rule_doc(rule, module_name, entity_name, attributes: [], associations: [], module_associations: [],
                        read_only: [])
      rule = resolve_access_edit(rule, "#{module_name}.#{entity_name}",
                                 attributes:, associations:, module_associations:, read_only:)
      read = rule.fetch(:read, :none)
      write = rule.fetch(:write, :none)
      default_rights = rule[:default_rights] || access_default_rights(read, write)
      members = if rule[:members]
                  exact_access_member_docs(rule.fetch(:members), module_name, entity_name)
                else
                  access_member_docs(
                    read, write, module_name, entity_name, attributes:, associations:, read_only:
                  )
                end
      {
        '$ID' => rule.fetch(:id, nil).to_s.empty? ? SecureRandom.uuid : rule.fetch(:id).to_s,
        '$Type' => 'DomainModels$AccessRule',
        'Documentation' => rule.fetch(:documentation, '').to_s,
        'AllowedModuleRoles' => IO::BsonCodec.build_array(rule.fetch(:roles), marker: 1),
        'AllowCreate' => rule.fetch(:create, false),
        'AllowDelete' => rule.fetch(:delete, false),
        'DefaultMemberAccessRights' => default_rights,
        'MemberAccesses' => IO::BsonCodec.build_array(members),
        'XPathConstraint' => rule.fetch(:xpath, '')
      }.tap do |doc|
        caption = rule[:xpath_caption]
        doc['XPathConstraintCaption'] = caption.to_s unless caption.nil?
      end
    end

    def resolve_access_edit(rule, owner, **members)
      AccessEdit.new(rule, exported: (@exported_access_rules || {})[rule[:id].to_s],
                           members: AccessMembers.new(owner:, **members)).resolve
    end

    def exact_access_member_docs(members, module_name, entity_name)
      members.map do |member|
        association = member.fetch(:kind, :attribute).to_sym == :association
        name = member.fetch(:name).to_s
        reference = member[:reference].to_s
        {
          '$ID' => member.fetch(:id, nil).to_s.empty? ? SecureRandom.uuid : member.fetch(:id).to_s,
          '$Type' => 'DomainModels$MemberAccess',
          'Association' => association ? qualified_member(reference, "#{module_name}.#{name}") : '',
          'Attribute' => association ? '' : qualified_member(reference, "#{module_name}.#{entity_name}.#{name}"),
          'AccessRights' => member.fetch(:rights).to_s
        }
      end
    end

    def qualified_member(reference, fallback)
      reference.empty? ? fallback : reference
    end

    def access_default_rights(read, write)
      return 'ReadWrite' if write == :all
      return 'ReadOnly'  if read == :all

      'None'
    end

    # Mendix numbers and calculates these itself and refuses write rights on them.
    def read_only_attributes(entity)
      entity.fetch(:attributes).select { _1[:type].to_s == 'autonumber' || _1[:calculated] }.map { _1.fetch(:name).to_s }
    end

    def access_member_docs(read, write, module_name, entity_name, attributes: [], associations: [], read_only: [])
      explicit_writes = write.is_a?(Array) ? write.map(&:to_s) : []
      explicit_reads  = read.is_a?(Array)  ? read.map(&:to_s)  : []
      all_members = (attributes + associations + explicit_reads + explicit_writes).map(&:to_s).uniq
      all_members.map do |member|
        rights = if write == :all || explicit_writes.include?(member)
                   'ReadWrite'
                 elsif read == :all || explicit_reads.include?(member)
                   'ReadOnly'
                 else
                   'None'
                 end
        rights = 'ReadOnly' if rights == 'ReadWrite' && read_only.include?(member)
        association = associations.map(&:to_s).include?(member)
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'DomainModels$MemberAccess',
          'Association' => association ? "#{module_name}.#{member}" : '',
          'Attribute' => association ? '' : "#{module_name}.#{entity_name}.#{member}",
          'AccessRights' => rights
        }
      end
    end

    def association_doc(association, from_id:, to_id:, previous:, oql_view: false)
      doc = (previous || {}).merge(
        '$ID' => previous&.dig('$ID') || SecureRandom.uuid,
        '$Type' => 'DomainModels$Association',
        'Name' => association.fetch(:name),
        'Documentation' => association.fetch(:documentation, ''),
        'ParentPointer' => from_id,
        'ChildPointer' => to_id,
        'ParentConnection' => previous&.dig('ParentConnection') || '0;50',
        'ChildConnection' => previous&.dig('ChildConnection') || '100;50',
        'GUID' => previous&.dig('GUID') || SecureRandom.uuid,
        'Type' => association.fetch(:type).to_s,
        'Owner' => association.fetch(:owner, :Default).to_s,
        'StorageFormat' => association[:storage_format]&.to_s ||
          (association.fetch(:type) == :ReferenceSet ? 'Table' : 'Column')
      )
      behavior = previous&.dig('DeleteBehavior') || previous&.dig('deleteBehavior') || {}
      parent_key = native_key(behavior, 'parentDeleteBehavior', 'ParentDeleteBehavior')
      child_key = native_key(behavior, 'childDeleteBehavior', 'ChildDeleteBehavior')
      parent_error_key = native_key(behavior, 'parentErrorMessage', 'ParentErrorMessage')
      child_error_key = native_key(behavior, 'childErrorMessage', 'ChildErrorMessage')
      behavior = behavior.merge(
        '$ID' => behavior['$ID'] || SecureRandom.uuid,
        '$Type' => 'DomainModels$DeleteBehavior',
        parent_key => association.fetch(:parent_delete, :DeleteMeButKeepReferences).to_s,
        child_key => association.fetch(:child_delete, :DeleteMeButKeepReferences).to_s,
        parent_error_key => behavior[parent_error_key], child_error_key => behavior[child_error_key]
      )
      doc[native_key(previous, 'deleteBehavior', 'DeleteBehavior')] = behavior
      source_key = native_existing_key(previous, 'source', 'Source') || 'Source'
      if oql_view
        source = previous&.dig(source_key)
        source = {} unless source.is_a?(Hash)
        doc[source_key] = source.merge(
          '$ID' => source['$ID'] || SecureRandom.uuid,
          '$Type' => 'DomainModels$OqlViewAssociationSource',
          'Reference' => association.fetch(:name)
        )
      elsif doc.dig(source_key, '$Type') == 'DomainModels$OqlViewAssociationSource'
        doc.delete(source_key)
      end
      doc
    end

    def cross_association_doc(association, from_id:, target:, previous:, oql_view: false)
      doc = association_doc(
        association, from_id:, to_id: nil, previous:, oql_view:
      ).merge(
        '$Type' => 'DomainModels$CrossAssociation',
        'Child' => target,
        'ParentPointer' => from_id
      )
      doc.delete('ChildPointer')
      doc.delete('ParentConnection')
      doc.delete('ChildConnection')
      doc
    end

    # The stored handler keeps its identity, its fields and the name it stores the
    # event under, which differs between projects.
    def lifecycle_doc(callback, previous: nil)
      previous ||= {}
      event, moment = callback.fetch(:event).to_s.split('_', 2)
      type_key = native_existing_key(previous, 'Type', 'Event') || 'Type'
      id = callback.fetch(:id, nil).to_s
      previous.except('Type', 'Event').merge(
        '$ID' => id.empty? ? previous['$ID'] || SecureRandom.uuid : id,
        '$Type' => 'DomainModels$EventHandler',
        type_key => %w[before after].include?(event) ? moment.capitalize : event.capitalize,
        'Moment' => event.capitalize,
        'Microflow' => callback.fetch(:handler),
        'PassEventObject' => callback.fetch(:pass_event_object, true) == true,
        'RaiseErrorOnFalse' => callback.fetch(:raise_error_on_false, event == 'before') == true
      )
    end

    def page_baseline(mpr, candidates, page)
      unit_id = page[:unit_id].to_s
      raw = if unit_id.empty?
              Array(candidates).first
            else
              Array(candidates).find { _1.fetch('UnitID').to_s == unit_id }
            end
      raw && mpr.parse_contents(raw)
    end

    def page_doc(page, module_name = nil, baseline: nil)
      if page[:forms_model]
        document = forms_codec.encode(page.fetch(:forms_model), baseline:)
        unit_id = page[:unit_id].to_s
        document['$ID'] = unit_id.empty? ? document.fetch('$ID') : unit_id
        document['Name'] = page.fetch(:name).to_s
        document['__mxrb_unit_id'] = page[:unit_id]
        document['__mxrb_allowed_roles_declared'] = true
        document['__mxrb_deep_structure_declared'] = true
        return document
      end

      if page[:deep_structure].is_a?(Hash)
        overlay = page.fetch(:write_mode, :replace).to_sym == :overlay
        deep_structure = stringify_keys(deep_copy(page[:deep_structure]))
        metadata = deep_structure.delete(PageOverlay::METADATA_KEY)
        unit_id = page[:unit_id].to_s
        doc = deep_structure.merge(
          '$ID' => unit_id.empty? ? SecureRandom.uuid : unit_id,
          '$Type' => deep_structure.fetch('$Type', 'Forms$Page'),
          'Name' => page.fetch(:name),
          '__mxrb_unit_id' => page[:unit_id],
          '__mxrb_allowed_roles_declared' => !page[:allowed_roles].nil?,
          '__mxrb_deep_structure_declared' => true
        )
        if overlay
          widgets = page.fetch(:widgets, [])
          doc['__mxrb_page_overlay'] = {
            baseline: deep_structure, metadata:, widgets:,
            encoded_widgets: widgets.map { widget_doc(_1, module_name:) }
          }
        end
        doc['ExportLevel'] = 'Public' if page[:public] == true
        doc['__mxrb_page_header'] = stored_page_header(page, overlay:)
        return doc
      end

      page = with_qualified_handlers(page, module_name) if module_name && baseline.nil?
      context_entity = page_context_entity(page, module_name)
      widgets = page.fetch(:widgets, []).map { widget_doc(_1, context_entity:, module_name:) }
      # Backwards-compatible page-level bindings target widgets by name.
      page.fetch(:events, []).each do |event|
        next unless event[:target]

        target = widgets.find { _1['Name'] == event[:target].to_s }
        target[event_property(event.fetch(:event))] = client_action_doc(event) if target
      end
      content = if page[:data_source]
                  [data_view_doc(page.fetch(:data_source), widgets, module_name:)]
                else
                  widgets
                end
      content = content.map { legacy_widget_tree(_1) } if oldest_layout_contract?
      roles_declared = !page[:allowed_roles].nil?
      argument = {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$FormCallArgument',
        'Parameter' => "#{page.fetch(:layout)}.Main"
      }
      if oldest_layout_contract?
        argument['Widget'] = legacy_single_widget(content)
      else
        argument['Widgets'] = IO::BsonCodec.build_array(content, marker: 2)
      end
      form_call = {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$LayoutCall',
        'Arguments' => IO::BsonCodec.build_array([argument], marker: 2),
        'Form' => page.fetch(:layout)
      }
      doc = { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$Page', 'Name' => page.fetch(:name),
              '__mxrb_unit_id' => page[:unit_id],
              'Documentation' => '', 'Url' => '', 'FormCall' => form_call,
              'Title' => text_doc(page.fetch(:title)), 'MarkAsUsed' => false, 'Excluded' => false,
              'AllowedModuleRoles' => IO::BsonCodec.build_array(Array(page[:allowed_roles]), marker: 1),
              '__mxrb_allowed_roles_declared' => roles_declared,
              '__mxrb_deep_structure_declared' => false,
              'Parameters' => IO::BsonCodec.build_array(
                page.fetch(:parameters, []).map { page_parameter_doc(_1) }, marker: 3
              ),
              'PopupWidth' => page.fetch(:popup) ? 600 : 0,
              'PopupHeight' => page.fetch(:popup) ? 400 : 0,
              'PopupResizable' => page.fetch(:popup),
              'ExportLevel' => page[:public] == true ? 'Public' : 'Hidden' }
      if page[:overlay_metadata]
        doc['__mxrb_page_overlay'] = {
          baseline: nil, metadata: page.fetch(:overlay_metadata),
          widgets: page.fetch(:widgets, []), encoded_widgets: widgets
        }
        doc['__mxrb_page_header'] = stored_page_header(page, overlay: true)
      end
      apply_page_contract(doc, page)
    end

    # Content written as form_structure carries its own popup window, so there only a
    # popup! line of the source counts.
    def stored_page_header(page, overlay:)
      PageHeader.verify_supported!(page)
      declared = page.fetch(:declared_header, {})
      overlay || page[:popup] ? declared : declared.except(:popup)
    end

    def page_parameter_doc(parameter)
      {
        '$ID' => parameter[:id].to_s.empty? ? SecureRandom.uuid : parameter.fetch(:id),
        '$Type' => 'Forms$PageParameter', 'Name' => parameter.fetch(:name),
        'ParameterType' => page_value_type_doc(parameter),
        'IsRequired' => parameter.fetch(:required),
        'DefaultValue' => parameter.fetch(:default_value)
      }
    end

    def page_value_type_doc(definition)
      type = RubyApp::PresentationContracts.declared_type(definition)
      native = { 'datetime' => 'DateTime', 'long' => 'Integer' }.fetch(type.fetch('kind')) do
        type.fetch('kind').capitalize
      end
      { '$ID' => definition[:type_id] || SecureRandom.uuid, '$Type' => "DataTypes$#{native}Type",
        'Entity' => type['entity'], 'Enumeration' => type['enumeration'] }.compact
    end

    def apply_page_contract(document, page)
      fields = []
      fields << 'Parameters' unless Array(page[:parameters]).empty?
      unless Array(page[:variables]).empty?
        fields << 'Variables'
        document['Variables'] = IO::BsonCodec.build_array(page[:variables].map do |entry|
          { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$LocalVariable', 'Name' => entry.fetch(:name),
            'VariableType' => page_value_type_doc(entry), 'DefaultValue' => entry.fetch(:default_value) }
        end, marker: 2)
      end
      if page[:autofocus]
        fields << 'Autofocus'
        document['Autofocus'] = page[:autofocus]
      end
      if page[:popup_options]
        fields << 'PopupCloseAction'
        settings = page.fetch(:popup_options)
        document.merge!('PopupWidth' => settings.fetch(:width), 'PopupHeight' => settings.fetch(:height),
                        'PopupResizable' => settings.fetch(:resizable), 'PopupCloseAction' => settings.fetch(:close_action))
      end
      document['__mxrb_presentation_fields'] = fields
      document
    end

    def legacy_widget_tree(value)
      transformed = value.transform_values do |child|
        case child
        when Hash then legacy_widget_tree(child)
        when Array then child.map { _1.is_a?(Hash) ? legacy_widget_tree(_1) : _1 }
        else child
        end
      end
      singular = {
        'Forms$DivContainer' => [%w[Widgets Widget]],
        'Forms$DataView' => [%w[Widgets Widget], %w[FooterWidgets FooterWidget]],
        'Forms$TabPage' => [%w[Widgets Widget]]
      }.fetch(transformed['$Type'], [])
      singular.each do |plural, single|
        next unless transformed.key?(plural)

        transformed[single] = legacy_single_widget(array_items(transformed.delete(plural)))
      end
      transformed
    end

    def legacy_single_widget(widgets)
      return nil if widgets.empty?
      return widgets.first if widgets.one?

      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$VerticalFlow',
        'Widgets' => IO::BsonCodec.build_array(widgets, marker: 2),
        'Name' => 'verticalFlow', 'Class' => '', 'Style' => '', 'TabIndex' => 0
      }
    end

    def menu_baseline(mpr, candidates)
      Array(candidates).map { mpr.parse_contents(_1) }.find { _1['$Type'] == 'Menus$MenuDocument' }
    end

    def menu_doc(menu, baseline = nil)
      if menu[:deep_structure].is_a?(Hash)
        return menu[:deep_structure].merge(
          '$ID' => SecureRandom.uuid,
          'Name' => menu.fetch(:name)
        )
      end

      unit_id = menu[:unit_id].to_s
      {
        '$ID' => unit_id.empty? ? SecureRandom.uuid : unit_id,
        '$Type' => 'Menus$MenuDocument',
        'Name' => menu.fetch(:name),
        'Documentation' => menu.fetch(:documentation, ''),
        'Excluded' => menu.fetch(:excluded, false) == true,
        'ExportLevel' => menu.fetch(:export_level, 'Hidden').to_s,
        'ItemCollection' => navigation_menu_doc(menu.fetch(:items, []), previous: baseline&.fetch('ItemCollection', nil)),
        '__mxrb_unit_id' => unit_id
      }.tap { _1.delete('__mxrb_unit_id') if unit_id.empty? }
    end

    CONSTANT_TYPE_MAP = {
      string: 'DataTypes$StringType', integer: 'DataTypes$IntegerType',
      boolean: 'DataTypes$BooleanType', decimal: 'DataTypes$DecimalType',
      datetime: 'DataTypes$DateTimeType'
    }.freeze

    SCHEDULED_EVENT_INTERVAL_MAP = {
      milliseconds: 'Millisecond', seconds: 'Second', minutes: 'Minute',
      hours: 'Hour', days: 'Day', weeks: 'Week', months: 'Month', years: 'Year'
    }.freeze

    def enumeration_doc(enum)
      values = Array(enum.fetch(:values, [])).map do |val|
        captions = val.fetch(:captions, { 'en_US' => val[:caption] || val.fetch(:name) })
        caption_ids = val.fetch(:caption_ids, {})
        value = {
          '$ID' => val[:id].to_s.empty? ? SecureRandom.uuid : val[:id].to_s,
          '$Type' => 'Enumerations$EnumerationValue',
          'Name' => val.fetch(:name),
          'Caption' => {
            '$ID' => val[:caption_id].to_s.empty? ? SecureRandom.uuid : val[:caption_id].to_s,
            '$Type' => 'Texts$Text',
            'Items' => IO::BsonCodec.build_array(
              captions.map do |language, text|
                translation_id = caption_ids[language.to_s].to_s
                {
                  '$ID' => translation_id.empty? ? SecureRandom.uuid : translation_id,
                  '$Type' => 'Texts$Translation',
                  'LanguageCode' => language.to_s, 'Text' => text.to_s
                }
              end,
              marker: val.fetch(:translations_marker, 3)
            )
          },
          'Image' => val.fetch(:image, '').to_s,
          'RemoteValue' => val[:remote_value]
        }
        value['ExportLevel'] = val[:export_level].to_s unless val[:export_level].nil?
        value
      end
      document = {
        '$ID' => enum[:id].to_s.empty? ? SecureRandom.uuid : enum[:id].to_s,
        '$Type' => 'Enumerations$Enumeration',
        'Name' => enum.fetch(:name),
        'Documentation' => enum.fetch(:documentation, ''),
        'Excluded' => enum.fetch(:excluded, false) == true,
        'ExportLevel' => enum.fetch(:export_level, 'Hidden'),
        'RemoteSource' => enum[:remote_source],
        'Values' => IO::BsonCodec.build_array(values, marker: enum.fetch(:values_marker, 3))
      }
      document['__mxrb_unit_id'] = enum[:unit_id].to_s unless enum[:unit_id].to_s.empty?
      document
    end

    def constant_doc(constant)
      type_sym = constant.fetch(:type).to_sym
      type_str = CONSTANT_TYPE_MAP.fetch(type_sym) do
        raise ArgumentError, "unsupported constant type #{type_sym.inspect}; " \
                             "use one of: #{CONSTANT_TYPE_MAP.keys.join(', ')}"
      end
      document = constant.fetch(:properties, {}).to_h.merge(
        '$ID' => constant[:id].to_s.empty? ? SecureRandom.uuid : constant[:id].to_s,
        '$Type' => 'Constants$Constant',
        'Name' => constant.fetch(:name),
        'Documentation' => constant.fetch(:documentation, ''),
        'Excluded' => constant.fetch(:excluded, false) == true,
        'ExportLevel' => constant.fetch(:export_level, 'Hidden'),
        'ExposedToClient' => constant.fetch(:exposed_to_client, false) == true,
        'Type' => constant.fetch(:type_properties, {}).to_h.merge(
          '$ID' => constant[:type_id].to_s.empty? ? SecureRandom.uuid : constant[:type_id].to_s,
          '$Type' => type_str
        ),
        'DefaultValue' => constant.fetch(:value, '').to_s
      )
      document['__mxrb_unit_id'] = constant[:unit_id].to_s unless constant[:unit_id].to_s.empty?
      document
    end

    def scheduled_event_doc(event)
      interval_type = event[:interval_type].to_s
      if interval_type.empty?
        unit_sym = event.fetch(:unit).to_sym
        interval_type = SCHEDULED_EVENT_INTERVAL_MAP.fetch(unit_sym) do
          raise ArgumentError, "unsupported scheduled event unit #{unit_sym.inspect}; " \
                               "use one of: #{SCHEDULED_EVENT_INTERVAL_MAP.keys.join(', ')}"
        end
      end
      document = {
        '$ID' => event[:unit_id].to_s.empty? ? SecureRandom.uuid : event[:unit_id].to_s,
        '$Type' => 'ScheduledEvents$ScheduledEvent',
        'Name' => event.fetch(:name),
        'Documentation' => event.fetch(:documentation, ''),
        'Excluded' => event.fetch(:excluded, false) == true,
        'ExportLevel' => event.fetch(:export_level, 'Hidden'),
        'Microflow' => event.fetch(:microflow),
        'StartDateTime' => scheduled_event_start_at(event[:start_at]),
        'TimeZone' => event.fetch(:time_zone, 'UTC'),
        'Schedule' => scheduled_event_schedule(event),
        'OnOverlap' => event.fetch(:on_overlap, 'SkipNext'),
        'Enabled' => event.fetch(:enabled, true) == true,
        'IntervalType' => interval_type,
        'Interval' => event.fetch(:interval, 1)
      }
      document['__mxrb_unit_id'] = event[:unit_id].to_s unless event[:unit_id].to_s.empty?
      document
    end

    def scheduled_event_start_at(value)
      return Time.utc(2000, 1, 1) if value.to_s.empty?

      Time.iso8601(value.to_s)
    end

    def scheduled_event_schedule(event)
      return scheduled_event_schedule_doc(event) unless event[:schedule_specified]
      return nil unless event[:schedule]

      spec = event.fetch(:schedule)
      properties = spec.fetch(:properties).to_h.transform_keys do |key|
        key.to_s.split('_').map!(&:capitalize).join
      end
      properties.merge(
        '$ID' => spec[:id].to_s.empty? ? SecureRandom.uuid : spec[:id].to_s,
        '$Type' => spec.fetch(:type)
      )
    end

    def scheduled_event_schedule_doc(event)
      interval = Integer(event.fetch(:interval, 1))
      case event.fetch(:unit).to_sym
      when :minutes
        { '$ID' => SecureRandom.uuid, '$Type' => 'ScheduledEvents$MinuteSchedule',
          'Multiplier' => interval }
      when :hours
        { '$ID' => SecureRandom.uuid, '$Type' => 'ScheduledEvents$HourSchedule',
          'Multiplier' => interval, 'MinuteOffset' => 0 }
      when :days
        raise ArgumentError, 'day schedules support interval: 1' unless interval == 1

        { '$ID' => SecureRandom.uuid, '$Type' => 'ScheduledEvents$DaySchedule',
          'HourOfDay' => 0, 'MinuteOfHour' => 0 }
      else
        raise ArgumentError, 'modern schedules support minutes, hours, or days'
      end
    end

    def project_security_doc(security = nil, previous: {}, **keywords)
      security ||= keywords
      role_definitions = security.fetch(:user_roles, [])
      if role_definitions.empty?
        role_definitions = [
          { name: 'Administrator', admin: true, module_roles: [] }
        ]
      end
      previous_roles = array_items(previous['UserRoles']).group_by { _1['Name'].to_s }
      roles = role_definitions.map do |role|
        matches = previous_roles.fetch(role.fetch(:name).to_s, [])
        user_role_doc(role, previous: matches.one? ? matches.first : {})
      end
      default_admin = role_definitions.find { _1[:admin] == true }&.fetch(:name, nil)
      default_admin ||= roles.first.fetch('Name')
      previous_policy = previous['PasswordPolicySettings']
      previous_policy = {} unless previous_policy.is_a?(Hash)
      password_policy = previous_policy.merge(
        '$ID' => if security[:password_policy_id].to_s.empty?
                   previous_policy['$ID'] || SecureRandom.uuid
                 else
                   security[:password_policy_id].to_s
                 end,
        '$Type' => 'Security$PasswordPolicySettings',
        'MinimumLength' => 6,
        'RequireDigit' => true,
        'RequireMixedCase' => true,
        'RequireSymbol' => false
      )
      security.fetch(:password_policy, {}).to_h.each do |key, value|
        native_key = {
          minimum_length: 'MinimumLength',
          require_digit: 'RequireDigit',
          require_mixed_case: 'RequireMixedCase',
          require_symbol: 'RequireSymbol'
        }.fetch(key.to_sym, key.to_s)
        password_policy[native_key] = value
      end
      previous_demo_users = array_items(previous['DemoUsers']).group_by { _1['UserName'].to_s }
      file_document_access = project_access_container_doc(
        security[:file_document_access], previous['FileDocumentAccess'],
        'Security$FileDocumentAccessRuleContainer', 'FileDocument'
      )
      image_access = project_access_container_doc(
        security[:image_access], previous['ImageAccess'],
        'Security$ImageAccessRuleContainer', 'Image'
      )
      document = {
        '$ID' => security[:id].to_s.empty? ? (previous['$ID'] || SecureRandom.uuid) : security[:id].to_s,
        '$Type' => 'Security$ProjectSecurity',
        'SecurityLevel' => security[:security_level] || previous['SecurityLevel'] || 'CheckNothing',
        'CheckSecurity' => if security[:check_security].nil?
                             previous.fetch('CheckSecurity', true)
                           else
                             security[:check_security] == true
                           end,
        'AdminUserName' => security[:admin_user_name] || previous['AdminUserName'] || 'MxAdmin',
        'AdminPassword' => security[:admin_password] || previous['AdminPassword'] || '1',
        'AdminUserRole' => security[:admin_user_role] || previous['AdminUserRole'] || default_admin,
        'EnableDemoUsers' => if security[:demo_users_enabled].nil?
                               previous.fetch('EnableDemoUsers', false)
                             else
                               security[:demo_users_enabled] == true
                             end,
        'EnableGuestAccess' => if security[:guest_access_enabled].nil?
                                 previous.fetch('EnableGuestAccess', false)
                               else
                                 security[:guest_access_enabled] == true
                               end,
        'GuestUserRole' => if security[:guest_user_role].nil?
                             previous.fetch('GuestUserRole', '').to_s
                           else
                             security[:guest_user_role].to_s
                           end,
        'StrictMode' => if security[:strict_mode].nil?
                          previous.fetch('StrictMode', false)
                        else
                          security[:strict_mode] == true
                        end,
        'StrictPageUrlCheck' => if security[:strict_page_url_check].nil?
                                  previous.fetch('StrictPageUrlCheck', true)
                                else
                                  security[:strict_page_url_check] == true
                                end,
        'UserRoles' => IO::BsonCodec.build_array(roles, marker: 2),
        'DemoUsers' => IO::BsonCodec.build_array(
          Array(security[:demo_users]).map do |user|
            matches = previous_demo_users.fetch(user.fetch(:name).to_s, [])
            demo_user_doc(user, previous: matches.one? ? matches.first : {})
          end,
          marker: 2
        ),
        'FileDocumentAccess' => file_document_access,
        'ImageAccess' => image_access,
        'PasswordPolicySettings' => password_policy
      }
      document['SignInMicroflow'] = security[:sign_in_microflow].to_s unless security[:sign_in_microflow].nil?
      document
    end

    def project_access_container_doc(declarations, previous, type, entity_name)
      current = previous.is_a?(Hash) ? previous : {}
      if declarations.nil?
        return current unless current.empty?

        return access_container(type)
      end
      return access_container(type) if declarations.empty? && current.empty?

      declarations = declarations.map { resolve_access_edit(_1, "System.#{entity_name}") }
      ruby_project_access_container_doc(declarations, current, type, entity_name)
    end

    def user_role_doc(role, previous: {})
      id = role[:id].to_s
      guid = role[:guid].to_s
      module_roles = Array(role[:module_roles]).map(&:to_s)
      unless role[:exact_module_roles] == true || module_roles.any? { _1.start_with?('System.') }
        module_roles << (role[:admin] == true ? 'System.Administrator' : 'System.User')
      end
      previous.merge(
        '$ID' => id.empty? ? (previous['$ID'] || SecureRandom.uuid) : id,
        '$Type' => 'Security$UserRole',
        'Name' => role.fetch(:name),
        'Description' => role.fetch(:description, '').to_s,
        'CheckSecurity' => role.fetch(:check_security, true) == true,
        'GUID' => BSON::Binary.new(
          IO::BsonCodec.uuid_to_blob(guid.empty? ? (IO::BsonCodec.extract_id(previous['GUID']) || SecureRandom.uuid) : guid)
        ),
        'ManageableRoles' => IO::BsonCodec.build_array(
          Array(role[:manageable_roles]).map(&:to_s), marker: 1
        ),
        'ManageAllRoles' => role[:admin] == true,
        'ManageUsersWithoutRoles' => role.fetch(:manage_users_without_roles, false) == true,
        'ModuleRoles' => IO::BsonCodec.build_array(module_roles, marker: 1)
      )
    end

    def demo_user_doc(user, previous: {})
      previous.merge(
        '$ID' => user[:id].to_s.empty? ? (previous['$ID'] || SecureRandom.uuid) : user[:id].to_s,
        '$Type' => 'Security$DemoUserImpl',
        'UserName' => user.fetch(:name),
        'Password' => user.fetch(:password),
        'Entity' => user.fetch(:entity),
        'UserRoles' => IO::BsonCodec.build_array(user.fetch(:roles), marker: 1)
      )
    end

    def module_security_doc(roles, legacy: false)
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Security$ModuleSecurity',
        'ModuleRoles' => IO::BsonCodec.build_array(
          roles.map { module_role_doc(_1) }, marker: legacy ? 3 : 2
        )
      }
    end

    def module_role_doc(role)
      {
        '$ID' => role[:id].to_s.empty? ? SecureRandom.uuid : role[:id].to_s,
        '$Type' => 'Security$ModuleRole',
        'Name' => role.fetch(:name),
        'Description' => role.fetch(:description, '')
      }
    end

    def access_container(type)
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => type,
        'AccessRules' => IO::BsonCodec.build_array([])
      }
    end

    def form_action_doc(page, previous: nil, arguments: {})
      previous ||= {}
      settings = previous['FormSettings'] || {}
      {
        '$ID' => previous['$ID'] || SecureRandom.uuid,
        '$Type' => previous['$Type'] || 'Forms$FormAction',
        'DisabledDuringExecution' => false,
        'FormSettings' => {
          '$ID' => settings['$ID'] || SecureRandom.uuid,
          '$Type' => settings['$Type'] || 'Forms$FormSettings',
          'Form' => page.to_s,
          'ParameterMappings' => client_parameter_mapping_docs(
            arguments, handler: page, kind: :page
          ),
          'TitleOverride' => nil
        },
        'NumberOfPagesToClose2' => '',
        'PagesForSpecializations' => IO::BsonCodec.build_array([], marker: 2)
      }
    end

    def no_action_doc(disabled: false)
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$NoAction',
        'DisabledDuringExecution' => disabled
      }
    end

    # Newly inserted presentation widgets have no stored aliases to preserve.
    def editable_widget_doc(widget, module_name:)
      widget = deep_copy(widget)
      qualify_edit_widget_handlers!(widget, module_name)
      document = widget_doc(widget, module_name:)
      return legacy_widget_tree(document) if oldest_layout_contract?

      remove_redundant_caption_aliases!(document)
      document
    end

    # A handler named without its module belongs to the module of the page.
    def with_qualified_handlers(page, module_name)
      declared = deep_copy(page.slice(:widgets, :events))
      qualify_edit_widget_handlers!(declared, module_name)
      page.merge(declared)
    end

    def qualify_edit_widget_handlers!(value, module_name)
      case value
      when Hash
        Array(value[:events]).each do |event|
          if %w[page microflow nanoflow].include?(event[:kind].to_s) && !event.fetch(:handler).to_s.include?('.')
            event[:handler] = "#{module_name}.#{event.fetch(:handler)}"
          end
        end
        value.each_value { qualify_edit_widget_handlers!(_1, module_name) }
      when Array then value.each { qualify_edit_widget_handlers!(_1, module_name) }
      end
    end

    def remove_redundant_caption_aliases!(value)
      case value
      when Hash
        value.delete('Caption') if value['$Type'] == 'Forms$ActionButton' && value.key?('CaptionTemplate')
        value.each_value { remove_redundant_caption_aliases!(_1) }
      when Array then value.each { remove_redundant_caption_aliases!(_1) }
      end
    end

    def widget_doc(widget = nil, context_entity: nil, module_name: nil, **keyword_widget)
      widget ||= keyword_widget
      type = widget.fetch(:type).to_sym
      widget = qualify_page_widget_attribute(widget, context_entity)

      return snippet_call_doc(widget) if type == :snippet
      if type == :data_grid
        return pluggable_widget_doc(
          widget, data_grid2_descriptor, context_entity:, module_name:
        )
      end
      if %i[drop_down reference_selector].include?(type)
        return pluggable_widget_doc(
          widget, combo_box_descriptor, context_entity:, module_name:
        )
      end
      if type == :pluggable_widget
        options = widget.fetch(:options)
        return pluggable_widget_doc(widget, {
                                      id: options.fetch(:widget_id), name: options.fetch(:widget_name),
                                      studio_category: 'Custom', studio_pro_category: 'Custom'
                                    }, context_entity:, module_name:)
      end
      if type == :native_widget
        options = widget.fetch(:options)
        return deep_copy(options.fetch(:deep_structure)).merge(
          '$ID' => SecureRandom.uuid, '$Type' => options.fetch(:native_type),
          'Name' => widget.fetch(:name)
        )
      end
      return table_widget_doc(widget, context_entity:, module_name:) if type == :table
      return layout_grid_widget_doc(widget, context_entity:, module_name:) if type == :layout_grid
      return data_view_widget_doc(widget, context_entity:, module_name:) if type == :data_view
      if %i[
        file_manager image_uploader image_viewer menu_bar navigation_tree
        reference_set_selector navigation_list scroll_container sidebar_toggle
      ].include?(type)
        return legacy_semantic_widget_doc(widget)
      end

      options = widget.fetch(:options, {})
      doc = {
        '$ID' => SecureRandom.uuid,
        '$Type' => widget_storage_type(type),
        'Name' => widget.fetch(:name),
        'Appearance' => semantic_appearance_doc(options),
        'Class' => '',
        'Style' => ''
      }
      if type == :radio_button_group
        doc['AttributeRef'] = attribute_ref_doc(options[:attribute], entity: context_entity)
      elsif options[:attribute]
        doc['AttributePath'] = options[:attribute].to_s
      end
      doc['LabelText'] = text_doc(options[:caption]) if input_widget?(type) && options.key?(:caption)
      doc['Caption'] = text_doc(options[:caption]) if type == :button
      if type == :text
        doc['Appearance'] = semantic_appearance_doc(options)
        doc['Content'] = client_template_doc(
          options[:caption], parameters: options[:parameters], entity: context_entity
        )
      end
      doc['Appearance'] = semantic_appearance_doc(options) if %i[button container].include?(type)
      doc.merge!(modern_widget_properties(type, options, context_entity:))

      if type == :tab_control
        pages = tab_pages(options[:tabs], context_entity:, module_name:)
        doc['TabPages'] = IO::BsonCodec.build_array(pages)
        doc['DefaultPagePointer'] = pages.first&.fetch('$ID', nil)
      end

      if type == :container
        children = Array(widget[:children]).map { widget_doc(_1, context_entity:, module_name:) }
        doc['Widgets'] = IO::BsonCodec.build_array(children)
        doc['Class'] = options[:class].to_s if options[:class]
      end

      widget.fetch(:events, []).each do |event|
        field = event_property(event.fetch(:event))
        field = 'OnClickAction' if type == :container && field == 'Action'
        doc[field] = client_action_doc(event)
      end
      RubyApp::PageEditTranslations::FIELDS.each_key do |key|
        next unless options.key?(key.to_sym)

        RubyApp::PageEditTranslations.apply(doc, key, {}, stringify_keys(options.fetch(key.to_sym)))
      end
      doc
    end

    def qualify_page_widget_attribute(widget, context_entity)
      type = widget.fetch(:type).to_sym
      return widget unless input_widget?(type) || type == :drop_down

      attribute = widget.dig(:options, :attribute)
      return widget unless attribute

      qualified = qualified_attribute_identifier(attribute, context_entity)
      options = widget.fetch(:options, {}).merge(attribute: qualified)
      widget.merge(options:)
    end

    def page_context_entity(page, module_name)
      source = page[:data_source]
      return source[:entity].to_s unless source&.dig(:entity).to_s.empty?

      entity = flow_return_entity(source&.dig(:name), module_name)
      return entity if entity

      data_view_source = first_data_view_source(page.fetch(:widgets, []))
      return data_view_source[:entity].to_s unless data_view_source&.dig(:entity).to_s.empty?

      entity = flow_return_entity(data_view_source&.dig(:name), module_name)
      return entity if entity

      attributes = simple_page_attributes(page.fetch(:widgets, []))
      return if attributes.empty?

      matching = module_entities(module_name).select do |candidate|
        names = candidate.fetch(:attributes, []).map { _1.fetch(:name).to_s }
        (attributes - names).empty?
      end
      return unless matching.one?

      "#{module_name}.#{matching.first.fetch(:name)}"
    end

    def simple_page_attributes(widgets)
      Array(widgets).flat_map do |widget|
        type = widget.fetch(:type).to_sym
        attribute = widget.dig(:options, :attribute).to_s
        own = if (input_widget?(type) || type == :drop_down) &&
                 !attribute.empty? && !attribute.include?('.') && !attribute.include?('/')
                [attribute]
              else
                []
              end
        nested = direct_widget_children(widget)
        nested.concat(
          Array(widget.dig(:options, :rows)).flat_map do |row|
            Array(row[:cells]).flat_map { Array(_1[:widgets]) } +
              Array(row[:columns]).flat_map { Array(_1[:widgets]) }
          end
        )
        own + simple_page_attributes(nested)
      end.uniq
    end

    def first_data_view_source(widgets)
      Array(widgets).each do |widget|
        return symbolize_data_view_value(widget.dig(:options, :source)) if
          widget.fetch(:type).to_sym == :data_view

        nested = direct_widget_children(widget)
        source = first_data_view_source(nested)
        return source if source
      end
      nil
    end

    def direct_widget_children(widget)
      regions = widget[:regions]
      region_widgets = regions.is_a?(Hash) ? regions.values.flat_map { Array(_1) } : []

      (
        Array(widget[:children]) +
        Array(widget[:slots]).flat_map { Array(_1[:widgets]) } +
        Array(widget[:body]) +
        Array(widget[:footer]) +
        region_widgets
      ).uniq
    end

    def flow_return_entity(name, module_name)
      return if name.to_s.empty?

      owner_name, flow_name = qualified_artifact_parts(name, module_name)
      owner = @definition.fetch(:modules, []).find { _1.fetch(:name).to_s == owner_name }
      flow = Array(owner&.fetch(:microflows, [])).find { _1.fetch(:name).to_s == flow_name }
      return unless flow

      entity = object_entity_type(flow[:return_type], owner_name)
      return entity if entity

      variables = flow_variable_entities(flow[:body], flow[:parameters], owner_name)
      variables[flow[:return_variable_name].to_s]
    end

    def qualified_artifact_parts(name, module_name)
      value = name.to_s
      value.include?('.') ? value.split('.', 2) : [module_name.to_s, value]
    end

    def module_entities(module_name)
      mod = @definition.fetch(:modules, []).find { _1.fetch(:name).to_s == module_name.to_s }
      Array(mod&.fetch(:entities, []))
    end

    def deep_copy(value)
      case value
      when Hash then value.to_h { |key, item| [key, deep_copy(item)] }
      when Array then value.map { deep_copy(_1) }
      else value
      end
    end

    def snippet_call_doc(widget)
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Forms$SnippetCallWidget',
        'Name' => widget.fetch(:name),
        'Appearance' => semantic_appearance_doc(widget.fetch(:options, {})), 'TabIndex' => 0,
        'FormCall' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Forms$SnippetCall',
          'Form' => widget.dig(:options, :snippet).to_s,
          'ParameterMappings' => client_parameter_mapping_docs(
            widget.dig(:options, :arguments) || {}, handler: widget.dig(:options, :snippet), kind: :snippet
          )
        }
      }
    end

    def input_widget?(type)
      %i[text_box number_input text_area check_box date_picker radio_button_group]
        .include?(type.to_sym)
    end

    def widget_storage_type(type)
      {
        button: 'Forms$ActionButton',
        text_box: 'Forms$TextBox',
        number_input: 'Forms$TextBox',
        text_area: 'Forms$TextArea',
        check_box: 'Forms$CheckBox',
        date_picker: 'Forms$DatePicker',
        radio_button_group: 'Forms$RadioButtonGroup',
        text: 'Forms$DynamicText',
        page_title: 'Forms$Title',
        static_image: 'Forms$StaticImageViewer',
        file_manager: 'Forms$FileManager',
        image_viewer: 'Forms$ImageViewer',
        image_uploader: 'Forms$ImageUploader',
        menu_bar: 'Forms$MenuBar',
        navigation_tree: 'Forms$NavigationTree',
        reference_set_selector: 'Forms$ReferenceSetSelector',
        navigation_list: 'Forms$NavigationList',
        scroll_container: 'Forms$ScrollContainer',
        sidebar_toggle: 'Forms$SidebarToggleButton',
        tab_control: 'Forms$TabControl',
        container: 'Forms$DivContainer',
        placeholder: 'Forms$Placeholder'
      }.fetch(type.to_sym)
    end

    def legacy_semantic_widget_doc(widget)
      type = widget.fetch(:type).to_sym
      options = widget.fetch(:options, {})
      common = {
        '$ID' => SecureRandom.uuid, '$Type' => widget_storage_type(type),
        'Name' => widget.fetch(:name), 'Appearance' => semantic_appearance_doc(options),
        'TabIndex' => options.fetch(:tab_index, 0).to_i
      }
      case type
      when :sidebar_toggle
        common.merge('CaptionTemplate' => client_template_doc(options.fetch(:caption, 'Menu')),
                     'ButtonStyle' => options.fetch(:button_style, :default).to_s.capitalize,
                     'Tooltip' => text_doc(options.fetch(:tooltip, '')),
                     'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
                     'Icon' => nil, 'RenderType' => 'Button')
      when :file_manager then common.merge(file_manager_widget_fields(options))
      when :image_viewer then common.merge(image_viewer_widget_fields(widget, options))
      when :image_uploader then common.merge(image_uploader_widget_fields(options))
      when :menu_bar, :navigation_tree then common.merge(menu_widget_fields(options))
      when :reference_set_selector then common.merge(reference_set_selector_widget_fields(options))
      when :navigation_list
        common.merge(
          'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
          'Items' => IO::BsonCodec.build_array([], marker: 2)
        )
      when :scroll_container then common.merge(scroll_container_widget_fields(options))
      end
    end

    def image_viewer_widget_fields(widget, options)
      click = Array(widget[:events]).find { _1.fetch(:event).to_sym == :on_click }
      {
        'AlternativeText' => client_template_doc(options.fetch(:alternative_text, '')),
        'ClickAction' => click ? client_action_doc(click) : no_action_doc(disabled: true),
        'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
        'DataSource' => {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$ImageViewerSource',
          'EntityRef' => {
            '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$DirectEntityRef',
            'Entity' => options.fetch(:entity).to_s
          },
          'ForceFullObjects' => options[:force_full_objects] == true,
          'SourceVariable' => nil
        },
        'DefaultImage' => options.fetch(:default_image, '').to_s,
        'Height' => options.fetch(:height, 100).to_i,
        'HeightUnit' => camelized_enum(options.fetch(:height_unit, :auto)),
        'NativeAccessibilitySettings' => nil,
        'OnClickEnlarge' => options[:on_click_enlarge] == true,
        'Responsive' => options.fetch(:responsive, true) == true,
        'ShowAsThumbnail' => options[:show_as_thumbnail] == true,
        'Width' => options.fetch(:width, 100).to_i,
        'WidthUnit' => camelized_enum(options.fetch(:width_unit, :auto))
      }
    end

    def image_uploader_widget_fields(options)
      width = options.fetch(:thumbnail_width, 100).to_i
      height = options.fetch(:thumbnail_height, 75).to_i
      {
        'AllowedExtensions' => options.fetch(:allowed_extensions, '').to_s,
        'ConditionalEditabilitySettings' => nil,
        'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
        'Editable' => camelized_enum(options.fetch(:editable, :always)),
        'LabelTemplate' => client_template_doc(options.fetch(:caption, '')),
        'MaxFileSize' => options.fetch(:max_file_size, 5).to_i,
        'ScreenReaderLabel' => nil,
        'ThumbnailSize' => "#{width.positive? ? width : 100};#{height.positive? ? height : 75}"
      }
    end

    def menu_widget_fields(options)
      if options[:navigation_profile]
        return { 'MenuSource' => { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$NavigationSource',
                                   'NavigationProfile' => options.fetch(:navigation_profile).to_s } }
      end

      {
        'MenuSource' => {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$MenuDocumentSource',
          'Menu' => options.fetch(:menu).to_s
        }
      }
    end

    def file_manager_widget_fields(options)
      {
        'AllowedExtensions' => options.fetch(:allowed_extensions, '').to_s,
        'ConditionalEditabilitySettings' => nil,
        'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
        'Editable' => camelized_enum(options.fetch(:editable, :always)),
        'LabelTemplate' => nil, 'MaxFileSize' => options.fetch(:max_file_size, 5).to_i,
        'ScreenReaderLabel' => nil,
        'ShowFileInBrowser' => options[:show_file_in_browser] == true,
        'Type' => camelized_enum(options.fetch(:mode, :both))
      }
    end

    def reference_set_selector_widget_fields(options)
      {
        'Columns' => IO::BsonCodec.build_array([], marker: 2),
        'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
        'ConstrainedByRefs' => IO::BsonCodec.build_array([], marker: 2),
        'ControlBar' => nil, 'DataSource' => nil,
        'DefaultButtonTrigger' => 'Double',
        'IsControlBarVisible' => options.fetch(:control_bar, true) == true,
        'NumberOfRows' => options.fetch(:number_of_rows, 20).to_i,
        'OnChangeAction' => no_action_doc,
        'RefreshTime' => 0, 'SelectFirst' => options[:select_first] == true,
        'SelectableXPathConstraint' => options.fetch(:selectable_xpath, '').to_s,
        'SelectionMode' => camelized_enum(options.fetch(:selection, :multi)),
        'ShowEmptyRows' => options[:show_empty_rows] == true,
        'ShowPagingBar' => camelized_enum(options.fetch(:paging, :yes_with_total_count)),
        'TooltipForm' => '', 'WidthUnit' => camelized_enum(options.fetch(:width_unit, :weight))
      }
    end

    def scroll_container_widget_fields(options)
      {
        'Alignment' => camelized_enum(options.fetch(:alignment, :center)),
        'Bottom' => nil, 'CenterRegion' => nil,
        'LayoutMode' => camelized_enum(options.fetch(:layout_mode, :headline)),
        'Left' => nil, 'NativeHideScrollbars' => options[:hide_scrollbars] == true,
        'Right' => nil,
        'ScrollBehavior' => camelized_enum(options.fetch(:scroll_behavior, :per_region)),
        'Top' => nil, 'Width' => options.fetch(:width, 0).to_i,
        'WidthMode' => camelized_enum(options.fetch(:width_mode, :auto))
      }
    end

    def camelized_enum(value)
      value.to_s.split('_').map!(&:capitalize).join
    end

    def table_widget_doc(widget, context_entity: nil, module_name: nil)
      options = widget.fetch(:options, {})
      rows = Array(options[:rows])
      cells = []
      row_docs = rows.map.with_index do |row, row_index|
        cursor = 0
        Array(row[:cells]).each do |cell|
          column = cell.fetch(:column, cursor).to_i
          colspan = [cell.fetch(:colspan, 1).to_i, 1].max
          rowspan = [cell.fetch(:rowspan, 1).to_i, 1].max
          cells << {
            '$ID' => SecureRandom.uuid, '$Type' => 'Forms$DbTableCell',
            'Appearance' => semantic_appearance_doc(cell.fetch(:options, {})),
            'Height' => rowspan, 'IsHeader' => cell[:header] == true,
            'LeftColumnIndex' => column, 'TopRowIndex' => row_index,
            'Widgets' => IO::BsonCodec.build_array(
              Array(cell[:widgets]).map { widget_doc(_1, context_entity:, module_name:) }, marker: 2
            ),
            'Width' => colspan
          }
          cursor = column + colspan
        end
        {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$TableRow',
          'Appearance' => semantic_appearance_doc(row.fetch(:options, {})),
          'ConditionalVisibilitySettings' => conditional_visibility_doc(row.dig(:options, :visible))
        }
      end
      columns = Array(options[:columns]).map do |column|
        {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$TableColumn',
          'Value' => column.fetch(:width, 0).to_i
        }
      end
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$Table',
        'Appearance' => semantic_appearance_doc(options),
        'Cells' => IO::BsonCodec.build_array(cells, marker: 2),
        'ColumnWidths' => IO::BsonCodec.build_array(columns, marker: 2),
        'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
        'Name' => widget.fetch(:name),
        'Rows' => IO::BsonCodec.build_array(row_docs, marker: 2),
        'TabIndex' => options.fetch(:tab_index, 0).to_i,
        'WidthUnit' => options.fetch(:width_unit, :weight).to_s.capitalize
      }
    end

    def layout_grid_widget_doc(widget, context_entity: nil, module_name: nil)
      options = widget.fetch(:options, {})
      rows = Array(options[:rows]).map do |row|
        row_options = row.fetch(:options, {})
        columns = Array(row[:columns]).map do |column|
          column_options = column.fetch(:options, {})
          {
            '$ID' => SecureRandom.uuid, '$Type' => 'Forms$LayoutGridColumn',
            'Appearance' => semantic_appearance_doc(column_options),
            'PhoneWeight' => layout_grid_weight_value(column_options.fetch(:phone, :grow)),
            'PreviewWidth' => -1,
            'TabletWeight' => layout_grid_weight_value(column_options.fetch(:tablet, :grow)),
            'VerticalAlignment' => layout_grid_enum_value(
              column_options.fetch(:vertical_alignment, :none)
            ),
            'Weight' => layout_grid_weight_value(column_options.fetch(:desktop, :grow)),
            'Widgets' => IO::BsonCodec.build_array(
              Array(column[:widgets]).map { widget_doc(_1, context_entity:, module_name:) }, marker: 2
            )
          }
        end
        {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$LayoutGridRow',
          'Appearance' => semantic_appearance_doc(row_options),
          'Columns' => IO::BsonCodec.build_array(columns, marker: 2),
          'ConditionalVisibilitySettings' => conditional_visibility_doc(row_options[:visible]),
          'HorizontalAlignment' => layout_grid_enum_value(
            row_options.fetch(:horizontal_alignment, :none)
          ),
          'SpacingBetweenColumns' => row_options.fetch(:gutters, true) == true,
          'VerticalAlignment' => layout_grid_enum_value(
            row_options.fetch(:vertical_alignment, :none)
          )
        }
      end
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$LayoutGrid',
        'Appearance' => semantic_appearance_doc(options),
        'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
        'Name' => widget.fetch(:name),
        'Rows' => IO::BsonCodec.build_array(rows, marker: 2),
        'TabIndex' => options.fetch(:tab_index, 0).to_i,
        'Width' => options.fetch(:width, :full).to_sym == :fixed ? 'FixedWidth' : 'FullWidth'
      }
    end

    def data_view_widget_doc(widget, context_entity: nil, module_name: nil)
      options = widget.fetch(:options, {})
      source = symbolize_data_view_value(options.fetch(:source))
      source = qualify_data_view_source(source, module_name)
      child_entity = data_view_source_entity(source) || context_entity
      body = Array(widget[:body]).map do |child|
        widget_doc(child, context_entity: child_entity, module_name:)
      end
      footer = Array(widget[:footer]).map do |child|
        widget_doc(child, context_entity: child_entity, module_name:)
      end
      native = deep_copy(options.fetch(:unknown_native, {}))
      native.merge(
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$DataView',
        'Appearance' => data_view_appearance_doc(options),
        'ConditionalEditabilitySettings' => data_view_condition_doc(
          options[:editability], type: 'Forms$ConditionalEditabilitySettings'
        ),
        'ConditionalVisibilitySettings' => data_view_condition_doc(
          options[:visibility], type: 'Forms$ConditionalVisibilitySettings'
        ),
        'DataSource' => data_view_source_doc(source),
        'Editability' => data_view_enum_value(options.fetch(:editable, :always)),
        'FooterWidgets' => IO::BsonCodec.build_array(footer, marker: 2),
        'LabelWidth' => options.fetch(:label_width, 0).to_i,
        'Name' => widget.fetch(:name),
        'NoEntityMessage' => text_doc(options.fetch(:no_entity_message, '')),
        'ReadOnlyStyle' => data_view_enum_value(options.fetch(:read_only_style, :control)),
        'ShowFooter' => options.fetch(:show_footer, true) == true,
        'TabIndex' => options.fetch(:tab_index, 0).to_i,
        'Widgets' => IO::BsonCodec.build_array(body, marker: 2)
      )
    end

    def data_view_appearance_doc(options)
      semantic_appearance_doc(options).merge(
        'DesignProperties' => IO::BsonCodec.build_array(
          Array(options[:design_properties]).map { data_view_design_property_doc(_1) }, marker: 3
        )
      )
    end

    def data_view_design_property_doc(value)
      semantic = symbolize_data_view_value(value)
      return value unless semantic.is_a?(Hash) && semantic.key?(:key)

      nested = semantic[:properties]
      option = semantic[:option]
      return value if option.nil? && !nested.is_a?(Array) && semantic[:toggle] != true

      property_value = {
        '$ID' => semantic[:value_id].to_s.empty? ? SecureRandom.uuid : semantic[:value_id].to_s
      }
      if nested.is_a?(Array)
        property_value.merge!(
          '$Type' => 'Forms$CompoundDesignPropertyValue',
          'Properties' => IO::BsonCodec.build_array(
            nested.map { data_view_design_property_doc(_1) }, marker: 2
          )
        )
      elsif semantic[:toggle] == true
        property_value['$Type'] = 'Forms$ToggleDesignPropertyValue'
      else
        property_value.merge!(
          '$Type' => 'Forms$OptionDesignPropertyValue', 'Option' => option.to_s
        )
      end
      {
        '$ID' => semantic[:id].to_s.empty? ? SecureRandom.uuid : semantic[:id].to_s,
        '$Type' => 'Forms$DesignPropertyValue', 'Key' => semantic.fetch(:key).to_s,
        'Value' => property_value
      }
    end

    def data_view_condition_doc(raw_condition, type:)
      return nil unless raw_condition

      condition = symbolize_data_view_value(raw_condition)
      native = deep_copy(condition.fetch(:unknown_native, {}))
      native.merge(
        '$ID' => SecureRandom.uuid, '$Type' => type,
        'Attribute' => condition.fetch(:attribute, '').to_s,
        'Conditions' => IO::BsonCodec.build_array(
          Array(condition[:conditions]).map { data_view_attribute_condition_doc(_1) }, marker: 2
        ),
        'Expression' => condition.fetch(:expression, '').to_s,
        'IgnoreSecurity' => condition[:ignore_security] == true,
        'ModuleRoles' => IO::BsonCodec.build_array(Array(condition[:roles]).map(&:to_s), marker: 1),
        'SourceVariable' => data_view_page_variable_doc(condition[:source_variable])
      )
    end

    # Attribute values from the DSL pairs gain the identity of a model document.
    def data_view_attribute_condition_doc(condition)
      { '$ID' => SecureRandom.uuid, '$Type' => 'Enumerations$Condition' }.merge(condition.transform_keys(&:to_s))
    end

    def data_view_source_entity(source)
      return source[:entity].to_s unless source[:entity].to_s.empty?

      Array(source[:steps]).last&.fetch(:entity, nil).to_s.then { _1.empty? ? nil : _1 }
    end

    def qualify_data_view_source(source, module_name)
      return source unless %i[microflow nanoflow].include?(source.fetch(:kind).to_sym)
      return source if source[:name].to_s.include?('.') || module_name.to_s.empty?

      source.merge(name: "#{module_name}.#{source.fetch(:name)}")
    end

    def data_view_enum_value(value)
      value.to_s.split('_').map(&:capitalize).join
    end

    def symbolize_data_view_value(value)
      case value
      when Hash
        value.to_h do |key, item|
          normalized = key.respond_to?(:to_sym) ? key.to_sym : key
          [normalized, symbolize_data_view_value(item)]
        end
      when Array then value.map { symbolize_data_view_value(_1) }
      else value
      end
    end

    def layout_grid_weight_value(value)
      return -1 if value.to_s == 'grow'
      return -2 if value.to_s == 'auto'

      weight = Integer(value)
      return weight if (1..12).cover?(weight) || [-1, -2].include?(weight)

      raise ArgumentError, 'layout grid weight must be 1..12, :grow, or :auto'
    end

    def layout_grid_enum_value(value)
      value.to_s.capitalize
    end

    def semantic_appearance_doc(options)
      appearance_doc(options[:class]).merge(
        'DynamicClasses' => options[:dynamic_class].to_s,
        'Style' => options[:style].to_s
      )
    end

    def conditional_visibility_doc(expression)
      return nil if expression.to_s.empty?

      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$ConditionalVisibilitySettings',
        'Attribute' => '', 'Conditions' => IO::BsonCodec.build_array([], marker: 2),
        'Expression' => expression.to_s, 'IgnoreSecurity' => false,
        'ModuleRoles' => IO::BsonCodec.build_array([], marker: 1), 'SourceVariable' => nil
      }
    end

    def data_grid2_descriptor
      {
        id: 'com.mendix.widget.web.datagrid.Datagrid', name: 'Data grid 2',
        studio_category: 'Data Containers', studio_pro_category: 'Data containers'
      }
    end

    # A project created outside Studio Pro may not have the pluggable-widget
    # package available yet. These standard-shaped fallback fields preserve
    # the concise Ruby projection until Studio Pro can hydrate the widget.
    def configure_fallback_data_grid!(doc, options)
      entity = options[:entity].to_s
      columns = Array(options[:columns]).map do |column|
        attribute = column[:attribute].to_s
        attribute = "#{entity}.#{attribute}" if !entity.empty? && !attribute.empty? && !attribute.include?('.')
        {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$DataGridColumn',
          'Name' => column[:name].to_s,
          'AttributeRef' => attribute_ref_doc(attribute),
          'Caption' => text_doc(column[:caption] || column[:name])
        }
      end
      toolbar = Array(options.dig(:toolbar, :buttons)).map do |button|
        kind = { new: 'New', delete: 'Delete', search: 'Search', export: 'ExportToExcel' }
               .fetch(button[:type].to_sym)
        {
          '$ID' => SecureRandom.uuid, '$Type' => "Forms$Grid#{kind}Button",
          'Caption' => text_doc(button[:caption].to_s)
        }
      end
      doc['DataSource'] = {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$DatabaseSource', 'Entity' => entity
      }
      doc['Columns'] = IO::BsonCodec.build_array(columns)
      doc['ToolBar'] = {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$GridControlBar',
        'Buttons' => IO::BsonCodec.build_array(toolbar)
      }
      doc
    end

    def configure_fallback_combo_box!(doc, options)
      doc['AttributePath'] = options[:attribute].to_s if options[:attribute]
      doc['LabelText'] = text_doc(options[:caption]) if options.key?(:caption)
      doc['SelectorType'] = options[:__kind].to_sym == :reference_selector ? 'Reference' : 'Enumeration'
      doc['DisplayAttribute'] = options[:display_attribute].to_s if options[:display_attribute]
      doc
    end

    def combo_box_descriptor
      {
        id: 'com.mendix.widget.web.combobox.Combobox', name: 'Combo box',
        studio_category: 'Input Widgets', studio_pro_category: 'Input widgets'
      }
    end

    def pluggable_widget_doc(
      widget, descriptor = nil, context_entity: nil, module_name: nil,
      id: nil, name: nil, studio_category: nil, studio_pro_category: nil
    )
      descriptor ||= {
        id:, name:, studio_category:, studio_pro_category:
      }
      definition = WidgetPackage.find(File.dirname(@path), descriptor.fetch(:id))
      validate_official_data_grid2_contract!(widget, descriptor, definition)
      if definition
        type, object = WidgetPackage.template(definition)
      else
        object_type_id = SecureRandom.uuid
        object = {
          '$ID' => SecureRandom.uuid, '$Type' => 'CustomWidgets$WidgetObject',
          'Properties' => IO::BsonCodec.build_array([], marker: 2),
          'TypePointer' => object_type_id
        }
        type = {
          '$ID' => SecureRandom.uuid, '$Type' => 'CustomWidgets$CustomWidgetType',
          'HelpUrl' => '',
          'ObjectType' => {
            '$ID' => object_type_id, '$Type' => 'CustomWidgets$WidgetObjectType',
            'PropertyTypes' => IO::BsonCodec.build_array([], marker: 2)
          },
          'OfflineCapable' => true, 'StudioCategory' => descriptor.fetch(:studio_category),
          'StudioProCategory' => descriptor.fetch(:studio_pro_category),
          'SupportedPlatform' => 'Web', 'WidgetDescription' => '',
          'WidgetId' => descriptor.fetch(:id), 'WidgetName' => descriptor.fetch(:name),
          'WidgetNeedsEntityContext' => false, 'WidgetPluginWidget' => true
        }
      end
      widget_options = widget.fetch(:options, {}).merge(
        __kind: widget.fetch(:type), __slots: widget.fetch(:slots, []),
        __context_entity: context_entity, __module_name: module_name
      )
      doc = {
        '$ID' => SecureRandom.uuid, '$Type' => 'CustomWidgets$CustomWidget',
        'Appearance' => semantic_appearance_doc(widget.fetch(:options, {})),
        'ConditionalEditabilitySettings' => nil,
        'ConditionalVisibilitySettings' => conditional_visibility_doc(widget.dig(:options, :visible)),
        'Editable' => 'Always', 'LabelTemplate' => nil, 'Name' => widget.fetch(:name),
        'Object' => object,
        'TabIndex' => 0,
        'Type' => type,
        '__mxrb_widget_options' => widget_options
      }
      options = doc.fetch('__mxrb_widget_options')
      type['SupportedPlatform'] = options[:platform].to_s if options[:platform]
      configure_data_grid2!(doc, options) if descriptor.fetch(:id) == data_grid2_descriptor[:id]
      configure_combo_box!(doc, options) if descriptor.fetch(:id) == combo_box_descriptor[:id]
      configure_pluggable_widget!(doc, options) if widget.fetch(:type) == :pluggable_widget && definition
      if definition.nil? && descriptor.fetch(:id) == data_grid2_descriptor[:id]
        configure_fallback_data_grid!(doc, options)
      end
      if definition.nil? && descriptor.fetch(:id) == combo_box_descriptor[:id]
        configure_fallback_combo_box!(doc, options)
      end
      widget.fetch(:events, []).each do |event|
        if descriptor.fetch(:id) == data_grid2_descriptor[:id] && event.fetch(:event).to_sym == :on_change
          property = custom_widget_properties(doc)['onSelectionChange']
          if property
            property['Value']['Action'] = client_action_doc(event)
          else
            doc[event_property(event.fetch(:event))] = client_action_doc(event)
          end
        else
          doc[event_property(event.fetch(:event))] = client_action_doc(event)
        end
      end
      doc
    end

    def validate_official_data_grid2_contract!(widget, descriptor, definition)
      return unless definition && descriptor.fetch(:id) == data_grid2_descriptor[:id]

      toolbar = Array(widget.dig(:options, :toolbar, :buttons))
      unless toolbar.empty?
        raise ValidationError,
              'Data Grid 2 toolbar buttons are not portable to the official widget schema; ' \
              'use explicit page buttons or a pluggable widget'
      end
      return unless widget.fetch(:events, []).any? { _1.fetch(:event).to_sym == :on_change }

      raise ValidationError,
            'Data Grid 2 on_change is not certified against the official widget schema; ' \
            'use an explicit action button to call the nanoflow or microflow'
    end

    def modern_widget_properties(type, options, context_entity: nil)
      case type.to_sym
      when :text
        {
          'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
          'NativeAccessibilitySettings' => nil,
          'NativeTextStyle' => 'Text', 'RenderMode' => 'Text', 'TabIndex' => 0
        }
      when :container
        {
          'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
          'NativeAccessibilitySettings' => nil,
          'OnClickAction' => no_action_doc(disabled: true), 'RenderMode' => 'Div',
          'ScreenReaderHidden' => false, 'TabIndex' => 0
        }
      when :button
        {
          'Action' => no_action_doc(disabled: true), 'AriaRole' => 'Button',
          'ButtonStyle' => camelized_enum(options.fetch(:button_style, 'Default')),
          'CaptionTemplate' => client_template_doc(
            options[:caption], parameters: options[:parameters], entity: context_entity
          ),
          'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]), 'Icon' => nil,
          'NativeAccessibilitySettings' => nil, 'RenderType' => 'Button', 'TabIndex' => 0,
          'Tooltip' => text_doc('')
        }
      when :text_box, :number_input then text_box_properties(options)
      when :text_area               then text_area_properties(options)
      when :check_box                then check_box_properties(options)
      when :date_picker              then date_picker_properties(options)
      when :radio_button_group
        editable_widget_properties(options).tap do |properties|
          properties.delete('NativeAccessibilitySettings')
          properties['RenderHorizontal'] = options[:horizontal] == true
        end
      when :page_title
        {
          'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
          'NativeAccessibilitySettings' => nil, 'TabIndex' => 0
        }
      when :static_image
        {
          'AlternativeText' => client_template_doc(options[:alternative_text]),
          'ClickAction' => no_action_doc(disabled: true),
          'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
          'Height' => options.fetch(:height, 0).to_i,
          'HeightUnit' => options.fetch(:height_unit, :pixels).to_s.capitalize,
          'Image' => options.fetch(:image).to_s,
          'NativeAccessibilitySettings' => nil,
          'Responsive' => options.fetch(:responsive, true) == true,
          'TabIndex' => 0, 'Width' => options.fetch(:width, 0).to_i,
          'WidthUnit' => options.fetch(:width_unit, :pixels).to_s.capitalize
        }
      when :tab_control
        {
          'ActivePageAttributeRef' => nil, 'ActivePageOnChangeAction' => no_action_doc,
          'ActivePageSourceVariable' => nil, 'ConditionalVisibilitySettings' => nil,
          'TabIndex' => 0
        }
      else {}
      end
    end

    def text_box_properties(options)
      editable_widget_properties(options).merge(
        'Autocomplete' => true, 'AutocompletePurpose' => 'On', 'AutoFocus' => false,
        'FormattingInfo' => formatting_info_doc, 'InputMask' => '', 'IsPasswordBox' => options.fetch(:password, false),
        'KeyboardType' => 'Default', 'MaxLengthCode' => options.fetch(:max_length, options[:source_variable] ? 0 : -1),
        'OnEnterKeyPressAction' => no_action_doc, 'PlaceholderTemplate' => client_template_doc(options.fetch(:placeholder, '')),
        'SubmitBehaviour' => 'OnEndEditing', 'SubmitOnInputDelay' => 300
      )
    end

    def text_area_properties(options)
      editable_widget_properties(options).merge(
        'AutoFocus' => false, 'CounterMessage' => text_doc(''),
        'MaxLengthCode' => -1, 'NumberOfLines' => options.fetch(:lines, 5),
        'PlaceholderTemplate' => client_template_doc('')
      )
    end

    def check_box_properties(options)
      editable_widget_properties(options).merge(
        'LabelPosition' => 'Default', 'NativeRenderMode' => 'Switch'
      )
    end

    def date_picker_properties(options)
      editable_widget_properties(options).merge(
        'AutoFocus' => false, 'FormattingInfo' => formatting_info_doc,
        'PlaceholderTemplate' => client_template_doc('')
      )
    end

    def editable_widget_properties(options)
      {
        'AriaRequired' => options.fetch(:aria_required, false), 'AttributeRef' => attribute_ref_doc(options[:attribute]),
        'ConditionalEditabilitySettings' => nil,
        'ConditionalVisibilitySettings' => conditional_visibility_doc(options[:visible]),
        'Editable' => 'Always', 'LabelTemplate' => client_template_doc(options[:caption]),
        'NativeAccessibilitySettings' => nil,
        'OnChangeAction' => no_action_doc, 'OnEnterAction' => no_action_doc,
        'OnLeaveAction' => no_action_doc, 'ReadOnlyStyle' => 'Inherit',
        'ScreenReaderLabel' => options[:aria_label] ? client_template_doc(options[:aria_label]) : nil,
        'SourceVariable' => data_view_page_variable_doc(options[:source_variable]), 'TabIndex' => options.fetch(:tab_index, 0),
        'Validation' => widget_validation_doc
      }
    end

    def attribute_ref_doc(attribute, entity: nil)
      identifier = qualified_attribute_identifier(attribute, entity)
      return nil unless identifier

      {
        '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$AttributeRef',
        'Attribute' => identifier, 'EntityRef' => nil
      }
    end

    def qualified_attribute_identifier(attribute, entity = nil)
      value = attribute.to_s
      return if value.empty?

      value = value.tr('/', '.')
      return value if value.split('.').size >= 3
      return unless entity

      entity_name = qualified_entity_name(entity)
      return unless entity_name
      if value.include?('.') && value.split('.').first == entity_name.split('.').last
        return "#{entity_name.split('.').first}.#{value}"
      end
      return if value.include?('.')

      "#{declaring_entity(entity_name, value)}.#{value}"
    end

    # The entity that declares an attribute: the entity itself or the nearest
    # generalization that does, among the declared entities and the System
    # domain; the entity itself when none is known to.
    def declaring_entity(entity_name, attribute)
      current = entity_name
      seen = []
      while current && !seen.include?(current)
        return current if declared_attributes(current).include?(attribute)

        seen << current
        current = declared_generalizations[current]
      end
      entity_name
    end

    def declared_attributes(entity_name)
      return Runtime::SystemDomain::ATTRIBUTES.fetch(entity_name, []).map(&:first) if entity_name.start_with?('System.')

      declared_entities.dig(entity_name, :attributes) || []
    end

    def declared_generalizations
      @declared_generalizations ||= declared_entities.filter_map do |name, entity|
        target = entity.dig(:generalization, :target).to_s
        [name, target] unless target.empty?
      end.to_h
    end

    def declared_entities
      @declared_entities ||= Array(@definition[:modules]).flat_map do |mod|
        Array(mod[:entities]).map do |entity|
          ["#{mod.fetch(:name)}.#{entity.fetch(:name)}",
           { attributes: Array(entity[:attributes]).map { _1.fetch(:name).to_s }, generalization: entity[:generalization] }]
        end
      end.to_h
    end

    def qualified_entity_name(entity, module_name = nil)
      value = entity.to_s
      return if value.empty?
      return value if value.include?('.')
      return unless module_name

      "#{module_name}.#{value}"
    end

    def formatting_info_doc
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$FormattingInfo',
        'CustomDateFormat' => '', 'DateFormat' => 'Date', 'DecimalPrecision' => 2,
        'EnumFormat' => 'Text', 'GroupDigits' => false
      }
    end

    def widget_validation_doc
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$WidgetValidation',
        'Expression' => '', 'Message' => text_doc('')
      }
    end

    def tab_pages(tabs, context_entity: nil, module_name: nil)
      Array(tabs).map do |tab|
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Forms$TabPage',
          'Name' => tab.fetch(:name),
          'Caption' => text_doc(tab[:caption].to_s),
          'Widgets' => IO::BsonCodec.build_array(
            Array(tab[:widgets]).map { widget_doc(_1, context_entity:, module_name:) }, marker: 2
          )
        }
      end
    end

    def event_property(event)
      {
        on_change: 'OnChangeAction', on_click: 'Action',
        on_enter: 'OnEnterAction', on_leave: 'OnLeaveAction',
        on_submit: 'Action', on_load: 'OnLoadAction'
      }.fetch(event.to_sym)
    end

    def client_action_doc(event)
      document = client_action_base_doc(event)
      options = symbolize_data_view_value(event.fetch(:settings, {}))
      if options.key?(:disabled_during_execution)
        document['DisabledDuringExecution'] =
          options[:disabled_during_execution]
      end
      if options.key?(:close_count)
        field = event.fetch(:handler).to_s == 'close_page' ? 'NumberOfPagesToClose' : 'NumberOfPagesToClose2'
        document[field] = options[:close_count].to_s
      end
      document['SourceVariable'] = data_view_page_variable_doc(options[:source]) if options.key?(:source)
      settings = document['MicroflowSettings'] || document
      if options[:confirmation]
        confirmation = options.fetch(:confirmation)
        settings['ConfirmationInfo'] = {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$ConfirmationInfo',
          'Question' => text_doc(confirmation.fetch(:question)),
          'ProceedButtonCaption' => text_doc(confirmation.fetch(:proceed, 'Proceed')),
          'CancelButtonCaption' => text_doc(confirmation.fetch(:cancel, 'Cancel'))
        }
      end
      settings['ProgressBar'] = options[:progress] if options.key?(:progress)
      settings['ProgressMessage'] = text_doc(options[:progress_message]) if options.key?(:progress_message)
      settings['Asynchronous'] = options[:asynchronous] if options.key?(:asynchronous)
      settings['ProgressBar'] = 'NonBlocking' if options[:asynchronous] == true && !options.key?(:progress)
      if options[:outputs]
        settings['OutputMappings'] = IO::BsonCodec.build_array(options[:outputs].map do |mapping|
          { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$OutputMapping',
            'SourceVariable' => data_view_page_variable_doc(mapping[:source]),
            'Expression' => mapping.fetch(:expression, ''),
            'AttributeRef' => mapping[:attribute] ? attribute_ref_doc(mapping[:attribute]) : nil,
            'SourceAttributeRef' => mapping[:source_attribute] ? attribute_ref_doc(mapping[:source_attribute]) : nil }
        end, marker: 3)
      end
      if options[:create]
        creation = options.fetch(:create)
        reference = if creation[:association]
                      { kind: :association, steps: [{ association: creation.fetch(:association),
                                                      entity: creation.fetch(:entity) }] }
                    else
                      { kind: :context, entity: creation.fetch(:entity) }
                    end
        document['EntityRef'] = data_view_entity_ref_doc(reference)
        if creation[:page]
          document['FormSettings'] =
            form_action_doc(creation[:page], arguments: event.fetch(:arguments, {}))['FormSettings']
        end
      end
      if options[:title] && document['FormSettings']
        document['FormSettings']['TitleOverride'] = page_title_template_doc('en_US' => options[:title])
      end
      if options[:link]
        link = options.fetch(:link)
        document['LinkType'] = link.fetch(:type, 'Web')
        document['Address'] = {
          '$ID' => SecureRandom.uuid, '$Type' => 'Forms$StaticOrDynamicString',
          'Value' => link.fetch(:value, ''), 'IsDynamic' => link.key?(:attribute),
          'AttributeRef' => link[:attribute] ? attribute_ref_doc(link[:attribute]) : nil
        }
      end
      document
    end

    def client_action_base_doc(event)
      kind = event.fetch(:kind).to_sym
      case kind
      when :action
        native_action_doc(event.fetch(:handler)).tap do |action|
          action['ClosePage'] = event[:close_page] if event.key?(:close_page)
        end
      when :page
        form_action_doc(event.fetch(:handler), arguments: event.fetch(:arguments, {}))
      when :nanoflow
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Forms$CallNanoflowClientAction',
          'ConfirmationInfo' => nil, 'DisabledDuringExecution' => true,
          'Nanoflow' => event.fetch(:handler),
          'OutputMappings' => IO::BsonCodec.build_array([], marker: 3),
          'ParameterMappings' => client_parameter_mapping_docs(
            event.fetch(:arguments, {}), handler: event.fetch(:handler), kind: :nanoflow
          ),
          'ProgressBar' => 'None', 'ProgressMessage' => nil
        }
      when :microflow
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Forms$MicroflowAction',
          'MicroflowSettings' => {
            '$ID' => SecureRandom.uuid,
            '$Type' => 'Forms$MicroflowSettings',
            'Microflow' => event.fetch(:handler),
            'Asynchronous' => false, 'ConfirmationInfo' => nil,
            'FormValidations' => 'All',
            'OutputMappings' => IO::BsonCodec.build_array([], marker: 3),
            'ParameterMappings' => client_parameter_mapping_docs(
              event.fetch(:arguments, {}), handler: event.fetch(:handler), kind: :microflow
            ),
            'ProgressBar' => 'None', 'ProgressMessage' => nil
          },
          'DisabledDuringExecution' => true
        }
      else
        raise ValidationError, "unknown client action kind #{kind.inspect}"
      end
    end

    def client_parameter_mapping_docs(arguments, handler:, kind:)
      mappings = arguments.map do |parameter, configured|
        variable = configured if configured.is_a?(Hash)
        value_field = %i[page snippet].include?(kind.to_sym) ? 'Argument' : 'Expression'
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => "Forms$#{kind.to_s.capitalize}ParameterMapping",
          value_field => variable ? '' : configured.to_s,
          'Parameter' => qualify_action_parameter(handler, parameter),
          'Variable' => data_view_page_variable_doc(variable)
        }
      end
      IO::BsonCodec.build_array(mappings, marker: 2)
    end

    def qualify_action_parameter(handler, parameter)
      parameter = parameter.to_s
      parameter.include?('.') ? parameter : "#{handler}.#{parameter}"
    end

    def native_action_doc(handler)
      case handler.to_s
      when 'save_changes'
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Forms$SaveChangesClientAction',
          'DisabledDuringExecution' => true,
          'ClosePage' => true,
          'SyncAutomatically' => false
        }
      when 'cancel_changes'
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Forms$CancelChangesClientAction',
          'DisabledDuringExecution' => true,
          'ClosePage' => true
        }
      when 'delete'
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Forms$DeleteClientAction',
          'ClosePage' => false, 'DisabledDuringExecution' => true,
          'SourceVariable' => nil
        }
      when 'create_object'
        { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$CreateObjectClientAction', 'DisabledDuringExecution' => true }
      when 'sign_out', 'open_link'
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => "Forms$#{handler.to_s == 'sign_out' ? 'SignOut' : 'OpenLink'}ClientAction",
          'DisabledDuringExecution' => true
        }
      when 'close_page'
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Forms$ClosePageClientAction',
          'DisabledDuringExecution' => true, 'NumberOfPagesToClose' => ''
        }
      else
        raise ArgumentError, "unsupported native action #{handler.inspect}"
      end
    end

    def microflow_doc(flow, module_name = nil, identity_by_unit_id: false, qualified: false)
      flow_name = flow.fetch(:name)
      identity = if identity_by_unit_id then flow.fetch(:unit_id)
                 elsif qualified && module_name then "#{module_name}.#{flow_name}"
                 else flow_name
                 end
      params = flow.fetch(:parameters).map do |param|
        parameter_id = if param[:id].to_s.empty?
                         stable_id(identity, 'parameter', param.fetch(:name))
                       else
                         param.fetch(:id)
                       end
        { '$ID' => parameter_id,
          '$Type' => 'Microflows$MicroflowParameter',
          'DefaultValue' => param.fetch(:default_value, ''),
          'Documentation' => param.fetch(:documentation, ''),
          'HasVariableNameBeenChanged' => false, 'IsRequired' => param.fetch(:required, true),
          'Name' => param.fetch(:name),
          'RelativeMiddlePoint' => param.fetch(:relative_middle_point, '0;0'),
          'Size' => param.fetch(:size, '30;30'),
          'VariableType' => microflow_data_type_doc(
            param.fetch(:type), module_name,
            identity: [identity, 'parameter', param.fetch(:name), 'variable_type']
          ) }
      end
      roles_declared  = !flow[:allowed_roles].nil?
      body_declared   = !flow[:body].nil? || !flow[:return_expression].nil?
      annotations_declared = flow[:annotations_authoritative] == true
      annotation_flows_declared = flow[:annotation_flows_authoritative] == true
      return_var_name = flow[:return_variable_name] || 'ReturnValue'
      allow_concurrent = flow[:allow_concurrent_execution]
      apply_entity_access = flow[:apply_entity_access]
      mark_as_used = flow[:mark_as_used]
      excluded = flow[:excluded]

      body = qualify_flow_member_references(flow[:body], flow[:parameters], module_name)
      graph = build_microflow_graph(
        body, flow[:return_expression] || flow[:return_variable_name],
        identity:, return_node_ref: flow[:return_node_ref]
      )
      object_collection = {
        '$ID' => stable_id(identity, 'object_collection'),
        '$Type' => 'Microflows$MicroflowObjectCollection',
        'Objects' => IO::BsonCodec.build_array(params + graph[:objects])
      }

      { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$Microflow',
        '__mxrb_unit_id' => flow[:unit_id],
        'Name' => flow_name, 'Documentation' => flow.fetch(:documentation, ''),
        'ReturnVariableName' => return_var_name,
        'AllowConcurrentExecution' => allow_concurrent.nil? || allow_concurrent,
        'ApplyEntityAccess' => apply_entity_access.nil? ? false : apply_entity_access,
        'MarkAsUsed' => mark_as_used.nil? ? false : mark_as_used,
        'Excluded' => excluded.nil? ? false : excluded,
        'AllowedModuleRoles' => IO::BsonCodec.build_array(Array(flow[:allowed_roles]), marker: 1),
        '__mxrb_allowed_roles_declared' => roles_declared,
        '__mxrb_body_declared' => body_declared,
        '__mxrb_annotations_declared' => annotations_declared,
        '__mxrb_parameters_undeclared' => undeclared_parameter_fields(flow[:parameters]),
        '__mxrb_parameters_removed' => flow[:removed_parameters],
        '__mxrb_annotation_flows_declared' => annotation_flows_declared,
        '__mxrb_return_type_declared' => !flow[:return_type].nil?,
        '__mxrb_return_variable_declared' => !flow[:return_variable_name].nil?,
        '__mxrb_preserve_native_body' => flow[:preserve_native_body] == true,
        '__mxrb_allow_concurrent_execution_declared' => !allow_concurrent.nil?,
        '__mxrb_apply_entity_access_declared' => !apply_entity_access.nil?,
        '__mxrb_mark_as_used_declared' => !mark_as_used.nil?,
        '__mxrb_excluded_declared' => !excluded.nil?,
        '__mxrb_activity_options_declared' => flow[:activity_options_authoritative] == true,
        'MicroflowReturnType' => microflow_data_type_doc(
          flow[:return_type], module_name, identity: [identity, 'return_type']
        ),
        'ObjectCollection' => object_collection,
        'Flows' => IO::BsonCodec.build_array(graph[:flows]) }
    end

    # What each parameter leaves out in Ruby: an original keeps its own value.
    def undeclared_parameter_fields(parameters)
      parameters.to_h do |param|
        [param.fetch(:name), FLOW_PARAMETER_FIELDS.reject { |option, _field| param.key?(option) }.values]
      end
    end

    def microflow_data_type_doc(type, module_name, identity: nil)
      identity_parts = Array(identity)
      if type.is_a?(Hash)
        id = type['$ID'] || type[:$ID] ||
             stable_id('data_type', module_name, type.to_s, *identity_parts)
        return type.merge('$ID' => id)
      end

      name = type.to_s
      native = case name.downcase
               when '', 'void', 'nil' then 'DataTypes$VoidType'
               when 'boolean', 'bool' then 'DataTypes$BooleanType'
               when 'string' then 'DataTypes$StringType'
               when 'integer' then 'DataTypes$IntegerType'
               when 'long' then 'DataTypes$IntegerType'
               when 'decimal' then 'DataTypes$DecimalType'
               when 'float' then 'DataTypes$FloatType'
               when 'datetime', 'date_time' then 'DataTypes$DateTimeType'
               else
                 'DataTypes$ObjectType'
               end
      doc = {
        '$ID' => stable_id('data_type', module_name, name, *identity_parts), '$Type' => native
      }
      if native == 'DataTypes$ObjectType'
        doc['Entity'] = name.include?('.') ? name : "#{module_name}.#{name}"
      end
      doc
    end

    def qualify_flow_member_references(body, parameters, module_name)
      variables = parameter_entity_types(parameters, module_name)
      qualify_activity_members(Array(body), variables, module_name).first
    end

    def flow_variable_entities(body, parameters, module_name)
      variables = parameter_entity_types(parameters, module_name)
      qualify_activity_members(Array(body), variables, module_name).last
    end

    def parameter_entity_types(parameters, module_name)
      Array(parameters).each_with_object({}) do |parameter, result|
        entity = object_entity_type(parameter[:type], module_name)
        result[parameter.fetch(:name).to_s] = entity if entity
      end
    end

    def object_entity_type(type, module_name)
      if type.is_a?(Hash)
        native = type['$Type'] || type[:'$Type']
        return unless native == 'DataTypes$ObjectType'

        return qualified_entity_name(type['Entity'] || type[:Entity], module_name)
      end

      value = type.to_s
      primitive = %w[
        void nil boolean bool string integer long decimal float datetime date_time
      ]
      return if value.empty? || primitive.include?(value.downcase) || value.include?('$')

      qualified_entity_name(value, module_name)
    end

    def qualify_activity_members(activities, inherited_variables, module_name)
      variables = inherited_variables.dup
      qualified = Array(activities).map do |activity|
        item = activity.dup
        type = item.fetch(:type).to_sym
        case type
        when :create_object, :retrieve_objects
          entity = qualified_entity_name(item[:entity], module_name)
          item[:entity] = entity if entity
          variables[item[:variable].to_s] = entity if entity
        when :retrieve_association
          entity = association_destination(item[:association])
          variables[item[:variable].to_s] = entity unless entity.to_s.empty?
        when :change_object
          item[:entity] ||= variables[item[:variable].to_s]
        when :decision
          item = qualify_decision_activity(item, variables, module_name)
        when :inheritance_decision
          item[:branches] = item.fetch(:branches).transform_values do |branch|
            qualify_activity_members(branch, variables, module_name).first
          end
        when :loop_over
          loop_variables = variables.dup
          iterator_entity = variables[item[:variable].to_s]
          loop_variables[item[:iterator].to_s] = iterator_entity if iterator_entity
          item[:activities] = qualify_activity_members(
            item[:activities], loop_variables, module_name
          ).first
        when :while_loop, :rescue_all
          item[:activities] = qualify_activity_members(
            item[:activities], variables, module_name
          ).first
        end
        item
      end
      [qualified, variables]
    end

    def qualify_decision_activity(activity, variables, module_name)
      item = activity.dup
      if item[:branches]
        item[:branches] = item.fetch(:branches).transform_values do |branch|
          qualify_activity_members(branch, variables, module_name).first
        end
      else
        item[:true_branch] = qualify_activity_members(
          item[:true_branch], variables, module_name
        ).first
        item[:false_branch] = qualify_activity_members(
          item[:false_branch], variables, module_name
        ).first
      end
      item
    end

    def build_microflow_graph(body, return_expression, identity: nil, return_node_ref: nil)
      objects = []
      flows   = []

      annotation_flows, executable_graph = Array(body).partition do |activity|
        activity[:type].to_sym == :annotation_flow
      end
      if flow_activities(executable_graph).any? { _1[:type].to_sym == :annotation_flow }
        raise ValidationError, 'annotation_flow declarations must be at the flow root'
      end

      validate_flow_node_references!(executable_graph, additional: [return_node_ref])
      previous_identity = @flow_graph_identity
      previous_joins = @flow_joins
      @flow_graph_identity = identity
      @flow_joins = flow_joins(executable_graph)

      start_id = SecureRandom.uuid
      objects << flow_object_doc(start_id, 'Microflows$StartEvent', 50, 100, '20;20')

      annotations, executable_body = executable_graph.partition do |activity|
        activity[:type].to_sym == :annotation
      end
      objects.concat(annotations.map { annotation_doc(_1) })

      prev_id = start_id
      x = 190

      # An error path belongs to the step declared right before it.
      error_paths = []
      root_flow_steps(executable_body).each do |activity, handler|
        error_type = handler ? rescue_error_type(handler) : 'None'
        prev_id, x = process_activity(activity, prev_id, objects, flows, x, 100, error_type: error_type) if activity
        error_paths << [handler, prev_id] if handler
      end

      return_reference = return_node_ref.to_s
      end_id = if return_reference.empty?
                 SecureRandom.uuid
               else
                 flow_node_id(type: :return_event, node_ref: return_reference)
               end
      end_value = return_expression.to_s
      if prev_id
        objects << flow_object_doc(end_id, 'Microflows$EndEvent', x, 100, '20;20').merge(
          'Documentation' => '', 'ReturnValue' => end_value
        )
        flows << sequence_flow_doc(prev_id, end_id)
      end

      error_paths.each_with_index do |(handler, origin_id), index|
        build_root_rescue(handler, origin_id, objects, flows, 250 + (index * 150))
      end

      node_ids = flow_node_references(executable_graph)
      node_ids[return_reference] = end_id if prev_id && !return_reference.empty?
      flows.concat(annotation_flows.map { annotation_flow_doc(_1, node_ids) })

      { objects: objects, flows: flows }
    ensure
      @flow_graph_identity = previous_identity
      @flow_joins = previous_joins
    end

    # Pairs every root step with the error path declared after it. An error path
    # declared before any step keeps its former meaning: it belongs to the last one.
    def root_flow_steps(body)
      steps = []
      leading = nil
      body.each do |activity|
        if activity[:type].to_sym != :rescue_all
          steps << [activity, nil]
        elsif steps.empty?
          leading ||= activity
        else
          steps.last[1] ||= activity
        end
      end
      return [[nil, leading]] if leading && steps.empty?

      steps.last[1] ||= leading if leading
      steps
    end

    # The error path may hold anything a branch can: decisions, loops, joins.
    def build_root_rescue(rescue_block, origin_id, objects, flows, y_err)
      annotations, activities = Array(rescue_block[:activities]).partition { _1[:type].to_sym == :annotation }
      objects.concat(annotations.map { annotation_doc(_1) })
      previous = origin_id
      x_err = 190
      activities.each_with_index do |activity, index|
        if index.zero? && activity[:type].to_sym == :continue_at
          flows << flow_join_arrival(origin_id, activity, error: true)
          return nil
        end
        if activity[:type].to_sym == :rescue_all
          build_rescue_branch(
            previous, activity[:activities], objects, flows, x_err, y_err + 120, rollback: activity[:rollback] == true
          )
          next
        end

        before = objects.size
        previous, x_err = process_activity(activity, index.zero? ? nil : previous, objects, flows, x_err, y_err)
        flows << sequence_flow_doc(origin_id, objects[before].fetch('$ID')).tap { mark_error_flow!(_1) } if index.zero?
        return nil unless previous
      end

      end_id = SecureRandom.uuid
      objects << flow_object_doc(end_id, 'Microflows$EndEvent', x_err, y_err, '20;20')
                 .merge('Documentation' => '', 'ReturnValue' => '')
      flows << sequence_flow_doc(previous, end_id)
    end

    # Each node a continue_at names gets a merge in front of it, so the paths
    # that reach it share one node instead of declaring it once per path.
    def flow_joins(activities)
      nodes = flow_activities(activities)
      targets = nodes.select { _1[:type].to_sym == :continue_at }.map { _1.fetch(:target).to_s }.uniq
      missing = (targets - nodes.filter_map { _1[:node_ref]&.to_s }).first
      raise ValidationError, "continue_at references an unknown flow node: #{missing}" if missing

      targets.to_h { [_1, stable_id(@flow_graph_identity, 'flow_join', _1)] }
    end

    def active_flow_joins = @flow_joins || {}

    def flow_join_arrival(origin_id, activity, error: false)
      flow = sequence_flow_doc(origin_id, active_flow_joins.fetch(activity.fetch(:target).to_s))
      mark_error_flow!(flow) if error
      flow
    end

    def annotation_doc(annotation)
      {
        '$ID' => flow_node_id(annotation),
        '$Type' => 'Microflows$Annotation',
        'Caption' => annotation[:caption].to_s,
        'RelativeMiddlePoint' => annotation[:position].to_s,
        'Size' => annotation[:size].to_s
      }
    end

    def flow_activities(activities)
      Array(activities).flat_map do |activity|
        nested = [activity[:activities]]
        if activity.fetch(:branches, {}).empty?
          nested.concat([activity[:true_branch], activity[:false_branch]])
        else
          nested.concat(activity.fetch(:branches).values)
        end
        [activity, *nested.flat_map { flow_activities(_1) }]
      end
    end

    def validate_flow_node_references!(activities, additional: [])
      references = flow_activities(activities).filter_map { _1[:node_ref]&.to_s }
      references.concat(Array(additional).map(&:to_s).reject(&:empty?))
      duplicate = references.tally.find { |_reference, count| count > 1 }&.first
      raise ValidationError, "duplicate flow node reference: #{duplicate}" if duplicate
    end

    def flow_node_references(activities)
      flow_activities(activities).filter_map do |activity|
        reference = activity[:node_ref]&.to_s
        [reference, flow_node_id(activity)] unless reference.to_s.empty?
      end.to_h
    end

    def flow_node_id(activity)
      reference = activity[:node_ref]&.to_s
      return SecureRandom.uuid if reference.to_s.empty?

      native_id = reference[/\A[a-z_]+:([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\z/i, 1]
      return native_id if native_id

      stable_id(@flow_graph_identity, 'flow_node', reference)
    end

    def annotation_flow_doc(flow, node_ids)
      origin = node_ids[flow.fetch(:from).to_s]
      destination = node_ids[flow.fetch(:to).to_s]
      unless origin && destination
        missing = origin ? flow.fetch(:to) : flow.fetch(:from)
        available = node_ids.keys.sort.join(', ')
        raise ValidationError,
              "unknown annotation_flow node reference: #{missing}; available: #{available}"
      end

      document = {
        '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$AnnotationFlow',
        'OriginPointer' => origin, 'DestinationPointer' => destination,
        'OriginConnectionIndex' => flow.fetch(:origin_index),
        'DestinationConnectionIndex' => flow.fetch(:destination_index)
      }
      major = @definition.fetch(:version).to_s.split('.').first.to_i
      if major >= 10
        document['Line'] = {
          '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$BezierCurve',
          'OriginControlVector' => flow.fetch(:origin_vector),
          'DestinationControlVector' => flow.fetch(:destination_vector)
        }
      else
        document['OriginBezierVector'] = flow.fetch(:origin_vector)
        document['DestinationBezierVector'] = flow.fetch(:destination_vector)
      end
      document
    end

    def process_activity(activity, prev_id, objects, flows, x, y, error_type: 'None')
      if activity[:type].to_sym == :continue_at
        raise ValidationError, 'continue_at needs a preceding step on its path' unless prev_id

        flows << flow_join_arrival(prev_id, activity)
        return [nil, x]
      end
      join_id = active_flow_joins[activity[:node_ref].to_s]
      return process_flow_node(activity, prev_id, objects, flows, x, y, error_type:) unless join_id

      objects << flow_object_doc(join_id, 'Microflows$ExclusiveMerge', x, y, '40;40')
      flows << sequence_flow_doc(prev_id, join_id) if prev_id
      process_flow_node(activity, join_id, objects, flows, x + 140, y, error_type:)
    end

    def process_flow_node(activity, prev_id, objects, flows, x, y, error_type: 'None')
      case activity[:type].to_sym
      when :decision
        process_decision(activity, prev_id, objects, flows, x, y)
      when :inheritance_decision
        process_inheritance_decision(activity, prev_id, objects, flows, x, y)
      when :loop_over, :while_loop
        act_id = flow_node_id(activity)
        objects << loop_activity_doc(activity, act_id, x, y, flows)
        flows << sequence_flow_doc(prev_id, act_id) if prev_id
        [act_id, x + 140]
      when :return_event, :error_event, :continue_event, :break_event
        act_id = flow_node_id(activity)
        type = {
          return_event: 'Microflows$EndEvent',
          error_event: 'Microflows$ErrorEvent',
          continue_event: 'Microflows$ContinueEvent',
          break_event: 'Microflows$BreakEvent'
        }.fetch(activity[:type].to_sym)
        object = flow_object_doc(act_id, type, x, y, '20;20')
        if activity[:type].to_sym == :return_event
          object['Documentation'] = ''
          object['ReturnValue'] = activity[:expression].to_s
        end
        objects << object
        flows << sequence_flow_doc(prev_id, act_id) if prev_id
        [nil, x + 140]
      else
        act_id = flow_node_id(activity)
        objects << build_activity(activity, act_id, x, y, error_type: error_type)
        flows << sequence_flow_doc(prev_id, act_id) if prev_id
        [act_id, x + 140]
      end
    end

    def process_decision(activity, prev_id, objects, flows, x, y)
      split_id = flow_node_id(activity)
      branches = activity[:branches] || {
        true => Array(activity[:true_branch]),
        false => Array(activity[:false_branch])
      }

      objects << flow_object_doc(
        split_id, 'Microflows$ExclusiveSplit', x, y, '90;60'
      ).merge(
        'SplitCondition' => split_condition_doc(activity[:condition]),
        'Caption' => activity[:condition].is_a?(Hash) ? activity[:condition][:rule].to_s : activity[:condition],
        'ErrorHandlingType' => 'Rollback',
        'Documentation' => ''
      )
      flows << sequence_flow_doc(prev_id, split_id) if prev_id

      branch_width = [branches.values.map(&:size).max.to_i, 1].max
      x_branch = x + 140
      x_merge  = x + 140 * (branch_width + 1)
      results = branches.each_with_index.map do |(case_value, activities), index|
        process_decision_branch(
          Array(activities), split_id, case_value,
          objects, flows, x_branch, y + index * 150
        )
      end
      return [nil, x_merge + 140] if results.all? { _1[:terminal] }

      merge_id = SecureRandom.uuid
      objects << flow_object_doc(
        merge_id, 'Microflows$ExclusiveMerge', x_merge, y, '40;40'
      )
      results.each do |result|
        if result[:first].nil?
          flows << decision_flow_doc(split_id, merge_id, result[:case])
        elsif !result[:terminal]
          flows << sequence_flow_doc(result[:last], merge_id)
        end
      end
      [merge_id, x_merge + 140]
    end

    def split_condition_doc(condition)
      unless condition.is_a?(Hash)
        return {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$ExpressionSplitCondition',
          'Expression' => condition
        }
      end

      mappings = condition.fetch(:pass, {}).map do |parameter, argument|
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$RuleCallParameterMapping',
          'Parameter' => parameter.to_s,
          'Argument' => member_value_expr(argument)
        }
      end
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$RuleSplitCondition',
        'RuleCall' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$RuleCall',
          'Microflow' => condition[:rule].to_s,
          'ParameterMappings' => IO::BsonCodec.build_array(mappings, marker: 2)
        }
      }
    end

    def process_decision_branch(activities, split_id, case_value, objects, flows, x, y)
      annotations, activities = activities.partition { _1[:type].to_sym == :annotation }
      objects.concat(annotations.map { annotation_doc(_1) })
      first = nil
      previous = nil
      terminal = false
      activities.each do |activity|
        break if terminal

        if activity[:type].to_sym == :rescue_all
          build_rescue_branch(
            previous, activity[:activities], objects, flows, x, y + 120, rollback: activity[:rollback] == true
          )
          next
        end

        if previous.nil? && activity[:type].to_sym == :continue_at
          first = active_flow_joins.fetch(activity.fetch(:target).to_s)
          flows << decision_flow_doc(split_id, first, case_value)
          terminal = true
          next
        end

        before = objects.size
        next_id, next_x = process_activity(
          activity, previous, objects, flows, x, y
        )
        created_first = objects[before]&.dig('$ID')
        first ||= created_first
        flows << decision_flow_doc(split_id, created_first, case_value) unless previous
        terminal = next_id.nil?
        previous = next_id
        x = next_x
      end
      { first: first, last: previous, terminal: terminal, case: case_value }
    end

    def build_rescue_branch(origin_id, activities, objects, flows, x, y, rollback: false)
      return unless origin_id

      annotations, activities = Array(activities).partition do |activity|
        activity[:type].to_sym == :annotation
      end
      objects.concat(annotations.map { annotation_doc(_1) })

      origin = objects.find { _1['$ID'] == origin_id }
      if origin&.dig('Action').is_a?(Hash)
        origin['Action']['ErrorHandlingType'] = rollback ? 'Custom' : custom_error_handling_type
      end
      previous = nil
      activities.each do |activity|
        if previous.nil? && activity[:type].to_sym == :continue_at
          flows << flow_join_arrival(origin_id, activity, error: true)
          break
        end

        before = objects.size
        next_id, x = process_activity(
          activity, previous, objects, flows, x, y
        )
        created_first = objects[before]&.dig('$ID')
        unless previous
          error_flow = sequence_flow_doc(origin_id, created_first)
          mark_error_flow!(error_flow)
          flows << error_flow
        end
        previous = next_id
        break unless previous
      end
    end

    def process_inheritance_decision(activity, prev_id, objects, flows, x, y)
      split_id = flow_node_id(activity)
      branches = activity.fetch(:branches)
      objects << flow_object_doc(
        split_id, 'Microflows$InheritanceSplit', x, y, '60;40'
      ).merge(
        'Caption' => '', 'Documentation' => '',
        'SplitVariableName' => activity[:variable]
      )
      flows << sequence_flow_doc(prev_id, split_id) if prev_id
      width = [branches.values.map(&:size).max.to_i, 1].max
      x_merge = x + 140 * (width + 1)
      results = branches.each_with_index.map do |(case_value, activities), index|
        process_decision_branch(
          Array(activities), split_id, case_value,
          objects, flows, x + 140, y + index * 150
        ).tap { _1[:case_kind] = :inheritance }
      end
      # Replace the just-created enumeration case documents with inheritance
      # cases. Their edge endpoints remain unchanged.
      flows.select { _1['OriginPointer'] == split_id }.each do |flow|
        set_flow_case(flow, flow_case_raw_value(flow), kind: :inheritance)
      end
      return [nil, x_merge + 140] if results.all? { _1[:terminal] }

      merge_id = SecureRandom.uuid
      objects << flow_object_doc(
        merge_id, 'Microflows$ExclusiveMerge', x_merge, y, '40;40'
      )
      results.each do |result|
        if result[:first].nil?
          flow = decision_flow_doc(split_id, merge_id, result[:case])
          set_flow_case(flow, result[:case], kind: :inheritance)
          flows << flow
        elsif !result[:terminal]
          flows << sequence_flow_doc(result[:last], merge_id)
        end
      end
      [merge_id, x_merge + 140]
    end

    def loop_activity_doc(activity, id, x, y, all_flows)
      inner_objs = []
      i_prev = nil
      i_x    = 50
      started = false
      annotations, activities = Array(activity[:activities]).partition do |item|
        item[:type].to_sym == :annotation
      end
      inner_objs.concat(annotations.map { annotation_doc(_1) })
      activities.each do |act|
        break if started && i_prev.nil?

        i_prev, i_x = process_activity(
          act, i_prev, inner_objs, all_flows, i_x, 100
        )
        started = true
      end

      source = if activity[:type].to_sym == :while_loop
                 {
                   '$ID' => SecureRandom.uuid,
                   '$Type' => 'Microflows$WhileLoopCondition',
                   'WhileExpression' => activity[:condition]
                 }
               else
                 {
                   '$ID' => SecureRandom.uuid,
                   '$Type' => 'Microflows$IterableList',
                   'ListVariableName' => activity[:variable],
                   'VariableName' => activity[:iterator]
                 }
               end
      doc = flow_object_doc(id, 'Microflows$LoopedActivity', x, y, '300;200').merge(
        'ErrorHandlingType' => 'Rollback',
        'ObjectCollection' => {
          '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$MicroflowObjectCollection',
          'Objects' => IO::BsonCodec.build_array(inner_objs)
        }
      )
      major = @definition.fetch(:version).to_s.split('.').first.to_i
      if major < 8 && activity[:type].to_sym == :loop_over
        doc['ListVariableName'] = activity[:variable]
        doc['IteratorVariableName'] = activity[:iterator]
        doc['Documentation'] = ''
      else
        doc['LoopSource'] = source
      end
      doc
    end

    def decision_flow_doc(split_id, to_id, value)
      sequence_flow_doc(split_id, to_id, case_value: value)
    end

    def flow_case_raw_value(flow)
      array_items(flow['CaseValues']).first&.dig('Value') ||
        flow.dig('NewCaseValue', 'Value') || ''
    end

    def set_flow_case(flow, value, kind:)
      case_doc = {
        '$ID' => SecureRandom.uuid,
        '$Type' => if kind == :inheritance
                     'Microflows$InheritanceCase'
                   else
                     'Microflows$EnumerationCase'
                   end,
        'Value' => value.to_s
      }
      major = @definition.fetch(:version).to_s.split('.').first.to_i
      if major >= 10
        flow['CaseValues'] = IO::BsonCodec.build_array([case_doc], marker: 2)
        flow.delete('NewCaseValue')
      else
        flow['NewCaseValue'] = case_doc
        flow.delete('CaseValues')
      end
      flow
    end

    def sequence_flow_doc(from_id, to_id, case_value: nil)
      major = @definition.fetch(:version).to_s.split('.').first.to_i
      case_doc = {
        '$ID' => SecureRandom.uuid,
        '$Type' => case_value.nil? ? 'Microflows$NoCase' : 'Microflows$EnumerationCase'
      }
      case_doc['Value'] = case_value.to_s unless case_value.nil?
      doc = {
        '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$SequenceFlow',
        'OriginPointer' => from_id, 'DestinationPointer' => to_id,
        'OriginConnectionIndex' => 1, 'DestinationConnectionIndex' => 3,
        'IsErrorHandler' => false
      }
      if major >= 10
        doc['Line'] = {
          '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$BezierCurve',
          'OriginControlVector' => '0;0', 'DestinationControlVector' => '0;0'
        }
        doc['CaseValues'] = IO::BsonCodec.build_array([case_doc], marker: 2)
      else
        doc['OriginBezierVector'] = '30;0'
        doc['DestinationBezierVector'] = '-30;0'
        doc['NewCaseValue'] = case_doc
      end
      doc
    end

    def mark_error_flow!(flow)
      flow['IsErrorHandler'] = true
      flow['OriginConnectionIndex'] = 2
      flow['DestinationConnectionIndex'] = 0
      if flow['Line']
        flow['Line']['OriginControlVector'] = '0;30'
        flow['Line']['DestinationControlVector'] = '0;-15'
      else
        flow['OriginBezierVector'] = '0;30'
        flow['DestinationBezierVector'] = '0;-15'
      end
      flow
    end

    def build_activity(activity, id, x, y, error_type: 'None')
      action = activity_action_doc(activity)
      doc = flow_object_doc(id, 'Microflows$ActionActivity', x, y, '120;60').merge(
        'Documentation' => '',
        'AutoGenerateCaption' => true, 'BackgroundColor' => 'Default',
        'Caption' => 'Activity', 'Action' => action
      )
      doc['Disabled'] = true if activity[:disabled] == true
      action['ErrorHandlingType'] = 'Continue' if activity[:on_error]&.to_sym == :continue
      action['ErrorHandlingType'] = custom_error_handling_type if error_type == 'Custom'
      action['ErrorHandlingType'] = 'Custom' if error_type == 'CustomWithRollback'
      doc
    end

    def rescue_error_type(rescue_block) = rescue_block[:rollback] ? 'CustomWithRollback' : 'Custom'

    def custom_error_handling_type
      major = @definition.fetch(:version).to_s.split('.').first.to_i
      major >= 7 ? 'CustomWithoutRollBack' : 'Custom'
    end

    def flow_object_doc(id, type, x, y, size)
      {
        '$ID' => id, '$Type' => type,
        'RelativeMiddlePoint' => "#{x};#{y}", 'Size' => size
      }
    end

    def activity_action_doc(activity)
      case activity[:type].to_sym
      when :create_object
        commit = if activity[:commit] == true
                   activity[:with_events] == false ? 'YesWithoutEvents' : 'Yes'
                 else
                   'No'
                 end
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$CreateChangeAction',
          'Commit' => commit,
          'Entity' => activity[:entity], 'ErrorHandlingType' => 'Rollback',
          'Items' => IO::BsonCodec.build_array(
            Array(activity[:members]).map { change_action_item_doc(_1, entity: activity[:entity]) },
            marker: 2
          ),
          'RefreshInClient' => activity[:refresh] == true,
          'VariableName' => activity[:variable] }
      when :change_object
        commit = if activity[:commit] == true
                   activity[:with_events] == false ? 'YesWithoutEvents' : 'Yes'
                 else
                   'No'
                 end
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$ChangeAction',
          'ChangeVariableName' => activity[:variable],
          'Commit' => commit,
          'ErrorHandlingType' => 'Rollback',
          'Items' => IO::BsonCodec.build_array(
            Array(activity[:members]).map do |member|
              change_action_item_doc(member, entity: activity[:entity])
            end, marker: 2
          ),
          'RefreshInClient' => activity[:refresh] == true }
      when :retrieve_objects
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$RetrieveAction',
          'ErrorHandlingType' => 'Rollback',
          'ResultVariableName' => activity[:variable],
          'RetrieveSource' => {
            '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$DatabaseRetrieveSource',
            'Entity' => activity[:entity],
            'NewSortings' => {
              '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$SortingsList',
              'Sortings' => IO::BsonCodec.build_array(
                Array(activity[:sortings]).map { retrieve_sorting_doc(_1) }, marker: 2
              )
            },
            'Range' => retrieve_range_doc(activity),
            'XpathConstraint' => activity[:xpath] || ''
          } }
      when :retrieve_association
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$RetrieveAction',
          'ErrorHandlingType' => 'Rollback',
          'ResultVariableName' => activity[:variable],
          'RetrieveSource' => {
            '$ID' => SecureRandom.uuid,
            '$Type' => 'Microflows$AssociationRetrieveSource',
            'AssociationId' => activity[:association],
            'StartVariableName' => activity[:start_variable]
          } }
      when :commit
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$CommitAction',
          'CommitVariableName' => activity[:variable],
          'ErrorHandlingType' => 'Rollback',
          'RefreshInClient' => activity[:refresh] == true,
          'WithEvents' => activity[:with_events] == true }
      when :delete_object
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$DeleteAction',
          'DeleteVariableName' => activity[:variable],
          'ErrorHandlingType' => 'Rollback',
          'RefreshInClient' => activity[:refresh] == true }
      when :call_microflow
        major = @definition.fetch(:version).to_s.split('.').first.to_i
        result_name = activity[:result_name] || activity[:variable].to_s
        mappings = Array(activity[:mappings]).map do |m|
          parameter = m[:param].to_s
          parameter = "#{activity[:name]}.#{parameter}" unless parameter.include?('.')
          mapping = {
            '$ID' => SecureRandom.uuid,
            '$Type' => 'Microflows$MicroflowCallParameterMapping',
            'Parameter' => parameter,
            'Argument' => member_value_expr(m[:value])
          }
          mapping['ArgumentModel'] = no_expression_doc if major.between?(6, 10)
          mapping
        end
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$MicroflowCallAction',
          'ErrorHandlingType' => 'Rollback',
          'UseReturnVariable' => activity[:use_return] == true,
          'ResultVariableName' => result_name,
          'MicroflowCall' => {
            '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$MicroflowCall',
            'Microflow' => activity[:name],
            'ParameterMappings' => IO::BsonCodec.build_array(mappings, marker: 2)
          }.tap { |call| call['Queue'] = '' if major.between?(8, 9) } }
      when :create_variable
        doc = { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$CreateVariableAction',
                'ErrorHandlingType' => 'Rollback',
                'InitialValue' => member_value_expr(activity[:value]),
                'InitialValueModel' => no_expression_doc,
                'VariableName' => activity[:variable] }
        doc['VariableType'] = variable_type_doc(activity[:variable_type]) if activity[:variable_type]
        doc
      when :change_variable
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$ChangeVariableAction',
          'ChangeVariableName' => activity[:variable],
          'ErrorHandlingType' => 'Rollback',
          'Value' => member_value_expr(activity[:value]),
          'ValueModel' => no_expression_doc }
      when :show_message
        translations = activity[:translations] || { 'en_US' => activity[:text] }
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$ShowMessageAction',
          'Blocking' => activity[:blocking] == true,
          'ErrorHandlingType' => 'Rollback',
          'Template' => {
            '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$TextTemplate',
            'Parameters' => IO::BsonCodec.build_array(
              template_parameter_docs(activity[:parameters]), marker: 2
            ),
            'Text' => localized_text_doc(translations)
          },
          'Type' => activity[:message_type].to_s.capitalize }
      when :log_message
        major = @definition.fetch(:version).to_s.split('.').first.to_i
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$LogMessageAction',
          'ErrorHandlingType' => 'Rollback',
          'IncludeLatestStackTrace' => activity[:include_stack] == true,
          'Level' => activity[:level].to_s.capitalize,
          'MessageTemplate' => {
            '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$StringTemplate',
            'Parameters' => IO::BsonCodec.build_array(
              template_parameter_docs(activity[:parameters]), marker: 2
            ),
            'Text' => activity[:message]
          },
          'Node' => activity[:node] || "'MXRB'" }.tap do |document|
            document['NodeModel'] = no_expression_doc if major.between?(6, 10)
          end
      when :show_page
        show_form_action_doc(activity)
      when :close_page
        close_form_action_doc(activity)
      when :show_home_page
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$ShowHomePageAction',
          'ErrorHandlingType' => 'Rollback'
        }
      when :call_java
        java_action_call_doc(activity)
      when :call_javascript
        javascript_action_call_doc(activity)
      when :call_nanoflow
        nanoflow_call_doc(activity)
      when :call_app_service
        app_service_call_doc(activity)
      when :aggregate
        doc = { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$AggregateAction',
                'AggregateFunction' => mendix_enum(activity[:function]),
                'AggregateVariableName' => activity[:variable],
                'Attribute' => activity[:attribute].to_s,
                'ErrorHandlingType' => 'Rollback',
                'VariableName' => activity[:output] }
        doc.merge!('Expression' => activity[:expression], 'UseExpression' => true) if activity[:expression]
        doc['ReduceInitialValueExpression'] = activity[:initial] if activity[:initial]
        doc['ReduceReturnDataType'] = variable_type_doc(activity[:returns]) if activity[:returns]
        doc
      when :rollback
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$RollbackAction',
          'ErrorHandlingType' => 'Rollback',
          'RefreshInClient' => activity[:refresh] == true,
          'RollbackVariableName' => activity[:variable] }
      when :cast
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$CastAction',
          'ErrorHandlingType' => 'Rollback',
          'VariableName' => activity[:variable] }
      when :create_list
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$CreateListAction',
          'Entity' => activity[:entity], 'ErrorHandlingType' => 'Rollback',
          'VariableName' => activity[:variable] }
      when :list_operation
        operation = {
          '$ID' => SecureRandom.uuid,
          '$Type' => "Microflows$#{mendix_enum(activity[:operation])}",
          'ListName' => activity[:variable]
        }
        operation['SecondListOrObjectName'] = activity[:second] if activity[:second]
        if %w[find filter].include?(activity[:operation].to_s)
          operation.merge!('Association' => activity[:association].to_s, 'Attribute' => activity[:attribute].to_s)
        end
        operation['Expression'] = activity[:expression] if activity[:expression]
        if activity[:operation].to_s == 'list_range'
          operation['CustomRange'] = {
            '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$CustomRange',
            'LimitExpression' => activity[:limit].to_s, 'OffsetExpression' => activity[:offset].to_s
          }
        end
        if activity[:sortings]
          operation['Sortings'] = {
            '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$SortingsList',
            'Sortings' => IO::BsonCodec.build_array(activity[:sortings].map { retrieve_sorting_doc(_1) }, marker: 2)
          }
        end
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$ListOperationsAction',
          'ErrorHandlingType' => 'Rollback',
          'NewOperation' => operation,
          'ResultVariableName' => activity[:output] }
      when :change_list
        { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$ChangeListAction',
          'ChangeVariableName' => activity[:variable],
          'ErrorHandlingType' => 'Rollback',
          'Type' => mendix_enum(activity[:action]),
          'Value' => member_value_expr(activity[:value]) }
      when :validation_feedback
        validation_feedback_action_doc(activity)
      when :call_rest
        rest_call_action_doc(activity)
      when :execute_database_query
        database_query_action_doc(activity)
      when :import_xml
        import_xml_action_doc(activity)
      when :export_xml
        export_xml_action_doc(activity)
      when :download_file
        download_file_action_doc(activity)
      end
    end

    def database_query_action_doc(activity)
      if activity[:query].to_s.empty? && activity[:dynamic_query].to_s.empty?
        raise ValidationError, 'database query action requires query or dynamic_query'
      end

      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'DatabaseConnector$ExecuteDatabaseQueryAction',
        'ConnectionParameterMappings' => database_query_parameter_docs(
          activity[:connection_parameters], 'DatabaseConnector$ConnectionParameterMapping'
        ),
        'DynamicQuery' => member_value_expr(activity[:dynamic_query]),
        'ErrorHandlingType' => mendix_enum(activity[:error]),
        'OutputVariableName' => activity[:variable].to_s,
        'ParameterMappings' => database_query_parameter_docs(
          activity[:parameters], 'DatabaseConnector$QueryParameterMapping'
        ),
        'Query' => activity[:query].to_s
      }
    end

    def database_query_parameter_docs(mappings, type)
      documents = Array(mappings).map do |mapping|
        {
          '$ID' => SecureRandom.uuid, '$Type' => type,
          'ParameterName' => mapping.fetch(:name).to_s,
          'Value' => member_value_expr(mapping[:value])
        }
      end
      IO::BsonCodec.build_array(documents, marker: 2)
    end

    def import_xml_action_doc(activity)
      if activity[:variable].to_s.empty? || activity[:mapping].to_s.empty? ||
         activity[:output].to_s.empty? || activity[:result_entity].to_s.empty?
        raise ValidationError,
              'import_xml requires document, mapping, as, and result_entity'
      end

      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$ImportXmlAction',
        'ResultHandling' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$ResultHandling',
          'Bind' => true,
          'ImportMappingCall' => import_mapping_call_doc(activity),
          'ResultVariableName' => activity[:output].to_s,
          'VariableType' => mapping_result_type_doc(activity)
        },
        'IsValidationRequired' => activity[:validate] == true,
        'XmlDocumentVariableName' => activity[:variable].to_s,
        'ErrorHandlingType' => mendix_enum(activity[:error])
      }
    end

    def mapping_result_type_doc(activity)
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => activity[:result_list] ? 'DataTypes$ListType' : 'DataTypes$ObjectType',
        'Entity' => activity[:result_entity].to_s
      }
    end

    def import_mapping_call_doc(activity)
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$ImportMappingCall',
        'Commit' => mendix_enum(activity[:commit]),
        'ContentType' => mendix_enum(activity[:content_type]),
        'ForceSingleOccurrence' => activity[:force_single] == true,
        'ObjectHandlingBackup' => mendix_enum(activity[:object_handling]),
        'ParameterVariableName' => activity[:parameter_variable].to_s,
        'Range' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$ConstantRange',
          'SingleObject' => activity[:single] == true
        },
        'ReturnValueMapping' => activity[:mapping].to_s
      }
    end

    def export_xml_action_doc(activity)
      if activity[:variable].to_s.empty? || activity[:mapping].to_s.empty? ||
         activity[:output].to_s.empty?
        raise ValidationError, 'export_xml requires variable, mapping, and as'
      end

      content_type = activity.fetch(:content_type, 'xml').to_s
      unless %w[xml json].include?(content_type)
        raise ValidationError, "unsupported export mapping content type #{content_type.inspect}"
      end

      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$ExportXmlAction',
        'ErrorHandlingType' => mendix_enum(activity[:error]),
        'IsValidationRequired' => activity[:validate] == true,
        'OutputMethod' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'ExportXmlAction$StringExport',
          'OutputVariableName' => activity[:output].to_s
        },
        'ResultHandling' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$MappingRequestHandling',
          'ContentType' => mendix_enum(content_type),
          'MappingId' => activity[:mapping].to_s,
          'MappingVariableName' => activity[:variable].to_s
        }
      }
    end

    def download_file_action_doc(activity)
      raise ValidationError, 'download_file requires a variable' if activity[:variable].to_s.empty?

      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$DownloadFileAction',
        'FileDocumentVariableName' => activity[:variable].to_s,
        'ShowFileInBrowser' => activity[:show_in_browser] == true,
        'ErrorHandlingType' => mendix_enum(activity[:error])
      }
    end

    def rest_call_action_doc(activity)
      result_handling = activity.fetch(:result_handling, 'mapping').to_s
      unless %w[mapping http_response string].include?(result_handling)
        raise ValidationError, "unsupported REST result handling #{result_handling.inspect}"
      end

      request_handling_type = rest_request_handling_type(activity)
      username = activity[:username].to_s
      password = activity[:password].to_s
      if username.empty? != password.empty?
        raise ValidationError, 'REST basic authentication requires both username and password'
      end

      proxy_type = activity.fetch(:request_proxy_type, 'DefaultProxy').to_s
      unless %w[DefaultProxy Override NoProxy].include?(proxy_type)
        raise ValidationError, "unsupported REST proxy type #{proxy_type.inspect}"
      end

      proxy_configuration = rest_proxy_configuration_doc(activity, proxy_type)

      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$RestCallAction',
        'ErrorHandlingType' => mendix_enum(activity[:error]),
        'ErrorResultHandlingType' => mendix_enum(activity[:error_result]),
        'HttpConfiguration' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$HttpConfiguration',
          'ClientCertificate' => activity[:client_certificate].to_s,
          'CustomLocation' => '',
          'CustomLocationTemplate' => {
            '$ID' => SecureRandom.uuid,
            '$Type' => 'Microflows$StringTemplate',
            'Parameters' => IO::BsonCodec.build_array(
              template_parameter_docs(activity[:location_parameters]), marker: 2
            ),
            'Text' => activity[:location]
          },
          'HttpAuthenticationPassword' => password,
          'HttpAuthenticationUserName' => username,
          'HttpHeaderEntries' => IO::BsonCodec.build_array(
            activity[:headers].map do |key, value|
              {
                '$ID' => SecureRandom.uuid,
                '$Type' => 'Microflows$HttpHeaderEntry',
                'Key' => key, 'Value' => value
              }
            end
          ),
          'HttpMethod' => mendix_enum(activity[:method]),
          'OverrideLocation' => true,
          'UseHttpAuthentication' => !username.empty?
        },
        'ProxyConfiguration' => proxy_configuration,
        'RequestHandling' => rest_request_handling_doc(activity, request_handling_type),
        'RequestHandlingType' => request_handling_type,
        'RequestProxyType' => proxy_type,
        'ResultHandling' => rest_result_handling_doc(activity),
        'ResultHandlingType' => mendix_enum(result_handling),
        'TimeOutExpression' => activity[:timeout].to_s,
        'UseRequestTimeOut' => !activity[:timeout].to_s.empty?
      }
    end

    def rest_proxy_configuration_doc(activity, proxy_type)
      proxy = activity[:proxy]
      if proxy_type != 'Override'
        raise ValidationError, 'REST proxy configuration requires the Override proxy type' if proxy

        return nil
      end
      unless proxy.is_a?(Hash) && !proxy[:host].to_s.empty? && !proxy[:port].to_s.empty?
        raise ValidationError, 'REST proxy override requires host and port expressions'
      end
      if proxy[:username].to_s.empty? != proxy[:password].to_s.empty?
        raise ValidationError, 'REST proxy authentication requires both username and password'
      end

      {
        '$ID' => proxy[:id].to_s.empty? ? SecureRandom.uuid : proxy[:id].to_s,
        '$Type' => 'Microflows$ProxyConfiguration',
        'UsernameExpression' => proxy[:username].to_s,
        'PasswordExpression' => proxy[:password].to_s,
        'HostExpression' => proxy[:host].to_s,
        'PortExpression' => proxy[:port].to_s,
        'UseConfigurationExpression' => proxy.fetch(:use, 'true').to_s
      }
    end

    def rest_request_handling_type(activity)
      mapping_set = !activity[:request_mapping].to_s.empty?
      variable_set = !activity[:request_variable].to_s.empty?
      if mapping_set != variable_set
        raise ValidationError,
              'REST request mapping requires both request_mapping and request_variable'
      end
      if !activity[:request_body].nil? && mapping_set
        raise ValidationError, 'REST call accepts either a request body or a request mapping'
      end

      mapping_set ? 'Mapping' : 'Custom'
    end

    def rest_request_handling_doc(activity, handling_type = rest_request_handling_type(activity))
      if handling_type == 'Custom'
        return {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$CustomRequestHandling',
          'Template' => {
            '$ID' => SecureRandom.uuid,
            '$Type' => 'Microflows$StringTemplate',
            'Parameters' => IO::BsonCodec.build_array(
              template_parameter_docs(activity[:request_parameters]), marker: 2
            ),
            'Text' => activity[:request_body].to_s
          }
        }
      end

      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$MappingRequestHandling',
        'ContentType' => 'Json',
        'MappingId' => activity[:request_mapping].to_s,
        'MappingVariableName' => activity[:request_variable].to_s
      }
    end

    def rest_result_handling_doc(activity)
      result_handling = activity.fetch(:result_handling, 'mapping').to_s
      if result_handling == 'http_response'
        if activity[:variable].to_s.empty? || activity[:result_entity].to_s.empty?
          raise ValidationError,
                'HTTP response result handling requires as and result_entity'
        end

        return {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$ResultHandling',
          'Bind' => true,
          'ImportMappingCall' => nil,
          'ResultVariableName' => activity[:variable].to_s,
          'VariableType' => {
            '$ID' => SecureRandom.uuid,
            '$Type' => 'DataTypes$ObjectType',
            'Entity' => activity[:result_entity].to_s
          }
        }
      end

      if result_handling == 'string'
        raise ValidationError, 'string REST result handling requires as' if activity[:variable].to_s.empty?
        unless activity[:result_entity].to_s.empty? && activity[:result_mapping].to_s.empty?
          raise ValidationError,
                'string REST result handling does not accept a result mapping or entity'
        end

        return {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$ResultHandling',
          'Bind' => true,
          'ImportMappingCall' => nil,
          'ResultVariableName' => activity[:variable].to_s,
          'VariableType' => {
            '$ID' => SecureRandom.uuid,
            '$Type' => 'DataTypes$StringType'
          }
        }
      end

      unless result_handling == 'mapping'
        raise ValidationError, "unsupported REST result handling #{result_handling.inspect}"
      end

      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$ResultHandling',
        'Bind' => !activity[:variable].to_s.empty?,
        'ImportMappingCall' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$ImportMappingCall',
          'Commit' => mendix_enum(activity[:commit]),
          'ContentType' => mendix_enum(activity.fetch(:result_content_type, 'json')),
          'ForceSingleOccurrence' => activity[:force_single] == true,
          'ObjectHandlingBackup' => mendix_enum(activity.fetch(:object_handling, 'create')),
          'ParameterVariableName' => activity[:parameter_variable].to_s,
          'Range' => {
            '$ID' => SecureRandom.uuid,
            '$Type' => 'Microflows$ConstantRange',
            'SingleObject' => activity[:single] == true
          },
          'ReturnValueMapping' => activity[:result_mapping].to_s
        },
        'ResultVariableName' => activity[:variable].to_s,
        'VariableType' => mapping_result_type_doc(activity)
      }
    end

    def show_form_action_doc(activity)
      major = @definition.fetch(:version).to_s.split('.').first.to_i
      settings = {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Forms$FormSettings',
        'Form' => activity[:page]
      }
      modern = modern_page_settings?
      if modern
        settings['ParameterMappings'] = IO::BsonCodec.build_array(
          Array(activity[:mappings]).map { page_parameter_mapping_doc(_1) }, marker: 2
        )
        settings['TitleOverride'] = page_title_template_doc(activity[:title])
      elsif major >= 8
        settings['TitleOverride'] = (localized_text_doc(activity[:title]) if activity[:title])
      else
        settings['FormTitle'] = (localized_text_doc(activity[:title]) if activity[:title])
        settings['Location'] = mendix_enum(activity[:location] || 'Content')
      end

      doc = {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$ShowFormAction',
        'ErrorHandlingType' => 'Rollback',
        'FormSettings' => settings
      }
      doc['FormObjectVariable'] = activity[:variable].to_s unless modern || activity[:variable].to_s.empty?
      doc['NumberOfPagesToClose'] = activity[:close_pages].to_s if major >= 8
      doc
    end

    # Page settings with parameter mappings and a title template. MxBuild 10.24
    # refuses the earlier form; the versions between 10.0 and 10.24 were not checked.
    def modern_page_settings?
      major, minor = @definition.fetch(:version).to_s.split('.').map(&:to_i)
      major >= 11 || (major == 10 && minor >= 24)
    end

    def page_title_template_doc(translations)
      return nil unless translations

      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$TextTemplate',
        'Text' => localized_text_doc(translations),
        'Parameters' => IO::BsonCodec.build_array([], marker: 2)
      }
    end

    def retrieve_range_doc(activity)
      limit = activity[:limit]
      if limit
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$CustomRange',
          'LimitExpression' => limit.to_s,
          'OffsetExpression' => ''
        }
      else
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$ConstantRange',
          'SingleObject' => activity[:single] == true
        }
      end
    end

    # "Mod.Assoc/Mod.Target" pairs before a sort attribute become entity reference steps.
    def sort_entity_ref_doc(steps)
      return nil if steps.empty?

      {
        '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$IndirectEntityRef',
        'Steps' => IO::BsonCodec.build_array(steps.each_slice(2).map do |association, destination|
          { '$ID' => SecureRandom.uuid, '$Type' => 'DomainModels$EntityRefStep',
            'Association' => association.to_s, 'DestinationEntity' => destination.to_s }
        end, marker: 2)
      }
    end

    def retrieve_sorting_doc(sorting)
      attribute, order = Array(sorting)
      major, minor = @definition.fetch(:version).to_s.split('.').map(&:to_i)
      doc = {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$RetrieveSorting',
        'SortOrder' => mendix_enum(order || 'Ascending')
      }
      if major > 7 || (major == 7 && minor >= 11)
        *steps, member = attribute.to_s.split('/')
        doc['AttributeRef'] = {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'DomainModels$AttributeRef',
          'Attribute' => steps.empty? ? member : "#{steps.last}.#{member.split('.').last}",
          'EntityRef' => sort_entity_ref_doc(steps)
        }
      else
        doc['AttributePath'] = attribute.to_s
      end
      doc
    end

    def close_form_action_doc(activity)
      major = @definition.fetch(:version).to_s.split('.').first.to_i
      doc = {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$CloseFormAction',
        'ErrorHandlingType' => 'Rollback'
      }
      doc['NumberOfPagesToClose'] = activity[:count].to_s if major >= 8
      doc
    end

    def page_parameter_mapping_doc(mapping)
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Forms$PageParameterMapping',
        'Argument' => member_value_expr(mapping[:value]),
        'Parameter' => mapping[:parameter],
        'Variable' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Forms$PageVariable',
          'PageParameter' => '',
          'SnippetParameter' => '',
          'UseAllPages' => false,
          'Widget' => ''
        }
      }
    end

    def mendix_enum(value)
      value.to_s.split('_').map(&:capitalize).join
    end

    def java_action_call_doc(activity)
      major, minor = @definition.fetch(:version).to_s.split('.').map(&:to_i)
      result_name = activity[:result_name] || activity[:variable].to_s
      value_type = if major >= 8
                     'Microflows$BasicCodeActionParameterValue'
                   else
                     'Microflows$BasicJavaActionParameterValue'
                   end
      mappings = Array(activity[:mappings]).map do |mapping|
        value = code_action_parameter_doc(
          mapping[:value], basic_type: value_type, code: false,
                           modern_java: major >= 11
        )
        if value['Argument'] &&
           (major.between?(8, 10) || (major == 7 && minor >= 11))
          value['ArgumentModel'] = no_expression_doc
        end
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$JavaActionParameterMapping',
          'Parameter' => mapping[:param],
          'Value' => value
        }
      end
      doc = {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$JavaActionCallAction',
        'ErrorHandlingType' => 'Rollback',
        'JavaAction' => activity[:name],
        'ParameterMappings' => IO::BsonCodec.build_array(mappings, marker: 2),
        'ResultVariableName' => result_name
      }
      doc['UseReturnVariable'] = activity[:use_return] == true if major >= 8 || (major == 7 && minor >= 11)
      doc['QueueSettings'] = nil if major >= 10
      doc['Queue'] = '' if major.between?(8, 9)
      doc
    end

    def javascript_action_call_doc(activity)
      result_name = activity[:result_name] || activity[:variable].to_s
      mappings = Array(activity[:mappings]).map do |mapping|
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$JavaScriptActionParameterMapping',
          'Parameter' => mapping[:param],
          'ParameterValue' => code_action_parameter_doc(
            mapping[:value],
            basic_type: 'Microflows$BasicCodeActionParameterValue',
            code: true
          )
        }
      end
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$JavaScriptActionCallAction',
        'ErrorHandlingType' => 'Abort',
        'JavaScriptAction' => activity[:name],
        'OutputVariableName' => result_name,
        'ParameterMappings' => IO::BsonCodec.build_array(mappings, marker: 2),
        'UseReturnVariable' => activity[:use_return] == true
      }
    end

    def code_action_parameter_doc(value, basic_type:, code:, modern_java: false)
      unless value.is_a?(Hash) && value[:kind]
        return {
          '$ID' => SecureRandom.uuid,
          '$Type' => basic_type,
          'Argument' => member_value_expr(value)
        }
      end

      kind = value[:kind].to_sym
      if kind == :entity_type
        entity = value[:value].to_s
        raise ValidationError, 'entity type code action parameter requires an entity' if entity.empty?

        return {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$EntityTypeCodeActionParameterValue',
          'Entity' => entity
        }
      end
      if modern_java && kind == :microflow
        return {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$MicroflowParameterValue',
          'Microflow' => value[:value]
        }
      end

      suffix = code ? 'CodeActionParameterValue' : 'JavaActionParameterValue'
      prefix, field = case kind
                      when :entity         then %w[EntityType Entity]
                      when :microflow      then %w[Microflow Microflow]
                      when :import_mapping then %w[ImportMapping ImportMapping]
                      when :export_mapping then %w[ExportMapping ExportMapping]
                      else
                        return value[:value] if value[:value].is_a?(Hash)

                        %w[Basic Argument]
                      end
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => "Microflows$#{prefix}#{suffix}",
        field => value[:value]
      }
    end

    def nanoflow_call_doc(activity)
      result_name = activity[:result_name] || activity[:variable].to_s
      mappings = Array(activity[:mappings]).map do |mapping|
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$NanoflowCallParameterMapping',
          'Argument' => member_value_expr(mapping[:value]),
          'Parameter' => mapping[:param]
        }
      end
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$NanoflowCallAction',
        'ErrorHandlingType' => 'Abort',
        'NanoflowCall' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$NanoflowCall',
          'Nanoflow' => activity[:name],
          'ParameterMappings' => IO::BsonCodec.build_array(mappings, marker: 2)
        },
        'OutputVariableName' => result_name,
        'UseReturnVariable' => activity[:use_return] == true
      }
    end

    def app_service_call_doc(activity)
      result_name = activity[:result_name] || activity[:variable].to_s
      mappings = Array(activity[:mappings]).map do |mapping|
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'AppServices$AppServiceActionParameterMapping',
          'Argument' => member_value_expr(mapping[:value]),
          'Parameter' => mapping[:param]
        }
      end
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$AppServiceCallAction',
        'AppServiceAction' => activity[:name],
        'ErrorHandlingType' => 'Rollback',
        'ParameterMappings' => IO::BsonCodec.build_array(mappings, marker: 2),
        'ResultVariableName' => result_name,
        'UseReturnVariable' => activity[:use_return] == true
      }
    end

    def validation_feedback_action_doc(activity)
      translations = activity[:translations].map do |language, text|
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Texts$Translation',
          'LanguageCode' => language,
          'Text' => text
        }
      end
      parameters = Array(activity[:parameters]).map do |expression|
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$TemplateParameter',
          'Expression' => member_value_expr(expression),
          'ExpressionModel' => no_expression_doc
        }
      end
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Microflows$ValidationFeedbackAction',
        'Association' => activity[:association].to_s,
        'Attribute' => activity[:attribute].to_s,
        'ErrorHandlingType' => mendix_enum(activity[:error]),
        'FeedbackTemplate' => {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$TextTemplate',
          'Parameters' => IO::BsonCodec.build_array(parameters, marker: 2),
          'Text' => {
            '$ID' => SecureRandom.uuid,
            '$Type' => 'Texts$Text',
            'Items' => IO::BsonCodec.build_array(translations)
          }
        },
        'ValidationVariableName' => activity[:variable]
      }
    end

    def forms_codec
      Forms::MprCodec.new(mendix_version: @definition[:version])
    end

    def no_expression_doc
      { '$ID' => SecureRandom.uuid, '$Type' => 'Expressions$NoExpression' }
    end

    def template_parameter_docs(parameters)
      Array(parameters).map do |expression|
        {
          '$ID' => SecureRandom.uuid,
          '$Type' => 'Microflows$TemplateParameter',
          'Expression' => member_value_expr(expression),
          'ExpressionModel' => no_expression_doc
        }
      end
    end

    def localized_text_doc(translations)
      {
        '$ID' => SecureRandom.uuid,
        '$Type' => 'Texts$Text',
        'Items' => IO::BsonCodec.build_array(
          translations.map do |language, text|
            {
              '$ID' => SecureRandom.uuid,
              '$Type' => 'Texts$Translation',
              'LanguageCode' => language.to_s,
              'Text' => text.to_s
            }
          end
        )
      }
    end

    def variable_type_doc(type)
      return { '$ID' => SecureRandom.uuid }.merge(type) if type.is_a?(Hash)

      native_type = type.to_s
      unless native_type.include?('$')
        type_name = native_type.split('_').map(&:capitalize).join
        type_name = 'DateTime' if type_name == 'Datetime'
        native_type = "DataTypes$#{type_name}Type"
      end
      { '$ID' => SecureRandom.uuid, '$Type' => native_type }
    end

    def change_action_item_doc(member, entity: nil)
      association = qualified_association_identifier(member[:association], entity)
      attribute = qualified_attribute_identifier(member[:attribute], entity)
      if member[:association] && !association
        raise SerializationError,
              "cannot qualify association #{member[:association].inspect} without an object entity"
      end
      if member[:attribute] && !attribute
        raise SerializationError,
              "cannot qualify attribute #{member[:attribute].inspect} without an object entity"
      end
      { '$ID' => SecureRandom.uuid, '$Type' => 'Microflows$ChangeActionItem',
        'Association' => association.to_s,
        'Attribute' => attribute.to_s,
        'Type' => mendix_enum(member[:operation] || 'Set'),
        'Value' => member_value_expr(member[:value]),
        'ValueModel' => no_expression_doc }
    end

    def qualified_association_identifier(association, entity = nil)
      value = association.to_s
      return if value.empty?

      value = value.tr('/', '.')
      return value if value.include?('.')

      entity_name = qualified_entity_name(entity)
      return unless entity_name

      "#{entity_name.split('.').first}.#{value}"
    end

    def member_value_expr(value)
      case value
      when Symbol then "$#{value}"
      when Integer, Float then value.to_s
      when true, false    then value.to_s
      when nil            then ''
      else value.to_s
      end
    end

    def nanoflow_doc(flow, module_name = nil, identity_by_unit_id: false, qualified: false)
      doc = microflow_doc(flow, module_name, identity_by_unit_id:, qualified:)
      normalize_nanoflow_error_handling!(doc)
      doc.merge(
        '$Type' => 'Microflows$Nanoflow',
        'AllowConcurrentExecution' => nil,
        'UseListParameterByReference' => true
      ).compact
    end

    def rule_doc(flow, module_name = nil, identity_by_unit_id: false, qualified: false)
      doc = microflow_doc(flow, module_name, identity_by_unit_id:, qualified:)
      doc.delete('AllowConcurrentExecution')
      doc.delete('AllowedModuleRoles')
      doc.merge(
        '$Type' => 'Microflows$Rule',
        'ExportLevel' => flow.fetch(:export_level, 'Hidden').to_s,
        'ReturnVariableName' => flow[:return_variable_name].to_s
      )
    end

    def normalize_nanoflow_error_handling!(value)
      case value
      when Hash
        value['ErrorHandlingType'] = 'Abort' if value['ErrorHandlingType'] == 'Rollback'
        value.each_value { normalize_nanoflow_error_handling!(_1) }
      when Array
        value.each { normalize_nanoflow_error_handling!(_1) }
      end
      value
    end

    def text_doc(text)
      { '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Text',
        'Items' => IO::BsonCodec.build_array([
                                               { '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Translation',
                                                 'LanguageCode' => 'en_US', 'Text' => text }
                                             ]) }
    end

    def client_template_doc(text, parameters: [], entity: nil, translations: {}, fallback: '')
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$ClientTemplate',
        'Fallback' => text_doc(fallback),
        'Parameters' => IO::BsonCodec.build_array(
          Array(parameters).map { client_template_parameter_doc(_1, entity:) }, marker: 2
        ),
        'Template' => caption_text_doc(text.to_s, translations)
      }
    end

    def caption_text_doc(text, translations)
      document = text_doc(text)
      return document if translations.empty?

      document['Items'] = IO::BsonCodec.build_array(
        { 'en_US' => text }.merge(Caption.translations(translations)).map do |language, translation|
          { '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Translation', 'LanguageCode' => language, 'Text' => translation }
        end
      )
      document
    end

    def client_template_parameter_doc(expression, entity: nil)
      return structured_caption_parameter_doc(expression, entity:) if expression.is_a?(Hash)

      expression = expression.to_s
      attribute = expression.delete_prefix('$currentObject/') if expression.start_with?('$currentObject/')
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$ClientTemplateParameter',
        'AttributeRef' => attribute_ref_doc(attribute, entity:),
        'Expression' => attribute ? '' : expression,
        'FormattingInfo' => formatting_info_doc,
        'SourceVariable' => nil
      }
    end

    def structured_caption_parameter_doc(parameter, entity: nil)
      parameter = Caption.parameter(parameter)
      document = client_template_parameter_doc('', entity:)
      document['AttributeRef'] = attribute_ref_doc(parameter[:attribute], entity:)
      document['Expression'] = parameter.fetch(:expression, '')
      document['SourceVariable'] = data_view_page_variable_doc(parameter[:source])
      parameter.fetch(:format, {}).each do |key, value|
        document['FormattingInfo'][Caption::FORMAT_FIELDS.fetch(key)] = value
      end
      document
    end

    def empty_client_template_doc
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$ClientTemplate',
        'Fallback' => {
          '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Text',
          'Items' => IO::BsonCodec.build_array([])
        },
        'Parameters' => IO::BsonCodec.build_array([], marker: 2),
        'Template' => {
          '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Text',
          'Items' => IO::BsonCodec.build_array([])
        }
      }
    end

    def appearance_doc(class_name = '')
      {
        '$ID' => SecureRandom.uuid, '$Type' => 'Forms$Appearance',
        'Class' => class_name.to_s,
        'DesignProperties' => IO::BsonCodec.build_array([]),
        'DynamicClasses' => '', 'Style' => ''
      }
    end

    def array_items(value)
      IO::BsonCodec.parse_array(value)[:items]
    end
  end
end
