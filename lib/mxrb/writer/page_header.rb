# frozen_string_literal: true

module Mxrb
  class Writer
    # The title, layout and popup window that Ruby declares for a page whose content
    # comes from the model. Only what differs from the stored page is changed, so the
    # other translations and the stored details of the page survive.
    class PageHeader
      POPUP_FIELDS = {
        width: ['PopupWidth', 0], height: ['PopupHeight', 0],
        resizable: ['PopupResizable', false], close_action: ['PopupCloseAction', '']
      }.freeze
      # Settings of a page that its stored content does not take from Ruby.
      UNSUPPORTED = { parameters: 'parameter', variables: 'variable', autofocus: 'autofocus' }.freeze

      def self.verify_supported!(page)
        name = UNSUPPORTED.find { |key, _name| !Array(page[key]).empty? }&.last
        return unless name

        raise ValidationError,
              "page #{page[:name]}: #{name} cannot be declared on an exported page of this Mendix version; " \
              'change it in Studio Pro'
      end

      # `edits` collects [page, layout, placeholders] for verify_layouts!.
      def initialize(stored, declared, edits:)
        @stored = stored
        @declared = declared
        @edits = edits
      end

      def apply!(document)
        apply_title!(document)
        apply_layout!(document)
        apply_popup!(document)
        document
      end

      # Runs once the whole project is written: the layout may come from Ruby too.
      def self.verify_layouts!(edits, layouts)
        edits.each do |page, name, used|
          layout = layouts[name]
          raise ValidationError, "page #{page}: layout #{name} does not exist" unless layout

          available = placeholders(layout)
          missing = used - available
          next if missing.empty?

          raise ValidationError,
                "page #{page}: layout #{name} has no placeholder #{missing.join(', ')}, " \
                "which the content of the page uses (it has #{available.join(', ')})"
        end
      end

      # The document with the header of the exported page.
      def self.restore(document, exported)
        return document unless exported

        fields = ['Title', *POPUP_FIELDS.values.map(&:first)]
        result = document.merge(exported.slice(*fields))
        calls = [document, exported].map { _1['FormCall'] }
        result['FormCall'] = restored_call(*calls) if calls.all?(Hash)
        result
      end

      def self.restored_call(call, exported)
        previous = Array(exported['Arguments'])
        arguments = Array(call['Arguments']).zip(previous).map do |argument, before|
          [argument, before].all?(Hash) ? argument.merge(before.slice('Parameter')) : argument
        end
        call.merge('Form' => exported['Form'], 'Arguments' => arguments)
      end
      private_class_method :restored_call

      def self.placeholders(value)
        case value
        when Hash
          own = value['$Type'].to_s.end_with?('$Placeholder') ? [value['Name'].to_s] : []
          own + value.each_value.flat_map { placeholders(_1) }
        when Array then value.flat_map { placeholders(_1) }
        else []
        end
      end

      private

      def apply_title!(document)
        title = @declared[:title]
        return if title.nil? || title.to_s == first_text(@stored).to_s

        text = document['Title'] ||= { '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Text' }
        add_translation!(text) if translations(text).empty?
        translations(text).first['Text'] = title.to_s
      end

      def add_translation!(text)
        text['Items'] = [*(text['Items'] || [3]), {
          '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Translation', 'LanguageCode' => 'en_US'
        }]
      end

      # The translation the export shows as the title.
      def first_text(document)
        translations(document['Title'] || {}).first&.fetch('Text', nil)
      end

      def translations(text) = IO::BsonCodec.parse_array(text['Items']).fetch(:items)

      def apply_layout!(document)
        layout = @declared[:layout].to_s
        call = document['FormCall']
        return if !call.is_a?(Hash) || ['', @stored.dig('FormCall', 'Form')].include?(layout)

        call['Form'] = layout
        arguments = IO::BsonCodec.parse_array(call['Arguments']).fetch(:items)
        @edits << [document['Name'], layout, arguments.map { move_argument!(_1, layout) }]
      end

      # Returns the name of the placeholder; newer versions store it after the layout.
      def move_argument!(argument, layout)
        return argument['ParameterName'].to_s unless argument['Parameter']

        argument['Parameter'].to_s.split('.').last.tap { argument['Parameter'] = "#{layout}.#{_1}" }
      end

      def apply_popup!(document)
        (@declared[:popup] || {}).each do |option, value|
          field, default = POPUP_FIELDS.fetch(option)
          next if value == @stored.fetch(field, default)
          unless @stored.key?(field)
            raise ValidationError, "page #{document['Name']}: this Mendix version has no popup! #{option}"
          end

          document[field] = value
        end
      end
    end
  end
end
