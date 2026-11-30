# frozen_string_literal: true

require "fileutils"
require "spec_helper"
require "tmpdir"

# Process-free: `Process.fork` is stubbed and the block it receives is lifted
# and called here, the same way launcher_spec.rb does it, so this file runs
# inside mutant children and through bin/verify-process-free-specs.
# rubocop:disable RSpec/MultipleMemoizedHelpers
RSpec.describe Henitai::ForkServer::ServerProcess, :aggregate_failures do
  let(:integration) { instance_double(Henitai::Integration::Rspec) }
  let(:mutant) { instance_double(Henitai::Mutant, id: "m1") }
  let(:test_files) { ["spec/henitai/fork_server/reaper_spec.rb"] }
  let(:server_pid) { 4_242 }
  let(:log_dir) { Dir.mktmpdir }
  let(:log_path) { File.join(log_dir, "nested", "server.log") }
  let(:server) { instance_double(Henitai::ForkServer::Server, serve: nil) }
  let(:served) { {} }
  let(:forked) { {} }
  let(:redirected) { {} }
  let(:traps) { {} }
  let(:pipes) { [] }

  before do
    # The wake pipe is real: only a real pipe can be filled up.
    allow(IO).to receive(:pipe).and_wrap_original do |original|
      original.call.tap { |pair| pipes.concat(pair) }
    end
    allow(Process).to receive(:fork) do |&work|
      forked[:block] = work
      server_pid
    end
    forked[:client] = described_class.start(integration:, mutants: [mutant], test_files:, log_path:)
  end

  after do
    # The registry is global and reports_directory_lock_spec.rb asserts it is
    # empty, so the handles this file's lifted fork block registered are
    # unregistered here.
    [forked[:client]&.io, *pipes].compact.each do |io|
      Henitai::InheritedFdRegistry.unregister(io)
      io.close unless io.closed?
    end
    FileUtils.remove_entry(log_dir)
  end

  describe "the connection it hands the parent" do
    it "keeps its connection out of the mutant processes the parent forks later" do
      expect(Henitai::InheritedFdRegistry.registered).to include(forked[:client].io)

      forked[:client].shutdown

      expect(Henitai::InheritedFdRegistry.registered).not_to include(forked[:client].io)
    end
  end

  describe "the work it does in the forked server process" do
    before do
      allow(Process).to receive(:exit!)
      allow(Henitai::Integration::ChildBootstrap).to receive(:after_fork!)
      allow(integration).to receive(:preload_environment)
      allow(Henitai::ForkServer::Launcher).to receive(:new)
        .and_return(instance_double(Henitai::ForkServer::Launcher, call: 1))
      allow(Henitai::ForkServer::Server).to receive(:new) do |**options|
        served.merge!(options)
        server
      end
      allow(Signal).to receive(:trap) { |name, &handler| traps[name] = handler }
      allow($stdout).to receive(:reopen) { |io| redirected[:stdout] = io.path }
      allow($stderr).to receive(:reopen) { |io| redirected[:stderr] = io.path }
      allow($stdin).to receive(:reopen) { |io| redirected[:stdin] = io }
      allow($stdout).to receive(:sync=)
      allow($stderr).to receive(:sync=)
    end

    def wake_writer
      reader = served.fetch(:wake_reader)
      pipes.find { |io| io != reader }
    end

    def fill_wake_pipe
      loop { wake_writer.write_nonblock("." * 4096) }
    rescue IO::WaitWritable
      nil
    end

    it "hangs up the parent's end of the connection inside the child" do
      forked[:block].call

      expect(forked[:client].io).to be_closed
    end

    it "boots as one of the forking process's children" do
      forked[:block].call

      expect(Henitai::Integration::ChildBootstrap).to have_received(:after_fork!)
        .with(parent_pid: Process.pid)
    end

    it "puts both output streams in its log file, unbuffered, and takes input off the terminal" do
      forked[:block].call

      expect(redirected).to eq({ stdout: log_path, stderr: log_path, stdin: File::NULL })
      expect([$stdout, $stderr]).to all(have_received(:sync=).with(true))
    end

    it "loads the environment only once all three streams belong to the log file" do
      loaded_after = nil
      allow(integration).to receive(:preload_environment) { loaded_after = redirected.dup }

      forked[:block].call
      served.fetch(:boot).call

      expect(loaded_after).to eq({ stdout: log_path, stderr: log_path, stdin: File::NULL })
    end

    it "starts listening for ended children once the environment is loaded" do
      forked[:block].call
      served.fetch(:boot).call

      expect(integration).to have_received(:preload_environment).with(test_files)
      expect(traps.keys).to eq(["CHLD"])
    end

    it "wakes the request loop when a mutant child ends" do
      forked[:block].call
      served.fetch(:boot).call

      traps.fetch("CHLD").call

      expect(served.fetch(:wake_reader).read_nonblock(1)).to eq(".")
    end

    it "cannot raise out of the signal handler when the wake pipe is full" do
      forked[:block].call
      served.fetch(:boot).call
      fill_wake_pipe

      expect { wake_writer.write_nonblock(".") }.to raise_error(IO::WaitWritable)
      expect { traps.fetch("CHLD").call }.not_to raise_error
    end

    it "hands the request loop the mutants of this run, keyed by id" do
      forked[:block].call

      expect(Henitai::ForkServer::Launcher).to have_received(:new).with(
        integration:, mutants: { "m1" => mutant }, socket: served.fetch(:socket)
      )
    end

    it "ends the server process with a zero status once the request loop returns" do
      forked[:block].call

      expect(Process).to have_received(:exit!).with(0)
    end
  end
end
# rubocop:enable RSpec/MultipleMemoizedHelpers
