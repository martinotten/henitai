# frozen_string_literal: true

require "spec_helper"
require "stringio"

# Process-free: `Process.fork` is stubbed and the child block is run inline.
# rubocop:disable RSpec/MultipleMemoizedHelpers, RSpec/DescribeMethod
RSpec.describe Henitai::ForkServer::Launcher, "slot database", :aggregate_failures do
  let(:mutant) { instance_double(Henitai::Mutant, id: "m1") }
  let(:integration) { instance_double(Henitai::Integration::Minitest, run_in_child: 0) }
  let(:reconnect) { instance_double(Henitai::Integration::SlotDatabaseReconnect) }
  let(:launcher) do
    described_class.new(integration:, mutants: { "m1" => mutant }, socket: StringIO.new,
                        server_pid: 1, reconnect:)
  end
  let(:request) do
    { "mutant_id" => "m1", "log_paths" => {}, "env" => { "HENITAI_WORKER_SLOT" => "1" } }
  end
  let(:slot_seen) { [] }

  before do
    allow(Henitai::Integration::ChildBootstrap).to receive(:after_fork!)
    allow(Process).to receive(:exit)
    allow(Process).to receive(:fork).and_yield
    allow(reconnect).to receive(:call) { slot_seen << ENV.fetch("HENITAI_WORKER_SLOT") }
  end

  after { ENV.delete("HENITAI_WORKER_SLOT") }

  it "reconnects after the slot environment is applied, before the tests run" do
    launcher.call(request)

    expect(slot_seen).to eq(["1"])
    expect(reconnect).to have_received(:call).ordered
    expect(integration).to have_received(:run_in_child).ordered
  end
end
# rubocop:enable RSpec/MultipleMemoizedHelpers, RSpec/DescribeMethod
