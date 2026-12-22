# frozen_string_literal: true

module Henitai
  class VerdictStore
    # Connection, schema and transaction handling for {VerdictStore}.
    # Mixed in; relies on its +path+.
    module Database
      # How long a statement waits for another connection's lock. Long enough
      # for any reader that just runs a query, short enough not to stall the
      # event loop that writes the checkpoints.
      BUSY_TIMEOUT_MS = 2000

      private

      # One transaction per write, committed or rolled back as a whole: signals
      # wait until it ends, and any exception -- not only a StandardError, which
      # is all sqlite3's block form rolls back for -- undoes it.
      def write
        FileUtils.mkdir_p(File.dirname(path))
        SignalDeferral.call do
          with_database do |db|
            ensure_schema(db)
            atomically(db) { yield db }
          end
        end
      end

      def atomically(db)
        db.transaction
        yield
        db.commit
      rescue Exception # rubocop:disable Lint/RescueException -- an Interrupt must roll back too
        db.rollback if db.transaction_active?
        raise
      end

      def with_database
        db = SQLite3::Database.new(path)
        db.results_as_hash = true
        # Unlike busy_timeout=, this lets other threads run while it waits.
        db.busy_handler_timeout = BUSY_TIMEOUT_MS
        yield db
      ensure
        db&.close
      end

      def ensure_schema(db) = db.execute_batch(Sql::VERDICTS_TABLE)
    end
  end
end
