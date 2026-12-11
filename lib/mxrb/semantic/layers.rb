# frozen_string_literal: true

module Mxrb
  module Semantic
    # Places an indexed artifact in the layer its exported Ruby file belongs to,
    # and names the dependencies between layers that the architecture forbids.
    module Layers
      INFRASTRUCTURE_FLOW = /\A(?:API|INT)_/
      KINDS = {
        entity: :domain, attribute: :domain, association: :domain,
        page: :presentation, nanoflow: :presentation
      }.freeze
      DOCUMENT_TYPES = {
        domain: Model::Module::DOMAIN_DOCUMENT_ROUTES,
        application: Model::Module::APPLICATION_DOCUMENT_ROUTES,
        presentation: Model::Module::PRESENTATION_DOCUMENT_ROUTES,
        infrastructure: Model::Module::INFRASTRUCTURE_DOCUMENT_ROUTES
      }.flat_map { |layer, routes| routes.keys.map { [_1, layer] } }.to_h.freeze
      # Native Mendix lets an application microflow open a page or call an
      # integration, and binds an external entity to its consumed service.
      # Those dependencies are not reported.
      FORBIDDEN = {
        domain: %i[infrastructure], presentation: %i[infrastructure], infrastructure: %i[presentation]
      }.freeze

      module_function

      def classify(artifact)
        return microflow_layer(artifact.name) if artifact.kind == :microflow

        KINDS[artifact.kind] || DOCUMENT_TYPES[artifact.metadata[:bson_type]]
      end

      def microflow_layer(name) = name.match?(INFRASTRUCTURE_FLOW) ? :infrastructure : :application

      def forbidden?(source, target)
        from = classify(source)
        to = classify(target)
        return false unless FORBIDDEN.fetch(from, []).include?(to)

        from != :domain || target.kind == :microflow
      end
    end
  end
end
