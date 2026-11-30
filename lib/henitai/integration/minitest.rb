# frozen_string_literal: true

# Guarded to avoid a circular require: integration.rb requires this file at its
# tail, by which point Base is already defined, so the require is skipped.
require_relative "../integration" unless defined?(Henitai::Integration::Base)
require_relative "baseline_suite_run"
require_relative "minitest_load_path"
require_relative "minitest_preload"
require_relative "minitest_suite_command"
require_relative "minitest_test_runner"
require_relative "rails_environment_preloader"

module Henitai
  module Integration
    # Minitest integration adapter.
    #
    # A sibling of Rspec behind Base: it shares the framework-agnostic mutant-run
    # orchestration (MutantRunSupport) and test selection (RspecTestSelection)
    # but implements its own Minitest-specific test invocation and suite command.
    # Per-test coverage collection is not yet wired into this path.
    class Minitest < Base
      include BaselineSuiteRun
      include MinitestPreload
      include MutantRunSupport
      include RspecTestSelection

      # Preserve the private baseline spawn hook on this adapter.
      private :spawn_suite_process

      def test_files = spec_files

      def per_test_coverage_supported?
        true
      end

      def spawn_mutant(mutant:, test_files:)
        MinitestLoadPath.ensure!
        super
      end

      def run_in_child(mutant:, test_files:, log_paths:)
        ENV["RAILS_ENV"] = "test" unless ENV["RAILS_ENV"] == "test"
        RailsEnvironmentPreloader.new.call
        super
      end

      def suite_command(test_files)
        MinitestSuiteCommand.new.build(test_files)
      end

      private

      def run_tests(test_files, outcomes, &)
        MinitestTestRunner.new(preloaded: @minitest_preloaded == true).call(test_files, outcomes, &)
      end

      def subprocess_env
        env = super
        env["RAILS_ENV"] = "test" unless ENV["RAILS_ENV"] == "test"
        env["PARALLEL_WORKERS"] = "1"
        env
      end

      def spec_files
        @spec_files ||= (Dir.glob("test/**/*_test.rb") + Dir.glob("test/**/*_spec.rb"))
                        .reject { |f| f.start_with?("test/system/") }
      end
    end
  end
end
