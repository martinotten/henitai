# frozen_string_literal: true

require "fileutils"

module Henitai
  # Replaces a file's content in one step: the content goes to a temporary
  # file next to the target, which is then renamed over it. A process killed
  # while writing leaves the previous content intact, never half a file.
  module AtomicFile
    def self.write(path, content)
      FileUtils.mkdir_p(File.dirname(path))
      temp_path = "#{path}.#{Process.pid}.tmp"
      File.write(temp_path, content)
      File.rename(temp_path, path)
      nil
    ensure
      # Already gone after a successful rename; left over after a failure.
      FileUtils.rm_f(temp_path) if temp_path
    end
  end
end
