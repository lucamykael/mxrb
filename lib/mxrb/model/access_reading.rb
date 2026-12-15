# frozen_string_literal: true

module Mxrb
  module Model
    # Reads the exact rights of an access rule as the `read:` and `write:` an
    # export writes for it.
    module AccessReading
      module_function

      def axes(default_rights, members)
        { read: axis(default_rights.to_s, members, 'ReadOnly', 'ReadWrite'),
          write: axis(default_rights.to_s, members, 'ReadWrite', nil) }
          .transform_values { _1.is_a?(Array) ? _1.sort : _1 }
      end

      # :all, :none or the members that have the right, in their stored order.
      def axis(default_rights, members, primary, secondary)
        return :all if default_rights == 'ReadWrite'
        return :all if default_rights == 'ReadOnly' && primary == 'ReadOnly'

        accepted = default_rights == 'ReadOnly' ? [primary] : [primary, secondary]
        names = members.select { accepted.include?(_1[:rights].to_s) }.map { _1[:name].to_s }
        names.empty? ? :none : names
      end
    end
  end
end
