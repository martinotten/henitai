# frozen_string_literal: true

require "spec_helper"
require "yaml"

# rubocop:disable RSpec/DescribeClass
RSpec.describe "CI workflow" do
  it "runs rubocop, steep, rspec, integration smoke tests the oracle corpus and its reuse check in the test job" do
    workflow = YAML.safe_load_file(
      File.expand_path("../../.github/workflows/ci.yml", __dir__)
    )

    commands = workflow.fetch("jobs").fetch("test").fetch("steps").filter_map do |step|
      step["run"]
    end

    expect(commands).to include(
      "bundle exec rubocop --parallel",
      "bundle exec steep check",
      "bundle exec rspec",
      "bundle exec ruby bin/verify-process-free-specs",
      "bundle exec rake smoke:integration:all",
      "bundle exec rake oracle",
      "bundle exec rake oracle:reuse"
    )
  end

  def rails_job
    YAML.safe_load_file(File.expand_path("../../.github/workflows/ci.yml", __dir__))
        .fetch("jobs").fetch("rails")
  end

  it "tests every supported Rails minor" do
    expect(rails_job.fetch("strategy").fetch("matrix").fetch("rails")).to eq(["~> 8.0.0", "~> 8.1.0"])
  end

  it "tests the rails smoke application on SQLite and PostgreSQL" do
    expect(rails_job.fetch("strategy").fetch("matrix").fetch("database")).to eq(%w[sqlite3 postgresql])
  end

  it "runs the rails smoke application in the rails job" do
    commands = rails_job.fetch("steps").filter_map { |step| step["run"] }

    expect(commands).to include("bundle exec rake smoke:integration:rails")
  end

  it "uses a fixed Ubuntu image for every job" do
    workflow = YAML.safe_load_file(
      File.expand_path("../../.github/workflows/ci.yml", __dir__)
    )

    runners = workflow.fetch("jobs").values.map { |job| job.fetch("runs-on") }

    expect(runners).to all(eq("ubuntu-24.04"))
  end
end
# rubocop:enable RSpec/DescribeClass
