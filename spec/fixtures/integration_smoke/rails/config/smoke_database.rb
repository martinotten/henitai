# frozen_string_literal: true

# Creates the worker slot's database when it does not exist yet (PostgreSQL)
# and loads the schema into it. Shared by the Minitest and RSpec helpers.
module SmokeDatabase
  def self.prepare!
    create_postgres_database if ENV["SMOKE_DATABASE"] == "postgresql"
    ActiveRecord::Schema.verbose = false
    load File.expand_path("../db/schema.rb", __dir__)
  end

  def self.create_postgres_database
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    ActiveRecord::Base.establish_connection(config.merge(database: "postgres"))
    ActiveRecord::Base.with_connection { |connection| create_unless_present(connection, config.fetch(:database)) }
    ActiveRecord::Base.establish_connection(config)
  end

  def self.create_unless_present(connection, name)
    present = connection.select_value("SELECT 1 FROM pg_database WHERE datname = #{connection.quote(name)}")
    connection.create_database(name) unless present
  end
end
