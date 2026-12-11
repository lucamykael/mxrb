# frozen_string_literal: true

require_relative 'page_edit_properties'
require_relative 'page_edit_texts'
require_relative 'page_edit_contracts'
require_relative 'page_edit_bindings'
require_relative 'page_edit_consistency'
require_relative 'page_widget_renames'
require_relative 'page_edit_translations'
require_relative 'presentation_references'

module Mxrb
  module RubyApp
    # rubocop:disable Metrics
    # Carries edits of an exported Ruby page to its native Mendix document.
    #
    # The Ruby page is a leaner projection of the document, so the document cannot
    # be rebuilt from it. The export keeps the page's source as a baseline. A page
    # still equal to its baseline leaves the document untouched; otherwise the two
    # evaluated pages are compared and only the differences are applied. An edit
    # with no native counterpart here raises instead of being lost.
    class PageEdits
      BASELINE_DIRECTORY = File.join('.mxrb', 'page_baselines')
      CAPTION_PATHS = [%w[caption], %w[options caption]].freeze
      APPEARANCE_PATHS = { %w[options class] => 'Class', %w[options style] => 'Style' }.freeze
      PAGE_APPEARANCE = { appearance_class: 'Class', appearance_style: 'Style' }.freeze
      # The fields that show a widget's caption. Older models repeat it in two of them.
      CAPTION_FIELDS = %w[Caption CaptionTemplate Label LabelTemplate LabelText].freeze

      # An edit of a Ruby page that this synchronization cannot apply to the document.
      class UnsupportedEdit < ValidationError; end

      def self.baseline_path(root, unit_id) = File.join(root, BASELINE_DIRECTORY, "#{unit_id}.rb")
      def self.baseline?(root, unit_id) = File.file?(baseline_path(root, unit_id))

      def self.write_baseline(root, unit_id, source_path)
        path = baseline_path(root, unit_id)
        FileUtils.mkdir_p(File.dirname(path))
        FileUtils.cp(source_path, path)
      end

      # A value as JSON, without the element identities. Declarations of unsupported
      # structures generate those each time they are evaluated, and they are not edits.
      def self.comparable(value)
        case value
        when Hash then value.to_h { [_1.to_s, comparable(_2)] }.except('$ID')
        when Array then value.map { comparable(_1) }
        else JSON.parse(JSON.generate(value))
        end
      end

      # Under the same contexts as the application's own sources.
      def self.evaluate(manifest, path)
        SourceIdentity.with(manifest) do |identities|
          PageDesignIdentity.with(manifest) do
            PluggableProperties.with(manifest) do
              RubyApp.with_native_fragments(manifest.root) { identities.load_file(path) { load path, true } }
            end
          end
        end
      end

      def initialize(project, manifest)
        @project = project
        @manifest = manifest
        @root = manifest.root
      end

      def apply!(deferred_references: nil)
        documents = @project.modules.flat_map(&:pages).to_h { [_1.id, _1] }
        edited = @manifest.modules.flat_map { _1.fetch('pages') }.select { edited?(_1) }
        return if edited.empty?

        @removed_contracts = []
        @project.mpr.transaction do
          edited.each { apply_page(_1, documents.fetch(_1.fetch('id'))) }
          if deferred_references
            deferred_references.concat(@removed_contracts)
          else
            PresentationReferences.validate!(@project, @removed_contracts)
          end
        end
        @project.refresh!
      end

      private

      def edited?(entry)
        return false unless self.class.baseline?(@root, entry.fetch('id'))

        page = Registry.fetch(:page, entry.fetch('name'))
        unsupported!(entry.fetch('name'), 'the page declaration was removed or renamed') unless page
        return false if page.native_definition

        current = File.join(@root, entry.fetch('path'))
        !File.file?(current) ||
          File.binread(current) != File.binread(self.class.baseline_path(@root, entry.fetch('id')))
      end

      def apply_page(entry, document)
        name = entry.fetch('name')
        changes = Comparison.new(name, snapshot(baseline_page(entry)), snapshot(Registry.fetch(:page, name))).changes
        return if changes.empty?

        raw = document.raw_document
        before = Marshal.load(Marshal.dump(raw))
        Document.new(name, raw, language: @manifest.data.dig('languages', 'default'),
                                version: @project.mendix_version, layouts: layout_documents).apply(changes)
        PageEditConsistency.enforce!(name, before, raw, PageEditConsistency.string_lengths(@project))
        @project.mpr.update_unit(document.id, raw)
        removed = PresentationReferences.removed(before, raw)
        @removed_contracts << [name, document.id, removed] unless removed.empty?
      end

      def layout_documents
        @project.modules.flat_map do |mod|
          mod.presentation_documents.map { ["#{mod.name}.#{_1.fetch(:name)}", _1.fetch(:doc)] }
        end.to_h
      end

      def snapshot(page)
        {
          title: page.title.to_s, appearance_class: page.appearance_class.to_s,
          title_translations: self.class.comparable(page.title_translations || {}),
          appearance_style: page.appearance_style.to_s,
          allowed_module_roles: Array(page.allowed_module_roles).map(&:to_s),
          presentation: self.class.comparable(page.presentation_contract || {}),
          excluded: page.excluded?,
          widget_renames: page.widget_renames || {},
          data_source: self.class.comparable(page.data_source),
          widgets: self.class.comparable(page.widgets)
        }
      end

      # Evaluates the baseline apart from the application's own declarations.
      def baseline_page(entry)
        registered = Registry.snapshot
        Registry.reset!
        self.class.evaluate(@manifest, self.class.baseline_path(@root, entry.fetch('id')))
        Registry.fetch(:page, entry.fetch('name'))
      ensure
        Registry.restore!(registered)
      end

      def unsupported!(page, reason) = raise(UnsupportedEdit, "#{page}: #{reason}")

      # Compares two evaluated pages and lists the differences that have a native counterpart.
      class Comparison
        attr_reader :changes

        def initialize(page, before, after)
          @page = page
          @changes = []
          before = Marshal.load(Marshal.dump(before))
          after.fetch(:widget_renames, {}).each do |old, name|
            @changes << [:rename, old, name]
            before[:widgets] = PageWidgetRenames.semantic(before.fetch(:widgets), old, name, require_widget: true)
            before[:presentation] = PageWidgetRenames.semantic(before.fetch(:presentation, {}), old, name)
          end
          @widgets_before = {}
          collect_widgets(before.fetch(:widgets))
          unless before.fetch(:data_source) == after.fetch(:data_source)
            source = after.fetch(:data_source)
            unless source.is_a?(Hash) && %w[context association microflow nanoflow listen].include?(source['kind'])
              unsupported!('data_source requires a supported source')
            end
            @changes << [:root_source, before.fetch(:data_source), source]
          end
          @changes << [:roles, before.fetch(:allowed_module_roles), after.fetch(:allowed_module_roles)] unless
            before.fetch(:allowed_module_roles) == after.fetch(:allowed_module_roles)
          compare_presentation(before.fetch(:presentation, {}), after.fetch(:presentation, {}))
          @changes << [:excluded, before.fetch(:excluded, false), after.fetch(:excluded, false)] unless
            before.fetch(:excluded, false) == after.fetch(:excluded, false)
          compare_scalar_page_fields(before, after)
          compare(before.fetch(:widgets), after.fetch(:widgets), 'widgets', nil, [])
          @changes.uniq!
        end

        private

        def collect_widgets(value)
          case value
          when Hash
            @widgets_before[value['name']] = value if value.key?('type') && value.key?('name')
            value.each_value { collect_widgets(_1) }
          when Array then value.each { collect_widgets(_1) }
          end
        end

        def compare_presentation(before, after)
          @changes.concat(PageEditContracts.changes(before, after))
        rescue ArgumentError => e
          unsupported!(e.message)
        end

        def compare_scalar_page_fields(before, after)
          old_title = before.fetch(:title)
          new_title = after.fetch(:title)
          @changes << [:title, old_title, new_title] unless old_title == new_title
          if before.fetch(:title_translations, {}) != after.fetch(:title_translations, {})
            @changes << [:title_translations, before.fetch(:title_translations, {}),
                         after.fetch(:title_translations, {})]
          end
          PAGE_APPEARANCE.each do |field, key|
            value = after.fetch(field)
            @changes << [:page_appearance, key, value] unless before.fetch(field) == value
          end
        end

        def compare(before, after, path, widget, relative)
          return if before == after

          if widget && widget[:type] == 'layout' && relative == %w[options layout]
            @changes << [:layout, before, after]
          elsif widget && relative.size == 2 && relative.first == 'options' &&
                PageEditTranslations.supported?(relative.last)
            @changes << [:translations_property, widget.fetch(:name), relative.last, before, after]
          elsif widget && (relative == ['events'] || relative == %w[options
                                                                    attribute] || relative == %w[options parameters] ||
                           relative == %w[options source_variable] ||
                           (widget[:type] == 'snippet' && [%w[options snippet],
                                                           %w[options arguments]].include?(relative)) ||
                        (widget[:type] == 'data_view' && relative == %w[options source]) ||
                        (widget[:type] == 'pluggable_widget' && relative == %w[options properties]))
            @changes << [:binding, widget.fetch(:name), relative.last, before, after]
          elsif before.is_a?(Hash) && after.is_a?(Hash)
            compare_hashes(before, after, path, widget, relative)
          elsif (before.is_a?(Hash) && after.nil?) || (before.nil? && after.is_a?(Hash))
            compare_hashes(before.to_h, after.to_h, path, widget, relative)
          elsif (before.is_a?(Array) || before.nil?) && (after.is_a?(Array) || after.nil?)
            compare_arrays(before.to_a, after.to_a, path, widget, relative)
          else
            compare_values(before, after, path, widget, relative)
          end
        end

        def compare_hashes(before, after, path, widget, relative)
          if before.key?('type') && after.key?('type')
            compare_widgets(before, after, path)
          else
            (before.keys | after.keys).each do |key|
              compare(before[key], after[key], "#{path}.#{key}", widget, relative + [key])
            end
          end
        end

        def compare_widgets(before, after, path)
          name = after['name'].to_s
          layout = before['type'] == 'layout' && after['type'] == 'layout'
          unsupported!("#{path} changed its widget name without a declared rename") \
            unless layout || before['name'] == after['name']
          return replace_widget(before, after, path) unless before['type'] == after['type']

          (before.keys | after.keys).each do |key|
            next if layout && key == 'name'

            compare(before[key], after[key], "#{path}.#{key}", { name:, type: after.fetch('type') }, [key])
          end
        end

        # The same name with another type is a new widget in the same place.
        # Widgets it keeps underneath stay stored and are compared on their own.
        def replace_widget(before, after, path)
          unsupported!("#{path} cannot turn a layout call into a widget or a widget into one") \
            if [before, after].any? { _1['type'] == 'layout' }

          @changes << [:replace, after.fetch('name'), after]
          after.each_value { compare_moved_descendants(_1, path) }
        end

        def compare_arrays(before, after, path, widget, relative)
          if widget_list?(before) && widget_list?(after)
            compare_widget_lists(before, after, path, widget, relative)
          elsif before.size == after.size
            before.each_index { compare(before[_1], after[_1], "#{path}[#{_1}]", widget, relative + [_1]) }
          else
            unsupported!("#{path} changed in a way that cannot be applied to the document")
          end
        end

        def widget_list?(list)
          names = list.map { _1.is_a?(Hash) && _1.key?('type') ? _1['name'].to_s : '' }
          names.none?(&:empty?) && names.uniq.size == names.size
        end

        def compare_widget_lists(before, after, path, widget, relative)
          if before.one? && after.one? && before.first['type'] == 'layout' && after.first['type'] == 'layout'
            return compare_widgets(before.first, after.first, path)
          end

          names_before = before.map { _1.fetch('name') }
          names_after = after.map { _1.fetch('name') }
          added = names_after - names_before
          if added.empty?
            (names_before - names_after).each { @changes << [:remove, _1] }
            kept = names_before & names_after
            @changes << [:order, names_after] unless kept == names_after
          else
            @changes << [:children, widget, relative, names_before, after]
          end
          after.each do |entry|
            previous = @widgets_before[entry.fetch('name')]
            if previous
              compare_widgets(previous, entry, "#{path}.#{entry.fetch('name')}")
            else
              compare_moved_descendants(entry, path)
            end
          end
        end

        def compare_moved_descendants(value, path)
          case value
          when Hash
            previous = @widgets_before[value['name']] if value.key?('type')
            return compare_widgets(previous, value, path) if previous

            value.each_value { compare_moved_descendants(_1, path) }
          when Array then value.each { compare_moved_descendants(_1, path) }
          end
        end

        def compare_values(before, after, path, widget, relative)
          if widget && CAPTION_PATHS.include?(relative)
            @changes << [:caption, widget.fetch(:name), before.to_s, after.to_s]
          elsif widget && APPEARANCE_PATHS.key?(relative)
            @changes << [:appearance, widget.fetch(:name), APPEARANCE_PATHS.fetch(relative), after.to_s]
          elsif widget && relative.size == 2 && relative.first == 'options' &&
                PageEditProperties.supported?(widget.fetch(:type), relative.last)
            @changes << [:property, widget.fetch(:name), widget.fetch(:type), relative.last, before, after]
          elsif widget && relative.size == 2 && relative.first == 'options' &&
                PageEditTexts.supported?(widget.fetch(:type), relative.last)
            @changes << [:text_property, widget.fetch(:name), widget.fetch(:type), relative.last, before, after]
          else
            unsupported!("#{path} changed from #{before.inspect} to #{after.inspect}, " \
                         'which cannot be applied to the document yet')
          end
        end

        def unsupported!(reason) = raise(UnsupportedEdit, "#{@page}: #{reason}")
      end

      # Applies listed differences to the raw document of a page.
      class Document
        WIDGET_REFERENCES = %w[Widget ListenTarget PopupCloseAction].freeze

        def initialize(page, raw, language: nil, version: '11.12.1', layouts: {})
          @page = page
          @raw = raw
          @language = language
          @version = version
          @layouts = layouts
          @bindings = PageEditBindings.new(page, version:)
        end

        def apply(changes)
          renamed, changes = changes.partition { _1.first == :rename }
          renamed.each { send(*_1) }
          @original_widgets = {}
          each_value(@raw) do |value|
            (@original_widgets[value['Name']] ||= []) << value if widget?(value)
          end
          removed, remaining = changes.partition { _1.first == :remove }
          removed.each { send(*_1) }
          structural, values = remaining.partition { _1.first == :children }
          structural.each { send(*_1) }
          replaced, values = values.partition { _1.first == :replace }
          replaced.each { send(*_1) }
          layouts, values = values.partition { _1.first == :layout }
          layouts.each { send(*_1) }
          values.each { send(*_1) }
        end

        private

        def title(before, after) = replace_text(@raw.fetch('Title'), before, after, 'the page title')

        def title_translations(before, after)
          PageEditTranslations.apply({ 'Caption' => @raw.fetch('Title') }, 'caption_translations', before, after)
        end

        def page_appearance(key, value) = set_appearance(@raw, key, value, 'the page')

        def appearance(name, key, value) = set_appearance(widget(name), key, value, name)

        def binding(name, key, before, after)
          @bindings.public_send(key, widget(name), before, after)
        rescue ArgumentError, KeyError => e
          unsupported!("#{name}.#{key}: #{e.message}")
        end

        def root_source(before, after)
          roots = Model::Page.allocate.send(:widget_roots, @raw)
          unless roots.one? && roots.first['$Type'] == 'Forms$DataView'
            unsupported!('data_source requires one root DataView')
          end

          @bindings.source(roots.first, before, after)
        rescue ArgumentError, KeyError => e
          unsupported!(e.message)
        end

        def property(name, type, key, before, after)
          PageEditProperties.apply(widget(name), type, key, before, after)
        rescue ArgumentError => e
          unsupported!("#{name}.#{key}: #{e.message}")
        end

        def text_property(name, type, key, before, after)
          PageEditTexts.apply(widget(name), type, key, before, after, language: @language)
        rescue ArgumentError => e
          unsupported!("#{name}.#{key}: #{e.message}")
        end

        def translations_property(name, key, before, after)
          PageEditTranslations.apply(widget(name), key, before, after)
        rescue ArgumentError => e
          unsupported!("#{name}.#{key}: #{e.message}")
        end

        def popup(key, before, after)
          PageEditContracts.apply(@raw, key, before, after)
        rescue ArgumentError => e
          unsupported!(e.message)
        end

        def layout(before, after)
          call = @raw.fetch('FormCall')
          key = call.key?('Form') ? 'Form' : 'Layout'
          NativeEditPatch.assert_baseline!(call[key], before, 'Layout')
          resource = Registry.fetch(:presentation, after)
          unless @layouts.key?(after) || resource&.fetch(:kind) == 'layout'
            unsupported!("layout #{after} does not exist")
          end

          call[key] = after
          Array(call['Arguments']).grep(Hash).each do |argument|
            parameter = argument['Parameter'].to_s
            if parameter.start_with?("#{before}.")
              argument['Parameter'] =
                "#{after}.#{parameter.delete_prefix("#{before}.")}"
            end
          end
        end

        def popup_mode(_before, after)
          call = @raw.fetch('FormCall')
          resource = Registry.fetch(:presentation, call['Layout'] || call['Form'])
          mode = resource && resource[:mode]
          mode ||= PresentationContracts.popup_mode(@raw, @layouts)
          return if %w[modal popup].include?(after) && mode == after

          unsupported!('popup mode must match the selected layout; edit its declaration or select a matching layout')
        end

        def contract(key, before, after)
          PageEditContracts.contract(@raw, key, before, after)
        rescue ArgumentError, KeyError => e
          unsupported!(e.message)
        end

        def excluded(before, after)
          NativeEditPatch.assert_baseline!(@raw.fetch('Excluded', false), before, 'Excluded')
          @raw['Excluded'] = after
        end

        def roles(before, after)
          field = @raw.key?('AllowedRoles') ? 'AllowedRoles' : 'AllowedModuleRoles'
          list = @raw.fetch(field)
          NativeEditPatch.assert_baseline!(list.drop(1), before, field)
          @raw[field] = [list.first, *after]
        rescue ArgumentError, KeyError => e
          unsupported!(e.message)
        end

        # Mendix before 8 keeps the class and style on the widget itself.
        def set_appearance(owner, key, value, label)
          holder = owner['Appearance'] || owner
          unsupported!("#{label} has no #{key} in the document") unless holder.key?(key)

          holder[key] = value
        end

        def caption(name, before, after)
          texts = owner_texts(widget(name)).select { |_field, text| translations(text, before).any? }
          unsupported!("no caption of #{name} reads #{before.inspect} in the document") if texts.empty?

          captions = texts.select { |field, _text| CAPTION_FIELDS.include?(field) }
          unsupported!("more than one text of #{name} reads #{before.inspect}") if captions.empty? && texts.size > 1

          (captions.empty? ? texts : captions).map(&:last).each { replace_text(_1, before, after, name) }
        end

        def remove(name)
          widget(name)
          each_value(@raw) do |value|
            if value.is_a?(Array)
              value.delete_if { named?(_1, name) }
            elsif value.is_a?(Hash)
              value.each { |key, child| value[key] = nil if named?(child, name) }
            end
          end
        end

        def rename(before, after)
          owner = widget(before)
          each_value(@raw) do |value|
            unsupported!("widget name #{after} is already used") if named?(value, after)
          end
          owner['Name'] = after
          each_value(@raw) do |value|
            next unless value.is_a?(Hash)

            WIDGET_REFERENCES.each do |key|
              value[key] = after if value[key] == before
              value[key] = "#{@page}.#{after}" if value[key] == "#{@page}.#{before}"
            end
          end
        end

        def children(parent, relative, before, after)
          holder, field = child_slot(parent, relative, before)
          writer = Writer.new('.', version: @version, modules: [])
          children = after.map do |entry|
            existing = @original_widgets.fetch(entry.fetch('name'), [])
            unsupported!("ambiguous widget #{entry.fetch('name')}") if existing.size > 1
            next existing.first if existing.one?

            semantic = writer.send(:symbolize_data_view_value, entry)
            preserve_moved_widgets(writer.send(:editable_widget_doc, semantic, module_name: @page.split('.').first))
          end
          previous = holder[field]
          holder[field] = if previous.is_a?(Array)
                            [previous.first, *children]
                          else
                            writer.send(:legacy_single_widget, children)
                          end
        rescue ArgumentError, KeyError => e
          unsupported!(e.message)
        end

        def replace(name, entry)
          previous = widget(name)
          each_value(@raw) do |value|
            next unless value.is_a?(Hash) && WIDGET_REFERENCES.any? { [name, "#{@page}.#{name}"].include?(value[_1]) }

            unsupported!("#{name} is referenced by another element and cannot change its type")
          end
          writer = Writer.new('.', version: @version, modules: [])
          semantic = writer.send(:symbolize_data_view_value, entry)
          replacement = writer.send(:editable_widget_doc, semantic, module_name: @page.split('.').first)
          replacement.transform_values! { preserve_moved_widgets(_1) }
          each_value(@raw) do |value|
            if value.is_a?(Array)
              value.map! { _1.equal?(previous) ? replacement : _1 }
            elsif value.is_a?(Hash)
              value.each { |key, child| value[key] = replacement if child.equal?(previous) }
            end
          end
        rescue ArgumentError, KeyError => e
          unsupported!("#{name}: #{e.message}")
        end

        def preserve_moved_widgets(value)
          if widget?(value)
            existing = @original_widgets.fetch(value['Name'], [])
            unsupported!("ambiguous widget #{value['Name']}") if existing.size > 1
            return existing.first if existing.one?
          end
          case value
          when Hash then value.transform_values! { preserve_moved_widgets(_1) }
          when Array then value.map! { preserve_moved_widgets(_1) }
          else value
          end
        end

        def child_slot(parent, relative, before)
          if before.any?
            each_value(@raw) do |value|
              next unless value.is_a?(Hash)

              value.each do |key, child|
                return [value, key] if named?(child, before.first) ||
                                       (child.is_a?(Array) && child.any? { named?(_1, before.first) })
              end
            end
          end
          if parent && parent[:type] == 'layout' && relative.first == 'regions'
            call = @raw.fetch('FormCall')
            argument = Array(call['Arguments']).grep(Hash).find do |entry|
              entry['Parameter'].to_s.split('.').last == relative.last
            end
            unsupported!("missing layout slot #{relative.last}") unless argument

            return [argument, argument.key?('Widgets') ? 'Widgets' : 'Widget']
          end
          owner = if !parent || (parent[:name] == 'LayoutAppearance' && @raw['$Type'] == 'Forms$Layout')
                    @raw['Content'] || @raw
                  else
                    widget(parent.fetch(:name))
                  end
          fields = { ['children'] => %w[Widgets Widget], ['body'] => %w[Widgets Widget],
                     ['footer'] => %w[FooterWidgets FooterWidget], [] => %w[Widgets Widget] }[relative]
          field = fields&.find { owner.key?(_1) }
          return nested_child_slot(owner, relative) unless field

          [owner, field]
        end

        def nested_child_slot(owner, relative)
          keys = relative.reject { _1 == 'options' }
          mapping = { 'rows' => 'Rows', 'columns' => 'Columns', 'cells' => 'Cells', 'tabs' => 'TabPages',
                      'widgets' => 'Widgets' }
          keys.each_with_index do |key, index|
            if key.is_a?(Integer) && owner.is_a?(Array)
              owner = owner.fetch(key + (owner.first.is_a?(Integer) ? 1 : 0))
              next
            end
            field = mapping[key]
            unsupported!("cannot resolve the child slot #{relative.inspect}") unless field && owner.is_a?(Hash)
            field = 'Widget' if field == 'Widgets' && !owner.key?(field) && owner.key?('Widget')
            return [owner, field] if index == keys.size - 1 && owner.key?(field)

            owner = owner.fetch(field)
          end
          unsupported!("cannot resolve the empty child slot #{relative.inspect}")
        end

        def order(names)
          list = list_holding(names.first)
          placed = names.map do |name|
            list.find { named?(_1, name) } || unsupported!("#{name} does not share a parent in the document")
          end
          positions = list.each_index.select { placed.include?(list[_1]) }
          positions.zip(placed).each { |position, entry| list[position] = entry }
        end

        def replace_text(text, before, after, label)
          items = translations(text, before)
          unsupported!("no text of #{label} reads #{before.inspect} in the document") if items.empty?

          items.first['Text'] = after
        end

        def translations(text, value)
          Array(text['Items']).grep(Hash).first(1).select { _1['Text'] == value }
        end

        # The texts that belong to the widget itself, not to the widgets inside it,
        # with the widget field each one is under.
        def owner_texts(value, field = nil, found = [])
          case value
          when Hash
            found << [field, value] if value['$Type'] == 'Texts$Text'
            value.each do |key, entry|
              next if key == 'Fallback' || widget?(entry)

              owner_texts(entry, field || key, found)
            end
          when Array then value.each { owner_texts(_1, field, found) unless widget?(_1) }
          end
          found
        end

        def widget(name)
          widgets = []
          each_value(@raw) { widgets << _1 if named?(_1, name) }
          unsupported!("widget #{name} is not in the document") if widgets.empty?
          unsupported!("more than one element of the document is named #{name}") if widgets.size > 1

          widgets.first
        end

        def list_holding(name)
          each_value(@raw) do |value|
            return value if value.is_a?(Array) && value.any? { named?(_1, name) }
          end
          unsupported!("widget #{name} is not in the document")
        end

        def each_value(value, &block)
          block.call(value)
          case value
          when Hash then value.each_value { each_value(_1, &block) }
          when Array then value.each { each_value(_1, &block) }
          end
        end

        def named?(value, name) = widget?(value) && value['Name'] == name

        def widget?(value)
          value.is_a?(Hash) && value.key?('Name') && value['$Type'].to_s.match?(/\A(?:Forms|CustomWidgets)\$/) &&
            !%w[Forms$Page Forms$Layout Forms$Snippet Forms$PageParameter Forms$SnippetParameter
                Forms$LocalVariable].include?(value['$Type'])
        end

        def unsupported!(reason) = raise(UnsupportedEdit, "#{@page}: #{reason}")
      end
    end
    # rubocop:enable Metrics
  end
end
