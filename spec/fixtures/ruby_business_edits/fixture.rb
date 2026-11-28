# frozen_string_literal: true

require 'mxrb'
require 'tmpdir'

# Each change is made in the exported application's public Ruby declarations.
# rubocop:disable Metrics/BlockLength, Metrics/MethodLength, Metrics/AbcSize
module RubyBusinessEditsFixture
  module_function

  def seed(path)
    Mxrb.define(path) do
      mendix_version '11.12.1'
      self.module(:Audit) do
        entity(:Customer) { string :Name, length: 50 }
        entity(:Order) do
          string :Number
          association 'Audit.Customer', name: :Order_Customer, cardinality: :many_to_one,
                                        storage_format: :Column
        end
        rule(:Accept) do
          parameter :Name, type: :string
          return_type :boolean
          return_value 'length($Name) > 100'
        end
        microflow(:Persist) do
          return_type :string
          create_object 'Audit.Customer', as: :customer, commit: true, set: { Name: "'Original name'" }
          create_object 'Audit.Order', as: :order, commit: true do
            set 'Audit.Order.Number', to: "'ORDER'"
            set_association 'Audit.Order_Customer', to: '$customer'
          end
          retrieve_objects 'Audit.Order', as: :saved, xpath: "[Number = 'ORDER']", single: true
          retrieve_association :saved, association: 'Audit.Order_Customer', as: :owner
          create_variable :result, type: :string, value: "'rejected'"
          rule_decision 'Audit.Accept' do
            argument 'Audit.Accept.Name', '$owner/Name'
            on(true) { change_variable :result, to: "'accepted-original'" }
            on(false) {}
          end
          return_value "$result + '|' + toString(length($owner/Name))"
        end
        microflow(:FetchRemote) do
          return_type :string
          call_rest method: :post, location: 'http://127.0.0.1:9395/old', request_body: 'original={1}',
                    request_parameters: ["'payload'"], result_handling: :string, as: :response
          return_value '$response'
        end
        nanoflow(:Notify) { show_message 'Original client message' }
        page(:Home) { text :Title, caption: 'Original home' }
        page(:Alternate) do
          text :Title, caption: 'Edited business home'
          button(:RunClient, caption: 'Run edited client') { on_click nanoflow: 'Audit.Notify' }
        end
        published_rest_service :AuditApi, path: 'rest/audit/v1', version: '1.0', requires_authentication: false do
          resource :audit do
            get :persist, path: 'persist', microflow: 'Audit.Persist'
            get :remote, path: 'remote', microflow: 'Audit.FetchRemote'
          end
        end
      end
      navigation { profile :Responsive, home_page: 'Audit.Home' }
    end
  end

  def replace!(app, file, from, to)
    path = File.join(app, 'app', file)
    code = File.read(path)
    raise "expected one match in #{file}: #{from}" unless code.scan(from).size == 1

    File.write(path, code.sub(from, to))
  end

  def edit(app)
    replace!(app, 'models/audit/customer.rb', 'length: 50', 'length: 80')
    replace!(app, 'models/audit/order.rb', 'storage_format: :Column', 'storage_format: :Table')
    replace!(app, 'services/audit/accept.rb', 'length($Name) > 100', 'length($Name) > 60')
    replace!(app, 'services/audit/persist.rb', 'Original name', 'A' * 65)
    replace!(app, 'services/audit/persist.rb', 'accepted-original', 'accepted-edited')
    replace!(app, 'services/audit/fetch_remote.rb', '9395/old', '9395/echo')
    replace!(app, 'services/audit/fetch_remote.rb', 'original={1}', 'edited={1}')
    replace!(app, 'services/audit/notify_nanoflow.rb', 'Original client message', 'Edited client message')
    File.open(File.join(app, 'app/pages/audit/alternate_page.rb'), 'a') do |file|
      file.puts "\nAudit::AlternatePage.navigation(caption: 'Edited home', home: true)"
    end
  end

  def generate(output)
    previous = ENV['MXRB_OUTPUT_PATH']
    Dir.mktmpdir('mxrb-business-edits-') do |root|
      source = File.join(root, 'source/Audit.mpr')
      ENV['MXRB_OUTPUT_PATH'] = source
      seed(source)
      app = File.join(root, 'ruby')
      Mxrb::Exporter.new(source, app, mode: :ruby).export!
      edit(app)
      Mxrb::RubyApp.compile(app, output)
    end
  ensure
    previous ? ENV['MXRB_OUTPUT_PATH'] = previous : ENV.delete('MXRB_OUTPUT_PATH')
  end
end
# rubocop:enable Metrics/BlockLength, Metrics/MethodLength, Metrics/AbcSize
