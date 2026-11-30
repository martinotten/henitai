# frozen_string_literal: true

require "spec_helper"

# The fork server is the only process that may wait on the mutant children, so
# this is the one place where an OS wait becomes the status the parent
# classifies. `Process.wait2` is stubbed: it is the OS seam, and a real child
# would turn this file into a process spec.
RSpec.describe Henitai::ForkServer::Reaper, :aggregate_failures do
  let(:exited) { instance_double(Process::Status, exitstatus: 0, termsig: nil) }
  let(:signaled) { instance_double(Process::Status, exitstatus: nil, termsig: 9) }

  def stub_ended_children(*children)
    allow(Process).to receive(:wait2).and_return(*children.map { |pid, status| [pid, status] }, nil)
  end

  it "pairs every pid that has ended with how its process ended" do
    stub_ended_children([111, exited], [222, signaled])

    reaped = described_class.reap

    expect(reaped.map { |pid, status| [pid, status.to_event] }).to eq([
                                                                        [111, { "exitstatus" => 0, "termsig" => nil }],
                                                                        [222, { "exitstatus" => nil, "termsig" => 9 }]
                                                                      ])
  end

  it "never blocks, because the request loop still has to answer the parent" do
    stub_ended_children

    expect(described_class.reap).to eq([])
    expect(Process).to have_received(:wait2).with(-1, Process::WNOHANG)
  end

  it "keeps the children it already collected when no further child is waiting" do
    calls = 0
    allow(Process).to receive(:wait2) do
      raise Errno::ECHILD unless (calls += 1) == 1

      [111, exited]
    end

    expect(described_class.reap.map(&:first)).to eq([111])
  end

  it "returns nothing when this process has no children at all" do
    allow(Process).to receive(:wait2).and_raise(Errno::ECHILD)

    expect(described_class.reap).to eq([])
  end
end
