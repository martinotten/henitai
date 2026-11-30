# frozen_string_literal: true

require "fileutils"
require "minitest"
require "spec_helper"
require "tmpdir"

# The shared lifecycle that both adapters must implement when they run the
# baseline suite: spawn it as a process-group leader, wait for it with a
# timeout, turn its captured output into a ScenarioExecutionResult, and clean
# up the group exactly once -- except when the spawn itself fails.
#
# Only the OS seams are stubbed (spawn, wait, kill, last_status). No real
# child process is created and no adapter-internal method is reached.
RSpec.shared_examples "a baseline suite lifecycle" do |integration_class:, test_file:|
  let(:integration) { integration_class.new }
  let(:spawned) { [] }
  let(:waits) { [] }
  let(:kills) { [] }

  around do |example|
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) { example.run }
    end
  end

  def suite_pid
    4_321
  end

  def suite_status
    Struct.new(:success?, :exitstatus).new(true, 0)
  end

  def blocking_waits
    waits.count { |_wait_pid, flags| flags.nil? }
  end

  # +all_exited+ false models a child that never exits on its own, so the wait
  # has to reach its timeout. SIGTERM always reports an already-empty group;
  # that keeps group teardown immediate without changing which calls are made.
  def stub_suite_process(all_exited:)
    stub_suite_spawn
    stub_suite_wait(all_exited)
    allow(Process).to receive(:last_status).and_return(suite_status)
    stub_suite_kill
  end

  def stub_suite_spawn
    allow(Process).to receive(:spawn) do |*args|
      spawned << args
      suite_pid
    end
  end

  def stub_suite_wait(all_exited)
    allow(Process).to receive(:wait) do |wait_pid, flags = nil|
      waits << [wait_pid, flags]
      exited = flags != Process::WNOHANG || all_exited
      exited ? wait_pid : nil
    end
  end

  def stub_suite_kill
    allow(Process).to receive(:kill) do |signal, target|
      kills << [signal, target]
      raise Errno::ESRCH
    end
  end

  it "spawns a logged, timestamped process-group leader and reports its exit", :aggregate_failures do
    stub_suite_process(all_exited: true)

    result = integration.run_suite([test_file], timeout: 4.0)

    env, *command_and_options = spawned.fetch(0)
    options = command_and_options.pop
    expect(env).to include("PARALLEL_WORKERS" => "1")
    expect(Float(env.fetch(Henitai::SuiteBootClock::STARTED_AT_ENV))).to be_positive
    expect(command_and_options).to include(test_file)
    expect(options).to include(out: kind_of(File), err: kind_of(File), pgroup: true)
    expect(result.status).to eq(:survived)
    expect(result.log_path).to eq("reports/mutation-logs/baseline.log")
    expect(File.directory?("reports/mutation-logs")).to be(true)
    expect(Dir["reports/mutation-logs/baseline.*.log"]).to contain_exactly(
      "reports/mutation-logs/baseline.stdout.log",
      "reports/mutation-logs/baseline.stderr.log"
    )
  end

  it "cleans the process group after a normal exit without reaping the child again", :aggregate_failures do
    stub_suite_process(all_exited: true)

    result = integration.run_suite([test_file], timeout: 4.0)

    expect(result.status).to eq(:survived)
    expect(kills).to eq([[:SIGTERM, -suite_pid]])
    expect(waits).not_to be_empty
    expect(blocking_waits).to be_zero
  end

  it "does not clean up or reap a second time after a timeout", :aggregate_failures do
    stub_suite_process(all_exited: false)

    result = integration.run_suite([test_file], timeout: 0.01)

    expect(result.status).to eq(:timeout)
    # Exactly one group teardown and the one reap from the timeout handler.
    expect(kills).to eq([[:SIGTERM, -suite_pid]])
    expect(blocking_waits).to eq(1)
  end

  it "cleans up, reaps and re-raises when the wait is interrupted", :aggregate_failures do
    stub_suite_process(all_exited: false)
    allow(IO).to receive(:select).and_raise(Interrupt)

    expect { integration.run_suite([test_file], timeout: 4.0) }.to raise_error(Interrupt)

    expect(kills).to eq([[:SIGTERM, -suite_pid]])
    expect(blocking_waits).to eq(1)
  end

  it "propagates a spawn failure without waiting or cleaning up", :aggregate_failures do
    allow(Process).to receive(:spawn).and_raise(Errno::ENOENT)
    allow(Process).to receive(:wait)
    allow(Process).to receive(:kill)

    expect { integration.run_suite([test_file], timeout: 4.0) }.to raise_error(Errno::ENOENT)

    expect(Process).not_to have_received(:wait)
    expect(Process).not_to have_received(:kill)
  end
end

RSpec.describe Henitai::Integration::BaselineSuiteRun do
  it_behaves_like "a baseline suite lifecycle",
                  integration_class: Henitai::Integration::Rspec,
                  test_file: "spec/foo_spec.rb"

  it_behaves_like "a baseline suite lifecycle",
                  integration_class: Henitai::Integration::Minitest,
                  test_file: "test/foo_test.rb"
end
