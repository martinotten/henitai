# frozen_string_literal: true

module Henitai
  # Last progress observer of a run: passes each verdict on, then frees the
  # child output captured with it.
  #
  # The scheduler keeps one result per mutant until the run ends, so output
  # has to go as soon as every observer has read it, and not earlier. It
  # therefore sits behind the {ControlGate}, which may hold a verdict back for
  # a while, and owns the release of every delivered result, however the mutant
  # finished (exit, timeout, spawn failure). Two results are never delivered and
  # are freed where they end: the original a {ControlGate} replaces with a
  # reclassified copy, and the result of a control run.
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
