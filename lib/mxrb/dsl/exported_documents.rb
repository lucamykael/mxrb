# frozen_string_literal: true

module Mxrb
  module Dsl
    # Compares what the export listed for a module with what its Ruby still
    # declares. Without that list nothing counts as removed.
    module ExportedDocuments
      COLLECTION_TYPES = {
        pages: 'Forms$Page', microflows: 'Microflows$Microflow', nanoflows: 'Microflows$Nanoflow',
        rules: 'Microflows$Rule', menus: 'Menus$MenuDocument', enumerations: 'Enumerations$Enumeration',
        constants: 'Constants$Constant', scheduled_events: 'ScheduledEvents$ScheduledEvent'
      }.freeze
      private_constant :COLLECTION_TYPES

      private

      def removed_documents
        declared = declared_documents.tally
        @exported.fetch('documents', {}).flat_map do |type, names|
          names.tally.filter_map do |name, count|
            kept = declared.fetch([type, name], 0)
            refuse_partial_removal(type, name) if kept.positive? && kept < count
            { type:, name: } if kept.zero?
          end
        end
      end

      def removed_associations
        declared = @entities.flat_map { _1.fetch(:associations) }
        @exported.fetch('associations', []) - declared.map { _1.fetch(:name).to_s }
      end

      def declared_documents
        collections = COLLECTION_TYPES.flat_map do |collection, type|
          public_send(collection).map { [type, _1.fetch(:name).to_s] }
        end
        sources = @entities.filter_map { _1.dig(:oql_view, :source)&.split('.')&.last }
        collections + @native_documents.map { [_1[:type], _1[:name]] } +
          sources.map { ['DomainModels$ViewEntitySourceDocument', _1] }
      end

      def refuse_partial_removal(type, name)
        raise ValidationError, "#{@name} has several documents named #{name} (#{type}) and the Ruby declares only " \
                               'some of them; remove or rename the others in Studio Pro'
      end
    end
  end
end
