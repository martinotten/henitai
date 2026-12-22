# frozen_string_literal: true

require "digest"
require "json"
require "spec_helper"
require "sqlite3"
require "tmpdir"
require "parser/current"

RSpec.describe Henitai::VerdictStore do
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

  def build_mutant(status:, source_location: nil)
    Struct.new(:subject, :operator, :description, :location, :status, :mutated_node).new(
      build_subject(source_location:),
      "ArithmeticOperator",
      "replaced + with -",
      build_location,
      status,
      Parser::CurrentRuby.parse("1 + 0")
    )
  end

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

  def build_result(mutants, authoritative: true)
    Struct.new(:mutants, :authoritative?).new(mutants, authoritative)
  end

  describe "writes" do
    def store_in(dir)
      described_class.new(
        path: File.join(dir, "henitai.sqlite3"), reuse_context: Struct.new(:fingerprint).new("ctx-sha")
      )
    end

    def killed_mutant(dir, id)
      build_cacheable_mutant(dir, status: :killed).tap do |mutant|
        mutant.define_singleton_method(:stable_id) { id }
      end
    end

    it "stores what a checkpoint hands over and answers how many it wrote", :aggregate_failures do
      Dir.mktmpdir do |dir|
        store = store_in(dir)

        expect(store.checkpoint([killed_mutant(dir, "a"), killed_mutant(dir, "b")])).to eq(2)
        expect(store.verdict_for("a")).to include(status: :killed)
        expect(store.verdict_for("b")).to include(status: :killed)
      end
    end

    describe "expiry" do
      let(:start) { Time.utc(2026, 1, 1) }
      let(:day) { 86_400 }

      def record(store, mutants, at, **) = store.record(build_result(mutants, **), recorded_at: at)

      it "deletes a verdict no run has confirmed for more than 90 days" do
        Dir.mktmpdir do |dir|
          store = store_in(dir)
          record(store, [killed_mutant(dir, "old")], start)

          record(store, [], start + (90 * day) + 1)

          expect(store.verdict_for("old")).to be_nil
        end
      end

      it "keeps a verdict confirmed exactly 90 days ago" do
        Dir.mktmpdir do |dir|
          store = store_in(dir)
          record(store, [killed_mutant(dir, "old")], start)

          record(store, [], start + (90 * day))

          expect(store.verdict_for("old")).not_to be_nil
        end
      end

      it "counts a cache hit as confirmation" do
        Dir.mktmpdir do |dir|
          store = store_in(dir)
          record(store, [killed_mutant(dir, "old")], start)
          reused = killed_mutant(dir, "old").tap { |mutant| mutant.define_singleton_method(:from_cache?) { true } }
          record(store, [reused], start + (60 * day))

          record(store, [], start + (120 * day))

          expect(store.verdict_for("old")).not_to be_nil
        end
      end

      it "deletes nothing at the end of a scoped run" do
        Dir.mktmpdir do |dir|
          store = store_in(dir)
          record(store, [killed_mutant(dir, "old")], start)

          record(store, [], start + (200 * day), authoritative: false)

          expect(store.verdict_for("old")).not_to be_nil
        end
      end

      it "compares instants, not local clock times" do
        Dir.mktmpdir do |dir|
          store = store_in(dir)
          record(store, [killed_mutant(dir, "old")], Time.new(2026, 1, 1, 1, 0, 0, "+02:00"))

          record(store, [], Time.utc(2026, 4, 1, 0, 0, 0))

          expect(store.verdict_for("old")).to be_nil
        end
      end
    end

    context "when another connection is reading the database" do
      def start_reading(path)
        SQLite3::Database.new(path).tap do |reader|
          reader.execute("BEGIN")
          reader.get_first_value("SELECT COUNT(*) FROM verdicts")
        end
      end

      it "waits for the reader to finish and then writes the checkpoint", :aggregate_failures do
        Dir.mktmpdir do |dir|
          store = store_in(dir)
          store.checkpoint([])
          reader = start_reading(store.path)
          release = Thread.new { sleep(0.2) && reader.execute("COMMIT") }

          expect(store.checkpoint([killed_mutant(dir, "a")])).to eq(1)
          release.join
          expect(store.verdict_for("a")).not_to be_nil
        ensure
          release&.join
          reader&.close
        end
      end

      it "gives up on a reader that never finishes" do
        stub_const("Henitai::VerdictStore::Database::BUSY_TIMEOUT_MS", 50)
        Dir.mktmpdir do |dir|
          store = store_in(dir)
          store.checkpoint([])
          reader = start_reading(store.path)

          expect { store.checkpoint([killed_mutant(dir, "a")]) }.to raise_error(SQLite3::BusyException)
        ensure
          reader&.close
        end
      end
    end

    it "leaves the database unchanged when a write is interrupted midway", :aggregate_failures do
      Dir.mktmpdir do |dir|
        store = store_in(dir)
        store.checkpoint([killed_mutant(dir, "a")])
        before = store.verdict_for("a")
        broken = build_mutant(status: :killed).tap do |mutant|
          mutant.define_singleton_method(:stable_id) { raise Interrupt }
        end

        expect { store.record(build_result([killed_mutant(dir, "b"), broken])) }.to raise_error(Interrupt)
        expect([store.verdict_for("a"), store.verdict_for("b")]).to eq([before, nil])
      end
    end

    it "defers signals until the write has finished" do
      Dir.mktmpdir do |dir|
        allow(Henitai::SignalDeferral).to receive(:call).and_call_original

        store_in(dir).checkpoint([killed_mutant(dir, "a")])

        expect(Henitai::SignalDeferral).to have_received(:call)
      end
    end
  end

  describe "fingerprints" do
    def store_at(dir, per_test_coverage: nil, context_sha: "ctx-sha", provenance: nil)
      described_class.new(
        path: File.join(dir, "henitai.sqlite3"),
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

    def coverage_double(covering_tests)
      coverage = instance_double(Henitai::PerTestCoverage)
      allow(coverage).to receive(:tests_covering).and_return(covering_tests)
      coverage
    end

    it "returns the stored hashes for a killed mutant" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)
        mutant = build_cacheable_mutant(dir, status: :killed)
        store.record(build_result([mutant]))

        verdict = store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))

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

          store_at(dir, provenance: checked).record(build_result([mutant]))

          expect(checked).to have_received(:intact?)
            .with([File.join(dir, "sample.rb"), File.join(dir, "sample_spec.rb")]).twice
        end
      end

      it "records no fingerprint for a killed mutant whose inputs drifted" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, provenance: provenance(false))
          mutant = build_cacheable_mutant(dir, status: :killed)

          store.record(build_result([mutant]))

          expect(store.verdict_for(stable_id(mutant))).to be_nil
        end
      end

      it "records no fingerprint when the inputs drift while they are being hashed" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, provenance: provenance(true, false))
          mutant = build_cacheable_mutant(dir, status: :killed)

          store.record(build_result([mutant]))

          expect(store.verdict_for(stable_id(mutant))).to be_nil
        end
      end

      it "records no fingerprint for a survived mutant whose inputs drifted, nor carries an old one" do
        Dir.mktmpdir do |dir|
          covering = [File.join(dir, "sample_spec.rb")]
          mutant = build_cacheable_mutant(dir, status: :survived)
          intact = store_at(dir, per_test_coverage: coverage_double(covering))
          intact.record(build_result([mutant]))
          drifted = store_at(dir, per_test_coverage: coverage_double(covering), provenance: provenance(false))

          drifted.record(build_result([mutant]))

          expect(drifted.verdict_for(stable_id(mutant))).to be_nil
        end
      end

      it "records no fingerprint for a kill whose flaky retries a shutdown cut short" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, provenance: provenance(true))
          mutant = build_cacheable_mutant(dir, status: :killed)
          mutant.define_singleton_method(:retry_cut_short?) { true }

          store.record(build_result([mutant]))

          expect(store.verdict_for(stable_id(mutant))).to be_nil
        end
      end

      it "records the fingerprints while the inputs are intact" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, provenance: provenance(true))
          mutant = build_cacheable_mutant(dir, status: :killed)

          store.record(build_result([mutant]))

          expect(store.verdict_for(stable_id(mutant))).not_to be_nil
        end
      end
    end

    it "records no killed fingerprint without a reuse context" do
      Dir.mktmpdir do |dir|
        store = store_at(dir, context_sha: nil)
        mutant = build_cacheable_mutant(dir, status: :killed)

        store.record(build_result([mutant]))

        expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
      end
    end

    it "records no survived fingerprint without a reuse context" do
      Dir.mktmpdir do |dir|
        mutant = build_cacheable_mutant(dir, status: :survived)
        covering_test = File.join(dir, "sample_spec.rb")
        store = store_at(dir, per_test_coverage: coverage_double([covering_test]), context_sha: nil)

        store.record(build_result([mutant]))

        expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
      end
    end

    it "preserves stored fingerprints when re-recording a cache-hit mutant" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)
        mutant = build_cacheable_mutant(dir, status: :killed)
        store.record(build_result([mutant]))

        cached = build_cacheable_mutant(dir, status: :killed, covered_by: nil)
        cached.define_singleton_method(:from_cache?) { true }
        store.record(build_result([cached]))

        expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).not_to be_nil
      end
    end

    it "does not cache a cache-hit mutant without stored fingerprints" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)
        mutant = build_cacheable_mutant(dir, status: :killed, covered_by: nil)
        mutant.define_singleton_method(:from_cache?) { true }

        store.record(build_result([mutant]))

        expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
      end
    end

    describe "survived verdicts" do
      it "persists the full-map intersection set for survived mutants, not covered_by" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived, covered_by: ["not/the/intersection_spec.rb"])
          covering_test = File.join(dir, "sample_spec.rb")
          store = store_at(dir, per_test_coverage: coverage_double([covering_test]))

          store.record(build_result([mutant]))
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

          store.record(build_result([mutant]))

          expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
        end
      end

      it "records no survived fingerprint without a per-test coverage collaborator" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived)
          store = store_at(dir)

          store.record(build_result([mutant]))

          expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
        end
      end

      it "keeps stored fingerprints when a survived fingerprint cannot be recomputed" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived)
          covering_test = File.join(dir, "sample_spec.rb")
          store = store_at(dir, per_test_coverage: coverage_double([covering_test]))
          store.record(build_result([mutant]))
          stored = store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))

          restored = build_cacheable_mutant(dir, status: :survived,
                                                 covered_by: ["restored_by_survivors_from_spec.rb"])
          degraded = store_at(dir, per_test_coverage: coverage_double([]))
          degraded.record(build_result([restored]))

          expect(degraded.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to eq(stored)
        end
      end

      it "never carries a killed row's fingerprints into a survived verdict" do
        Dir.mktmpdir do |dir|
          killed = build_cacheable_mutant(dir, status: :killed)
          store_at(dir).record(build_result([killed]))

          survived = build_cacheable_mutant(dir, status: :survived)
          degraded = store_at(dir, per_test_coverage: coverage_double([]))
          degraded.record(build_result([survived]))

          expect(degraded.verdict_for(Henitai::MutantIdentity.stable_id(killed))).to be_nil
        end
      end

      it "drops stored survived fingerprints once the subject source changed" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived)
          store = store_at(dir, per_test_coverage: coverage_double([File.join(dir, "sample_spec.rb")]))
          store.record(build_result([mutant]))

          File.write(File.join(dir, "sample.rb"), "class Sample\n  def value = 2\nend\n")
          degraded = store_at(dir, per_test_coverage: coverage_double([]))
          degraded.record(build_result([mutant]))

          expect(degraded.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
        end
      end

      it "carries stored fingerprints forward for cache-hit survivors" do
        Dir.mktmpdir do |dir|
          mutant = build_cacheable_mutant(dir, status: :survived)
          covering_test = File.join(dir, "sample_spec.rb")
          store = store_at(dir, per_test_coverage: coverage_double([covering_test]))
          store.record(build_result([mutant]))
          stored = store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))

          cached = build_cacheable_mutant(dir, status: :survived, covered_by: nil)
          cached.define_singleton_method(:from_cache?) { true }
          bare = store_at(dir)
          bare.record(build_result([cached]))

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
          store.record(build_result([killed]))

          survived = build_cacheable_mutant(dir, status: :survived)
          store.record(build_result([survived]))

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
          store.record(build_result([survived]))

          killed = build_cacheable_mutant(dir, status: :killed)
          store.record(build_result([killed]))

          expect(
            store.verdict_for(Henitai::MutantIdentity.stable_id(survived))[:status]
          ).to eq(:killed)
        end
      end

      it "forgets a killed verdict once the mutant ends with a status that is never reusable" do
        Dir.mktmpdir do |dir|
          store = store_at(dir)
          mutant = build_cacheable_mutant(dir, status: :killed)
          store.record(build_result([mutant]))
          mutant.status = :timeout

          store.record(build_result([mutant]))

          expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
        end
      end

      it "returns nil for statuses that are never reusable" do
        Dir.mktmpdir do |dir|
          store = store_at(dir, per_test_coverage: coverage_double([File.join(dir, "sample_spec.rb")]))
          mutant = build_cacheable_mutant(dir, status: :timeout)
          store.record(build_result([mutant]))

          expect(store.verdict_for(Henitai::MutantIdentity.stable_id(mutant))).to be_nil
        end
      end

      it "returns nil for unknown ids and missing databases" do
        Dir.mktmpdir do |dir|
          missing = store_at(dir).verdict_for("anything")
          store = store_at(dir)
          store.record(build_result([build_cacheable_mutant(dir, status: :killed)]))

          expect([missing, store.verdict_for("nope")]).to eq([nil, nil])
        end
      end
    end

    it "does not create a database during a lookup" do
      Dir.mktmpdir do |dir|
        store = store_at(dir)

        store.verdict_for("anything")

        expect(File).not_to exist(store.path)
      end
    end
  end
end
