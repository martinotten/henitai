# frozen_string_literal: true

require "json"

module Henitai
  # Merges a scoped/partial run's Stryker schema into the previously-written
  # canonical report on disk instead of letting it fully replace the file.
  #
  # Pure and fail-safe: any anomaly (missing/corrupt prior file, mismatched
  # shape, a merge that would end up thinner than the current run alone)
  # falls back to the current run's schema by itself -- structurally never
  # worse than the unconditional overwrite this replaces. A prior report that
  # exists but cannot be merged is reported on stderr.
  #
  # Files the current run lists under `completeFiles` (it mutated every subject
  # of them) are the exception: their prior entry is replaced wholesale, or
  # removed when the run produced no mutants for them, so stale mutants of
  # changed or deleted code cannot linger next to the new ones.
  #
  # Merges at mutant granularity, keyed by `stableId`, not file granularity:
  # a `--survivors-from` rerun's schema only contains the re-verified
  # survivors for a file, so replacing that file's whole entry would drop
  # every other mutant (e.g. Killed ones) in the same file.
  module CanonicalReportMerger
    # @param prune_missing [Boolean] when true, prior file entries whose source
    #   file no longer exists on disk are dropped from the merged report (a
    #   deleted module, or one removed from `includes`). Off by default so the
    #   merge stays a pure schema operation; the reporter enables it because it
    #   runs from the project root where relative source paths resolve.
    def self.merge(current_schema, prior_path, prune_missing: false)
      current = stringify(current_schema)
      return current unless File.exist?(prior_path)

      prior = JSON.parse(File.read(prior_path))
      return discard_prior(prior_path, "unexpected structure", current) unless report?(prior)

      merged = merge_files(current, prior, prune_missing:)
      return discard_prior(prior_path, "merge lost mutants", current) unless safe?(merged, current)

      merged
    rescue StandardError => e
      discard_prior(prior_path, e.class, stringify(current_schema))
    end

    def self.report?(prior)
      prior.is_a?(Hash) && prior["files"].is_a?(Hash)
    end
    private_class_method :report?

    # Falling back loses every result only the prior report held, so it must
    # never happen silently.
    def self.discard_prior(prior_path, reason, current)
      warn "henitai: warning: could not merge into #{prior_path} (#{reason}); " \
           "its earlier results are not carried over"
      current
    end
    private_class_method :discard_prior

    def self.merge_files(current, prior, prune_missing:)
      prior_files = deep_dup(prior["files"])
      Array(current["completeFiles"]).each { |file| prior_files.delete(file) }
      merged_files = overlay_current_mutants(prior_files, current)
      merged_files.reject! { |_, file| file["mutants"].empty? }
      prune_missing_source_files(merged_files) if prune_missing
      current.except("completeFiles").merge("files" => merged_files)
    end
    private_class_method :merge_files

    # Drops entries carried over from the prior report whose source file no
    # longer exists on disk (deleted module, or dropped from `includes`). Files
    # produced by the current run always exist, so a scoped rerun never removes
    # in-scope-but-untouched findings -- only genuinely gone paths.
    def self.prune_missing_source_files(merged_files)
      merged_files.select! { |file, _| File.exist?(file) }
    end
    private_class_method :prune_missing_source_files

    def self.overlay_current_mutants(merged_files, current)
      strip_rerun_mutants(merged_files, mutant_ids(current))
      append_current_mutants(merged_files, current)
      merged_files
    end
    private_class_method :overlay_current_mutants

    def self.strip_rerun_mutants(merged_files, current_ids)
      merged_files.each_value { |file| file["mutants"].reject! { |m| current_ids.include?(m["stableId"]) } }
    end
    private_class_method :strip_rerun_mutants

    def self.append_current_mutants(merged_files, current)
      current.fetch("files", {}).each do |file, entry|
        target = merged_files[file] ||= { "mutants" => [] }
        merge_provenance(target, entry)
        target["source"] = entry["source"]
        target["language"] = entry["language"]
        target["mutants"] += entry["mutants"]
      end
    end

    # A file merged from several sessions has no single snapshot holding all
    # its mutants, so its provenance is dropped unless both sides agree.
    def self.merge_provenance(target, entry)
      provenance = entry.slice("sessionId", "gitSha")
      # A fresh run with no prior mutants left in this file: the current
      # entry's provenance covers every mutant in it.
      fresh = target["mutants"].empty?
      agree = fresh || target["sessionId"] == entry["sessionId"]
      %w[sessionId gitSha].each { |key| target.delete(key) }
      target.merge!(provenance) if agree
    end
    private_class_method :merge_provenance
    private_class_method :append_current_mutants

    def self.mutant_ids(schema)
      schema.fetch("files", {}).each_value.flat_map do |file|
        file.fetch("mutants", []).flat_map do |mutant|
          [mutant["stableId"], mutant["legacyStableId"]].compact
        end
      end.to_set
    end
    private_class_method :mutant_ids

    def self.safe?(merged, current)
      mutant_count(merged) >= mutant_count(current)
    end
    private_class_method :safe?

    def self.mutant_count(schema)
      schema.fetch("files", {}).values.sum { |file| file.fetch("mutants", []).size }
    end
    private_class_method :mutant_count

    def self.deep_dup(object)
      Marshal.load(Marshal.dump(object))
    end
    private_class_method :deep_dup

    def self.stringify(schema)
      JSON.parse(JSON.generate(schema))
    end
    private_class_method :stringify
  end
end
