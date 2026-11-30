# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"

require_relative "../config/environment"
require_relative "../config/smoke_database"
SmokeDatabase.prepare!
require "rails/test_help"
