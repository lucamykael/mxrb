# frozen_string_literal: true

# rubocop:disable Metrics

module Mxrb
  module RubyApp
    # Page-owned contracts retain the identities of existing parameters and variables.
    module PageEditContracts
      POPUP_FIELDS = { 'width' => 'PopupWidth', 'height' => 'PopupHeight', 'resizable' => 'PopupResizable',
                       'close_action' => 'PopupCloseAction' }.freeze
      COLLECTIONS = %w[parameters variables].freeze

      module_function

      def changes(before, after)
        return [] if before == after

        unless before.except('popup', 'autofocus', *COLLECTIONS) == after.except('popup', 'autofocus', *COLLECTIONS)
          raise ArgumentError, 'unknown presentation contract changed'
        end

        changes = COLLECTIONS.filter_map do |key|
          [:contract, key, before.fetch(key, []), after.fetch(key, [])] unless before[key] == after[key]
        end
        unless before['autofocus'] == after['autofocus']
          changes << [:contract, 'autofocus', before['autofocus'],
                      after['autofocus']]
        end
        return changes if before['popup'] == after['popup']

        unless compatible_popups?(before['popup'], after['popup'])
          raise ArgumentError, 'popup mode changed; choose a layout with the requested mode'
        end

        changes + popup_changes(before.fetch('popup'), after.fetch('popup'))
      end

      def compatible_popups?(before, after)
        before.is_a?(Hash) && after.is_a?(Hash) &&
          before.except('mode', *POPUP_FIELDS.keys) == after.except('mode', *POPUP_FIELDS.keys)
      end

      def popup_changes(before, after)
        changes = POPUP_FIELDS.keys.filter_map do |key|
          next if before[key] == after[key]

          raise ArgumentError, 'popup fields must remain explicit' unless before.key?(key) && after.key?(key)

          [:popup, key, before[key], after[key]]
        end
        changes << [:popup_mode, before['mode'], after['mode']] unless before['mode'] == after['mode']
        changes
      end

      def apply(owner, key, before, after)
        field = POPUP_FIELDS.fetch(key)
        unless owner['$Type'] == 'Forms$Page' && owner.key?(field) && owner[field] == before
          raise ArgumentError, "#{field} has no matching native page baseline"
        end

        valid = case key
                when 'resizable' then [true, false].include?(after)
                when 'close_action' then after.is_a?(String)
                else valid_dimension?(after)
                end
        raise ArgumentError, "invalid popup #{key}: #{after.inspect}" unless valid

        owner[field] = after
      end

      def valid_dimension?(value) = value.is_a?(Integer) && value.between?(0, 2_147_483_647)

      def contract(owner, key, before, after)
        if key == 'autofocus'
          raise ArgumentError, 'invalid autofocus mode' unless %w[Off DesktopOnly AllPlatforms].include?(after)
          raise ArgumentError, 'autofocus is unavailable in this native page' unless owner.key?('Autofocus')

          NativeEditPatch.assert_baseline!(owner['Autofocus'], before, 'Autofocus')
          owner['Autofocus'] = after
        else
          collection(owner, key, before, after)
        end
      end

      def collection(owner, key, before, after)
        raise ArgumentError, 'unknown presentation collection' unless COLLECTIONS.include?(key)
        raise ArgumentError, 'presentation values must be arrays' unless before.is_a?(Array) && after.is_a?(Array)

        names = after.map { _1.fetch('name') }
        unless names.uniq == names && names.all? { _1.is_a?(String) && _1.match?(/\A[A-Za-z_]\w*\z/) }
          raise ArgumentError, 'presentation values require unique valid names'
        end

        NativeEditPatch.assert_baseline!(PresentationContracts.public_send(key, owner), before, key)
        field = key.capitalize
        raise ArgumentError, "#{field} is unavailable in this native document" unless owner.key?(field)

        previous = PresentationContracts.items(owner[field]).to_h { [_1.fetch('Name'), _1] }
        old = before.to_h { [_1.fetch('name'), _1] }
        marker = if owner[field].is_a?(Array)
                   owner[field].first
                 else
                   (key == 'parameters' ? 3 : 2)
                 end
        owner[field] = [marker, *after.map do |value|
          name = value.fetch('name')
          generated = value_document(value, key, snippet: owner['$Type'] == 'Forms$Snippet')
          if previous.key?(name)
            baseline = value_document(old.fetch(name), key, snippet: owner['$Type'] == 'Forms$Snippet')
            NativeEditPatch.apply(previous.fetch(name), baseline, generated, path: name)
          else
            generated
          end
        end]
      end

      def value_document(value, key, snippet: false)
        type = value.fetch('type')
        definition = { name: value.fetch('name'), type: type.fetch('kind'), entity: type['entity'],
                       enumeration: type['enumeration'], required: value.fetch('required', true),
                       default_value: value.fetch('default', '') }.compact
        writer = Writer.new('.', version: '11.12.1', modules: [])
        if key == 'parameters'
          document = writer.send(:page_parameter_doc, definition)
          if snippet
            unless definition[:required] == true && definition[:default_value] == ''
              raise ArgumentError, 'snippet parameters do not have optional/default settings'
            end

            document['$Type'] = 'Forms$SnippetParameter'
            document = document.except('IsRequired', 'DefaultValue')
          end
          return document
        end

        { '$ID' => SecureRandom.uuid, '$Type' => 'Forms$LocalVariable', 'Name' => definition.fetch(:name),
          'VariableType' => writer.send(:page_value_type_doc, definition),
          'DefaultValue' => definition.fetch(:default_value) }
      end
    end
  end
end

# rubocop:enable Metrics
