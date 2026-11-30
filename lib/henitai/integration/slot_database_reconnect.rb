# frozen_string_literal: true

module Henitai
  module Integration
    # Points a forked mutant process at the database of its worker slot.
    #
    # `database.yml` is evaluated when Rails boots. A fork-server child is
    # forked from a server that booted before any slot existed, so its
    # connection pool still names the server's database. After the slot
    # environment is applied, this re-resolves the configuration and replaces
    # the inherited pool. A no-op outside a Rails application with
    # ActiveRecord.
    class SlotDatabaseReconnect
      def call
        return unless rails_with_active_record?

        ActiveRecord::Base.configurations = Rails.application.config.database_configuration
        ActiveRecord::Base.establish_connection
      end

      private

      def rails_with_active_record?
        defined?(::ActiveRecord::Base) && defined?(::Rails) && !::Rails.application.nil?
      end
    end
  end
end
