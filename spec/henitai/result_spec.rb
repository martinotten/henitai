# frozen_string_literal: true

require "spec_helper"
require "delegate"
require "digest"
require "securerandom"
require "parser/current"
require "tmpdir"
require "unparser"

RSpec.describe Henitai::Result do
  def sample_source
    <<~RUBY
      class Sample
        def answer = 1 + 2
      end
    RUBY
  end

  def write_sample_file(dir)
    path = File.join(dir, "sample.rb")
    File.write(path, sample_source)
    path
  end

  def sample_subject(path)
    Henitai::Subject.new(
      namespace: "Sample",
      method_name: "answer",
      source_location: {
        file: path,
        range: 1..3
      }
    )
  end

  def sample_nodes(path)
    ast = Henitai::SourceParser.parse(sample_source, path:)
    {
      original: ast,
      mutated: ast
    }
  end

  # rubocop:disable Metrics/MethodLength
  def unsupported_mutant(status:)
    node = Parser::AST::Node.new(:dstr, [])
    mutant = Henitai::Mutant.new(
      subject: Henitai::Subject.new(
        namespace: "Sample",
        method_name: "message"
      ),
      operator: "StringLiteral",
      nodes: {
        original: node,
        mutated: node
      },
      description: "removed interpolation from string",
      location: {
        file: "(string)",
        start_line: 1,
        end_line: 1,
        start_col: 0,
        end_col: 30
      }
    )
    mutant.status = status
    mutant
  end
  # rubocop:enable Metrics/MethodLength

  def status_schema_mutant(file:, status: :survived)
    node = Parser::CurrentRuby.parse("1 - 0")
    mutant = Henitai::Mutant.new(
      subject: Henitai::Subject.new(namespace: "Sample", method_name: "value"),
      operator: "ArithmeticOperator",
      nodes: { original: node, mutated: node },
      description: "replaced + with -",
      location: { file:, start_line: 1, end_line: 1, start_col: 0, end_col: 5 }
    )
    mutant.status = status
    mutant
  end

  def sample_location(path)
    {
      file: path,
      start_line: 2,
      end_line: 2,
      start_col: 0,
      end_col: 20
    }
  end

  def build_mutant(status:, duration: nil, dir: nil)
    return build_mutant_in_dir(status:, duration:, dir:) if dir

    Dir.mktmpdir do |temp_dir|
      build_mutant(status:, duration:, dir: temp_dir)
    end
  end

  describe "#detected" do
    it "counts killed, timed out and runtime error mutants" do
      mutants = %i[killed timeout runtime_error survived].map { |status| status_mutant(status) }

      expect(result(mutants).detected).to eq(3)
    end
  end

  def build_mutant_in_dir(status:, duration:, dir:)
    path = write_sample_file(dir)
    mutant = Henitai::Mutant.new(
      subject: sample_subject(path),
      operator: "ArithmeticOperator",
      nodes: sample_nodes(path),
      description: "replaced + with -",
      location: sample_location(path)
    )
    mutant.status = status
    mutant.duration = duration
    mutant
  end

  def result(mutants, thresholds: nil, coverage_criteria: nil)
    described_class.new(
      mutants:,
      started_at: Time.at(0),
      finished_at: Time.at(1),
      thresholds:,
      coverage_criteria:
    )
  end

  def status_mutant(status)
    Struct.new(:status) do
      def killed?
        status == :killed
      end

      def survived?
        status == :survived
      end

      def equivalent?
        status == :equivalent
      end
    end.new(status)
  end

  def scoring_mutants
    %i[killed timeout runtime_error survived ignored no_coverage compile_error equivalent]
      .map { |status| status_mutant(status) }
  end

  def mutant_statuses(schema)
    schema[:files].values.flat_map do |file|
      file[:mutants].map { |mutant| mutant[:status] }
    end
  end

  it "exposes the mutants collection" do
    mutant = status_mutant(:killed)

    expect(result([mutant]).mutants).to eq([mutant])
  end

  it "exposes the start time" do
    expect(result([]).started_at).to eq(Time.at(0))
  end

  it "exposes the finish time" do
    expect(result([]).finished_at).to eq(Time.at(1))
  end

  it "calculates duration from the provided timestamps" do
    expect(result([]).duration).to eq(1.0)
  end

  it "counts survived mutants" do
    mutants = [status_mutant(:survived), status_mutant(:survived), status_mutant(:killed)]
    expect(result(mutants).survived).to eq(2)
  end

  it "counts equivalent mutants" do
    mutants = [status_mutant(:equivalent), status_mutant(:survived)]
    expect(result(mutants).equivalent).to eq(1)
  end

  it "calculates mutation score with excluded statuses removed" do
    expect(result(scoring_mutants).mutation_score).to eq(75.0)
  end

  it "calculates mutation score indicator from killed mutants only" do
    expect(result(scoring_mutants).mutation_score_indicator).to eq(12.5)
  end

  describe "coverage criteria" do
    # scoring_mutants is one mutant per status. Under the defaults the MS
    # numerator is killed + timeout + runtime_error (3) over the four
    # non-excluded statuses, i.e. 75.0. Switching a criterion off drops its
    # status out of the numerator only, so each single-off case lands on 50.0.

    it "defaults to counting test failures, timeouts and process aborts" do
      expect(result(scoring_mutants).coverage_criteria).to eq(
        test_result: true, timeout: true, process_abort: true
      )
    end

    it "reproduces the unconfigured mutation score under the defaults" do
      expect(result(scoring_mutants, coverage_criteria: nil).mutation_score).to eq(75.0)
    end

    it "drops timeouts from the numerator when the timeout criterion is off" do
      scored = result(scoring_mutants, coverage_criteria: { timeout: false })

      expect(scored.mutation_score).to eq(50.0)
    end

    it "drops runtime errors from the numerator when the process-abort criterion is off" do
      scored = result(scoring_mutants, coverage_criteria: { process_abort: false })

      expect(scored.mutation_score).to eq(50.0)
    end

    it "drops kills from the numerator when the test-result criterion is off" do
      scored = result(scoring_mutants, coverage_criteria: { test_result: false })

      expect(scored.mutation_score).to eq(50.0)
    end

    it "scores zero when every criterion is off" do
      criteria = { test_result: false, timeout: false, process_abort: false }

      expect(result(scoring_mutants, coverage_criteria: criteria).mutation_score).to eq(0.0)
    end

    it "leaves the denominator alone when a criterion is off" do
      excluded = result(scoring_mutants, coverage_criteria: { timeout: false })

      expect(excluded.mutation_score_indicator).to eq(result(scoring_mutants).mutation_score_indicator)
    end

    it "merges a partial criteria hash over the defaults" do
      expect(result([], coverage_criteria: { timeout: false }).coverage_criteria).to eq(
        test_result: true, timeout: false, process_abort: true
      )
    end

    it "matches the configuration defaults so the two constants cannot drift" do
      expect(described_class::DEFAULT_COVERAGE_CRITERIA).to eq(
        Henitai::Configuration::DEFAULT_COVERAGE_CRITERIA
      )
    end
  end

  it "returns nil scores for an empty mutant set" do
    empty_result = result([])

    expect(
      [
        empty_result.mutation_score,
        empty_result.mutation_score_indicator
      ]
    ).to eq([nil, nil])
  end

  it "summarises scoring for reporters" do
    expect(result(scoring_mutants).scoring_summary).to eq(
      mutation_score: 75.0,
      mutation_score_indicator: 12.5,
      equivalence_uncertainty: "~10-15% of live mutants"
    )
  end

  it "serialises the expected schema version" do
    expect(result([build_mutant(status: :pending)]).to_stryker_schema[:schemaVersion]).to eq("1.0")
  end

  it "marks every file section as ruby" do
    schema = result([build_mutant(status: :pending)]).to_stryker_schema

    expect(schema[:files].values.map { |file| file[:language] }).to eq(["ruby"])
  end

  it "serialises the pre-site-offset stable id for canonical report migration" do
    mutant = build_mutant(status: :killed)
    legacy_id = Digest::SHA256.hexdigest(
      [
        mutant.subject.expression,
        mutant.operator,
        mutant.description,
        mutant.location[:file],
        Unparser.unparse(mutant.mutated_node)
      ].join("\0")
    )

    schema = result([mutant]).to_stryker_schema
    file = schema[:files].keys.first

    expect(schema[:files][file][:mutants].first[:legacyStableId]).to eq(legacy_id)
  end

  it "omits a legacy alias for a recipe mutant with a precomputed stable id" do
    mutant = Henitai::Mutant.new(
      subject: Henitai::Subject.new(namespace: "Sample", method_name: "value"),
      operator: "ArithmeticOperator",
      nodes: { original: nil, mutated: nil },
      description: "replaced + with -",
      location: { file: "lib/sample.rb", start_line: 1, end_line: 1, start_col: 0, end_col: 5 },
      precomputed_stable_id: "from-report"
    )

    schema = result([mutant]).to_stryker_schema
    serialized = schema[:files]["lib/sample.rb"][:mutants].first

    expect(serialized).not_to have_key(:legacyStableId)
  end

  it "serialises the Stryker status vocabulary for every mutant status" do
    Dir.mktmpdir do |dir|
      mutants = %i[
        killed
        survived
        timeout
        ignored
        no_coverage
        compile_error
        runtime_error
        equivalent
        pending
        unknown
      ].map { |status| build_mutant(status:, dir:) }

      schema = result(mutants).to_stryker_schema

      expect(mutant_statuses(schema)).to eq(
        %w[
          Killed
          Survived
          Timeout
          Ignored
          NoCoverage
          CompileError
          RuntimeError
          Ignored
          Pending
          Pending
        ]
      )
    end
  end

  it "serialises configured thresholds" do
    schema = result(
      [build_mutant(status: :pending)],
      thresholds: { high: 90, low: 70 }
    ).to_stryker_schema

    expect(schema[:thresholds]).to eq(high: 90, low: 70)
  end

  it "serialises coveredBy and testsCompleted when test data is present" do
    Dir.mktmpdir do |dir|
      mutant = build_mutant(status: :killed, dir:)
      mutant.covered_by = ["spec/sample_spec.rb"]
      mutant.tests_completed = 1

      schema = result([mutant]).to_stryker_schema
      file = schema[:files].keys.first

      expect(schema[:files][file][:mutants].first).to include(
        coveredBy: ["spec/sample_spec.rb"],
        testsCompleted: 1
      )
    end
  end

  describe "source content" do
    it "builds the files section from an injected source provider without disk IO" do
      mutant = status_schema_mutant(file: "lib/sample.rb")
      provider = ->(file) { { "lib/sample.rb" => "class Sample; end\n" }.fetch(file, "") }
      result = described_class.new(
        mutants: [mutant], started_at: Time.at(0), finished_at: Time.at(1),
        source_provider: provider
      )
      allow(File).to receive(:read).and_call_original

      schema = result.to_stryker_schema

      aggregate_failures do
        expect(File).not_to have_received(:read)
        expect(schema[:files]["lib/sample.rb"][:source]).to eq("class Sample; end\n")
      end
    end

    it "defaults to empty source so the domain object performs no disk reads" do
      mutant = status_schema_mutant(file: "lib/sample.rb")
      result = described_class.new(
        mutants: [mutant], started_at: Time.at(0), finished_at: Time.at(1)
      )
      allow(File).to receive(:read).and_call_original

      schema = result.to_stryker_schema

      aggregate_failures do
        expect(File).not_to have_received(:read)
        expect(schema[:files]["lib/sample.rb"][:source]).to eq("")
      end
    end
  end

  it "omits equivalence uncertainty when there are no live mutants" do
    expect(
      result([status_mutant(:ignored), status_mutant(:equivalent)]).scoring_summary
    ).to eq(
      mutation_score: nil,
      mutation_score_indicator: 0.0,
      equivalence_uncertainty: nil
    )
  end

  it "returns all-nil scoring summary for an empty mutant set" do
    expect(result([]).scoring_summary).to eq(
      mutation_score: nil,
      mutation_score_indicator: nil,
      equivalence_uncertainty: nil
    )
  end

  it "serialises directive reasons as statusReason" do
    mutant = build_mutant(status: :ignored)
    mutant.ignore_reason = "log-format noise"
    schema = result([mutant]).to_stryker_schema
    file = schema[:files].keys.first

    expect(schema[:files][file][:mutants].first[:statusReason]).to eq("log-format noise")
  end

  it "serialises a harness status reason as statusReason" do
    mutant = build_mutant(status: :compile_error)
    mutant.status_reason = "activated code differs from the reported mutation"
    schema = result([mutant]).to_stryker_schema
    file = schema[:files].keys.first

    expect(schema[:files][file][:mutants].first[:statusReason])
      .to eq("activated code differs from the reported mutation")
  end

  it "omits statusReason when no reason is attached" do
    schema = result([build_mutant(status: :ignored)]).to_stryker_schema
    file = schema[:files].keys.first

    expect(schema[:files][file][:mutants].first.key?(:statusReason)).to be(false)
  end

  it "serialises fromCache for verdicts reused from earlier runs" do
    mutant = build_mutant(status: :killed)
    mutant.from_cache = true
    schema = result([mutant]).to_stryker_schema
    file = schema[:files].keys.first

    expect(schema[:files][file][:mutants].first[:fromCache]).to be(true)
  end

  it "serialises reused survivors with status Survived and fromCache" do
    mutant = build_mutant(status: :survived)
    mutant.from_cache = true
    schema = result([mutant]).to_stryker_schema
    file = schema[:files].keys.first
    serialized = schema[:files][file][:mutants].first

    expect([serialized[:status], serialized[:fromCache]]).to eq(["Survived", true])
  end

  describe "#executed_scoring_summary" do
    it "returns nil when no verdicts were reused" do
      expect(result([build_mutant(status: :killed)]).executed_scoring_summary).to be_nil
    end

    it "scores only the executed mutants when verdicts were reused" do
      reused = build_mutant(status: :killed)
      reused.from_cache = true
      executed = [build_mutant(status: :killed), build_mutant(status: :survived)]

      expect(result([reused, *executed]).executed_scoring_summary).to eq(
        mutation_score: 50.0,
        mutation_score_indicator: 50.0
      )
    end

    it "returns nil scores when every mutant was reused" do
      reused = build_mutant(status: :killed)
      reused.from_cache = true

      expect(result([reused]).executed_scoring_summary).to eq(
        mutation_score: nil,
        mutation_score_indicator: nil
      )
    end
  end

  describe "pending mutants" do
    let(:mutants) do
      [build_mutant(status: :killed), build_mutant(status: :survived), build_mutant(status: :pending)]
    end

    it "excludes pending mutants from the mutation score denominator" do
      expect(result(mutants).mutation_score).to eq(50.0)
    end

    it "excludes pending mutants from the mutation score indicator denominator" do
      expect(result(mutants).mutation_score_indicator).to eq(50.0)
    end

    it "returns nil scores when every mutant is pending" do
      pending_only = [build_mutant(status: :pending)]

      expect(result(pending_only).scoring_summary).to include(
        mutation_score: nil,
        mutation_score_indicator: nil
      )
    end
  end

  # A mutant from before mutated_source, status_reason and from_cache? existed.
  def legacy_mutant(mutant)
    hidden = %i[mutated_source status_reason from_cache?]
    Class.new(SimpleDelegator) do
      define_method(:respond_to_missing?) do |name, include_private = false|
        !hidden.include?(name) && super(name, include_private)
      end
      define_method(:method_missing) do |name, *args, &block|
        raise NoMethodError, "undefined method #{name}" if hidden.include?(name)

        super(name, *args, &block)
      end
    end.new(mutant)
  end

  it "serialises a mutant that lacks the newer reason and cache readers", :aggregate_failures do
    mutant = build_mutant(status: :ignored)
    mutant.ignore_reason = "log-format noise"
    serialized = result([legacy_mutant(mutant)]).to_stryker_schema[:files].values.first[:mutants].first

    expect(serialized[:replacement]).to eq(mutant.mutated_source)
    expect(serialized[:statusReason]).to eq("log-format noise")
    expect(serialized.key?(:fromCache)).to be(false)
  end

  it "omits fromCache for executed mutants" do
    schema = result([build_mutant(status: :killed)]).to_stryker_schema
    file = schema[:files].keys.first

    expect(schema[:files][file][:mutants].first.key?(:fromCache)).to be(false)
  end

  it "omits nil durations from the serialised mutant payload" do
    schema = result([build_mutant(status: :pending)]).to_stryker_schema
    file = schema[:files].keys.first

    expect(schema[:files][file][:mutants].first.key?(:duration)).to be(false)
  end

  it "serialises durations in milliseconds" do
    schema = result([build_mutant(status: :pending, duration: 1.234)]).to_stryker_schema
    file = schema[:files].keys.first

    expect(schema[:files][file][:mutants].first[:duration]).to eq(1234)
  end

  it "serialises column offsets as 1-based positions" do
    schema = result([build_mutant(status: :pending)]).to_stryker_schema
    file = schema[:files].keys.first
    location = schema[:files][file][:mutants].first[:location]

    expect(location).to eq(
      start: { line: 2, column: 1 },
      end: { line: 2, column: 21 }
    )
  end

  it "includes stableId in each mutant entry in the schema" do
    schema = result([build_mutant(status: :killed)]).to_stryker_schema
    file_mutants = schema[:files].values.first[:mutants]
    expect(file_mutants.first[:stableId]).to match(/\A[0-9a-f]{64}\z/)
  end

  it "falls back to the node type when a replacement cannot be unparsed" do
    mutant = unsupported_mutant(status: :pending)
    allow(Unparser).to receive(:unparse).with(mutant.mutated_node).and_raise(Unparser::UnsupportedNodeError, "boom")
    schema = result([mutant]).to_stryker_schema
    file = schema[:files].keys.first

    expect(schema[:files][file][:mutants].first[:replacement]).to eq("dstr")
  end

  it "reports the precomputed replacement of a recipe stub" do
    stub = Henitai::Mutant.new(
      subject: Henitai::Subject.new(namespace: "Sample", method_name: "answer"),
      operator: "ArithmeticOperator",
      nodes: { original: nil, mutated: nil },
      description: "replaced + with -",
      location: { file: "lib/sample.rb", start_line: 2, end_line: 2, start_col: 0, end_col: 5 },
      precomputed_stable_id: "stub-a",
      precomputed_activation: nil,
      precomputed_replacement: "1 - 2"
    )
    stub.status = :survived
    schema = result([stub]).to_stryker_schema

    expect(schema[:files]["lib/sample.rb"][:mutants].first[:replacement]).to eq("1 - 2")
  end

  describe "partial rerun" do
    def partial_result(survivor_stats: nil)
      described_class.new(
        mutants: [],
        started_at: Time.at(0),
        finished_at: Time.at(1),
        partial_rerun: true,
        survivor_stats:
      )
    end

    it "is not a partial rerun by default" do
      expect(result([])).not_to be_partial_rerun
    end

    it "is a partial rerun when constructed with partial_rerun: true" do
      expect(partial_result).to be_partial_rerun
    end

    it "returns nil survivor_stats by default" do
      expect(result([]).survivor_stats).to be_nil
    end

    it "returns the provided survivor_stats" do
      stats = { matched: 3, unmatched_count: 1, unmatched_ids: ["abc"], drift_warning: false }
      expect(partial_result(survivor_stats: stats).survivor_stats).to eq(stats)
    end

    it "includes partialRerun: true in the Stryker schema" do
      expect(partial_result.to_stryker_schema[:partialRerun]).to be(true)
    end

    it "omits partialRerun from the schema for full runs" do
      expect(result([]).to_stryker_schema).not_to have_key(:partialRerun)
    end

    it "includes unmatchedSurvivorIds in the schema when partial" do
      stats = { matched: 2, unmatched_count: 1, unmatched_ids: ["abc123"], drift_warning: false }
      schema = partial_result(survivor_stats: stats).to_stryker_schema
      expect(schema[:unmatchedSurvivorIds]).to eq(["abc123"])
    end

    it "emits an empty unmatchedSurvivorIds when survivor_stats is nil" do
      schema = partial_result(survivor_stats: nil).to_stryker_schema
      expect(schema[:unmatchedSurvivorIds]).to eq([])
    end
  end

  describe "authoritative?" do
    it "is authoritative by default" do
      expect(result([])).to be_authoritative
    end

    it "is not authoritative when constructed with authoritative: false" do
      scoped_result = described_class.new(
        mutants: [],
        started_at: Time.at(0),
        finished_at: Time.at(1),
        authoritative: false
      )

      expect(scoped_result).not_to be_authoritative
    end
  end

  describe "since" do
    it "is nil by default" do
      expect(result([]).since).to be_nil
    end

    it "exposes the --since ref the run was scoped with" do
      scoped_result = described_class.new(
        mutants: [], started_at: Time.at(0), finished_at: Time.at(1),
        since: "origin/main"
      )

      expect(scoped_result.since).to eq("origin/main")
    end
  end

  describe "sampling" do
    it "omits the sampling field when no sampling was applied" do
      schema = result([build_mutant(status: :pending)]).to_stryker_schema

      expect(schema).not_to have_key(:sampling)
    end

    it "records the strategy, ratio and seed when sampling was applied" do
      sampling = { strategy: "stratified", ratio: 0.05, seed: 7 }
      schema = described_class.new(
        mutants: [build_mutant(status: :pending)],
        started_at: Time.at(0),
        finished_at: Time.at(1),
        sampling:
      ).to_stryker_schema

      expect(schema[:sampling]).to eq(sampling)
    end

    it "exposes the applied sampling through its reader" do
      sampling = { strategy: "stratified", ratio: 0.05, seed: 7 }
      result = described_class.new(
        mutants: [], started_at: Time.at(0), finished_at: Time.at(1), sampling:
      )

      expect(result.sampling).to eq(sampling)
    end
  end

  describe "session identity" do
    it "has a session_id that is a UUID" do
      expect(result([]).session_id).to match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/)
    end

    it "accepts a caller-supplied session_id" do
      r = described_class.new(
        mutants: [], started_at: Time.at(0), finished_at: Time.at(1),
        session_id: "fixed-id"
      )
      expect(r.session_id).to eq("fixed-id")
    end

    it "includes sessionId in the schema" do
      schema = result([]).to_stryker_schema
      expect(schema[:sessionId]).to match(/\A[0-9a-f]{8}-/)
    end

    it "includes gitSha in the schema when set" do
      r = described_class.new(
        mutants: [], started_at: Time.at(0), finished_at: Time.at(1),
        git_sha: "abc123def"
      )
      expect(r.to_stryker_schema[:gitSha]).to eq("abc123def")
    end

    it "omits gitSha from the schema when nil" do
      expect(result([]).to_stryker_schema).not_to have_key(:gitSha)
    end
  end
end
