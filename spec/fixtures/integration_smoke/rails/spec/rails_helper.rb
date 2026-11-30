# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"

require "spec_helper"
require_relative "../config/environment"
require_relative "../config/smoke_database"
SmokeDatabase.prepare!
require "rspec/rails"

RSpec.configure do |config|
  config.use_transactional_fixtures = true
end
