# frozen_string_literal: true

require_relative "boot"

require "rails"
require "active_record/railtie"

Bundler.require(:default)

module SmokeApp
  # Minimal, version-neutral Rails application: no assets, mailers or jobs.
  class Application < Rails::Application
    config.load_defaults 8.0
    config.eager_load = false
    config.root = File.expand_path("..", __dir__)
    config.secret_key_base = "henitai-smoke"
    config.logger = Logger.new(File::NULL)
  end
end
