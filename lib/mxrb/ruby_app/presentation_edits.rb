# frozen_string_literal: true

module Mxrb
  module RubyApp
    # rubocop:disable Metrics
    # Carries edits of exported layouts and snippets to their native documents, as
    # PageEdits does for pages. A file still equal to its baseline is not evaluated.
    # Menus, images and icons have no native counterpart here, so editing one raises.
    class PresentationEdits
      BASELINE_DIRECTORY = File.join('.mxrb', 'presentation_baselines')
      SOURCE_DIRECTORY = File.join('app', 'presentation')
      DOCUMENT_KINDS = %w[layout snippet].freeze
      # The exporter wraps a layout in this container to show the layout's own appearance.
      LAYOUT_APPEARANCE = 'LayoutAppearance'

      def self.write_baselines(root)
        source = File.join(root, SOURCE_DIRECTORY)
        return unless File.directory?(source)

        FileUtils.mkdir_p(File.dirname(File.join(root, BASELINE_DIRECTORY)))
        FileUtils.cp_r(source, File.join(root, BASELINE_DIRECTORY))
      end

      def initialize(project, manifest)
        @project = project
        @manifest = manifest
        @root = manifest.root
      end

      def apply!(deferred_references: nil)
        return unless File.directory?(File.join(@root, BASELINE_DIRECTORY)) && edited?

        before = baseline_resources
        after = Registry.all(:presentation)
        documents = @project.modules.flat_map do |mod|
          mod.presentation_documents.map { ["#{mod.name}.#{_1.fetch(:name)}", _1] }
        end.to_h
        changed = (before.keys | after.keys).reject { before[_1] == after[_1] }
        return if changed.empty?

        @removed_contracts = []
        @project.mpr.transaction do
          changed.sort_by { after[_1] ? 0 : 1 }.each { apply_resource(_1, before[_1], after[_1], documents[_1]) }
          if deferred_references
            deferred_references.concat(@removed_contracts)
          else
            PresentationReferences.validate!(@project, @removed_contracts)
          end
        end
        @project.refresh!
      end

      private

      def edited?
        sources(BASELINE_DIRECTORY) != sources(SOURCE_DIRECTORY)
      end

      def sources(directory)
        base = File.join(@root, directory)
        Dir.glob('**/*.rb', base:).sort.to_h { [_1, File.binread(File.join(base, _1))] }
      end

      def baseline_resources
        registered = Registry.snapshot
        Registry.reset!
        Dir.glob('**/*.rb', base: File.join(@root, BASELINE_DIRECTORY)).sort.each do |path|
          PageEdits.evaluate(@manifest, File.join(@root, BASELINE_DIRECTORY, path))
        end
        Registry.all(:presentation)
      ensure
        Registry.restore!(registered)
      end

      def apply_resource(name, before, after, document)
        return create_resource(name, after) unless before
        return remove_resource(name, document) unless after

        kind = after.fetch(:kind)
        unless before.fetch(:kind) == kind && DOCUMENT_KINDS.include?(kind)
          unsupported!(name, "editing a #{kind} is not supported yet")
        end
        unless PageEdits.comparable(before.except(:widgets, :parameters, :variables, :mode)) ==
               PageEdits.comparable(after.except(:widgets, :parameters, :variables, :mode))
          unsupported!(name, 'unknown presentation property changed')
        end

        changes = PageEdits::Comparison.new(name, snapshot(before), snapshot(after)).changes
        mode_changed = before[:mode] != after[:mode]
        return if changes.empty? && !mode_changed

        unsupported!(name, 'the document is not in the model') unless document

        raw = document.fetch(:doc)
        previous = Marshal.load(Marshal.dump(raw))
        (raw['Content'] || raw)['LayoutType'] = layout_mode(after[:mode]) if mode_changed
        PageEdits::Document.new(name, raw, language: @manifest.data.dig('languages', 'default'),
                                           version: @project.mendix_version).apply(changes.map do
                                                                                     layout_appearance(_1)
                                                                                   end)
        PageEditConsistency.enforce!(name, previous, raw, PageEditConsistency.string_lengths(@project))
        @project.mpr.update_unit(document.fetch(:id), raw)
        removed = PresentationReferences.removed(previous, raw)
        @removed_contracts << [name, document.fetch(:id), removed] unless removed.empty?
      end

      def layout_appearance(change)
        kind, widget, key, value = change
        kind == :appearance && widget == LAYOUT_APPEARANCE ? [:page_appearance, key, value] : change
      end

      def snapshot(resource)
        { title: '', appearance_class: '', appearance_style: '', allowed_module_roles: [], data_source: nil,
          presentation: PageEdits.comparable(resource.slice(:parameters, :variables)),
          widgets: PageEdits.comparable(resource.fetch(:widgets)) }
      end

      def create_resource(name, resource)
        kind = resource.fetch(:kind)
        unsupported!(name, "creating a #{kind} is not supported") unless DOCUMENT_KINDS.include?(kind)
        module_name, short = name.split('.', 2)
        mod = @project.modules.find { _1.name == module_name }
        unsupported!(name, 'the owning module does not exist') unless mod && short&.match?(/\A[A-Za-z_]\w*\z/)

        writer = Writer.new('.', version: @project.mendix_version, modules: [])
        widgets = resource.fetch(:widgets).map do |widget|
          writer.send(:editable_widget_doc, writer.send(:symbolize_data_view_value, widget), module_name:)
        end
        raw = { '$ID' => SecureRandom.uuid, '$Type' => "Forms$#{kind.capitalize}", 'Name' => short,
                'CanvasHeight' => 600, 'CanvasWidth' => 800, 'Documentation' => '', 'Excluded' => false,
                'ExportLevel' => 'Hidden' }
        if kind == 'snippet'
          raw.merge!('Type' => 'Web', 'Widgets' => [2, *widgets], 'Parameters' => [3], 'Variables' => [3])
          if writer.send(:oldest_layout_contract?)
            raw.delete('Widgets')
            raw['Widget'] = writer.send(:legacy_single_widget, widgets)
          end
          %w[parameters variables].each do |key|
            PageEditContracts.collection(raw, key, [], PageEdits.comparable(resource.fetch(key.to_sym, [])))
          end
        else
          raw.merge!('Appearance' => writer.send(:appearance_doc), 'Content' => {
                       '$ID' => SecureRandom.uuid, '$Type' => 'Forms$WebLayoutContent',
                       'LayoutType' => layout_mode(resource[:mode]), 'LayoutCall' => nil, 'Widgets' => [2, *widgets]
                     })
          raw = writer.send(:legacy_layout_doc, raw, module_name:) if writer.send(:legacy_layout?)
        end
        @project.mpr.insert_unit(container_uuid: mod.id, containment_name: 'Documents', contents_doc: raw)
      end

      def layout_mode(mode)
        { nil => 'Responsive', 'responsive' => 'Responsive', 'modal' => 'ModalPopup', 'popup' => 'Popup' }.fetch(mode)
      end

      def remove_resource(name, document)
        unsupported!(name, 'the document is not in the model') unless document
        id = document.fetch(:id)
        referenced = @project.mpr.all_units.any? do |unit|
          unit.fetch('UnitID') != id && reference?(@project.mpr.parse_contents(unit), name)
        end
        unsupported!(name, 'update or remove its callers before deleting this resource') if referenced
        unsupported!(name, 'the resource has child units') unless @project.children_of(id).empty?

        @project.mpr.delete_unit(id)
      end

      def reference?(value, name)
        case value
        when Hash then value.values.any? { reference?(_1, name) }
        when Array then value.any? { reference?(_1, name) }
        when String then value == name || value.start_with?("#{name}.")
        else false
        end
      end

      def unsupported!(name, reason) = raise(PageEdits::UnsupportedEdit, "#{name}: #{reason}")
    end
    # rubocop:enable Metrics
  end
end
