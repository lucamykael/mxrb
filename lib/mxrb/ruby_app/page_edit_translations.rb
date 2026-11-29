# frozen_string_literal: true

# rubocop:disable Metrics

module Mxrb
  module RubyApp
    # Secondary translations are explicit options; the first language remains
    # the caption/placeholder/aria_label used by the Ruby runtime.
    module PageEditTranslations
      FIELDS = {
        'caption_translations' => %w[Caption CaptionTemplate LabelText LabelTemplate Content Text],
        'placeholder_translations' => %w[PlaceholderTemplate Placeholder],
        'aria_label_translations' => %w[ScreenReaderLabel]
      }.freeze

      module_function

      def supported?(key) = FIELDS.key?(key)

      def texts(owner, key)
        FIELDS.fetch(key).filter_map do |field|
          value = owner[field]
          value = value['Template'] if value.is_a?(Hash) && value['$Type'] == 'Forms$ClientTemplate'
          value if value.is_a?(Hash) && value['$Type'] == 'Texts$Text'
        end
      end

      def apply(owner, key, before, after)
        before = before.to_h
        after = after.to_h
        unless after.all? { |language, text| language.is_a?(String) && !language.empty? && text.is_a?(String) }
          raise ArgumentError, 'translations require language codes and string values'
        end

        targets = texts(owner, key)
        raise ArgumentError, 'the widget has no native text container for these translations' if targets.empty?

        targets.each do |text|
          items = PageEditTexts.translation_items(text)
          first = items[1]
          (before.keys | after.keys).each do |language|
            next if before[language] == after[language]
            if first && first['LanguageCode'] == language
              raise ArgumentError, 'edit the primary translation through the caption or input text option'
            end

            matches = items.grep(Hash).select { _1['LanguageCode'] == language }
            raise ArgumentError, 'duplicate native translations' if matches.size > 1

            previous = matches.first
            NativeEditPatch.assert_baseline!(previous && previous['Text'], before[language], language)
            if !after.key?(language)
              items.delete(previous)
            elsif previous
              previous['Text'] = after.fetch(language)
            else
              items << { '$ID' => SecureRandom.uuid, '$Type' => 'Texts$Translation',
                         'LanguageCode' => language, 'Text' => after.fetch(language) }
            end
          end
        end
      end
    end
  end
end

# rubocop:enable Metrics
