# frozen_string_literal: true

require_relative '../caption'

require_relative 'unit'
require_relative '../forms/input_presentation'

module Mxrb
  module Model
    # $Type: Pages$Page / Forms$Page
    # ContainmentName: "Documents"
    class Page < Unit
      attr_reader :name, :documentation, :url, :layout_id, :title,
                  :popup_width, :popup_height, :popup_resizable, :excluded,
                  :allowed_module_roles, :parameters, :export_level,
                  :widgets, :data_source, :appearance_class, :appearance_style,
                  :raw_document

      def decode(doc)
        @raw_document        = doc
        @storage_type        = doc['$Type'] || 'Forms$Page'
        @name                = doc['Name'] || doc['name']
        @documentation       = doc['Documentation'] || doc['documentation'] || ''
        @url                 = doc['Url'] || doc['URL'] || doc['url'] || ''
        @title               = extract_text(doc['Title'] || doc['title'])
        @layout_id           = extract_layout(doc)
        @popup_width         = doc['PopupWidth'] || 0
        @popup_height        = doc['PopupHeight'] || 0
        @popup_resizable     = doc['PopupResizable'] == true
        @excluded            = doc['Excluded'] == true
        @export_level        = doc['ExportLevel'] || 'Hidden'
        @appearance_class    = doc.dig('Appearance', 'Class').to_s
        @appearance_style    = doc.dig('Appearance', 'Style').to_s
        @allowed_module_roles = parse_array(doc['AllowedModuleRoles'] || doc['AllowedRoles'] || doc['allowedModuleRoles'])
        @parameters          = parse_array(doc['Parameters'] || doc['parameters'])
        @widgets             = []
        roots = widget_roots(doc)
        parse_widgets(roots)
        @data_source = canonical_root_data_source(roots)
      end

      def decode_public(document)
        @public_text_translations = true
        decode(document)
      end

      def to_bson
        {
          '$ID' => @id,
          '$Type' => @storage_type,
          'Name' => @name,
          'Documentation' => @documentation || '',
          'Url' => @url || '',
          'Title' => serialize_title,
          'Layout' => @layout_id,
          'MarkAsUsed' => false,
          'Excluded' => @excluded || false,
          'AllowedModuleRoles' => IO::BsonCodec.build_array(@allowed_module_roles || [], marker: 1),
          'Parameters' => IO::BsonCodec.build_array(@parameters || []),
          'PopupWidth' => @popup_width || 0,
          'PopupHeight' => @popup_height || 0,
          'PopupResizable' => @popup_resizable || false,
          'ExportLevel' => @export_level || 'Hidden'
        }
      end

      def inspect
        "#<Mxrb::Page name=#{@name.inspect} layout=#{@layout_id.to_s.slice(0, 8)}>"
      end

      private

      def extract_text(obj)
        return obj if obj.is_a?(String)
        return '' unless obj.is_a?(Hash)
        return extract_text(obj['Template']) if obj['$Type'] == 'Forms$ClientTemplate'
        return extract_text(obj['Text']) if obj['$Type'].to_s.end_with?('$TextTemplate')

        translations = parse_array(obj['Translations'] || obj['Items'] || obj['translations'] || [])
        translation = translations.first
        return '' unless translation.is_a?(Hash)

        translation['Translation'] || translation['Text'] || translation['text'] || ''
      end

      def extract_layout(doc)
        return doc.dig('FormCall', 'Form') if doc.dig('FormCall', 'Form')

        IO::BsonCodec.extract_id(doc['Layout'] || doc['LayoutId'])
      end

      def serialize_title
        { '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Text', 'Translations' => [1] }
      end

      def parse_widgets(items, target = @widgets)
        items.each do |widget|
          next unless widget.is_a?(Hash)

          type = widget['$Type']
          if %w[Forms$Placeholder Pages$Placeholder].include?(type)
            target << { type: :placeholder, name: widget['Name'].to_s,
                        options: { parameter: local_name(widget['Parameter'] || widget['Name']) }, events: [] }
            next
          end
          if %w[Pages$DataView Forms$DataView].include?(type)
            target << data_view_widget(widget)
            next
          end
          if type == 'CustomWidgets$CustomWidget'
            target << pluggable_widget(widget)
            next
          end
          if %w[Pages$DataGrid Forms$DataGrid].include?(type)
            target << data_grid_widget(widget)
            next
          end
          if %w[Pages$TabControl Forms$TabControl].include?(type)
            target << tab_control_widget(widget)
            next
          end
          if %w[Pages$Table Forms$Table].include?(type)
            target << table_widget(widget)
            next
          end
          if type == 'Forms$LayoutGrid'
            target << layout_grid_widget(widget)
            next
          end
          if %w[Forms$ScrollContainer Pages$ScrollContainer].include?(type)
            regions = %w[Top Bottom Left Right CenterRegion].to_h do |key|
              region = widget[key] || (widget['Center'] if key == 'CenterRegion')
              children = []
              parse_widgets(widget_collection(region || {}), children)
              [key == 'CenterRegion' ? 'center' : key.downcase, children]
            end
            target << { type: :scroll_container, name: widget['Name'],
                        options: scroll_container_options(widget), regions:, events: [] }
            next
          end
          if %w[Forms$NavigationList Pages$NavigationList].include?(type)
            children = parse_array(widget['Items']).map do |item|
              content = []
              parse_widgets(widget_collection(item), content)
              action = parse_action(item['Action'])
              { type: :container, name: item['Name'].to_s, options: appearance_options(item),
                children: content, events: action ? [action.merge(event: :on_click)] : [] }
            end
            target << { type: :navigation_list, name: widget['Name'],
                        options: navigation_list_options(widget), children:, events: [] }
            next
          end
          if %w[Pages$SnippetCall Forms$SnippetCall Forms$SnippetCallWidget].include?(type)
            settings = widget['SnippetCall'] || widget['SnippetSettings'] || widget['FormCall'] || {}
            snippet_ref = (settings['Snippet'] || settings['Form']).to_s
            arguments = parse_array(settings['ParameterMappings']).to_h do |mapping|
              [local_name(mapping['Parameter']), parse_action_mapping_value(mapping)]
            end
            target << { type: :snippet, name: widget['Name'] || 'snippet',
                        options: appearance_options(widget).merge(snippet: snippet_ref, arguments:), events: [] }
            next
          end
          if %w[Pages$Container Forms$Container Forms$DivContainer].include?(type)
            children = []
            parse_widgets(widget_collection(widget), children)
            target << { type: :container, name: widget['Name'] || 'container',
                        options: container_options(widget), children: children,
                        events: container_events(widget) }
            next
          end
          if layout_container?(widget)
            parse_widgets(child_widgets(widget), target)
            parse_form_call_arguments(widget['Arguments'], target)
            next
          end
          unless supported_widget?(type)
            target << native_widget(widget)
            next
          end

          events = {
            'OnChangeAction' => :on_change,
            'OnEnterAction' => :on_enter,
            'OnLeaveAction' => :on_leave,
            'ClickAction' => :on_click,
            'Action' => :on_click
          }.filter_map do |property, event|
            action = parse_action(widget[property])
            action&.merge(event: event)
          end
          widget_type = widget_type(type)
          target << {
            type: widget_type,
            name: widget['Name'],
            options: widget_options(widget, widget_type),
            events: events
          }
        end
      end

      def supported_widget?(type)
        widget_type(type)
      end

      def widget_type(type)
        case type
        when 'Pages$ActionButton', 'Forms$ActionButton', 'Forms$GridActionButton'
          :button
        when 'Pages$TextBox', 'Forms$TextBox'
          :text_box
        when 'Pages$TextArea', 'Forms$TextArea'
          :text_area
        when 'Pages$CheckBox', 'Forms$CheckBox'
          :check_box
        when 'Pages$DatePicker', 'Forms$DatePicker'
          :date_picker
        when 'Pages$ReferenceSelector', 'Forms$ReferenceSelector'
          :reference_selector
        when 'Pages$DynamicText', 'Forms$DynamicText', 'Pages$Label', 'Forms$Label'
          :text
        when 'Pages$DropDownWidget', 'Forms$DropDownWidget', 'Forms$DropDown'
          :drop_down
        when 'Forms$RadioButtonGroup'
          :radio_button_group
        when 'Forms$StaticImageViewer'
          :static_image
        when 'Forms$SidebarToggleButton', 'Pages$SidebarToggleButton'
          :sidebar_toggle
        when 'Forms$Title'
          :page_title
        when 'Forms$FileManager'
          :file_manager
        when 'Forms$ReferenceSetSelector', 'Pages$ReferenceSetSelector',
             'Pages$InputReferenceSetSelector', 'Forms$InputReferenceSetSelector'
          :reference_set_selector
        when 'Forms$NavigationList'
          :navigation_list
        when 'Forms$ScrollContainer'
          :scroll_container
        when 'Forms$ImageViewer', 'Forms$DynamicImageViewer', 'Pages$DynamicImageViewer'
          :image_viewer
        when 'Forms$ImageUploader'
          :image_uploader
        when 'Forms$MenuBar'
          :menu_bar
        when 'Forms$NavigationTree'
          :navigation_tree
        end
      end

      def widget_options(widget, widget_type)
        if widget_type == :sidebar_toggle
          icon = widget['Icon']
          return appearance_options(widget).merge(
            caption: extract_text(widget['CaptionTemplate']),
            button_style: widget.fetch('ButtonStyle', 'Default').downcase, tooltip: extract_text(widget['Tooltip']),
            icon: (icon['Image'].to_s if icon.is_a?(Hash) && icon['$Type'] == 'Forms$IconCollectionIcon')
          ).compact
        end
        return appearance_options(widget) if widget_type == :page_title
        return static_image_options(widget) if widget_type == :static_image
        return file_manager_options(widget) if widget_type == :file_manager
        return reference_set_selector_options(widget) if widget_type == :reference_set_selector
        return navigation_list_options(widget) if widget_type == :navigation_list
        return scroll_container_options(widget) if widget_type == :scroll_container
        return image_viewer_options(widget) if widget_type == :image_viewer
        return image_uploader_options(widget) if widget_type == :image_uploader
        return menu_widget_options(widget) if %i[menu_bar navigation_tree].include?(widget_type)

        options = appearance_options(widget).merge(
          attribute: attribute_path(widget),
          caption: widget_caption(widget, widget_type)
        ).compact
        parameters = template_parameters(widget)
        options[:parameters] = parameters unless parameters.empty?
        options[:lines] = widget['NumberOfLines'] if widget_type == :text_area && widget['NumberOfLines']
        options[:horizontal] = widget['RenderHorizontal'] == true if widget_type == :radio_button_group
        options[:button_style] = widget['ButtonStyle'].downcase if widget_type == :button && widget['ButtonStyle']
        options.merge!(text_button_options(widget, widget_type)) if %i[text button].include?(widget_type)
        options.merge!(input_options(widget)) if %i[
          text_box text_area check_box date_picker drop_down reference_selector radio_button_group
        ].include?(widget_type)
        options.merge!(secondary_text_translations(widget)) if @public_text_translations
        options
      end

      def secondary_text_translations(widget)
        {
          caption_translations: %w[Caption LabelText LabelTemplate CaptionTemplate Content Text],
          placeholder_translations: %w[PlaceholderTemplate Placeholder],
          aria_label_translations: %w[ScreenReaderLabel]
        }.each_with_object({}) do |(key, fields), result|
          text = fields.filter_map { widget[_1] }.first
          text = text['Template'] if text.is_a?(Hash) && text['$Type'] == 'Forms$ClientTemplate'
          next unless text.is_a?(Hash)

          translations = parse_array(text['Items']).drop(1).to_h { [_1.fetch('LanguageCode'), _1.fetch('Text')] }
          result[key] = translations unless translations.empty?
        end
      end

      # Visibility by attribute values and the icon of a button, as the Runtime
      # shows them.
      def text_button_options(widget, widget_type)
        result = {}
        visibility = widget['ConditionalVisibilitySettings']
        if visibility.is_a?(Hash) && !visibility['Attribute'].to_s.empty?
          result[:visibility] = parse_data_view_condition(visibility)
        end
        icon = widget['Icon']
        if widget_type == :button && icon.is_a?(Hash) && icon['$Type'] == 'Forms$IconCollectionIcon'
          result[:icon] = icon['Image'].to_s
        end
        result[:render_type] = 'link' if widget_type == :button && widget['RenderType'] == 'Link'
        mode = widget['RenderMode'].to_s
        result[:render_mode] = mode.downcase if widget_type == :text && !['', 'Text'].include?(mode)
        result
      end

      # These values used to survive only in the native baseline. They are
      # public Ruby options now, consumed directly by the Ruby web runtime.
      def input_options(widget)
        result = {}
        source = parse_page_variable(widget['SourceVariable'])
        result[:source_variable] = source if source
        { 'Editable' => :editable, 'ReadOnlyStyle' => :read_only_style }.each do |native, key|
          result[key] = data_view_editability(widget[native]) if widget.key?(native)
        end
        { 'PlaceholderTemplate' => :placeholder, 'ScreenReaderLabel' => :aria_label }.each do |native, key|
          result[key] = extract_text(widget[native]) if widget.key?(native)
        end
        result[:placeholder] = extract_text(widget['Placeholder']) if
          widget.key?('Placeholder') && !widget.key?('PlaceholderTemplate')
        {
          'IsPasswordBox' => :password, 'MaxLengthCode' => :max_length,
          'AriaRequired' => :aria_required, 'TabIndex' => :tab_index
        }.each { |native, key| result[key] = widget[native] if widget.key?(native) }
        if widget.key?('ConditionalEditabilitySettings')
          result[:editability] = parse_data_view_condition(widget['ConditionalEditabilitySettings'])
        end
        if widget.key?('Autocomplete') || widget.key?('AutocompletePurpose')
          result[:autocomplete] = Forms::InputPresentation.autocomplete(widget)
        end
        result.compact
      end

      def file_manager_options(widget)
        appearance_options(widget).merge(
          allowed_extensions: widget.fetch('AllowedExtensions', ''),
          editable: data_view_enum(widget.fetch('Editable', 'Always')),
          max_file_size: widget.fetch('MaxFileSize', 5),
          show_file_in_browser: widget['ShowFileInBrowser'] == true,
          mode: data_view_enum(widget.fetch('Type', 'Both')),
          tab_index: widget.fetch('TabIndex', 0)
        )
      end

      def reference_set_selector_options(widget)
        reference = widget['AttributeRef'] || {}
        steps = parse_array(reference.dig('EntityRef', 'Steps'))
        step = steps.last || {}
        appearance_options(widget).merge(
          association: step['Association'], target_entity: step['DestinationEntity'],
          display_attribute: reference['Attribute'],
          association_steps: steps.length,
          association_path: steps.map { { association: _1['Association'], entity: _1['DestinationEntity'] } },
          caption: extract_text(widget['LabelTemplate']),
          editable: data_view_enum(widget.fetch('Editable', 'Always')),
          selection: data_view_enum(widget.fetch('SelectionMode', 'Multi')),
          number_of_rows: widget.fetch('NumberOfRows', 20),
          selectable_xpath: widget.fetch('SelectableXPathConstraint', ''),
          control_bar: widget['IsControlBarVisible'] == true,
          select_first: widget['SelectFirst'] == true,
          show_empty_rows: widget['ShowEmptyRows'] == true,
          paging: data_view_enum(widget.fetch('ShowPagingBar', 'YesWithTotalCount')),
          tab_index: widget.fetch('TabIndex', 0),
          width_unit: data_view_enum(widget.fetch('WidthUnit', 'Weight'))
        ).compact
      end

      def navigation_list_options(widget)
        appearance_options(widget).merge(tab_index: widget.fetch('TabIndex', 0))
      end

      def scroll_container_options(widget)
        regions = %w[Top Bottom Left Right Center].to_h do |key|
          region = widget[key] || (widget['CenterRegion'] if key == 'Center') || {}
          [key.downcase, appearance_options(region).merge(
            size: region.fetch('Size', 200), size_mode: data_view_enum(region.fetch('SizeMode', 'Auto')),
            toggle_mode: data_view_enum(region.fetch('ToggleMode', 'None'))
          )]
        end
        appearance_options(widget).merge(
          region_options: regions, native_layout: true,
          alignment: data_view_enum(widget.fetch('Alignment', 'Center')),
          layout_mode: data_view_enum(widget.fetch('LayoutMode', 'Headline')),
          hide_scrollbars: widget['NativeHideScrollbars'] == true,
          scroll_behavior: data_view_enum(widget.fetch('ScrollBehavior', 'PerRegion')),
          tab_index: widget.fetch('TabIndex', 0), width: widget.fetch('Width', 0),
          width_mode: data_view_enum(widget.fetch('WidthMode', 'Auto'))
        )
      end

      def image_viewer_options(widget)
        source = widget['DataSource'].is_a?(Hash) ? widget.fetch('DataSource') : {}
        parsed = source.empty? ? nil : parse_data_view_source(source)
        appearance_options(widget).merge(
          # Over an association the entity is the destination of its last step.
          entity: source.dig('EntityRef', 'Entity') || source['EntityPath'] || parsed&.dig(:entity),
          source: parsed,
          alternative_text: extract_text(widget['AlternativeText']),
          default_image: widget.fetch('DefaultImage', '').to_s,
          force_full_objects: source['ForceFullObjects'] == true,
          width: widget.fetch('Width', 100).to_i,
          height: widget.fetch('Height', 100).to_i,
          width_unit: data_view_enum(widget.fetch('WidthUnit', 'Auto')),
          height_unit: data_view_enum(widget.fetch('HeightUnit', 'Auto')),
          responsive: widget.fetch('Responsive', true) == true,
          show_as_thumbnail: widget['ShowAsThumbnail'] == true,
          on_click_enlarge: widget['OnClickEnlarge'] == true,
          tab_index: widget.fetch('TabIndex', 0).to_i
        ).compact
      end

      def image_uploader_options(widget)
        thumbnail_size = widget.fetch('ThumbnailSize', '100;75').to_s.split(';', 2).map(&:to_i)
        thumbnail_width = thumbnail_size.fetch(0, 0)
        thumbnail_height = thumbnail_size.fetch(1, 0)
        appearance_options(widget).merge(
          allowed_extensions: widget.fetch('AllowedExtensions', '').to_s,
          caption: extract_text(widget['LabelTemplate']),
          editable: data_view_enum(widget.fetch('Editable', 'Always')),
          max_file_size: widget.fetch('MaxFileSize', 5).to_i,
          thumbnail_width: thumbnail_width.positive? ? thumbnail_width : 100,
          thumbnail_height: thumbnail_height.positive? ? thumbnail_height : 75,
          tab_index: widget.fetch('TabIndex', 0).to_i
        )
      end

      def menu_widget_options(widget)
        appearance_options(widget).merge(
          menu: widget.dig('MenuSource', 'Menu').to_s,
          tab_index: widget.fetch('TabIndex', 0).to_i,
          navigation_profile: widget.dig('MenuSource', 'NavigationProfile')
        ).compact
      end

      def static_image_options(widget)
        appearance_options(widget).merge(
          image: widget['Image'].to_s,
          alternative_text: extract_text(widget['AlternativeText']),
          width: widget.fetch('Width', 0), height: widget.fetch('Height', 0),
          width_unit: widget.fetch('WidthUnit', 'Pixels').to_s.downcase.to_sym,
          height_unit: widget.fetch('HeightUnit', 'Pixels').to_s.downcase.to_sym,
          responsive: widget.fetch('Responsive', true) == true
        )
      end

      def container_options(widget)
        appearance_options(widget)
      end

      def appearance_options(widget)
        class_name = widget.dig('Appearance', 'Class') || widget['Class']
        style = widget.dig('Appearance', 'Style') || widget['Style']
        dynamic = widget.dig('Appearance', 'DynamicClasses')
        visibility = widget.dig('ConditionalVisibilitySettings', 'Expression')
        { class: class_name.to_s, style: style.to_s,
          dynamic_class: dynamic.to_s, visible: visibility.to_s }.reject { |_key, value| value.empty? }
      end

      def container_events(widget)
        action = parse_action(widget['OnClickAction'] || widget['Action'])
        action ? [action.merge(event: :on_click)] : []
      end

      def template_parameters(widget)
        template = widget['Content'] || widget['CaptionTemplate'] || widget['LabelTemplate']
        parse_array(template.is_a?(Hash) ? template['Parameters'] : nil).filter_map do |parameter|
          expression = parameter['Expression'].to_s
          attribute = parameter.dig('AttributeRef', 'Attribute').to_s.split('.').last.to_s
          expression = "$currentObject/#{attribute}" if expression.empty? && !attribute.empty?
          expression unless expression.empty?
        end
      end

      def attribute_path(widget)
        widget['AttributePath'] || widget.dig('AttributeRef', 'Attribute')
      end

      def widget_caption(widget, widget_type)
        if widget_type == :text
          return extract_text(widget['Content'] || widget['Text'] || widget['LabelText'] || widget['Caption'])
        end

        extract_text(
          widget['Caption'] ||
          widget['LabelText'] ||
          widget['LabelTemplate'] ||
          widget.dig('CaptionTemplate', 'Template')
        )
      end

      def data_grid_widget(widget)
        columns = parse_array(widget['Columns']).map do |column|
          {
            name: column['Name'],
            attribute: attribute_path(column),
            caption: extract_text(column['Caption'])
          }.compact
        end
        options = { entity: grid_entity(widget), columns: columns }.compact
        options[:search_bar] = parse_search_bar(widget['SearchBar']) if widget['SearchBar'].is_a?(Hash)
        options[:toolbar]    = parse_toolbar(widget['ToolBar']) if widget['ToolBar'].is_a?(Hash)
        options.compact!
        { type: :data_grid, name: widget['Name'], options: options, events: grid_events(widget) }
      end

      def data_view_widget(widget)
        body = []
        footer = []
        parse_widgets(widget_collection(widget), body)
        parse_widgets(widget_collection(widget, 'FooterWidgets', 'FooterWidget'), footer)
        appearance = appearance_options(widget)
        appearance.delete(:visible)
        options = appearance.merge(
          source: parse_data_view_source(widget['DataSource']),
          editable: data_view_editability(
            widget.fetch('Editability', widget.fetch('Editable', 'Always'))
          ),
          read_only_style: data_view_enum(widget.fetch('ReadOnlyStyle', 'Control')),
          label_width: widget.fetch('LabelWidth', 0).to_i,
          show_footer: widget.fetch('ShowFooter', true) == true,
          no_entity_message: extract_text(widget['NoEntityMessage']),
          tab_index: widget.fetch('TabIndex', 0).to_i,
          visibility: parse_data_view_condition(widget['ConditionalVisibilitySettings']),
          editability: parse_data_view_condition(widget['ConditionalEditabilitySettings']),
          design_properties: parse_array(widget.dig('Appearance', 'DesignProperties')).map do |value|
            design_property_spec(value)
          end,
          unknown_native: unknown_native_fields(
            widget,
            %w[Appearance Class ConditionalEditabilitySettings ConditionalVisibilitySettings DataSource
               Editability Editable FooterWidgets LabelWidth Name NoEntityMessage ReadOnlyStyle ShowFooter
               Style TabIndex UseSchema Widgets]
          )
        ).compact
        options.delete(:design_properties) if options[:design_properties].empty?
        options.delete(:unknown_native) if options[:unknown_native].empty?
        {
          type: :data_view, name: widget['Name'] || 'dataView',
          options:, body:, footer:, events: []
        }
      end

      def design_property_spec(value)
        option = value['Value']
        return value unless value['$Type'] == 'Forms$DesignPropertyValue' && option.is_a?(Hash)

        result = {
          id: IO::BsonCodec.extract_id(value['$ID']), key: value.fetch('Key', ''),
          value_id: IO::BsonCodec.extract_id(option['$ID'])
        }
        case option['$Type']
        when 'Forms$OptionDesignPropertyValue'
          result.merge(option: option.fetch('Option', ''))
        when 'Forms$ToggleDesignPropertyValue'
          result.merge(toggle: true)
        when 'Forms$CompoundDesignPropertyValue'
          properties = parse_array(option['Properties']).map { design_property_spec(_1) }
          return value unless properties.all? { semantic_design_property?(_1) }

          result.merge(properties:)
        else value
        end
      end

      def semantic_design_property?(value)
        value.is_a?(Hash) && value.key?(:key) &&
          (value.key?(:option) || value[:toggle] == true || value[:properties].is_a?(Array))
      end

      def parse_data_view_source(source)
        return { kind: :context } unless source.is_a?(Hash)

        type = source['$Type'].to_s
        common = {
          force_full_objects: source['ForceFullObjects'] == true,
          unknown_native: unknown_native_fields(source, data_view_source_keys(type))
        }
        semantic = case type
                   when 'Pages$NanoflowSource', 'Forms$NanoflowSource'
                     {
                       kind: :nanoflow,
                       name: source_name(source['Nanoflow'] || source.dig('NanoflowSettings', 'Nanoflow')),
                       mappings: parse_data_view_mappings(source['ParameterMappings'])
                     }
                   when 'Pages$MicroflowSource', 'Forms$MicroflowSource'
                     settings = source['MicroflowSettings'] || source
                     {
                       kind: :microflow, name: source_name(settings['Microflow'] || source['Microflow']),
                       mappings: parse_data_view_mappings(settings['ParameterMappings']),
                       settings_native: data_view_microflow_settings(settings)
                     }
                   when 'Pages$ListenTargetSource', 'Forms$ListenTargetSource'
                     { kind: :listen, target: source['ListenTarget'].to_s }
                   when 'Pages$DataViewSource', 'Forms$DataViewSource', 'Forms$ImageViewerSource', 'Pages$ImageViewerSource'
                     parse_context_data_view_source(source)
                   else
                     { kind: :native, native_type: type }
                   end
        common.merge(semantic).reject do |key, value|
          value.nil? || (value.respond_to?(:empty?) && value.empty?) ||
            (key == :force_full_objects && value == false)
        end
      end

      def data_view_source_keys(type)
        common = %w[$ID $Type ForceFullObjects]
        case type
        when 'Pages$NanoflowSource', 'Forms$NanoflowSource'
          common + %w[Nanoflow NanoflowSettings ParameterMappings]
        when 'Pages$MicroflowSource', 'Forms$MicroflowSource'
          common + %w[Microflow MicroflowSettings]
        when 'Pages$ListenTargetSource', 'Forms$ListenTargetSource'
          common + %w[ListenTarget]
        when 'Pages$DataViewSource', 'Forms$DataViewSource', 'Forms$ImageViewerSource', 'Pages$ImageViewerSource'
          common + %w[EntityPath EntityRef PageParameter SourceVariable]
        else common
        end
      end

      def data_view_microflow_settings(settings)
        values = unknown_native_fields(settings, %w[Microflow ParameterMappings])
        defaults = {
          'Asynchronous' => false, 'ConfirmationInfo' => nil,
          'FormValidations' => 'All', 'ProgressBar' => 'None', 'ProgressMessage' => nil
        }
        defaults.each { |key, value| values.delete(key) if values[key] == value }
        values.delete('OutputMappings') if parse_array(values['OutputMappings']).empty?
        values
      end

      def parse_context_data_view_source(source)
        reference = source['EntityRef'] || legacy_entity_reference(source['EntityPath'])
        steps = parse_array(reference['Steps']).map do |step|
          {
            association: step['Association'].to_s,
            entity: step['DestinationEntity'].to_s,
            unknown_native: unknown_native_fields(step, %w[$ID $Type Association DestinationEntity])
          }.reject { |_key, value| value.respond_to?(:empty?) && value.empty? }
        end
        variable_source = source['SourceVariable']
        variable_source ||= { 'PageParameter' => source['PageParameter'] } if source.key?('PageParameter')
        variable = parse_page_variable(variable_source)
        if steps.empty?
          {
            kind: :context, entity: reference['Entity'].to_s,
            variable:, entity_ref_native: unknown_native_fields(reference, %w[$ID $Type Entity])
          }
        else
          {
            kind: :association, steps:, variable:,
            entity: steps.last[:entity],
            entity_ref_native: unknown_native_fields(reference, %w[$ID $Type Steps])
          }
        end
      end

      def legacy_entity_reference(path)
        parts = path.to_s.split('/')
        return { 'Entity' => parts.first } if parts.size <= 1

        { 'Steps' => parts.each_slice(2).map do |association, entity|
          { 'Association' => association,
            'DestinationEntity' => entity }
        end }
      end

      # The source of a list widget that is not an XPath query: a microflow,
      # nanoflow or association, in the shape of a Data View source.
      def list_source(source)
        return unless source.is_a?(Hash)

        if %w[Forms$AssociationSource Pages$AssociationSource].include?(source['$Type'])
          parsed = parse_context_data_view_source(source)
          return unless parsed[:kind] == :association

          parsed[:force_full_objects] = source['ForceFullObjects'] == true
          return parsed.reject do |key, value|
            value.nil? || (value.respond_to?(:empty?) && value.empty?) || (key == :force_full_objects && !value)
          end
        end
        parsed = parse_data_view_source(source)
        parsed if %i[microflow nanoflow].include?(parsed[:kind])
      end

      def parse_page_variable(variable)
        return unless variable.is_a?(Hash)

        kind, name = %w[PageParameter SnippetParameter LocalVariable Widget].filter_map do |key|
          value = variable[key].to_s
          [data_view_enum(key), value] unless value.empty?
        end.first
        {
          kind: kind || :current, name:, sub_key: variable['SubKey'].to_s,
          use_all_pages: variable['UseAllPages'] == true,
          unknown_native: unknown_native_fields(
            variable,
            %w[$ID $Type LocalVariable PageParameter SnippetParameter SubKey UseAllPages Widget]
          )
        }.reject do |_key, value|
          value.nil? || value == false || (value.respond_to?(:empty?) && value.empty?)
        end
      end

      def parse_data_view_mappings(mappings)
        parse_array(mappings).map do |mapping|
          {
            parameter: mapping['Parameter'].to_s,
            expression: mapping['Expression'].to_s,
            variable: parse_page_variable(mapping['Variable']),
            unknown_native: unknown_native_fields(
              mapping, %w[$ID $Type Parameter Expression Variable]
            )
          }.reject do |_key, value|
            value.nil? || (value.respond_to?(:empty?) && value.empty?)
          end
        end
      end

      def parse_data_view_condition(condition)
        return unless condition.is_a?(Hash)

        {
          expression: condition['Expression'].to_s,
          attribute: condition['Attribute'].to_s,
          conditions: parse_array(condition['Conditions']),
          roles: parse_array(condition['ModuleRoles']).map(&:to_s),
          ignore_security: condition['IgnoreSecurity'] == true,
          source_variable: parse_page_variable(condition['SourceVariable']),
          unknown_native: unknown_native_fields(
            condition,
            %w[$ID $Type Attribute Conditions Expression IgnoreSecurity ModuleRoles SourceVariable]
          )
        }.reject do |_key, value|
          value.nil? || value == false || (value.respond_to?(:empty?) && value.empty?)
        end
      end

      def unknown_native_fields(value, known)
        return {} unless value.is_a?(Hash)

        value.reject do |key, _item|
          %w[$ID $Type].include?(key.to_s) || known.include?(key.to_s)
        end
      end

      def data_view_enum(value)
        value.to_s.gsub(/([a-z\d])([A-Z])/, '\\1_\\2').downcase.to_sym
      end

      def data_view_editability(value)
        return :always if value == true || value.to_s.casecmp('true').zero?
        return :never if value == false || value.to_s.casecmp('false').zero?

        data_view_enum(value)
      end

      def pluggable_widget(widget)
        widget_id = widget.dig('Type', 'WidgetId').to_s
        return native_widget(widget) if widget_id.empty?

        case widget_id
        when 'com.mendix.widget.web.datagrid.Datagrid' then data_grid2_widget(widget)
        when 'com.mendix.widget.web.combobox.Combobox'  then combo_box_widget(widget)
        when 'com.mendix.widget.web.gallery.Gallery'    then gallery_widget(widget)
        else generic_pluggable_widget(widget)
        end
      end

      def generic_pluggable_widget(widget)
        object_type = widget.dig('Type', 'ObjectType')
        properties = pluggable_properties(widget['Object'], object_type)
        slots = pluggable_widget_slots(properties)
        children = nested_pluggable_widgets(properties)
        properties = strip_pluggable_widgets(properties)
        options = appearance_options(widget).merge(
          widget_id: widget.dig('Type', 'WidgetId'),
          widget_name: widget.dig('Type', 'WidgetName'),
          platform: widget.dig('Type', 'SupportedPlatform'),
          properties:
        ).compact
        value = {
          type: :pluggable_widget, name: widget['Name'] || 'widget',
          options:, children:, events: pluggable_events(properties)
        }
        value[:slots] = slots unless slots.empty?
        value
      end

      def pluggable_properties(object, object_type)
        return {} unless object.is_a?(Hash) && object_type.is_a?(Hash)

        types = parse_array(object_type['PropertyTypes'])
        types_by_id = types.to_h { [IO::BsonCodec.extract_id(_1['$ID']), _1] }
        parse_array(object['Properties']).each_with_object({}) do |property, result|
          type = types_by_id[IO::BsonCodec.extract_id(property['TypePointer'])]
          next unless type

          value_type = type['ValueType']
          projected = pluggable_value(property['Value'], value_type)
          next if projected.nil? && !clearable_pluggable_value_type?(value_type)

          result[type['PropertyKey'].to_s] = projected
        end
      end

      def pluggable_template(template)
        parameters = parse_array(template['Parameters']).map { pluggable_template_parameter(_1) }
        text = extract_text(template)
        translations = parse_array(template.dig('Template', 'Items')).to_h do |item|
          [item['LanguageCode'].to_s, item['Text'].to_s]
        end
        translations.reject! { |language, value| language.empty? || (language == 'en_US' && value == text) }
        fallback = extract_text(template['Fallback'])
        return text if parameters.empty? && translations.empty? && fallback.empty?

        { text:, parameters: }.tap do |result|
          result[:translations] = translations unless translations.empty?
          result[:fallback] = fallback unless fallback.empty?
        end
      end

      def pluggable_template_parameter(parameter)
        expression = parameter['Expression'].to_s
        attribute = parameter.dig('AttributeRef', 'Attribute').to_s
        source = parse_page_variable(parameter['SourceVariable'])
        formatting = parameter['FormattingInfo'] || {}
        format = Caption::FORMAT_FIELDS.filter_map do |key, field|
          [key, formatting[field]] if formatting.key?(field) && formatting[field] != Caption::FORMAT_DEFAULTS[key]
        end.to_h
        unknown = unknown_native_fields(formatting, %w[$ID $Type] + Caption::FORMAT_FIELDS.values)
        format[:unknown_native] = unknown unless unknown.empty?
        if source.nil? && format.empty?
          return expression.empty? && !attribute.empty? ? "$currentObject/#{attribute}" : expression
        end

        result = attribute.empty? ? { expression: } : { attribute: }
        result[:source] = source if source
        result[:format] = format unless format.empty?
        result
      end

      def clearable_pluggable_value_type?(value_type)
        value_type.is_a?(Hash) && %w[
          String Boolean Integer Decimal Number Enumeration Expression TextTemplate
          Attribute Association DataSource Action Widgets Object Selection
          Microflow Nanoflow TranslatableString
        ].include?(value_type['Type'].to_s)
      end

      def pluggable_value(value, value_type)
        return nil unless value.is_a?(Hash)

        type = value_type.is_a?(Hash) ? value_type['Type'].to_s : ''
        widgets = parse_array(value['Widgets'])
        unless widgets.empty?
          parsed = []
          parse_widgets(widgets, parsed)
          return { widgets: parsed }
        end
        objects = parse_array(value['Objects'])
        unless objects.empty?
          object_type = value_type.is_a?(Hash) ? value_type['ObjectType'] : nil
          return { objects: objects.map { pluggable_properties(_1, object_type) } }
        end

        return pluggable_template(value['TextTemplate']) if value['TextTemplate'].is_a?(Hash)
        return value.dig('AttributeRef', 'Attribute') if value['AttributeRef'].is_a?(Hash)
        return pluggable_entity(value['EntityRef']) if value['EntityRef'].is_a?(Hash) && type == 'Entity'
        return value.dig('EntityRef', 'Entity') if value['EntityRef'].is_a?(Hash)
        return pluggable_data_source(value['DataSource']) if value['DataSource'].is_a?(Hash)
        return value['Expression'] unless value['Expression'].to_s.empty?
        return value['Image'] unless value['Image'].to_s.empty?
        return value['Form'] unless value['Form'].to_s.empty?
        return value[type] if %w[Microflow Nanoflow].include?(type) && !value[type].to_s.empty?
        return pluggable_translatable(value['TranslatableValue']) if type == 'TranslatableString'
        return value['XPathConstraint'] if type == 'EntityConstraint' && !value['XPathConstraint'].to_s.empty?

        primitive = value['PrimitiveValue']
        return primitive == true || primitive.to_s.casecmp('true').zero? if type == 'Boolean'
        return primitive.to_i if type == 'Integer'
        return primitive.to_f if %w[Decimal Number].include?(type)
        return primitive unless primitive.nil? || primitive.to_s.empty?

        action = value['Action']
        return pluggable_action(action) if action.is_a?(Hash) && action['$Type'] != 'Forms$NoAction'
        return value['Selection'] unless value['Selection'].to_s.empty? || value['Selection'] == 'None'

        nil
      end

      # An entity, or the path to it over associations as the Mendix client passes
      # it to a widget: "Module.Association/Module.Entity[/...]".
      def pluggable_entity(reference)
        return reference['Entity'] unless reference['$Type'] == 'DomainModels$IndirectEntityRef'

        steps = parse_array(reference['Steps']).flat_map { [_1['Association'], _1['DestinationEntity']] }
        steps.empty? ? nil : steps.join('/')
      end

      # Language code => text, as stored; nil when the text has no translations.
      def pluggable_translatable(text)
        translations = parse_array(text.is_a?(Hash) ? text['Items'] : nil).to_h do |item|
          [item['LanguageCode'].to_s, item['Text'].to_s]
        end
        translations.empty? ? nil : translations
      end

      # MxBuild reads only SortOrder, and compiles an item without it as ascending.
      def sort_direction(item) = item['SortOrder'].to_s == 'Descending' ? 'Descending' : 'Ascending'

      def pluggable_data_source(source)
        if (list = list_source(source))
          return { data_source: list[:entity], source: list }.compact
        end

        {
          data_source: source.dig('EntityRef', 'Entity') || source['Entity'],
          xpath: source['XPathConstraint'].to_s,
          sort: parse_array(source.dig('SortBar', 'SortItems')).map do |item|
            {
              attribute: item.dig('AttributeRef', 'Attribute'),
              direction: sort_direction(item)
            }.compact
          end
        }.compact
      end

      def pluggable_action(action)
        parsed = parse_action(action)
        return parsed.merge(kind: parsed.fetch(:kind).to_s) if parsed

        candidates = {
          'nanoflow' => action['Nanoflow'],
          'microflow' => action['Microflow'],
          'page' => action['Form']
        }
        kind, handler = candidates.find { |_candidate, value| !value.to_s.empty? }
        kind ||= 'action'
        handler ||= action['$Type']
        { kind:, handler: handler.to_s }
      end

      def nested_pluggable_widgets(value, found = [])
        case value
        when Hash
          widgets = value[:widgets] || value['widgets']
          found.concat(Array(widgets)) if widgets
          value.each_value { nested_pluggable_widgets(_1, found) }
        when Array then value.each { nested_pluggable_widgets(_1, found) }
        end
        found.uniq { [_1[:name] || _1['name'], _1[:type] || _1['type']] }
      end

      def pluggable_widget_slots(value, path = [], found = [])
        case value
        when Hash
          value.each do |key, child|
            if key.to_s == 'widgets'
              found << { path: path, widgets: Array(child) }
            else
              pluggable_widget_slots(child, path + [key], found)
            end
          end
        when Array
          value.each_with_index { |child, index| pluggable_widget_slots(child, path + [index], found) }
        end
        found
      end

      def strip_pluggable_widgets(value)
        case value
        when Hash
          value.each_with_object({}) do |(key, child), result|
            next if key.to_s == 'widgets'

            result[key] = strip_pluggable_widgets(child)
          end
        when Array then value.map { strip_pluggable_widgets(_1) }
        else value
        end
      end

      def pluggable_events(properties)
        properties.filter_map do |key, value|
          next unless value.is_a?(Hash) && value[:handler]

          event = key.to_s.match?(/change/i) ? :on_change : :on_click
          value.merge(event:)
        end
      end

      def gallery_widget(widget)
        properties = custom_property_map(widget['Object'], widget.dig('Type', 'ObjectType'))
        source = properties.dig('datasource', 'DataSource') || {}
        children = []
        parse_widgets(parse_array(properties.dig('content', 'Widgets')), children)
        sort = parse_array(source.dig('SortBar', 'SortItems')).map do |item|
          {
            attribute: item.dig('AttributeRef', 'Attribute'),
            direction: sort_direction(item)
          }.compact
        end
        xpath = source['XPathConstraint'].to_s
        list = list_source(source)
        options = appearance_options(widget).merge(
          entity: source.dig('EntityRef', 'Entity') || list&.dig(:entity), xpath: xpath, source: list,
          association: xpath[/\[([\w.]+)\s*=\s*\$\w+\]/, 1],
          context_variable: xpath[/\$([A-Za-z_]\w*)/, 1], sort: sort
        ).compact
        {
          type: :gallery, name: widget['Name'], options: options,
          children: children, events: []
        }
      end

      def native_widget(widget)
        deep = widget.reject { |key, _| %w[$ID $Type Name].include?(key.to_s) }
        type_metadata = widget['Type'].is_a?(Hash) ? widget['Type'] : {}
        widget_id = type_metadata['WidgetId'].to_s
        platform = type_metadata['SupportedPlatform'].to_s
        options = { native_type: widget['$Type'], deep_structure: deep }
        options[:widget_id] = widget_id unless widget_id.empty?
        options[:platform] = platform unless platform.empty?
        {
          type: :native_widget, name: widget['Name'] || 'widget',
          options:, events: []
        }
      end

      DATA_GRID2_FILTERS = {
        'com.mendix.widget.web.datagridtextfilter.DatagridTextFilter' => 'text',
        'com.mendix.widget.web.datagridnumberfilter.DatagridNumberFilter' => 'number',
        'com.mendix.widget.web.datagriddatefilter.DatagridDateFilter' => 'date',
        'com.mendix.widget.web.datagriddropdownfilter.DatagridDropdownFilter' => 'drop_down'
      }.freeze
      DATA_GRID2_OPERATORS = {
        'contains' => 'contains', 'startsWith' => 'starts_with', 'endsWith' => 'ends_with',
        'equal' => 'equals', 'notEqual' => 'not_equals', 'greater' => 'gt', 'greaterEqual' => 'gte',
        'smaller' => 'lt', 'smallerEqual' => 'lte', 'between' => 'between', 'empty' => 'empty',
        'notEmpty' => 'not_empty'
      }.freeze

      # Data grid 2 as the Runtime shows it: the datasource constraint and sort,
      # header widgets, per-column filters, content and widths.
      def data_grid2_widget(widget)
        properties = custom_property_map(widget['Object'], widget.dig('Type', 'ObjectType'))
        return data_grid_widget(widget) if properties.empty? && widget['DataSource']

        source = properties.dig('datasource', 'DataSource') || {}
        selection = properties.dig('itemSelection', 'Selection').to_s
        column_type = custom_property_type(widget.dig('Type', 'ObjectType'), 'columns')
                      &.dig('ValueType', 'ObjectType')
        columns = parse_array(properties.dig('columns', 'Objects')).map do |object|
          data_grid2_column(custom_property_map(object, column_type))
        end
        property_events = {
          'onSelectionChange' => :on_change,
          'onClick' => :on_click
        }.filter_map do |property, event|
          action = parse_action(properties.dig(property, 'Action'))
          action&.merge(event:)
        end
        header = []
        parse_widgets(parse_array(properties.dig('filtersPlaceholder', 'Widgets')), header)
        filter_type = custom_property_type(widget.dig('Type', 'ObjectType'), 'filterList')
                      &.dig('ValueType', 'ObjectType')
        filter_attributes = parse_array(properties.dig('filterList', 'Objects')).filter_map do |object|
          custom_property_map(object, filter_type).dig('filter', 'AttributeRef', 'Attribute')
        end
        xpath = source['XPathConstraint'].to_s.strip
        list = list_source(source)
        sort = parse_array(source.dig('SortBar', 'SortItems')).filter_map do |item|
          attribute = item.dig('AttributeRef', 'Attribute')
          { attribute:, direction: sort_direction(item) } if attribute
        end
        value = {
          type: :data_grid, name: widget['Name'],
          options: {
            entity: source.dig('EntityRef', 'Entity') || list&.dig(:entity), source: list, columns: columns,
            presentation: 'datagrid2',
            page_size: properties.dig('pageSize', 'PrimitiveValue').to_i.nonzero? || 20,
            columns_resizable: properties.dig('columnsResizable', 'PrimitiveValue') != 'false',
            columns_draggable: properties.dig('columnsDraggable', 'PrimitiveValue') != 'false',
            columns_hidable: properties.dig('columnsHidable', 'PrimitiveValue') != 'false',
            selection: (selection.empty? || selection == 'None' ? nil : selection.downcase.to_sym),
            xpath: (xpath unless xpath.empty?), sort: (sort unless sort.empty?),
            filter_attributes: (filter_attributes unless filter_attributes.empty?),
            on_click_trigger: ('double' if properties.dig('onClickTrigger', 'PrimitiveValue') == 'double')
          }.compact,
          events: (grid_events(widget) + property_events).uniq
        }
        value[:header] = header unless header.empty?
        value
      end

      def data_grid2_column(values)
        caption = extract_text(values.dig('header', 'TextTemplate'))
        reference = values.dig('attribute', 'AttributeRef') || {}
        column = { name: caption, attribute: reference['Attribute'], caption: caption }.compact
        steps = parse_array(reference.dig('EntityRef', 'Steps')).map do |step|
          { association: step['Association'], entity: step['DestinationEntity'] }
        end
        column[:association_path] = steps unless steps.empty?
        case values.dig('showContentAs', 'PrimitiveValue')
        when 'dynamicText'
          template = values.dig('dynamicText', 'TextTemplate') || {}
          column[:dynamic_text] = extract_text(template)
          parameters = template_parameters('Content' => template)
          column[:parameters] = parameters unless parameters.empty?
        when 'customContent'
          content = []
          parse_widgets(parse_array(values.dig('content', 'Widgets')), content)
          column[:content] = content
        end
        filter = data_grid2_filter(parse_array(values.dig('filter', 'Widgets')).first)
        column[:filter] = filter if filter
        column[:sortable] = false if values.dig('sortable', 'PrimitiveValue') == 'false'
        hidable = values.dig('hidable', 'PrimitiveValue').to_s
        column[:hidable] = hidable == 'hidden' ? 'hidden' : false unless ['', 'yes'].include?(hidable)
        width = values.dig('width', 'PrimitiveValue').to_s
        column[:width] = width == 'autoFit' ? 'auto_fit' : 'manual' unless ['', 'autoFill'].include?(width)
        size = values.dig('size', 'PrimitiveValue').to_i
        column[:size] = size if size > 1
        alignment = values.dig('alignment', 'PrimitiveValue').to_s
        column[:alignment] = alignment unless ['', 'left'].include?(alignment)
        column
      end

      def data_grid2_filter(widget)
        return unless widget.is_a?(Hash)

        type = DATA_GRID2_FILTERS[widget.dig('Type', 'WidgetId').to_s]
        return unless type

        properties = custom_property_map(widget['Object'], widget.dig('Type', 'ObjectType'))
        operator = DATA_GRID2_OPERATORS[properties.dig('defaultFilter', 'PrimitiveValue').to_s]
        operator ? { type:, operator: } : { type: }
      end

      def grid_events(widget)
        {
          'OnChangeAction' => :on_change,
          'OnClickAction' => :on_click,
          'Action' => :on_click
        }.filter_map do |property, event|
          action = parse_action(widget[property])
          action&.merge(event: event)
        end
      end

      def combo_box_widget(widget)
        properties = custom_property_map(widget['Object'], widget.dig('Type', 'ObjectType'))
        if properties.empty? && widget['AttributePath']
          reference = widget['SelectorType'] == 'Reference'
          options = {
            attribute: widget['AttributePath'], caption: extract_text(widget['LabelText']),
            display_attribute: widget['DisplayAttribute']
          }.compact
          return {
            type: reference ? :reference_selector : :drop_down,
            name: widget['Name'], options: options, events: grid_events(widget)
          }
        end

        association = parse_array(properties.dig('attributeAssociation', 'EntityRef', 'Steps'))
                      .first&.fetch('Association', nil)
        reference = properties.dig('optionsSourceType', 'PrimitiveValue') == 'association'
        attribute = if reference
                      association
                    else
                      properties.dig('attributeEnumeration', 'AttributeRef', 'Attribute')
                    end
        options = {
          attribute: attribute, caption: extract_text(widget['LabelTemplate'])
        }.compact
        if reference
          options[:display_attribute] = properties.dig(
            'optionsSourceAssociationCaptionAttribute', 'AttributeRef', 'Attribute'
          )
        end
        { type: reference ? :reference_selector : :drop_down,
          name: widget['Name'], options: options.compact, events: grid_events(widget) }
      end

      def custom_property_map(object, object_type)
        return {} unless object.is_a?(Hash) && object_type.is_a?(Hash)

        types = parse_array(object_type['PropertyTypes']).to_h do |type|
          [IO::BsonCodec.extract_id(type['$ID']), type['PropertyKey']]
        end
        parse_array(object['Properties']).to_h do |property|
          [types[IO::BsonCodec.extract_id(property['TypePointer'])], property['Value']]
        end.compact
      end

      def custom_property_type(object_type, key)
        parse_array(object_type && object_type['PropertyTypes']).find { _1['PropertyKey'] == key }
      end

      def parse_search_bar(sb)
        return nil unless sb.is_a?(Hash)

        fields = parse_array(sb['SearchFields']).filter_map do |sf|
          attr_ref = sf.dig('AttributeRef', 'Attribute') || sf['Attribute'] || sf['AttributePath']
          next unless attr_ref

          {
            attribute: attr_ref.to_s.split('/').last,
            caption: extract_text(sf['Label'] || sf['Caption'])
          }
        end
        fields.empty? ? nil : { fields: fields }
      end

      def parse_toolbar(tb)
        return nil unless tb.is_a?(Hash)

        type_map = {
          'Pages$GridNewButton' => :new,
          'Forms$GridNewButton' => :new,
          'Pages$GridDeleteButton' => :delete,
          'Forms$GridDeleteButton' => :delete,
          'Pages$GridSearchButton' => :search,
          'Forms$GridSearchButton' => :search,
          'Pages$GridExportToExcelButton' => :export,
          'Forms$GridExportToExcelButton' => :export
        }
        buttons = parse_array(tb['Buttons']).filter_map do |btn|
          t = type_map[btn['$Type']]
          next unless t

          { type: t, caption: extract_text(btn['Caption']) }
        end
        buttons.empty? ? nil : { buttons: buttons }
      end

      def tab_control_widget(widget)
        tabs = parse_array(widget['TabPages']).map do |tab|
          widgets = []
          parse_widgets(widget_collection(tab), widgets)
          {
            name: tab['Name'],
            caption: extract_text(tab['Caption']),
            widgets: widgets
          }.compact
        end
        {
          type: :tab_control,
          name: widget['Name'],
          options: { tabs: tabs },
          events: []
        }
      end

      def table_widget(widget)
        columns = parse_array(widget['ColumnWidths']).map do |column|
          { width: column.fetch('Value', 0).to_i }
        end
        cells_by_row = parse_array(widget['Cells']).group_by do |cell|
          cell.fetch('TopRowIndex', 0).to_i
        end
        rows = parse_array(widget['Rows']).each_with_index.map do |row, row_index|
          sorted_cells = cells_by_row.fetch(row_index, []).sort_by do |cell|
            cell.fetch('LeftColumnIndex', 0).to_i
          end
          cells = sorted_cells.map do |cell|
            widgets = []
            parse_widgets(widget_collection(cell), widgets)
            {
              column: cell.fetch('LeftColumnIndex', 0).to_i,
              colspan: [cell.fetch('Width', 1).to_i, 1].max,
              rowspan: [cell.fetch('Height', 1).to_i, 1].max,
              header: cell['IsHeader'] == true,
              options: appearance_options(cell),
              widgets:
            }
          end
          { options: appearance_options(row), cells: }
        end
        options = appearance_options(widget).merge(
          columns:, rows:,
          width_unit: widget.fetch('WidthUnit', 'Weight').to_s.downcase.to_sym,
          tab_index: widget.fetch('TabIndex', 0).to_i
        )
        { type: :table, name: widget['Name'] || 'table', options:, events: [] }
      end

      def layout_grid_widget(widget)
        rows = parse_array(widget['Rows']).map do |row|
          columns = parse_array(row['Columns']).map do |column|
            children = []
            parse_widgets(widget_collection(column), children)
            {
              options: appearance_options(column).merge(
                desktop: layout_grid_weight(column.fetch('Weight', -1)),
                tablet: layout_grid_weight(column.fetch('TabletWeight', -1)),
                phone: layout_grid_weight(column.fetch('PhoneWeight', -1)),
                vertical_alignment: layout_grid_enum(column.fetch('VerticalAlignment', 'None'))
              ),
              widgets: children
            }
          end
          {
            options: appearance_options(row).merge(
              horizontal_alignment: layout_grid_enum(row.fetch('HorizontalAlignment', 'None')),
              vertical_alignment: layout_grid_enum(row.fetch('VerticalAlignment', 'None')),
              gutters: row.fetch('SpacingBetweenColumns', true) == true
            ),
            columns:
          }
        end
        options = appearance_options(widget).merge(
          width: widget.fetch('Width', 'FullWidth').to_s == 'FixedWidth' ? :fixed : :full,
          tab_index: widget.fetch('TabIndex', 0).to_i, rows:
        )
        { type: :layout_grid, name: widget['Name'] || 'layoutGrid', options:, events: [] }
      end

      def layout_grid_weight(value)
        { -1 => :grow, -2 => :auto }.fetch(value.to_i, value.to_i)
      end

      def layout_grid_enum(value)
        value.to_s.gsub(/([a-z\d])([A-Z])/, '\\1_\\2').downcase.to_sym
      end

      def grid_entity(widget)
        widget.dig('DataSource', 'Entity') ||
          widget.dig('DataSource', 'EntityRef', 'Entity')
      end

      # Before Mendix 8, containment slots hold one Widget, often a flow
      # whose Widgets list carries the siblings. Keep plural slots authoritative.
      def widget_collection(document, plural = 'Widgets', singular = 'Widget')
        collection = document[plural] || document[plural.downcase]
        return parse_array(collection) if collection

        child = document[singular]
        child.is_a?(Hash) ? [child] : []
      end

      def widget_roots(doc)
        roots = widget_collection(doc)
        roots.concat(form_call_widgets(doc['FormCall']))
        roots
      end

      def canonical_root_data_source(roots)
        return unless roots.one?

        root = roots.first
        return unless %w[Pages$DataView Forms$DataView].include?(root['$Type'])

        source = parse_data_view_source(root['DataSource'])
        source unless source[:kind] == :native
      end

      def form_call_widgets(form_call)
        return [] unless form_call.is_a?(Hash)

        parse_array(form_call['Arguments']).flat_map do |argument|
          child_widgets(argument)
        end
      end

      def parse_form_call_arguments(arguments, target = @widgets)
        parse_array(arguments).each do |argument|
          parse_widgets(child_widgets(argument), target)
        end
      end

      def layout_container?(widget)
        child_widgets(widget).any? || widget.key?('Arguments')
      end

      def child_widgets(widget)
        direct = widget_collection(widget) + widget_collection(widget, 'FooterWidgets', 'FooterWidget')
        tab_widgets = parse_array(widget['TabPages']).flat_map { widget_collection(_1) }
        row_columns = parse_array(widget['Rows']).flat_map { parse_array(_1['Columns']) }
        column_widgets = row_columns.flat_map { widget_collection(_1) }
        direct + tab_widgets + column_widgets
      end

      def parse_source(source)
        return nil unless source.is_a?(Hash)

        result = if %w[Pages$NanoflowSource Forms$NanoflowSource].include?(source['$Type'])
                   { kind: :nanoflow,
                     name: source_name(source['Nanoflow'] || source.dig('NanoflowSettings', 'Nanoflow')) }
                 else
                   { kind: :microflow,
                     name: source_name(source['Microflow'] || source.dig('MicroflowSettings', 'Microflow')) }
                 end
        result[:name].to_s.empty? ? nil : result
      end

      # Page data sources are architectural references. Unlike widget-local
      # action handlers, their module qualification must survive export so a
      # native Core.Flow reference cannot silently become Portal.Flow.
      def source_name(name)
        name.to_s
      end

      def parse_action(action)
        return nil unless action.is_a?(Hash)

        event = parse_action_base(action)
        return unless event

        settings = action['MicroflowSettings'] || action['NanoflowSettings'] || action
        options = {}
        options[:disabled_during_execution] = false if action['DisabledDuringExecution'] == false
        count = action['NumberOfPagesToClose'] || action['NumberOfPagesToClose2']
        options[:close_count] = count unless count.to_s.empty?
        source = parse_page_variable(action['SourceVariable'])
        options[:source] = source if source
        confirmation = settings['ConfirmationInfo']
        if confirmation
          options[:confirmation] = {
            question: extract_text(confirmation['Question']),
            proceed: extract_text(confirmation['ProceedButtonCaption']),
            cancel: extract_text(confirmation['CancelButtonCaption'])
          }
        end
        options[:progress] = settings['ProgressBar'] if settings['ProgressBar'] && settings['ProgressBar'] != 'None'
        options[:progress_message] = extract_text(settings['ProgressMessage']) if settings['ProgressMessage']
        options[:asynchronous] = true if settings['Asynchronous'] == true
        outputs = parse_array(settings['OutputMappings']).map do |mapping|
          { source: parse_page_variable(mapping['SourceVariable']), expression: mapping['Expression'],
            attribute: mapping.dig('AttributeRef', 'Attribute'),
            source_attribute: mapping.dig('SourceAttributeRef', 'Attribute') }.compact
        end
        options[:outputs] = outputs unless outputs.empty?
        page_settings = action['FormSettings'] || action['PageSettings']
        if page_settings && page_settings['TitleOverride']
          options[:title] = extract_text(page_settings['TitleOverride'])
        end
        if event[:handler] == 'create_object'
          reference = action['EntityRef'] || {}
          steps = parse_array(reference['Steps'])
          options[:create] = {
            entity: reference['Entity'] || steps.last&.fetch('DestinationEntity', nil),
            page: page_settings && (page_settings['Form'] || page_settings['Page']),
            association: steps.last&.fetch('Association', nil)
          }.compact
        end
        if action['Address']
          address = action['Address']
          options[:link] = { type: action.fetch('LinkType', 'Web'), value: address['Value'],
                             attribute: address['IsDynamic'] ? address.dig('AttributeRef', 'Attribute') : nil }.compact
        end
        event[:settings] = options unless options.empty?
        event
      end

      def parse_action_base(action)
        return nil unless action.is_a?(Hash)

        if %w[Pages$CallNanoflowClientAction Forms$CallNanoflowClientAction].include?(action['$Type'])
          settings = action['NanoflowSettings'] || action
          handler = local_name(action['Nanoflow'] || settings['Nanoflow'])
          return nil if handler.to_s.empty?

          arguments = parse_array(settings['ParameterMappings']).to_h do |mapping|
            [local_name(mapping['Parameter']), parse_action_mapping_value(mapping)]
          end
          { kind: :nanoflow, handler: handler, arguments: arguments }
        elsif %w[Pages$MicroflowClientAction Forms$MicroflowAction
                 Forms$MicroflowClientAction].include?(action['$Type'])
          settings = action['MicroflowSettings'] || action
          handler = local_name(action['Microflow'] || settings['Microflow'])
          return nil if handler.to_s.empty?

          arguments = parse_array(settings['ParameterMappings']).to_h do |mapping|
            [local_name(mapping['Parameter']), parse_action_mapping_value(mapping)]
          end
          { kind: :microflow, handler: handler, arguments: arguments }
        elsif %w[Pages$FormAction Forms$FormAction Pages$PageClientAction
                 Forms$PageClientAction].include?(action['$Type'])
          settings = action['FormSettings'] || action['PageSettings'] || action
          handler = (settings['Form'] || settings['Page']).to_s
          return nil if handler.empty?

          arguments = parse_array(settings['ParameterMappings']).to_h do |mapping|
            [local_name(mapping['Parameter']), parse_action_mapping_value(mapping)]
          end
          { kind: :page, handler: handler, arguments: arguments }
        elsif %w[Pages$SaveChangesClientAction Forms$SaveChangesClientAction].include?(action['$Type'])
          { kind: :action, handler: 'save_changes' }.tap do |event|
            event[:close_page] = action['ClosePage'] if action.key?('ClosePage')
          end
        elsif %w[Pages$CancelChangesClientAction Forms$CancelChangesClientAction].include?(action['$Type'])
          { kind: :action, handler: 'cancel_changes' }.tap do |event|
            event[:close_page] = action['ClosePage'] if action.key?('ClosePage')
          end
        elsif %w[Pages$DeleteClientAction Forms$DeleteClientAction].include?(action['$Type'])
          { kind: :action, handler: 'delete' }.tap do |event|
            event[:close_page] = action['ClosePage'] if action.key?('ClosePage')
          end
        elsif %w[Pages$ClosePageClientAction Forms$ClosePageClientAction].include?(action['$Type'])
          { kind: :action, handler: 'close_page' }
        elsif %w[Pages$CreateObjectClientAction Forms$CreateObjectClientAction].include?(action['$Type'])
          settings = action['FormSettings'] || action['PageSettings'] || {}
          arguments = parse_array(settings['ParameterMappings']).to_h do |mapping|
            [local_name(mapping['Parameter']), parse_action_mapping_value(mapping)]
          end
          { kind: :action, handler: 'create_object', arguments: }
        elsif %w[Pages$SignOutClientAction Forms$SignOutClientAction].include?(action['$Type'])
          { kind: :action, handler: 'sign_out' }
        elsif %w[Pages$OpenLinkClientAction Forms$OpenLinkClientAction].include?(action['$Type'])
          { kind: :action, handler: 'open_link' }
        end
      end

      def parse_action_mapping_value(mapping)
        expression = (mapping['Expression'] || mapping['Argument']).to_s
        return expression unless expression.empty?

        parse_page_variable(mapping['Variable']) || ''
      end

      def local_name(name)
        name.to_s.split('.').last
      end
    end
  end
end
