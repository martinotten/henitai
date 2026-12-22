# Architecture Decisions

This directory contains one ADR per accepted architecture decision.

## Decisions

- [ADR-01: Prism translation instead of `RubyVM::AbstractSyntaxTree`](ADR-01-parser-gem-vs-rubyvm-ast.md)
- [ADR-02: `Process.fork` for test isolation](ADR-02-process-fork-for-test-isolation.md)
- [ADR-03: Stryker JSON schema as the native output format](ADR-03-stryker-json-native-output.md)
- [ADR-04: `define_method` for mutant injection](ADR-04-define_method-for-mutant-injection.md) (superseded by ADR-13)
- [ADR-05: Stryker-compatible operator names](ADR-05-stryker-compatible-operator-names.md)
- [ADR-06: Terminal progress separate from child logs](ADR-06-terminal-progress-separate-from-child-logs.md)
- [ADR-07: Raw Ruby method coverage for static coverage filtering](ADR-07-method-coverage-for-static-filter.md)
- [ADR-08: Remove per-line mutation cap](ADR-08-remove-per-line-mutation-cap.md)
- [ADR-09: Survivor-only reruns with stable mutant identity](ADR-09-survivor-only-reruns-with-stable-mutant-identity.md)
- [ADR-10: Split equality operator into relational and identity mutations](ADR-10-split-equality-identity-mutations.md)
- [ADR-11: Content-fingerprint verdict reuse, not git scoping, as the skip mechanism](ADR-11-verdict-reuse-fingerprints-over-git-scoping.md)
- [ADR-12: Hard operator set for usually-unkillable mutations](ADR-12-hard-operator-set.md)
- [ADR-13: `def` injection in the original lexical nesting](ADR-13-def-injection-in-lexical-nesting.md) (supersedes ADR-04)
- [ADR-14: Detected verdicts must be caused by the mutation](ADR-14-detected-verdicts-must-be-caused-by-the-mutation.md)
- [ADR-15: Fork-server execution model](ADR-15-fork-server-execution-model.md)
- [ADR-16: Supported Ruby range starts at 3.3.6, not 4.0](ADR-16-supported-ruby-range.md) (superseded by ADR-17)
- [ADR-17: Version support lifecycle for Ruby and Rails](ADR-17-version-support-lifecycle.md)
- [ADR-18: Defer five optimization techniques from the literature](ADR-18-deferred-optimization-techniques.md)
- [ADR-19: Resumable runs through history checkpoints](ADR-19-resumable-runs-via-history-checkpoints.md)
- [ADR-20: One mutant execution driver](ADR-20-one-mutant-execution-driver.md)
- [ADR-21: A verdict cache instead of a mutation history (proposed)](ADR-21-verdict-cache-instead-of-history.md)
- [ADR-22: Metrics history and a baseline check (proposed)](ADR-22-metrics-history-and-baseline-check.md)

## Maintenance Rule

Each decision should live in its own file. Update the relevant ADR first, then reflect any architecture-level consequences in [../architecture.md](../architecture.md) and [../../plans/implementation_plan.md](../../plans/implementation_plan.md).

An ADR that introduces a user-visible mode or option selecting a different code path contains an **Execution paths** section: the paths it adds, the existing paths it duplicates or extends, and its effect on the test matrix. See "No Parallel Implementations" in `AGENTS.md`.
