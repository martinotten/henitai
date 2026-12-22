# frozen_string_literal: true

module Henitai
  class VerdictStore
    # SQL statements of the {VerdictStore}.
    module Sql
      VERDICTS_TABLE = <<~SQL
        CREATE TABLE IF NOT EXISTS verdicts (
          mutant_id TEXT PRIMARY KEY,
          status TEXT NOT NULL,
          subject_source_hash TEXT NOT NULL,
          covered_tests_fingerprint TEXT NOT NULL,
          confirmed_at TEXT NOT NULL
        );
      SQL

      SELECT_VERDICT = "SELECT * FROM verdicts WHERE mutant_id = ?"

      UPSERT_VERDICT = <<~SQL
        INSERT INTO verdicts (
          mutant_id, status, subject_source_hash, covered_tests_fingerprint, confirmed_at
        ) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(mutant_id) DO UPDATE SET
          status = excluded.status,
          subject_source_hash = excluded.subject_source_hash,
          covered_tests_fingerprint = excluded.covered_tests_fingerprint,
          confirmed_at = excluded.confirmed_at
      SQL

      DELETE_VERDICT = "DELETE FROM verdicts WHERE mutant_id = ?"

      DELETE_EXPIRED = "DELETE FROM verdicts WHERE confirmed_at < ?"
    end
  end
end
