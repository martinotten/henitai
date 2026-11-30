# frozen_string_literal: true

require "fileutils"

module Henitai
  module Integration
    # Owns the baseline suite process for every adapter: the log directory and
    # the spawn (a process-group leader), the wait, the result built from the
    # captured output, and the cleanup.
    #
    # The adapter supplies the argv (#suite_command) and, where it differs, the
    # child environment (#subprocess_env). Integration::Base owns the
    # synchronous wait, the timeout handling and the process-group cleanup
    # primitives used here.
    module BaselineSuiteRun
      def run_suite(test_files, timeout: Configuration::DEFAULT_SUITE_TIMEOUT)
        log_paths = scenario_log_paths("baseline")
        wait_result = nil
        FileUtils.mkdir_p(File.dirname(log_paths[:stdout_path]))
        pid = spawn_suite_process(test_files, log_paths)
        wait_result = wait_with_timeout(pid, timeout)
        build_result(wait_result, log_paths)
      ensure
        # A timeout has already torn the group down and reaped the child in
        # #handle_timeout; signalling again would only race a recycled pid.
        if pid
          cleanup_process_group(pid) unless wait_result == :timeout
          reap_child(pid) if wait_result.nil?
        end
      end

      # `pgroup: true` makes the suite child a group leader, so the whole tree
      # it spawns -- a Rails test server, browser drivers -- is signalable as
      # one group. Without it the parent's `kill(:SIGTERM, -pid)` addresses a
      # group that does not exist, raises ESRCH, and leaves a timed-out suite
      # running to completion while the parent has already given up on it.
      def spawn_suite_process(test_files, log_paths)
        File.open(log_paths[:stdout_path], "w") do |stdout_file|
          File.open(log_paths[:stderr_path], "w") do |stderr_file|
            Process.spawn(
              suite_process_env,
              *suite_command(test_files),
              out: stdout_file,
              err: stderr_file,
              pgroup: true
            )
          end
        end
      end
    end
  end
end
