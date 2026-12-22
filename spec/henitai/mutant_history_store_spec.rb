# frozen_string_literal: true

require "digest"
require "json"
require "spec_helper"
require "sqlite3"
require "tmpdir"
require "parser/current"

RSpec.describe Henitai::MutantHistoryStore do
  def build_subject(source_location: nil)
    Henitai::Subject.new(namespace: "Sample", method_name: "value", source_location:)
  end

  def build_location
    {
      file: "lib/sample.rb",
      start_line: 2,
      end_line: 2,
      start_col: 0,
      end_col: 5
    }
  end

  # rubocop:disable Metrics/MethodLength
  def build_mutant(status:, mutated_source: "1 + 0", source_location: nil)
    Struct.new(
      :subject,
      :operator,
      :description,
      :location,
      :status,
      :mutated_node
    ) do
      def killed?
        status == :killed
      end

      def survived?
        status == :survived
      end

      def equivalent?
        status == :equivalent
      end
    end.new(
      build_subject(source_location:),
      "ArithmeticOperator",
      "replaced + with -",
      build_location,
      status,
      Parser::CurrentRuby.parse(mutated_source)
    )
  end
  # rubocop:enable Metrics/MethodLength

  def build_result(mutants, summary)
    Struct.new(:mutants, :scoring_summary) do
      def partial_rerun? = false
      def authoritative? = true
    end.new(mutants, summary)
  end

  def record_run(store, mutant:, summary:, version:, recorded_at:)
    store.record(
      build_result([mutant], summary),
      version:,
      recorded_at:
    )
  end

  def record_history_chain(store, mutant)
    record_first_history_run(store, mutant)
    mutant.status = :killed
    record_second_history_run(store, mutant)
  end

  def expect_mutant_history(mutant_report)
    expect(mutant_history_values(mutant_report)).to eq(expected_mutant_history_values)
  end

  def record_first_history_run(store, mutant)
    record_run(
      store,
      mutant:,
      summary: {
        mutation_score: 80.0,
        mutation_score_indicator: 40.0,
        equivalence_uncertainty: "~10-15% of live mutants"
      },
      version: "1.0.0",
      recorded_at: Time.utc(2026, 1, 1, 12, 0, 0)
    )
  end

  def record_second_history_run(store, mutant)
    record_run(
      store,
      mutant:,
      summary: {
        mutation_score: 90.0,
        mutation_score_indicator: 45.0,
        equivalence_uncertainty: nil
      },
      version: "1.1.0",
      recorded_at: Time.utc(2026, 1, 2, 12, 0, 0)
    )
  end

  def mutant_history_values(mutant_report)
    [
      mutant_report[:currentStatus],
      mutant_report[:daysAlive],
      mutant_report[:firstSeenVersion],
      mutant_report[:firstSeenAt],
      mutant_report[:lastSeenVersion],
      mutant_report[:lastSeenAt],
      mutant_report[:statusHistory].map { |entry| entry[:status] }
    ]
  end

  def expected_mutant_history_values
    [
      "killed",
      1,
      "1.0.0",
      "2026-01-01T12:00:00Z",
      "1.1.0",
      "2026-01-02T12:00:00Z",
      %w[survived killed]
    ]
  end

  # An operator rename or a description change retires a mutant identity: the
  # stable id can never match again, so the row would otherwise sit in the
  # trend export forever with a frozen lastSeenVersion and a daysAlive
  # counter that stopped meaning anything. Retirement is scoped per subject —
  # a run that never mutated a subject says nothing about that subject's
  # mutants, so narrow `--since` runs must not retire the whole database.
  describe "retired mutant identities" do
    def scan_summary
      { mutation_score: 100.0, mutation_score_indicator: 100.0, equivalence_uncertainty: nil }
    end

    def record_scan(store, mutants, version:, recorded_at:, **scan)
      store.record(
        build_result(mutants, scan_summary),
        version:, recorded_at:, operators: scan.fetch(:operators, :light),
        full_scan: scan.fetch(:full_scan, true)
      )
    end

    def subject_mutant(subject_name, description, status: :survived)
      mutant = build_mutant(status:)
      mutant.subject = Henitai::Subject.new(namespace: subject_name, method_name: "value")
      mutant.description = description
      mutant
    end

    def exported_ids(store)
      store.trend_report[:mutants].map { |entry| entry[:mutantId] }
    end

    it "drops a mutant whose subject was scanned again without it" do
      Dir.mktmpdir do |dir|
        store = described_class.new(path: File.join(dir, "history.sqlite3"))
        retired = subject_mutant("Sample", "replaced symbol key with string key")
        current = subject_mutant("Sample", "removed hash pair foo")
        record_scan(store, [retired], version: "0.4.0", recorded_at: Time.utc(2026, 1, 1))
        record_scan(store, [current], version: "0.5.0", recorded_at: Time.utc(2026, 1, 2))

        expect(exported_ids(store)).to eq([Henitai::MutantIdentity.stable_id(current)])
      end
    end

    it "keeps mutants of a subject that the later scan never touched" do
      Dir.mktmpdir do |dir|
        store = described_class.new(path: File.join(dir, "history.sqlite3"))
        untouched = subject_mutant("Other", "replaced + with -")
        rescanned = subject_mutant("Sample", "removed hash pair foo")
        record_scan(store, [untouched, rescanned], version: "0.4.0", recorded_at: Time.utc(2026, 1, 1))
        record_scan(store, [rescanned], version: "0.5.0", recorded_at: Time.utc(2026, 1, 2))

        expect(exported_ids(store)).to include(Henitai::MutantIdentity.stable_id(untouched))
      end
    end

    it "keeps the retired row in the database as an audit trail" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "history.sqlite3")
        store = described_class.new(path:)
        retired = subject_mutant("Sample", "replaced symbol key with string key")
        record_scan(store, [retired], version: "0.4.0", recorded_at: Time.utc(2026, 1, 1))
        record_scan(store, [subject_mutant("Sample", "removed hash pair foo")],
                    version: "0.5.0", recorded_at: Time.utc(2026, 1, 2))

        db = SQLite3::Database.new(path)
        stored = begin
          db.get_first_value("SELECT COUNT(*) FROM mutants WHERE mutant_id = ?",
                             Henitai::MutantIdentity.stable_id(retired))
        ensure
          db.close
        end

        expect(stored).to eq(1)
      end
    end

    # Sampling shrinks the generated set at generation time, so a sampled run
    # re-records a fraction of a subject's mutants. Advancing the baseline
    # there would retire everything it happened not to sample.
    it "does not retire mutants a sampled run left out" do
      Dir.mktmpdir do |dir|
        store = described_class.new(path: File.join(dir, "history.sqlite3"))
        sampled_out = subject_mutant("Sample", "replaced + with -")
        sampled_in = subject_mutant("Sample", "replaced * with /")
        record_scan(store, [sampled_out, sampled_in], version: "0.4.0", recorded_at: Time.utc(2026, 1, 1))
        record_scan(store, [sampled_in], version: "0.5.0", recorded_at: Time.utc(2026, 1, 2), full_scan: false)

        expect(exported_ids(store)).to include(Henitai::MutantIdentity.stable_id(sampled_out))
      end
    end

    # A `light` run cannot speak for mutants only a `full` run generates.
    it "does not retire mutants recorded under a wider operator set" do
      Dir.mktmpdir do |dir|
        store = described_class.new(path: File.join(dir, "history.sqlite3"))
        full_only = subject_mutant("Sample", "removed hash pair foo")
        light_one = subject_mutant("Sample", "replaced + with -")
        record_scan(store, [full_only, light_one], version: "0.4.0",
                                                   recorded_at: Time.utc(2026, 1, 1), operators: :full)
        record_scan(store, [light_one], version: "0.5.0",
                                        recorded_at: Time.utc(2026, 1, 2), operators: :light)

        expect(exported_ids(store)).to include(Henitai::MutantIdentity.stable_id(full_only))
      end
    end

    # A checkpoint (ADR-19) records the operator set like the end-of-run
    # write, or a resumed run's later scan could never retire its rows.
    it "retires a checkpointed mutant once its subject is rescanned under the same set" do
      Dir.mktmpdir do |dir|
        store = described_class.new(path: File.join(dir, "history.sqlite3"))
        gone = subject_mutant("Sample", "replaced + with -")
        store.checkpoint([gone], version: "0.4.0", run_id: "run-1",
                                 recorded_at: Time.utc(2026, 1, 1), operators: :light)
        record_scan(store, [subject_mutant("Sample", "replaced - with +")],
                    version: "0.5.0", recorded_at: Time.utc(2026, 1, 2))

        expect(exported_ids(store)).not_to include(Henitai::MutantIdentity.stable_id(gone))
      end
    end

    it "rebuilds a subject_scans table predating the operators column" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "history.sqlite3")
        legacy = SQLite3::Database.new(path)
        legacy.execute(
          "CREATE TABLE subject_scans (subject_expression TEXT PRIMARY KEY, last_scanned_at TEXT NOT NULL)"
        )
        legacy.close
        store = described_class.new(path:)

        expect do
          record_scan(store, [subject_mutant("Sample", "replaced + with -")],
                      version: "0.5.0", recorded_at: Time.utc(2026, 1, 1))
        end.not_to raise_error
      end
    end

    it "does not retire mutants a partial rerun left untouched" do
      Dir.mktmpdir do |dir|
        store = described_class.new(path: File.join(dir, "history.sqlite3"))
        killed = subject_mutant("Sample", "replaced + with -", status: :killed)
        survivor = subject_mutant("Sample", "replaced * with /", status: :survived)
        record_scan(store, [killed, survivor], version: "0.4.0", recorded_at: Time.utc(2026, 1, 1))
        partial = Struct.new(:mutants, :scoring_summary) do
          def partial_rerun? = true
        end.new([survivor], scan_summary)
        store.record(partial, version: "0.4.1", recorded_at: Time.utc(2026, 1, 2))

        expect(exported_ids(store)).to include(Henitai::MutantIdentity.stable_id(killed))
      end
    end
  end

  it "returns an empty report before any runs are recorded" do
    Dir.mktmpdir do |dir|
      report = described_class.new(path: File.join(dir, "mutation-history.sqlite3")).trend_report

      expect(
        [
          report[:generatedAt].match?(/\A\d{4}-\d{2}-\d{2}T/),
          report[:runs],
          report[:mutants]
        ]
      ).to eq([true, [], []])
    end
  end

  it "records run summaries" do
    Dir.mktmpdir do |dir|
      store = described_class.new(path: File.join(dir, "mutation-history.sqlite3"))
      store.record(
        build_result(
          [build_mutant(status: :survived)],
          {
            mutation_score: 80.0,
            mutation_score_indicator: 40.0,
            equivalence_uncertainty: "~10-15% of live mutants"
          }
        ),
        version: "1.0.0",
        recorded_at: Time.utc(2026, 1, 1, 12, 0, 0)
      )

      expect(store.trend_report[:runs].first).to eq(
        version: "1.0.0",
        recordedAt: "2026-01-01T12:00:00Z",
        mutationScore: 80.0,
        mutationScoreIndicator: 40.0,
        equivalenceUncertainty: "~10-15% of live mutants",
        totalMutants: 1,
        killedMutants: 0,
        survivedMutants: 1,
        timeoutMutants: 0,
        equivalentMutants: 0
      )
    end
  end

  it "generates a 64-character hexadecimal mutant ID" do
    Dir.mktmpdir do |dir|
      store = described_class.new(path: File.join(dir, "mutation-history.sqlite3"))
      store.record(
        build_result(
          [build_mutant(status: :survived)],
          { mutation_score: 80.0, mutation_score_indicator: 40.0, equivalence_uncertainty: nil }
        ),
        version: "1.0.0",
        recorded_at: Time.utc(2026, 1, 1)
      )

      expect(store.trend_report[:mutants].first[:mutantId]).to match(/\A[0-9a-f]{64}\z/)
    end
  end

  it "uses a stable SHA-256 mutant ID" do
    Dir.mktmpdir do |dir|
      store = described_class.new(path: File.join(dir, "mutation-history.sqlite3"))
      mutant = build_mutant(status: :survived, mutated_source: "1 - 0")

      store.record(
        build_result(
          [mutant],
          { mutation_score: 80.0, mutation_score_indicator: 40.0, equivalence_uncertainty: nil }
        ),
        version: "1.0.0",
        recorded_at: Time.utc(2026, 1, 1)
      )

      expect(store.trend_report[:mutants].first[:mutantId]).to eq(Henitai::MutantIdentity.stable_id(mutant))
    end
  end

  it "returns status history entries with symbol keys" do
    Dir.mktmpdir do |dir|
      store = described_class.new(path: File.join(dir, "mutation-history.sqlite3"))
      store.record(
        build_result(
          [build_mutant(status: :survived)],
          { mutation_score: 80.0, mutation_score_indicator: 40.0, equivalence_uncertainty: nil }
        ),
        version: "1.0.0",
        recorded_at: Time.utc(2026, 1, 1)
      )

      entry = store.trend_report[:mutants].first[:statusHistory].first
      aggregate_failures do
        expect(entry).to have_key(:status)
        expect(entry).not_to have_key("status")
      end
    end
  end

  it "appends mutant history across repeated runs" do
    Dir.mktmpdir do |dir|
      store = described_class.new(path: File.join(dir, "mutation-history.sqlite3"))
      mutant = build_mutant(status: :survived)

      record_history_chain(store, mutant)
      expect_mutant_history(store.trend_report[:mutants].first)
    end
  end

  describe "partial rerun result" do
    def partial_result(mutants)
      result = build_result(
        mutants,
        { mutation_score: 80.0, mutation_score_indicator: 40.0, equivalence_uncertainty: nil }
      )
      allow(result).to receive(:partial_rerun?).and_return(true)
      result
    end

    it "does not insert a runs row for a partial rerun" do
      Dir.mktmpdir do |dir|
        store = described_class.new(path: File.join(dir, "mutation-history.sqlite3"))
        store.record(partial_result([build_mutant(status: :survived)]), version: "0.1.0")

        db = SQLite3::Database.new(File.join(dir, "mutation-history.sqlite3"))
        db.results_as_hash = true
        count = db.get_first_value("SELECT COUNT(*) FROM runs")
        db.close

        expect(count).to eq(0)
      end
    end

    it "does not insert a runs row for an authoritative partial rerun" do
      Dir.mktmpdir do |dir|
        store = described_class.new(path: File.join(dir, "mutation-history.sqlite3"))
        result = build_result(
          [build_mutant(status: :killed)],
          { mutation_score: 100.0, mutation_score_indicator: 100.0, equivalence_uncertainty: nil }
        )
        allow(result).to receive_messages(authoritative?: true, partial_rerun?: true)
        store.record(result, version: "0.1.0")

        db = SQLite3::Database.new(File.join(dir, "mutation-history.sqlite3"))
        count = db.get_first_value("SELECT COUNT(*) FROM runs")
        db.close

        expect(count).to eq(0)
      end
    end

    it "still upserts mutant rows for a partial rerun" do
      Dir.mktmpdir do |dir|
        store = described_class.new(path: File.join(dir, "mutation-history.sqlite3"))
        mutants = [build_mutant(status: :survived)]
        store.record(partial_result(mutants), version: "0.1.0")

        db = SQLite3::Database.new(File.join(dir, "mutation-history.sqlite3"))
        db.results_as_hash = true
        count = db.get_first_value("SELECT COUNT(*) FROM mutants")
        db.close

        expect(count).to eq(1)
      end
    end
  end

  describe "recipe stubs with precomputed stable ids" do
    def build_stub(stable_id)
      Henitai::Mutant.new(
        subject: build_subject,
        operator: "ArithmeticOperator",
        nodes: { original: nil, mutated: nil },
        description: "replaced + with -",
        location: build_location,
        precomputed_stable_id: stable_id,
        precomputed_activation: nil
      ).tap { |mutant| mutant.status = :survived }
    end

    it "keeps distinct stubs with different precomputed ids in separate rows" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "mutation-history.sqlite3")
        store = described_class.new(path:)
        store.record(build_result([build_stub("stub-a"), build_stub("stub-b")], {}), version: "0.1.0")

        db = SQLite3::Database.new(path)
        count = db.get_first_value("SELECT COUNT(*) FROM mutants")
        ids = db.execute("SELECT mutant_id FROM mutants ORDER BY mutant_id").flatten
        db.close

        expect([count, ids]).to eq([2, %w[stub-a stub-b]])
      end
    end
  end

  describe "scoped (non-authoritative) result" do
    def scoped_result(mutants)
      result = build_result(
        mutants,
        { mutation_score: 80.0, mutation_score_indicator: 40.0, equivalence_uncertainty: nil }
      )
      allow(result).to receive(:authoritative?).and_return(false)
      result
    end

    it "does not insert a runs row for a non-authoritative run" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "mutation-history.sqlite3")
        described_class.new(path:).record(scoped_result([build_mutant(status: :killed)]), version: "0.1.0")

        db = SQLite3::Database.new(path)
        count = db.get_first_value("SELECT COUNT(*) FROM runs")
        db.close

        expect(count).to eq(0)
      end
    end

    it "still upserts mutant rows for a non-authoritative run" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "mutation-history.sqlite3")
        described_class.new(path:).record(scoped_result([build_mutant(status: :killed)]), version: "0.1.0")

        db = SQLite3::Database.new(path)
        count = db.get_first_value("SELECT COUNT(*) FROM mutants")
        db.close

        expect(count).to eq(1)
      end
    end
  end

  describe "run ids and checkpoints" do
    def store_in(dir) = described_class.new(path: File.join(dir, "mutation-history.sqlite3"))

    def history_of(store) = store.trend_report[:mutants].first[:statusHistory]

    let(:summary) { { mutation_score: 100.0, mutation_score_indicator: 100.0, equivalence_uncertainty: nil } }

    it "keeps one history entry per run when a run writes a mutant twice", :aggregate_failures do
      Dir.mktmpdir do |dir|
        store = store_in(dir)
        store.checkpoint([build_mutant(status: :survived)], version: "0.1.0", run_id: "run-1")
        store.record(build_result([build_mutant(status: :killed)], summary), version: "0.1.0", run_id: "run-1")

        expect(history_of(store).map { |entry| entry[:status] }).to eq(["killed"])
        expect(history_of(store).first[:runId]).to eq("run-1")
      end
    end

    it "appends an entry for every new run" do
      Dir.mktmpdir do |dir|
        store = store_in(dir)
        store.record(build_result([build_mutant(status: :killed)], summary), version: "0.1.0", run_id: "run-1")
        store.record(build_result([build_mutant(status: :killed)], summary), version: "0.1.0", run_id: "run-2")

        expect(history_of(store).map { |entry| entry[:runId] }).to eq(%w[run-1 run-2])
      end
    end

    it "checkpoints mutants without recording a run, and answers how many it wrote", :aggregate_failures do
      Dir.mktmpdir do |dir|
        store = store_in(dir)

        written = store.checkpoint([build_mutant(status: :killed)], version: "0.1.0", run_id: "run-1")

        expect(written).to eq(1)
        expect(store.trend_report[:runs]).to eq([])
        expect(store.trend_report[:mutants].size).to eq(1)
      end
    end

    context "when another connection is reading the database" do
      def start_reading(path)
        SQLite3::Database.new(path).tap do |reader|
          reader.execute("BEGIN")
          reader.get_first_value("SELECT COUNT(*) FROM mutants")
        end
      end

      it "waits for the reader to finish and then writes the checkpoint", :aggregate_failures do
        Dir.mktmpdir do |dir|
          store = store_in(dir)
          store.checkpoint([], version: "0.1.0", run_id: "run-0")
          reader = start_reading(store.path)
          release = Thread.new { sleep(0.2) && reader.execute("COMMIT") }

          expect(store.checkpoint([build_mutant(status: :killed)], version: "0.1.0", run_id: "run-1")).to eq(1)
          release.join
          expect(store.trend_report[:mutants].size).to eq(1)
        ensure
          release&.join
          reader&.close
        end
      end

      it "gives up on a reader that never finishes" do
        stub_const("Henitai::MutantHistoryStore::Database::BUSY_TIMEOUT_MS", 50)
        Dir.mktmpdir do |dir|
          store = store_in(dir)
          store.checkpoint([], version: "0.1.0", run_id: "run-0")
          reader = start_reading(store.path)

          expect { store.checkpoint([build_mutant(status: :killed)], version: "0.1.0", run_id: "run-1") }
            .to raise_error(SQLite3::BusyException)
        ensure
          reader&.close
        end
      end
    end

    it "leaves the database unchanged when a write is interrupted midway", :aggregate_failures do
      Dir.mktmpdir do |dir|
        store = store_in(dir)
        store.checkpoint([], version: "0.1.0", run_id: "run-0")
        broken = build_mutant(status: :killed).tap do |mutant|
          mutant.define_singleton_method(:stable_id) { raise Interrupt }
        end

        before = store.trend_report.values_at(:runs, :mutants)

        expect do
          store.record(build_result([build_mutant(status: :killed), broken], summary), version: "0.1.0")
        end.to raise_error(Interrupt)
        expect(store.trend_report.values_at(:runs, :mutants)).to eq(before)
      end
    end

    it "defers signals until the write has finished" do
      Dir.mktmpdir do |dir|
        allow(Henitai::SignalDeferral).to receive(:call).and_call_original

        store_in(dir).checkpoint([build_mutant(status: :killed)], version: "0.1.0", run_id: "run-1")

        expect(Henitai::SignalDeferral).to have_received(:call)
      end
    end
  end

  describe "verdict cache" do
    def build_cacheable_mutant(dir, status:, covered_by: :default)
      source = File.join(dir, "sample.rb")
      File.write(source, "class Sample\n  def value = 1\nend\n")
      test = File.join(dir, "sample_spec.rb")
      File.write(test, "it works\n")

      mutant = build_mutant(status:, source_location: { file: source, range: 2..2 })
      covering = covered_by == :default ? [test] : covered_by
      mutant.define_singleton_method(:covered_by) { covering }
      mutant
    end

    def store_at(dir, per_test_coverage: nil, context_sha: "ctx-sha", provenance: nil)
      described_class.new(
        path: File.join(dir, "mutation-history.sqlite3"),
        per_test_coverage:,
        reuse_context: Struct.new(:fingerprint).new(context_sha),
        provenance:
      )
    end

    def provenance(*answers)
      provenance = instance_double(Henitai::ExecutionProvenance)
      allow(provenance).to receive(:intact?).and_return(*answers)
      provenance
    end

    def summary
      { mutation_score: 100.0, mutation_score_indicator: 100.0, equivalence_uncertainty: nil }
    end

    def coverage_double(covering_tests)
      coverage = instance_double(Henitai::PerTestCoverage)
      allow(coverage).to receive(:tests_covering).and_return(covering_tests)
      coverage
    end

    it "returns the stored hashes for a killed mutant" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)
        mutant = build_cacheable_mutant(dir, status: :killed)
        store.record(build_result([mutant], summary), version: "0.1.0")

        verdict = store.killed_verdict_for(Henitai::MutantIdentity.stable_id(mutant))

        expect(
          status: verdict[:status],
          subject_hash: verdict[:subject_source_hash],
          fingerprint_current: Henitai::VerdictFingerprint.tests_fingerprint_current?(
            verdict[:covered_tests_fingerprint], context_sha: "ctx-sha"
          )
        ).to eq(
          status: :killed,
          subject_hash: Henitai::VerdictFingerprint.subject_source_hash(mutant),
          fingerprint_current: true
        )
      end
    end

    describe "execution provenance" do
      def stable_id(mutant) = Henitai::MutantIdentity.stable_id(mutant)

      it "checks the subject file and the covering tests of a killed mutant" do
        Dir.mktmpdir do |dir|
          checked = provenance(true)
          mutant = build_cacheable_mutant(dir, status: :killed)

          store_at(dir, provenance: checked).record(build_result([mutant], summary), version: "0.1.0")

          expect(checked).to have_received(:intact?)
            .with([File.join(dir, "sample.rb"), File.join(dir, "sample_spec.rb")]).twice
        end
      end

      it "records no fingerprint for a killed mutant whose inputs drifted" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, provenance: provenance(false))
          mutant = build_cacheable_mutant(dir, status: :killed)

          store.record(build_result([mutant], summary), version: "0.1.0")

          expect(store.verdict_for(stable_id(mutant))).to be_nil
        end
      end

      it "records no fingerprint when the inputs drift while they are being hashed" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, provenance: provenance(true, false))
          mutant = build_cacheable_mutant(dir, status: :killed)

          store.record(build_result([mutant], summary), version: "0.1.0")

          expect(store.verdict_for(stable_id(mutant))).to be_nil
        end
      end

      it "records no fingerprint for a survived mutant whose inputs drifted, nor carries an old one" do
        Dir.mktmpdir do |dir|
          covering = [File.join(dir, "sample_spec.rb")]
          mutant = build_cacheable_mutant(dir, status: :survived)
          intact = store_at(dir, per_test_coverage: coverage_double(covering))
          intact.record(build_result([mutant], summary), version: "0.1.0")
          drifted = store_at(dir, per_test_coverage: coverage_double(covering), provenance: provenance(false))

          drifted.record(build_result([mutant], summary), version: "0.1.1")

          expect(drifted.verdict_for(stable_id(mutant))).to be_nil
        end
      end

      it "records no fingerprint for a kill whose flaky retries a shutdown cut short" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, provenance: provenance(true))
          mutant = build_cacheable_mutant(dir, status: :killed)
          mutant.define_singleton_method(:retry_cut_short?) { true }

          store.record(build_result([mutant], summary), version: "0.1.0")

          expect(store.verdict_for(stable_id(mutant))).to be_nil
        end
      end

      it "records the fingerprints while the inputs are intact" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, provenance: provenance(true))
          mutant = build_cacheable_mutant(dir, status: :killed)

          store.record(build_result([mutant], summary), version: "0.1.0")

          expect(store.verdict_for(stable_id(mutant))).not_to be_nil
        end
      end
    end

    it "records no killed fingerprint without a reuse context" do
      Dir.mktmpdir do |dir|
        store = store_at(dir, context_sha: nil)
        mutant = build_cacheable_mutant(dir, status: :killed)

        store.record(build_result([mutant], summary), version: "0.1.0")

        expect(store.killed_verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
      end
    end

    it "records no survived fingerprint without a reuse context" do
      Dir.mktmpdir do |dir|
        mutant = build_cacheable_mutant(dir, status: :survived)
        covering_test = File.join(dir, "sample_spec.rb")
        store = store_at(dir, per_test_coverage: coverage_double([covering_test]), context_sha: nil)

        store.record(build_result([mutant], summary), version: "0.1.0")

        expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
      end
    end

    it "preserves stored fingerprints when re-recording a cache-hit mutant" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)
        mutant = build_cacheable_mutant(dir, status: :killed)
        store.record(build_result([mutant], summary), version: "0.1.0")

        cached = build_cacheable_mutant(dir, status: :killed, covered_by: nil)
        cached.define_singleton_method(:from_cache?) { true }
        store.record(build_result([cached], summary), version: "0.1.1")

        expect(store.killed_verdict_for(Henitai::MutantIdentity.stable_id(mutant))).not_to be_nil
      end
    end

    it "does not cache a cache-hit mutant without stored fingerprints" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)
        mutant = build_cacheable_mutant(dir, status: :killed, covered_by: nil)
        mutant.define_singleton_method(:from_cache?) { true }

        store.record(build_result([mutant], summary), version: "0.1.0")

        expect(store.killed_verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
      end
    end

    it "returns nil for survived mutants" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)
        mutant = build_cacheable_mutant(dir, status: :survived)
        store.record(build_result([mutant], summary), version: "0.1.0")

        expect(store.killed_verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
      end
    end

    describe "survived verdicts" do
      it "persists the full-map intersection set for survived mutants, not covered_by" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived, covered_by: ["not/the/intersection_spec.rb"])
          covering_test = File.join(dir, "sample_spec.rb")
          store = store_at(dir, per_test_coverage: coverage_double([covering_test]))

          store.record(build_result([mutant], summary), version: "0.1.0")
          verdict = store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))

          expect(
            status: verdict[:status],
            subject_hash: verdict[:subject_source_hash],
            recorded_paths: JSON.parse(verdict[:covered_tests_fingerprint]).fetch("paths"),
            context: JSON.parse(verdict[:covered_tests_fingerprint])["context"]
          ).to eq(
            status: :survived,
            subject_hash: Henitai::VerdictFingerprint.subject_source_hash(mutant),
            recorded_paths: [covering_test],
            context: "ctx-sha"
          )
        end
      end

      it "records no survived fingerprint when the live intersection set is empty" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived)
          store = store_at(dir, per_test_coverage: coverage_double([]))

          store.record(build_result([mutant], summary), version: "0.1.0")

          expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
        end
      end

      it "records no survived fingerprint without a per-test coverage collaborator" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived)
          store = store_at(dir)

          store.record(build_result([mutant], summary), version: "0.1.0")

          expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
        end
      end

      it "keeps stored fingerprints when a survived fingerprint cannot be recomputed" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived)
          covering_test = File.join(dir, "sample_spec.rb")
          store = store_at(dir, per_test_coverage: coverage_double([covering_test]))
          store.record(build_result([mutant], summary), version: "0.1.0")
          stored = store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))

          restored = build_cacheable_mutant(dir, status: :survived,
                                                 covered_by: ["restored_by_survivors_from_spec.rb"])
          degraded = store_at(dir, per_test_coverage: coverage_double([]))
          degraded.record(build_result([restored], summary), version: "0.1.1")

          expect(degraded.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to eq(stored)
        end
      end

      it "never carries a killed row's fingerprints into a survived verdict" do
        Dir.mktmpdir do |dir|
          killed = build_cacheable_mutant(dir, status: :killed)
          store_at(dir).record(build_result([killed], summary), version: "0.1.0")

          survived = build_cacheable_mutant(dir, status: :survived)
          degraded = store_at(dir, per_test_coverage: coverage_double([]))
          degraded.record(build_result([survived], summary), version: "0.1.1")

          expect(degraded.verdict_for(Henitai::MutantIdentity.stable_id(killed))).to be_nil
        end
      end

      it "drops stored survived fingerprints once the subject source changed" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived)
          store = store_at(dir, per_test_coverage: coverage_double([File.join(dir, "sample_spec.rb")]))
          store.record(build_result([mutant], summary), version: "0.1.0")

          File.write(File.join(dir, "sample.rb"), "class Sample\n  def value = 2\nend\n")
          degraded = store_at(dir, per_test_coverage: coverage_double([]))
          degraded.record(build_result([mutant], summary), version: "0.1.1")

          expect(degraded.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
        end
      end

      it "carries stored fingerprints forward for cache-hit survivors" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived)
          covering_test = File.join(dir, "sample_spec.rb")
          store = store_at(dir, per_test_coverage: coverage_double([covering_test]))
          store.record(build_result([mutant], summary), version: "0.1.0")
          stored = store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))

          cached = build_cacheable_mutant(dir, status: :survived, covered_by: nil)
          cached.define_singleton_method(:from_cache?) { true }
          bare = store_at(dir)
          bare.record(build_result([cached], summary), version: "0.1.1")

          expect(bare.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to eq(stored)
        end
      end
    end

    describe "#verdict_for" do
      it "resolves the latest verdict when a killed mutant later survives" do
        Dir.mktmpdir do |dir|
          covering_test = File.join(dir, "sample_spec.rb")
          store = store_at(dir, per_test_coverage: coverage_double([covering_test]))
          killed = build_cacheable_mutant(dir, status: :killed)
          store.record(build_result([killed], summary), version: "0.1.0")

          survived = build_cacheable_mutant(dir, status: :survived)
          store.record(build_result([survived], summary), version: "0.1.1")

          expect(
            store.verdict_for(Henitai::MutantIdentity.stable_id(killed))[:status]
          ).to eq(:survived)
        end
      end

      it "resolves the latest verdict when a survived mutant later gets killed" do
        Dir.mktmpdir do |dir|
          covering_test = File.join(dir, "sample_spec.rb")
          store = store_at(dir, per_test_coverage: coverage_double([covering_test]))
          survived = build_cacheable_mutant(dir, status: :survived)
          store.record(build_result([survived], summary), version: "0.1.0")

          killed = build_cacheable_mutant(dir, status: :killed)
          store.record(build_result([killed], summary), version: "0.1.1")

          expect(
            store.verdict_for(Henitai::MutantIdentity.stable_id(survived))[:status]
          ).to eq(:killed)
        end
      end

      it "returns nil for statuses that are never reusable" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, per_test_coverage: coverage_double([File.join(dir, "sample_spec.rb")]))
          mutant = build_cacheable_mutant(dir, status: :timeout)
          store.record(build_result([mutant], summary), version: "0.1.0")

          expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
        end
      end

      it "returns nil for unknown ids and missing databases" do
        Dir.mktmpdir do |dir|
          missing = store_at(dir).verdict_for("anything")
          store = store_at(dir)
          store.record(build_result([build_cacheable_mutant(dir, status: :killed)], summary), version: "0.1.0")

          expect([missing, store.verdict_for("nope")]).to eq([nil, nil])
        end
      end
    end

    it "returns nil for unknown ids" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)
        store.record(build_result([build_cacheable_mutant(dir, status: :killed)], summary), version: "0.1.0")

        expect(store.killed_verdict_for("nope")).to be_nil
      end
    end

    it "returns nil when the database does not exist yet" do
      Dir.mktmpdir do |dir|
        expect(store_at(dir).killed_verdict_for("anything")).to be_nil
      end
    end

    it "does not create a database during a lookup" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)

        store.killed_verdict_for("anything")

        expect(File).not_to exist(store.path)
      end
    end

    describe "legacy database migration" do
      def legacy_mutants_table
        <<~SQL
          CREATE TABLE mutants (
            mutant_id TEXT PRIMARY KEY,
            first_seen_version TEXT NOT NULL,
            first_seen_at TEXT NOT NULL,
            last_seen_version TEXT NOT NULL,
            last_seen_at TEXT NOT NULL,
            current_status TEXT NOT NULL,
            status_history TEXT NOT NULL,
            days_alive INTEGER NOT NULL
          );
        SQL
      end

      def create_legacy_database(dir)
        path = File.join(dir, "mutation-history.sqlite3")
        db = SQLite3::Database.new(path)
        db.execute_batch(legacy_mutants_table)
        db.execute(
          "INSERT INTO mutants VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
          ["legacy-id", "0.0.9", "2026-01-01T00:00:00Z", "0.0.9", "2026-01-01T00:00:00Z",
           "killed", "[]", 0]
        )
        db.close
        path
      end

      it "migrates in place and keeps legacy rows intact but non-reusable" do
        Dir.mktmpdir do |dir|
          path = create_legacy_database(dir)
          store = described_class.new(path:)

          verdict = store.killed_verdict_for("legacy-id")

          db = SQLite3::Database.new(path)
          db.results_as_hash = true
          row = db.get_first_row("SELECT * FROM mutants WHERE mutant_id = 'legacy-id'")
          db.close

          expect(
            verdict: verdict,
            status: row["current_status"],
            columns_added: row.key?("subject_source_hash") && row.key?("covered_tests_fingerprint")
          ).to eq(verdict: nil, status: "killed", columns_added: true)
        end
      end

      it "accepts new records after migrating a legacy database" do
        Dir.mktmpdir do |dir|
          path = create_legacy_database(dir)
          store = described_class.new(path:, reuse_context: Struct.new(:fingerprint).new("ctx-sha"))
          mutant = build_cacheable_mutant(dir, status: :killed)

          store.record(build_result([mutant], summary), version: "0.1.0")

          expect(store.killed_verdict_for(Henitai::MutantIdentity.stable_id(mutant))).not_to be_nil
        end
      end
    end
  end
end
