# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"

require_relative "../config/environment"
require "rails/test_help"

ActiveRecord::Schema.verbose = false
load File.expand_path("../db/schema.rb", __dir__)
