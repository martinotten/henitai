# frozen_string_literal: true

require "spec_helper"

# ChildRuntimeControl is mixed into every integration as a set of private steps,
# so it is exercised here through the public sequences that call them:
# #wait_with_timeout (the timeout diagnostics) and #run_in_child (the USR1
# thread-dump trap). Only OS seams are doubled; no example reaches into the
# module itself.
RSpec.describe Henitai::Integration::ChildRuntimeControl, :aggregate_failures do
  let(:integration) { Henitai::Integration::Rspec.new }

  # The child's diagnostics are driven by this variable; every example restores
  # it so no other spec inherits the debug log.
  def with_debug_child(value)
    original = ENV.fetch("HENITAI_DEBUG_CHILD", nil)
    value.nil? ? ENV.delete("HENITAI_DEBUG_CHILD") : ENV["HENITAI_DEBUG_CHILD"] = value
    yield
  ensure
    original.nil? ? ENV.delete("HENITAI_DEBUG_CHILD") : ENV["HENITAI_DEBUG_CHILD"] = original
  end

  describe "diagnosing a timed-out mutant child" do
    let(:pid) { 4_321 }
    let(:signals) { [] }
    let(:wakeup) { instance_double(Henitai::ProcessWakeup, wait: nil, drain: nil, close: nil) }

    before do
      allow(Henitai::ProcessWakeup).to receive(:new).and_return(wakeup)
      allow(wakeup).to receive(:install).and_return(wakeup)
      allow(Process).to receive(:wait) { |_waited, flags = nil| flags == Process::WNOHANG ? nil : pid }
      allow(Process).to receive(:kill) { |signal, target| signals << [signal, target] }
    end

    it "asks the outliving child for a thread dump before tearing its group down" do
      wait_result = nil

      with_debug_child("1") do
        expect { wait_result = integration.wait_with_timeout(pid, 1.0) }
          .to output(/timeout_signal_sent pid=#{pid}/).to_stdout
      end

      expect(wait_result).to eq(:timeout)
      expect(signals).to eq([[:USR1, pid], [:SIGTERM, -pid], [:SIGKILL, -pid]])
    end

    it "stays silent unless the child diagnostics are enabled" do
      with_debug_child(nil) do
        expect { integration.wait_with_timeout(pid, 1.0) }.not_to output.to_stdout
      end

      expect(signals).to eq([[:SIGTERM, -pid], [:SIGKILL, -pid]])
    end

    it "keeps the timeout verdict when the child has already gone" do
      allow(Process).to receive(:kill) do |signal, target|
        signals << [signal, target]
        raise Errno::ESRCH if signal == :USR1
      end
      wait_result = nil

      with_debug_child("1") do
        expect { wait_result = integration.wait_with_timeout(pid, 1.0) }.to output.to_stdout
      end

      expect(wait_result).to eq(:timeout)
      expect(signals).to eq([[:USR1, pid], [:SIGTERM, -pid], [:SIGKILL, -pid]])
    end
  end

  describe "the child's USR1 diagnostic handler" do
    let(:mutant) { instance_double(Henitai::Mutant, id: "m1") }
    let(:report_store) { instance_double(Henitai::Integration::ChildReportStore, write: nil, write_running: nil) }
    let(:log_support) { instance_double(Henitai::Integration::ScenarioLogSupport) }

    before do
      allow(Henitai::Integration::CoverageRuntimeSuppressors).to receive_messages(
        suppress_simplecov!: nil, suppress_coverage!: nil
      )
      allow(Thread).to receive(:report_on_exception=)
      allow(integration).to receive_messages(scenario_log_support: log_support, child_report_store: report_store)
      allow(log_support).to receive(:with_coverage_dir).and_yield
      allow(log_support).to receive(:capture_child_output).and_yield
      allow(integration).to receive(:run_tests).and_return(0)
    end

    def run_child
      integration.run_in_child(mutant:, test_files: ["spec/a_spec.rb"],
                               log_paths: { report_path: "reports/m1.report.json" })
    end

    # The handler outlives the run, so this process's own USR1 handling is put
    # back afterwards even when an expectation fails.
    def with_usr1_handler_restored
      previous = Signal.trap("USR1", "DEFAULT")
      yield
    ensure
      Signal.trap("USR1", previous)
    end

    it "dumps every thread when the child is signalled with USR1" do
      with_debug_child("1") do
        with_usr1_handler_restored do
          expect do
            run_child
            Process.kill(:USR1, Process.pid)
            sleep 0.05
          end.to output(/thread_dump reason=timeout/).to_stdout
        end
      end
    end

    it "leaves the child's USR1 handling alone unless the debug log is enabled" do
      allow(Signal).to receive(:trap)

      with_debug_child(nil) { run_child }

      expect(Signal).not_to have_received(:trap).with("USR1")
    end
  end
end
