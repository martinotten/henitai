# frozen_string_literal: true

require "spec_helper"

# The scheduler's only bridge to the kernel: every Process.wait* and
# Process.kill goes through the injected runtime. The cases pinned here are
# the errno answers a real container produces, all of which must degrade
# instead of aborting a run:
#
# * EPERM on a process group -- the group exists but belongs to another user
#   (a daemon that re-parented), so the group signal is refused.
# * ECHILD/ESRCH on a wait -- something else already reaped the child, or it
#   exited between the WNOHANG probe and the blocking reap.
RSpec.describe Henitai::SlotScheduler::ProcessControl do
  let(:slot_table) { Henitai::SlotScheduler::SlotTable.new }
  let(:integration) { instance_double(Henitai::Integration::Rspec) }
  let(:killed) do
    instance_double(Henitai::ScenarioExecutionResult, survived?: false, status: :killed, killing_tests: [])
  end

  def build_mutant
    Struct.new(:id, :subject, :status).new("m", Struct.new(:expression).new("Foo#bar"), :pending)
  end

  def build_slot(pid, draining: false, forced_outcome: nil)
    Henitai::SlotScheduler::Slot.new(
      0, build_mutant, pid, 0.0, 5.0, {}, 0, draining, nil, forced_outcome, 0
    )
  end

  # `on_kill` models the kernel's answer per (signal, target), so an example
  # can refuse signals for a negative (group) target and still let the pid
  # level behave differently.
  def build_runtime(now: 0.0, &on_kill)
    runtime = instance_double(Henitai::ProcessWorkerRunner::Runtime, clock_gettime: now, pause: nil)
    allow(runtime).to receive(:kill) { |signal, target| on_kill.call(signal, target) }
    allow(runtime).to receive_messages(wait2: nil, wait: nil)
    runtime
  end

  def build_scheduler(runtime:)
    host = Struct.new(:worker_count, :runtime, :wakeup) do
      def shutdown_requested? = false
    end.new(1, runtime, nil)
    Henitai::SlotScheduler.new(
      integration:, config: Struct.new(:max_flaky_retries).new(0), progress_reporter: nil,
      options: {}, host:, slot_table:, flaky_tests: Henitai::FlakyTestRegistry.new([])
    )
  end

  def inject(slot)
    slot_table.add(slot)
    slot_table.register_pid(slot.pid, slot.slot_id)
  end

  describe "a process group that may not be signalled (EPERM)" do
    it "signals the child's own pid when the group signal is refused" do
      delivered = []
      runtime = build_runtime do |signal, target|
        raise Errno::EPERM if target.negative? && signal != 0
        raise Errno::ESRCH if signal == 0

        delivered << [signal, target]
      end
      allow(runtime).to receive(:wait2).and_return([10, instance_double(Process::Status)], nil)
      allow(integration).to receive(:build_result).and_return(killed)
      inject(build_slot(10))

      build_scheduler(runtime: runtime).reap_all_completed_children

      expect(delivered).to eq([[:SIGTERM, 10]])
    end

    # Signal 0 on the group answers EPERM, which means "members exist". The
    # teardown therefore escalates to SIGKILL, and that signal can be refused
    # in turn -- or find the child already gone.
    it "escalates to SIGKILL and tolerates a pid that disappeared meanwhile", :aggregate_failures do
      attempts = []
      runtime = build_runtime do |signal, target|
        attempts << [signal, target]
        raise Errno::EPERM if target.negative?

        raise Errno::ESRCH
      end
      allow(runtime).to receive(:wait2).and_return([10, instance_double(Process::Status)], nil)
      allow(integration).to receive(:build_result).and_return(killed)
      inject(build_slot(10))

      build_scheduler(runtime: runtime).reap_all_completed_children

      expect(attempts).to include([:SIGKILL, -10])
      expect(attempts).to include([:SIGKILL, 10])
    end
  end

  describe "a child that something else already reaped" do
    it "keeps a timed-out slot in the drain path when the WNOHANG probe finds no child" do
      runtime = build_runtime(now: 10.0) { 1 }
      allow(runtime).to receive(:wait2).and_raise(Errno::ECHILD)
      slot = build_slot(10)
      inject(slot)

      build_scheduler(runtime: runtime).check_timeouts

      expect(slot.forced_outcome).to eq(:timeout)
    end

    it "finalizes a drained slot when the blocking reap finds no child" do
      runtime = build_runtime do |_signal, target|
        raise Errno::ESRCH if target.negative?

        1
      end
      allow(runtime).to receive(:wait).and_raise(Errno::ECHILD)
      allow(integration).to receive(:build_result).and_return(killed)
      inject(build_slot(10, draining: true, forced_outcome: :timeout))
      scheduler = build_scheduler(runtime: runtime)

      scheduler.drain_draining_slots

      expect(scheduler.results.size).to eq(1)
    end
  end
end
