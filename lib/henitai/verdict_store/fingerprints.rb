# frozen_string_literal: true

require_relative "../verdict_fingerprint"

module Henitai
  class VerdictStore
    # The two fingerprints a cached verdict is bound to: the subject source and
    # the covering tests. Mixed into {VerdictStore}. A nil among them means the
    # verdict is not reusable.
    module Fingerprints
      # Every other status always re-executes.
      CACHEABLE_STATUSES = %w[killed survived].freeze

      private

      # Cache-hit mutants (from_cache) were never executed this run, so their
      # covered tests are unknown — carry the stored fingerprints forward
      # instead of recomputing them from empty data (which would drop
      # the verdict after one cached run).
      def fingerprints_for(mutant, existing_row)
        status = mutant.status.to_s
        return [nil, nil] unless CACHEABLE_STATUSES.include?(status)
        return existing_fingerprints(existing_row) if from_cache?(mutant)
        return [nil, nil] if retry_cut_short?(mutant)
        return killed_fingerprints(mutant) if status == "killed"

        survived_fingerprints(mutant, existing_row)
      end

      def killed_fingerprints(mutant)
        tests = covered_tests_for(mutant)
        executed_fingerprints(mutant, tests) do
          [
            VerdictFingerprint.subject_source_hash(mutant),
            VerdictFingerprint.tests_fingerprint(tests, context_sha: reuse_context&.fingerprint)
          ]
        end
      end

      # Fingerprints describe the inputs that were executed only while the
      # provenance reports them unchanged since the run's capture (ADR-19).
      # Checked before and after hashing, so an edit during hashing cannot
      # slip in either.
      def executed_fingerprints(mutant, test_paths)
        paths = [subject_source_file(mutant), *Array(test_paths)].compact
        return [nil, nil] unless inputs_intact?(paths)

        fingerprints = yield
        inputs_intact?(paths) ? fingerprints : [nil, nil]
      end

      def inputs_intact?(paths) = provenance.nil? || provenance.intact?(paths)

      def subject_source_file(mutant)
        subject = mutant.subject
        subject.source_file if subject.respond_to?(:source_file)
      end

      # Survived rows fingerprint the full-map intersection set — the same
      # set the incremental filter recomputes live — never Mutant#covered_by,
      # which reflects selector fallback and test_excludes and would
      # permanently mismatch the live set. When the fingerprint cannot be
      # recomputed (no per-test map, recipe stubs without a source range),
      # the previously stored fingerprints are kept, but only from a survived
      # row of the same subject source: a killed row's or an edited method's
      # fingerprints would vouch for a state this survivor never ran in.
      def survived_fingerprints(mutant, existing_row)
        tests = per_test_coverage&.tests_covering(mutant)
        executed_fingerprints(mutant, tests) { recompute_survived(mutant, tests, existing_row) }
      end

      def recompute_survived(mutant, tests, existing_row)
        fingerprints = [
          VerdictFingerprint.subject_source_hash(mutant),
          survived_tests_fingerprint(tests)
        ]
        return fingerprints unless fingerprints.any?(&:nil?)
        return [nil, nil] unless carry_survived_fingerprints?(fingerprints.first, existing_row)

        existing_fingerprints(existing_row)
      end

      def carry_survived_fingerprints?(source_hash, existing_row)
        return false unless existing_row && existing_row["status"] == "survived"

        source_hash.nil? || source_hash == existing_row["subject_source_hash"]
      end

      def survived_tests_fingerprint(tests)
        return nil unless tests

        VerdictFingerprint.survivor_tests_fingerprint(tests, context_sha: reuse_context&.fingerprint)
      end

      def existing_fingerprints(existing_row)
        return [nil, nil] unless existing_row

        [existing_row["subject_source_hash"], existing_row["covered_tests_fingerprint"]]
      end

      def from_cache?(mutant)
        mutant.respond_to?(:from_cache?) && mutant.from_cache?
      end

      def retry_cut_short?(mutant)
        mutant.respond_to?(:retry_cut_short?) && mutant.retry_cut_short?
      end

      def covered_tests_for(mutant)
        mutant.respond_to?(:covered_by) ? mutant.covered_by : nil
      end
    end
  end
end
