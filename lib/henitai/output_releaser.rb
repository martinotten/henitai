# frozen_string_literal: true

module Henitai
  # Last progress observer of a run: passes each verdict on, then frees the
  # child output captured with it.
  #
  # The scheduler keeps one result per mutant until the run ends, so output
  # has to go as soon as every observer has read it, and not earlier. It
  # therefore sits behind the {ControlGate}, which may hold a verdict back for
  # a while, and is the single owner of the release for every way a mutant can
  # finish (exit, timeout, spawn failure).
  class OutputReleaser
    # @param downstream [#progress, nil] the run's observers
    def initialize(downstream:)
      @downstream = downstream
    end

    def progress(mutant, scenario_result: nil)
      @downstream&.progress(mutant, scenario_result:)
    ensure
      scenario_result.release_output! if scenario_result.respond_to?(:release_output!)
    end
  end
end
