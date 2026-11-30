# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"

require "spec_helper"
require_relative "../config/environment"
require "rspec/rails"

ActiveRecord::Schema.verbose = false
load File.expand_path("../db/schema.rb", __dir__)

RSpec.configure do |config|
  config.use_transactional_fixtures = true
end
