# frozen_string_literal: true

require "fileutils"
require "sqlite3"
require "time"
require_relative "mutant_identity"
require_relative "verdict_store/sql"
require_relative "verdict_store/fingerprints"
require_relative "verdict_store/database"

module Henitai
  # The verdict cache behind `--incremental`, `--survivors-from` and resumed
  # runs, in a SQLite database (ADR-21).
  #
  # It holds one row per mutant, and only while that mutant's latest verdict is
  # reusable: a killed or survived mutant with both fingerprints. Any other
  # outcome deletes the row, so an older verdict cannot outlive it.
  class VerdictStore
    # Verdicts no run has confirmed for this long are deleted: their mutants
    # were renamed, removed or are no longer in scope.
    RETENTION_DAYS = 90

    include Fingerprints
    include Database

    # @param per_test_coverage [PerTestCoverage, nil] live per-test coverage
    #   view used to record the full-map intersection set for survived
    #   verdicts; without it no survived verdict is cached.
    # @param reuse_context [ReuseContext, nil] fingerprint recorded with every
    #   cached verdict; without it no verdict is cached.
    # @param provenance [ExecutionProvenance, nil] only verdicts whose inputs
    #   it reports intact are cached (ADR-19); nil skips the check.
    def initialize(path:, per_test_coverage: nil, reuse_context: nil, provenance: nil)
      @path = path
      @per_test_coverage = per_test_coverage
      @reuse_context = reuse_context
      @provenance = provenance
    end

    attr_reader :path

    # The end-of-run write. An authoritative run also deletes expired verdicts;
    # a scoped one says nothing about the mutants it did not generate.
    def record(result, recorded_at: Time.now)
      write do |db|
        store_verdicts(db, result.mutants, recorded_at)
        delete_expired(db, recorded_at) if result.authoritative?
      end
    end

    # Persists verdicts while a run is in progress (ADR-19).
    # @return [Integer] how many mutants were written
    def checkpoint(mutants, recorded_at: Time.now)
      write { |db| store_verdicts(db, mutants, recorded_at) }
      mutants.size
    end

    # @return [Hash, nil] status and fingerprints of the mutant's latest
    #   verdict; nil when that verdict is not reusable or the id is unknown
    def verdict_for(stable_id)
      return nil unless File.exist?(path)

      with_database do |db|
        ensure_schema(db)
        verdict_from_row(existing_row(db, stable_id))
      end
    end

    private

    attr_reader :per_test_coverage, :reuse_context, :provenance

    def verdict_from_row(row)
      return nil unless row

      {
        status: row["status"].to_sym,
        subject_source_hash: row["subject_source_hash"],
        covered_tests_fingerprint: row["covered_tests_fingerprint"]
      }
    end

    def store_verdicts(db, mutants, recorded_at)
      mutants.each { |mutant| store_verdict(db, mutant, timestamp(recorded_at)) }
    end

    def store_verdict(db, mutant, confirmed_at)
      mutant_id = stable_mutant_id(mutant)
      fingerprints = fingerprints_for(mutant, existing_row(db, mutant_id))
      return db.execute(Sql::DELETE_VERDICT, [mutant_id]) if fingerprints.any?(&:nil?)

      db.execute(Sql::UPSERT_VERDICT, [mutant_id, mutant.status.to_s, *fingerprints, confirmed_at])
    end

    def delete_expired(db, recorded_at)
      db.execute(Sql::DELETE_EXPIRED, [timestamp(recorded_at - (RETENTION_DAYS * 86_400))])
    end

    # Stored as text and compared as text, so every timestamp must be UTC.
    # `getutc`, not `utc`, which would change the caller's Time object.
    def timestamp(time) = time.getutc.iso8601

    def existing_row(db, mutant_id) = db.get_first_row(Sql::SELECT_VERDICT, [mutant_id])

    # Recipe stubs carry a precomputed id that cannot be recomputed from
    # their (absent) AST nodes.
    def stable_mutant_id(mutant)
      mutant.respond_to?(:stable_id) ? mutant.stable_id : MutantIdentity.stable_id(mutant)
    end
  end
end
