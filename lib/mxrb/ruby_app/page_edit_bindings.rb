# frozen_string_literal: true

# rubocop:disable Metrics

require_relative 'native_edit_patch'

module Mxrb
  module RubyApp
    # Uses the writer's action/source codecs without regenerating their owner.
    class PageEditBindings
      def initialize(page, version:)
        @module_name = page.split('.').first
        @writer = Writer.new('.', version:, modules: [])
      end

      def attribute(owner, before, after)
        unless before.is_a?(String) && after.is_a?(String) && !after.empty?
          raise ArgumentError, 'attribute bindings require nonempty qualified names'
        end

        fields = []
        fields << [owner, 'AttributePath'] if owner.key?('AttributePath')
        reference = owner['AttributeRef']
        fields << [reference, 'Attribute'] if reference.is_a?(Hash) && reference.key?('Attribute')
        raise ArgumentError, 'the widget has no editable attribute binding' if fields.empty?

        NativeEditPatch.assert_baseline!(fields.map { |holder, key| holder[key] }, [before] * fields.size, 'Attribute')
        fields.each { |holder, key| holder[key] = after }
      end

      def events(owner, before, after)
        previous = indexed_events(before, owner)
        current = indexed_events(after, owner)
        (previous.keys | current.keys).each do |field|
          next if previous[field] == current[field]
          raise ArgumentError, "#{field} is not present on this native widget" unless owner.key?(field)

          baseline = action(previous[field])
          if !previous[field] && owner[field].is_a?(Hash) && owner[field]['$Type'] == 'Forms$NoAction'
            baseline = owner[field]
          end
          owner[field] = NativeEditPatch.apply(owner[field], baseline, action(current[field]), path: field)
        end
      end

      def source(owner, before, after)
        raise ArgumentError, 'the widget is not a DataView' unless owner['$Type'] == 'Forms$DataView'

        encode = lambda do |value|
          source = @writer.send(:symbolize_data_view_value, value)
          source = @writer.send(:qualify_data_view_source, source, @module_name)
          @writer.send(:data_view_source_doc, source)
        end
        owner['DataSource'] = NativeEditPatch.apply(owner['DataSource'], encode.call(before), encode.call(after),
                                                    path: 'DataSource')
      end

      def properties(owner, before, after)
        unless owner['$Type'] == 'CustomWidgets$CustomWidget'
          raise ArgumentError,
                'the widget has no embedded property schema'
        end

        properties = @writer.send(:custom_widget_properties, owner)
        (before.to_h.keys | after.to_h.keys).each do |key|
          previous = before.to_h[key]
          current = after.to_h[key]
          next if previous == current

          property = properties.fetch(key)
          encode = lambda do |value|
            copy = Marshal.load(Marshal.dump(property))
            @writer.send(:configure_custom_widget_value!, copy,
                         @writer.send(:symbolize_data_view_value, value), module_name: @module_name)
            copy.fetch('Value')
          end
          property['Value'].replace(NativeEditPatch.apply(property.fetch('Value'), encode.call(previous),
                                                          encode.call(current), path: "properties.#{key}"))
        end
      end

      def parameters(owner, before, after)
        raise ArgumentError, 'template parameters must be an array' unless after.is_a?(Array)

        template = %w[Content CaptionTemplate LabelTemplate].filter_map { owner[_1] }.first
        unless template.is_a?(Hash) && template['$Type'] == 'Forms$ClientTemplate'
          raise ArgumentError, 'the widget has no editable caption template'
        end

        projected = Model::Page.allocate.send(:template_parameters, owner)
        NativeEditPatch.assert_baseline!(projected, Array(before), 'Parameters')
        items = template.fetch('Parameters')
        previous = items.grep(Hash)
        template['Parameters'] = [items.first, *after.each_with_index.map do |value, index|
          current = previous[index]
          attribute = current&.dig('AttributeRef', 'Attribute') || owner.dig('AttributeRef', 'Attribute')
          entity = attribute.to_s.rpartition('.').first
          encode = lambda do |item|
            @writer.send(:client_template_parameter_doc, @writer.send(:symbolize_data_view_value, item),
                         entity: entity.empty? ? nil : entity)
          end
          desired = encode.call(value)
          current ? NativeEditPatch.apply(current, encode.call(before.fetch(index)), desired) : desired
        end]
      end

      def source_variable(owner, before, after)
        raise ArgumentError, 'the widget has no source variable field' unless owner.key?('SourceVariable')

        encode = ->(value) { @writer.send(:data_view_page_variable_doc, value) }
        owner['SourceVariable'] =
          NativeEditPatch.apply(owner['SourceVariable'], encode.call(before), encode.call(after))
      end

      def snippet(owner, before, after)
        call = snippet_call(owner)
        field = call.key?('Snippet') ? 'Snippet' : 'Form'
        NativeEditPatch.assert_baseline!(call[field], before, 'Snippet')
        call[field] = after
        Array(call['ParameterMappings']).grep(Hash).each do |mapping|
          parameter = mapping['Parameter'].to_s
          if parameter.start_with?("#{before}.")
            mapping['Parameter'] =
              "#{after}.#{parameter.delete_prefix("#{before}.")}"
          end
        end
      end

      def arguments(owner, before, after)
        call = snippet_call(owner)
        encode = lambda do |value|
          @writer.send(:client_parameter_mapping_docs, @writer.send(:symbolize_data_view_value, value.to_h),
                       handler: call['Snippet'] || call.fetch('Form'), kind: :snippet)
        end
        call['ParameterMappings'] =
          NativeEditPatch.apply(call['ParameterMappings'], encode.call(before), encode.call(after))
      end

      private

      def snippet_call(owner)
        owner['SnippetCall'] || owner['SnippetSettings'] || owner.fetch('FormCall')
      end

      def indexed_events(events, owner)
        Array(events).each_with_object({}) do |event, result|
          field = @writer.send(:event_property, event.fetch('event'))
          field = 'OnClickAction' if field == 'Action' && !owner.key?(field) && owner.key?('OnClickAction')
          raise ArgumentError, "duplicate event for #{field}" if result.key?(field)

          result[field] = event
        end
      end

      def action(event)
        return @writer.send(:no_action_doc, disabled: true) unless event

        event = @writer.send(:symbolize_data_view_value, event)
        if %w[page microflow nanoflow].include?(event.fetch(:kind).to_s) && !event.fetch(:handler).include?('.')
          event[:handler] = "#{@module_name}.#{event.fetch(:handler)}"
        end
        @writer.send(:client_action_doc, event)
      end
    end
  end
end

# rubocop:enable Metrics
