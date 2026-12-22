# Code and Architecture Review

Date: 2026-12-22
Revision reviewed: `7c81b9e` (`main`, after release 0.7.0)
Scope: pipeline, execution, verdict reuse, reporting, module structure, docs.
Read only in part: individual operators, specs.
Not run: RSpec, RuboCop, Steep, the oracle tasks (no RubyGems access in the
review environment).

## Summary

The core is sound: one execution driver (ADR-20), detections that need positive
evidence (ADR-14), and an oracle corpus outside henitai's own namespace. The
weak spots sit at the edges: when a cached verdict is reused, what the score
gate accepts, and how reporting failures surface.

Evidence levels: **R** reproduced with a script against the library classes,
**T** code trace only.

## Findings

| ID | Severity | Evidence | Title | Status |
|---|---|---|---|---|
| REV-01 | High | R | `--incremental` reuses verdicts after a called method changed | open |
| REV-02 | High | R | The threshold gate passes when almost nothing was tested | open |
| REV-03 | Medium | R | A crash while writing the report silently loses results | fixed with this review |
| REV-04 | Medium | R | `--all-logs` drops output of killed mutants | fixed with this review |
| REV-05 | Medium | R | Timed-out mutants keep their output in memory | fixed with this review |
| REV-06 | Medium | R | Dashboard upload ignores HTTP 401, 404 and 500 | open |
| REV-07 | Medium | T | The HTML report loads an unpinned third-party script | open |
| REV-08 | Medium | R | SIGKILL during the baseline leaves the suite running | open |
| REV-09 | Low | T | `x[i]` reads get no mutant of their own; `ReturnValue` skips common final expressions | open |
| REV-10 | Low | T | `verdict_for` opens SQLite and runs the schema setup per mutant | open |
| REV-11 | Low | T | `reports/sessions/` grows without limit | open |
| REV-12 | Low | T | `parser` is required directly but not declared | open |

### REV-01 `--incremental` reuses verdicts after a called method changed

With a stored verdict for `Price#total`, rewriting `Tax.add`, which it calls,
still reused both `Killed` and `Survived`. ADR-11 accepts blindness to
non-subject production files, but "Killed is monotone" holds only while the
production code the test runs is unchanged, and the README promises that reuse
"never happens on doubt". `rake oracle:reuse` cannot see it: its source edit
only adds a comment.

Proposal: first add an oracle step that changes the behaviour of a called
method. Then include the source files each covering test executes
(`henitai_per_test.json`) in the fingerprint. Code that runs only at load time,
such as constants, is not in that map and needs its own rule.

### REV-02 The threshold gate passes when almost nothing was tested

One killed plus 99 `NoCoverage` mutants gives MS 100 %, MSI 1 %, exit 0. One
killed plus 99 `CompileError` also exits 0, because `empty_score_status` only
covers an empty denominator. Deleting tests can raise the gated score. Stryker
counts uncovered mutants as undetected, so its viewer can show another score
for the same report.

Proposal: gate on a score that includes `NoCoverage` and add a maximum
harness-error rate. Breaking change.

### REV-03 A crash while writing the report silently loses results

`CanonicalReportWriter` overwrote the file in place, and
`CanonicalReportMerger` swallowed parse errors. After a truncated report of 500
mutants, a scoped run left 3 and printed nothing.

Fix: `AtomicFile` (also used by `ChildReportStore`, which had its own copy) and
a warning whenever a prior report is discarded.

### REV-04, REV-05 Release of captured output

`SlotScheduler#finalize_slot` released a result's output right after
`progress`, but `ControlGate` may still hold it, so `--all-logs` printed
nothing for those kills. `Draining#record_drain_result` never released it, so
each timeout kept up to `max_log_bytes` per stream until the run ended.

Fix: `OutputReleaser`, the last progress observer, owns the release of every
delivered result and runs after every observer has read the output.

### REV-06 Dashboard upload ignores HTTP errors

`send_request` rescues exceptions but never looks at the response, so a wrong
API key goes unnoticed. `open_timeout` is also set only after the connection
is open.

### REV-07 Unpinned script in the HTML report

`reporter.rb` loads `mutation-testing-elements` from unpkg without version or
integrity hash, into a page that embeds the project's source. The report is
also not usable offline, although it is described as standalone.

### REV-08 SIGKILL during the baseline

The baseline suite runs in its own process group without an orphan watchdog.
INT and TERM clean up. See
[`one owner for process-group teardown`](../backlog/2026-11-30-one-owner-for-process-group-teardown.md).

### REV-09 Unmutated expressions

Only `:indexasgn` is handled, never `:index`. `ReturnValue::NODE_TYPES` lacks
variables, `and`/`or`, `csend` and `block`.

## Architecture

1. **Module boundaries exist only on paper.** 88 files sit flat in
   `lib/henitai/`. A name-based scan finds a cycle of 13 units, including
   `Runner`, `ExecutionEngine`, `Integration` and `SlotScheduler`. Proposal:
   group into analysis, execution, verdicts and reporting, and enforce the
   direction with a spec in `spec/infra/`.
2. **Tests shape production code.** `lib` has 106 `respond_to?` calls; several
   comments say they serve incomplete doubles. Proposal: a real
   `Configuration` test builder.
3. **Steep covers 9 of about 180 files.** The scheduler and reuse logic are
   not among them.
4. **Doc drift.** `README.md` and `integration/minitest.rb` deny Minitest
   per-test coverage that the code enables; two README links point to local
   paths; about 64 of 84 top-level backlog files are finished.

## Suggested Order

1. REV-06, small and low risk.
2. REV-01, oracle step first.
3. REV-02, as a breaking change.
4. Module boundaries.
