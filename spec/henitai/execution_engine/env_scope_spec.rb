# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"

# Run-scoped ENV that the engine exports for its forked children. The values
# are read by the child, not by the engine, so each example snapshots ENV from
# inside the worker runner the engine drives -- that is the child's view -- and
# then checks what the parent process is left with.
RSpec.describe Henitai::ExecutionEngine::EnvScope do
  let(:cap_key) { Henitai::Integration::ScenarioLogSupport::MAX_LOG_BYTES_ENV }
  let(:reports_dir) { Dir.mktmpdir("henitai-env-scope") }
  let(:observed) { [] }
  let(:integration) { instance_double(Henitai::Integration::Rspec) }
  let(:mutant) do
    Struct.new(:status) do
      def pending? = status == :pending
    end.new(:pending)
  end

  after { FileUtils.rm_rf(reports_dir) }

  def build_config(**members)
    Struct.new(*members.keys).new(*members.values)
  end

  # Runs one mutant through the real engine with the worker runner stubbed, so
  # nothing is forked and the ENV snapshot is the one a child would inherit.
  def run_engine(config, keys:)
    runner = instance_double(Henitai::ProcessWorkerRunner, flaky_retry_count: 0, control_stats: nil)
    allow(runner).to receive(:run) { observed << ENV.to_h.slice(*keys) }
    allow(Henitai::ProcessWorkerRunner).to receive(:new).and_return(runner)

    Henitai::ExecutionEngine.new.run([mutant], integration, config)
  end

  def with_env(key, value)
    original = ENV.fetch(key, nil)
    value.nil? ? ENV.delete(key) : ENV[key] = value
    yield
  ensure
    original.nil? ? ENV.delete(key) : ENV[key] = original
  end

  describe "the per-stream log cap" do
    it "exports the configured byte cap to the children as a string" do
      run_engine(build_config(reports_dir:, jobs: 1, max_log_bytes: 1_234), keys: [cap_key])

      expect(observed.first[cap_key]).to eq("1234")
    end

    it "deletes the variable again when the run introduced it" do
      with_env(cap_key, nil) do
        run_engine(build_config(reports_dir:, jobs: 1, max_log_bytes: 1_234), keys: [])

        expect(ENV.fetch(cap_key, nil)).to be_nil
      end
    end

    it "restores a cap inherited from the surrounding process" do
      with_env(cap_key, "999") do
        run_engine(build_config(reports_dir:, jobs: 1, max_log_bytes: 1_234), keys: [])

        expect(ENV.fetch(cap_key, nil)).to eq("999")
      end
    end

    # A config object that does not expose the cap (spec doubles, minimal
    # callers) must leave the environment exactly as it found it rather than
    # exporting an empty or defaulted value.
    it "leaves the environment untouched when the config does not set a cap", :aggregate_failures do
      with_env(cap_key, "sentinel") do
        run_engine(build_config(reports_dir:, jobs: 1), keys: [cap_key])

        expect(observed.first[cap_key]).to eq("sentinel")
        expect(ENV.fetch(cap_key, nil)).to eq("sentinel")
      end
    end
  end
end
