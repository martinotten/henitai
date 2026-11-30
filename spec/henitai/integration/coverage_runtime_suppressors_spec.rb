# frozen_string_literal: true

require "spec_helper"

RSpec.describe Henitai::Integration::CoverageRuntimeSuppressors do
  it "suppresses SimpleCov startup through its singleton class", :aggregate_failures do
    simplecov = Object.new
    allow(described_class).to receive(:require).with("simplecov")
    allow(Object).to receive(:const_get).with(:SimpleCov).and_return(simplecov)
    allow(simplecov.singleton_class).to receive(:prepend)

    described_class.suppress_simplecov!

    expect(described_class).to have_received(:require).with("simplecov")
    expect(simplecov.singleton_class).to have_received(:prepend)
      .with(Henitai::Integration::SimpleCovStartSuppressor)
  end

  it "suppresses Coverage startup through its singleton class", :aggregate_failures do
    coverage = Object.new
    allow(described_class).to receive(:require).with("coverage")
    allow(Object).to receive(:const_get).with(:Coverage).and_return(coverage)
    allow(coverage.singleton_class).to receive(:prepend)

    described_class.suppress_coverage!

    expect(described_class).to have_received(:require).with("coverage")
    expect(coverage.singleton_class).to have_received(:prepend)
      .with(Henitai::Integration::CoverageStartSuppressor)
  end

  it "turns the prepended start into a silent no-op", :aggregate_failures do
    simplecov = Class.new { def self.start(*) = raise("SimpleCov.start must not run") }
    coverage = Class.new { def self.start(*) = raise("Coverage.start must not run") }
    simplecov.singleton_class.prepend(Henitai::Integration::SimpleCovStartSuppressor)
    coverage.singleton_class.prepend(Henitai::Integration::CoverageStartSuppressor)

    expect(simplecov.start).to be_nil
    expect(coverage.start).to be_nil
  end

  it "reports coverage startup as suppressed once suppression ran" do
    coverage = Class.new { def self.start(*_args) = nil }
    allow(described_class).to receive(:require).with("coverage")
    allow(Object).to receive(:const_get).with(:Coverage).and_return(coverage)
    allow(coverage.singleton_class).to receive(:prepend)

    described_class.suppress_coverage!

    expect(described_class.active?).to be(true)
  end

  describe ".suppress_simplecov!" do
    it "disables SimpleCov's at_exit hook when the gem supports it" do
      simplecov = Class.new { attr_accessor :external_at_exit }.new
      allow(described_class).to receive(:require).with("simplecov")
      allow(Object).to receive(:const_get).with(:SimpleCov).and_return(simplecov)
      allow(simplecov.singleton_class).to receive(:prepend)

      described_class.suppress_simplecov!

      expect(simplecov.external_at_exit).to be(true)
    end

    it "does not prepend the suppressor twice when it is already installed" do
      simplecov = Class.new { def self.start(*_args) = nil }
      simplecov.singleton_class.prepend(Henitai::Integration::SimpleCovStartSuppressor)
      allow(described_class).to receive(:require).with("simplecov")
      allow(Object).to receive(:const_get).with(:SimpleCov).and_return(simplecov)
      allow(simplecov.singleton_class).to receive(:prepend)

      described_class.suppress_simplecov!

      expect(simplecov.singleton_class).not_to have_received(:prepend)
    end

    it "marks coverage as suppressed when simplecov is not installed" do
      allow(described_class).to receive(:activate!)
      allow(described_class).to receive(:require).with("simplecov").and_raise(LoadError)

      described_class.suppress_simplecov!

      expect(described_class).to have_received(:activate!)
    end
  end

  describe ".suppress_coverage!" do
    it "does not prepend the suppressor twice when it is already installed" do
      coverage = Class.new { def self.start(*_args) = nil }
      coverage.singleton_class.prepend(Henitai::Integration::CoverageStartSuppressor)
      allow(described_class).to receive(:require).with("coverage")
      allow(Object).to receive(:const_get).with(:Coverage).and_return(coverage)
      allow(coverage.singleton_class).to receive(:prepend)

      described_class.suppress_coverage!

      expect(coverage.singleton_class).not_to have_received(:prepend)
    end

    it "marks coverage as suppressed when the coverage gem cannot be loaded" do
      allow(described_class).to receive(:activate!)
      allow(described_class).to receive(:require).with("coverage").and_raise(LoadError)

      described_class.suppress_coverage!

      expect(described_class).to have_received(:activate!)
    end
  end
end
