# frozen_string_literal: true

require "spec_helper"

RSpec.describe Henitai::OutputReleaser do
  let(:result) do
    Henitai::ScenarioExecutionResult.new(status: :killed, stdout: "child output", stderr: "", log_path: "/dev/null")
  end

  it "releases the output only after the observer has read it" do
    seen = nil
    observer = Class.new { define_method(:progress) { |_mutant, scenario_result:| seen = scenario_result.stdout } }.new

    described_class.new(downstream: observer).progress(:mutant, scenario_result: result)

    expect([seen, result.stdout]).to eq(["child output", ""])
  end

  it "releases the output without an observer" do
    described_class.new(downstream: nil).progress(:mutant, scenario_result: result)

    expect(result.stdout).to eq("")
  end

  it "releases the output when the observer raises", :aggregate_failures do
    observer = Class.new { def progress(*, **) = raise("observer failed") }.new

    expect { described_class.new(downstream: observer).progress(:mutant, scenario_result: result) }
      .to raise_error("observer failed")
    expect(result.stdout).to eq("")
  end

  it "passes on a verdict without a result" do
    seen = []
    observer = Class.new do
      define_method(:progress) { |mutant, scenario_result:| seen << [mutant, scenario_result] }
    end.new

    described_class.new(downstream: observer).progress(:mutant)

    expect(seen).to eq([[:mutant, nil]])
  end
end
