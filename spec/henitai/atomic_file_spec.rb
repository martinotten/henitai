# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe Henitai::AtomicFile do
  around do |example|
    Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } }
  end

  it "writes the content and creates missing directories" do
    described_class.write("a/b/report.json", "new")

    expect(File.read("a/b/report.json")).to eq("new")
  end

  it "leaves no temporary file behind" do
    described_class.write("report.json", "new")

    expect(Dir.children(".")).to eq(["report.json"])
  end

  it "keeps the previous content when the write is cut short", :aggregate_failures do
    File.write("report.json", "previous")
    allow(File).to receive(:rename).and_raise(Errno::ENOSPC)

    expect { described_class.write("report.json", "new") }.to raise_error(Errno::ENOSPC)
    expect(Dir.children(".")).to eq(["report.json"])
    expect(File.read("report.json")).to eq("previous")
  end
end
