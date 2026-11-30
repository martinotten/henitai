# frozen_string_literal: true

require "minitest"
require "spec_helper"

RSpec.describe Henitai::Integration::MinitestAutorun do
  it "makes Minitest.autorun a no-op, once", :aggregate_failures do
    2.times { described_class.suppress! }

    expect(Minitest.autorun).to be_nil
    expect(Minitest.singleton_class.ancestors.count(described_class::SUPPRESSOR)).to eq(1)
  end

  # Suppression is an optimisation for suites that carry minitest; a project
  # that does not have it installed must boot normally, so the failure to load
  # is swallowed rather than raised for every child of the run.
  it "does not raise when minitest cannot be loaded" do
    allow(described_class).to receive(:require).with("minitest").and_raise(LoadError)

    expect { described_class.suppress! }.not_to raise_error
  end

  # Requiring can report success while the constant is not resolvable (a suite
  # that prunes or shadows constants). The guard tolerates that too instead of
  # aborting the boot it is only meant to tidy up.
  it "does not raise when the Minitest constant is missing" do
    hide_const("Minitest")

    expect { described_class.suppress! }.not_to raise_error
  end
end
