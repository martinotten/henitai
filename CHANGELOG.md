# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- **Breaking:** a subject pattern without `*` matches only that class or module.
  `henitai run Billing` no longer includes `Billing::Tax`; use `'Billing*'` for
  that. Henitai prints a hint when a pattern leaves out nested namespaces. A
  module without methods of its own now selects nothing, and such a run exits
  `0`, so check the patterns in your CI scripts.
- **Breaking:** the mutation history is gone. Henitai no longer writes
  `mutation-history.json`, and no longer tracks latent mutants or the scores of
  past runs. The verdicts that `--incremental`, `--survivors-from` and resumed
  runs reuse are now in `henitai.sqlite3` instead of
  `mutation-history.sqlite3`. Existing verdicts are not migrated, so the first
  run after the upgrade executes every mutant. `henitai clean` removes both old
  files. If your CI caches the old database, change the path.
- Verdicts that no run has confirmed for 90 days are deleted at the end of a
  full run.

### Fixed

- Reading the verdict database while a run is in progress no longer stops
  that run's checkpoints. Writes now wait up to two seconds for a lock instead
  of failing at once, so an interrupted run stays resumable.
- `mutation-report.json` is replaced atomically. A run killed while writing it
  no longer leaves a truncated report, which the next scoped run silently
  replaced with its own few mutants. A report that cannot be merged is now
  named in a warning.
- `--all-logs` prints the output of every killed mutant again when
  `mutation.control_runs` is on (the default). For the detections that waited
  for a control run, the output was discarded before it was printed.
- The captured output of timed-out mutants is freed once it has been reported
  instead of staying in memory until the run ends.

### Security

- Survivor reruns generate mutants from the current project and use the prior
  report to select survivor IDs. Henitai no longer reads or writes
  `activation-recipes.json`, which could supply executable Ruby to a rerun.

## [0.7.0] - 2026-11-24

Minor release. Interrupted runs can be resumed, `jobs: 1` runs through the
same scheduler as parallel runs, a mutant's test run stops at its first
failure, and test files are ordered by what earlier runs learned (kills,
hangs). Expect shorter runs and a higher MSI: mutants that a test killed
before a later test hung used to be reported as `Timeout`. Custom
integrations must implement `#spawn_mutant` and `#build_result`;
`Integration#run_mutant` is gone.

### Added

- `mutation.suite_timeout` (default `900.0` seconds) sets the limit for one
  baseline suite run (coverage bootstrap and flaky detection).
- The test order learned in a run (kill counts per test file and the test files
  that hung per subject) is saved to `henitai_test_order.json` in the reports
  directory and seeds the next run, so a hang is paid once rather than in every
  run. `henitai clean` removes the file and so resets the learned order. A
  save failure (for example a read-only reports dir) only warns and never
  fails the run.
- Interrupted runs can be resumed with `henitai run --incremental`
  (ADR-19). Verdicts are written to the history store in batches while the
  run goes on; on Ctrl-C, `TERM` or `HUP` henitai saves what it has, prints
  `interrupted; N verdicts saved, resume with --incremental` and exits.
  After a hard kill at most the last unsaved batch is lost. Detections are
  saved only after their control run passed: the control now runs at a
  group's first detection instead of after the last mutant. A verdict is
  cached only if the files it ran against are unchanged since the run
  started, and a kill whose flaky retry was cut short by the shutdown is
  never cached. Aborted runs add no trend point; each run writes one
  history entry per mutant. Toggling `mutation.control_runs` now
  invalidates cached verdicts. `rake oracle:resume` checks the resume end
  to end

### Changed

- The default limit for a baseline suite run went from 300 s to 900 s; it is
  now configurable as `mutation.suite_timeout`.
- `jobs: 1` runs through the same scheduler as `jobs: N` (ADR-20); `jobs`
  only sets how many mutants run at once. One-job runs now handle INT, TERM
  and HUP like parallel runs (drain the running child, then stop with
  `Interrupt`), mark kills whose flaky retry a shutdown cut short, and run
  control runs as scheduler jobs. `jobs: 0` means one job. Verdicts are
  unchanged. Removed the synchronous mutant API `Integration#run_mutant`
  (and its RSpec, Minitest and fork-server variants); integrations implement
  `#spawn_mutant` and `#build_result`
- A mutant's test run stops at its first failure (RSpec: `fail_fast = 1`,
  overriding the project's setting; Minitest: no further test class starts).
  Killed mutants finish sooner. A mutant that one test kills before another
  test hangs, exits or crashes is now `Killed` instead of `Timeout` or
  `RuntimeError` (MSI rises; MS is unchanged with the default
  `coverage_criteria`). With `flaky_detection`, a kill whose first failing
  file is flaky is retried, and ends `Survived` if no retry fails

### Fixed

- A baseline suite run that exceeds its limit is reported as a timeout that
  names `mutation.suite_timeout`, instead of "Configured test suite failed
  while generating coverage".
- Test prioritization works. Kill counts never reached `TestPrioritizer`
  (it read a `config.history` that does not exist), and with
  `config.order = :random` the RSpec child reshuffled the spec files anyway.
  Now a test file that hung (timed out) for an earlier mutant of the same
  subject runs last; the others run by kills earlier in the run, then
  fastest first, and the RSpec child keeps that file order (random order
  still applies within a file). On the dogfood benchmark this cut wall time
  by 20-46% and timeouts by more than half. Minitest shuffles test classes
  and is unaffected
- `StringLiteral` no longer emits an equivalent mutant for strings without
  interpolation that parse as `dstr` (adjacent literals such as
  `"a " "b"`, multi-line heredocs). It used to "remove the interpolation"
  and reproduce the original string, which survived every time. Such
  strings now get the plain-string mutations (`""`,
  `"Henitai was here"`). Affected mutants get new stable ids and re-execute
  once under `--incremental`
- `HashKeyType` descriptions name the replaced key
  (`replaced symbol key foo with string key`) instead of one constant string,
  so several mutants of the same hash are distinguishable in every report
  surface. A symbol key containing a newline falls back to its position.
  Affected mutants get new stable ids and re-execute once under
  `--incremental`
- Retired mutant identities no longer linger in `mutation-history.json`.
  When a description or operator changes, the old stable id can never match
  again; those rows kept appearing in the trend export with a frozen
  `lastSeenVersion` and a meaningless `daysAlive`. Retirement is decided per
  subject — a mutant is retired only once its own subject has been mutated
  in full without it — so narrow `--since` runs and `--survivors-from`
  partial reruns cannot retire mutants they simply did not re-record, and a
  `light` scan never retires `full`-only mutants. Rows stay in the SQLite
  database as an audit trail; only the export filters. Rows written before
  this release carry no subject, and a retired identity is by definition
  never re-recorded, so pre-existing retired rows stay in the export —
  retirement applies from the first full scan after upgrading onward
- `HashLiteral` pair-removal descriptions no longer leak AST s-expressions
  into reports. Only literal keys are named (string keys now quoted, so
  `{ "a" => 1, a: 2 }` yields two distinguishable descriptions); variable,
  array, nested-hash and interpolated-symbol keys fall back to a positional
  label such as `removed hash pair #1`. A nested-hash key previously produced
  a multi-line description, which broke every single-line output surface and
  reached `stableId` in the JSON report and the SQLite history. Affected
  mutants get new stable ids and re-execute once under `--incremental`
- `henitai operator list` gains a `Hard set` section, so `HashKeyType` and
  `EqualityIdentityOperator` are discoverable again (`EqualityIdentityOperator`
  was listed in 0.3.1 and nowhere in 0.4.0). Sets now nest in the output —
  each section lists only what it adds to the previous one, instead of
  re-printing the light operators in every set
- `HashKeyType` requires `parser_current` itself instead of relying on a
  sibling operator having loaded the parser first

## [0.6.0] - 2026-10-20

Minor release with a deliberate score break: false kills and harness
failures no longer count as detected mutants, so most projects, including
Henitai's own dogfood run, will report lower Mutation Scores. Re-measure
before adjusting thresholds.

### Changed

- **Scores will drop, by design.** A mutant now counts as detected only when a
  test failed because of its mutation (ADR-14). Harness failures that used to
  be credited as kills are now reported as `CompileError` or `RuntimeError`,
  with the reason in `statusReason`. On an assertion-free test suite, 0.5.3
  reported 130 of 137 mutants as killed; this release reports none. Projects
  should expect lower Mutation Scores. Re-measure before adjusting thresholds.
- **Flaky-test handling.** Survivors are no longer retried: a retry could only
  turn a survivor into a kill and inflate the score. Kills are re-checked, up
  to `max_flaky_retries`, only when every failing test file is known to be
  flaky, as found by the new opt-in `mutation.flaky_detection` (baseline suite
  runs twice; flaky files go to `henitai_flaky_tests.json`, removed by
  `henitai clean`). Without it nothing is retried, so runtime on survivor-heavy
  suites drops. The ">5% of mutants needed a retry" warning is replaced by a
  report of flaky tests and re-checked kills. Child reports now carry
  `failed_tests`. Failures outside an example (an `after(:context)` hook error,
  a suite-level hook, a Minitest result without a file) are attributed to their
  spec file when RSpec names it; otherwise the run is flagged
  `unattributed_failures`, which makes a kill genuine (never retried) and makes
  the flaky baseline reject the run. Baseline runs that fail on a file the two
  runs cannot call flaky (for example one seen in a single run) now abort
  instead of being accepted. Minitest outcomes are keyed to the file defining
  the test class, not to a shared module that supplies the test method.
- Mutant runs are classified from an explicit report written by the child
  process instead of from its exit status. An exception while activating the
  mutant (for example a `NameError` from a superclass defined in another file)
  is `CompileError`, not `Killed`. A child killed by a signal, or one that
  exits without reporting, is `RuntimeError`, not `Killed`. A `SystemExit`
  raised by the code under test is `RuntimeError`, not `Survived`.
- Mutants are activated only after the spec or test files have loaded, so a
  subject whose superclass or constants live in other files can be tested.
  Previously the child loaded the subject file on its own and failed with a
  `NameError` (every `ApplicationRecord` model, for example).
- Mutants are activated by re-evaluating the subject's own `def` inside its
  original module and class openers (ADR-13), not through `define_method`.
  Constant lookup through enclosing modules, implicit `super`, `yield`,
  `block_given?`, argument forwarding, default values, `__FILE__`/`__LINE__`,
  `frozen_string_literal` and visibility now behave as in the original method.
  Mutations in default values take effect, and splices no longer shift after
  multibyte characters or leave heredoc bodies behind. Activation recipes from
  earlier versions are ignored and regenerated.

### Added

- `mutation.sampling.seed` (integer >= 0, default `0`) and real stratified
  sampling: per subject `max(1, ceil(size * ratio))` mutants, strata by
  operator ordered by `SHA256(seed, stable_id)`, visited round-robin, original
  order kept. The report records `"sampling": {strategy, ratio, seed}`.
- Report fields: top-level `completeFiles` (non-authoritative runs) and
  per-file `sessionId` and `gitSha` provenance.
- `rake oracle:reuse` (run in CI): on a scratch copy of the oracle corpus, the
  `--incremental` verdicts must equal a fresh full run after scripted edits to
  source, tests, a helper and the configuration.
- **Fork server for Minitest and parallel runs.** `mutation.fork_server`
  (opt-in, ADR-15) now supports Minitest and `jobs > 1`: the environment is
  booted once and each mutant process is forked from the server. Falls back to
  per-mutant boot with a warning if the server is unavailable.
- A fidelity check rejects, before execution, every mutant whose activated
  code differs from the original method by more than the reported mutation.
  Examples are a negated condition that lost its parentheses, keyword
  arguments re-rendered as a positional hash, `|x|` re-rendered as `|x,|`, a
  splice shifted by a multibyte character, and a removed assignment that turns
  a later local-variable read into a method call. Such mutants are reported as
  `CompileError` with the reason.
- `mutation.control_runs` (default `true`): after execution, every subject
  with a detected verdict runs once more with its unmutated method injected.
  If its tests fail, the subject's detected verdicts are reclassified as
  `CompileError`, because the injection itself broke them.
- Methods defined in a constructor block assigned to a constant
  (`Point = Struct.new(:x) do ... end`, likewise `Data.define` and
  `Class.new`) and in `class << CONST` are now subjects. Top-level
  `def Const.name` methods are subjects as well.
- `rake oracle` runs a corpus whose verdicts follow from its construction and
  fails on false kills or false survivors. CI runs it.

### Fixed

- **Verdict reuse is bound to a reuse context.** `--incremental` reused stale
  `Killed` verdicts after a spec helper, the configuration or the henitai
  version changed. Every cached `Killed` and `Survived` verdict now stores a
  `ReuseContext` fingerprint (test dependency files, henitai version,
  integration, operators, `test_excludes`, `coverage_criteria`) and is reused
  only under an identical one; rows recorded without it are never reused.
  `rake oracle:reuse` reproduced 121 mismatches against fresh runs after a
  helper edit before the fix and none after it.
- **`--survivors-from` no longer skips survivors on a git heuristic.** The
  selected survivors go through the same content-fingerprint reuse rules as
  `--incremental`, always: new or edited tests and helpers invalidate them,
  reused survivors are reported with `fromCache`, and recipe stubs without a
  source range are always re-executed. `SurvivorTestFilter` is removed.
  The recipe fast path now refreshes coverage (Gate 0) so new or edited tests
  are selected, recipe stubs also run their name-matched tests, and survivor
  reruns never sample (sampling had dropped prior survivors before matching).
  `--force` now also bypasses this reuse. Duplicate programs are collapsed
  before sampling, so a sampled run keeps the same representative as an
  unsampled survivor rerun and its survivors are found again.
- A survived verdict whose covering-test fingerprint cannot be recomputed keeps
  stored fingerprints only from a survived row of the same subject source,
  never from a killed row or an edited method.
- Gate 1 source selection has its own per-test coverage instance, so reuse and
  history read the post-bootstrap per-test map.
- Recipe stubs keep their precomputed stable ID and persist the `replacement`
  source in the history store.
- **Trend history only records authoritative runs.** `--since`,
  subject-scoped and survivor-rerun results no longer add a `runs` row.
- **Canonical report merge.** A scoped run that mutated every subject of a file
  replaces that file's prior entry wholesale (and removes it when it has no
  mutants), so stale mutants of edited or deleted code no longer linger.
  `--survivors-from <canonical report>` redirects to the session snapshot only
  when every file entry carries the report's `sessionId`; a file whose every
  prior mutant was re-run takes the new run's provenance.
- `--since` diffs against the merge base (`REF...HEAD`) instead of the ref's
  tip, so commits that landed on the base branch after the fork point are not
  treated as changes.
- The dashboard reporter uploads the merged canonical report for scoped runs
  instead of the partial one.
- `Pending` mutants are excluded from the MS and MSI denominators; MSI is
  `killed / (total - pending)`.
- **Equivalence detection only flags sound cases.** `false || x` and
  `true && x` (left literal only); `n + 0`, `n * 1` and siblings only for
  Integer/Float literal receivers (not `-0.0`); `==` <-> `eql?` only when both
  operands are string literals; `==` <-> `equal?` for singleton literals.
  Unsound rules (`x || false`, `x && true`, unknown receivers, a single string
  literal) no longer mark mutants `Equivalent`.
- **`mutation.ignore_patterns` is line-scoped.** A pattern is matched against
  the source line where the mutant's node starts, in `StaticFilter`; matching
  mutants are reported as `Ignored` with an `ignore_reason` instead of being
  dropped at generation time. An enclosing construct whose body matches is no
  longer suppressed. The line is decoded honouring a magic encoding comment,
  so a non-UTF-8 source file no longer aborts filtering.
- **Review follow-ups.** The slot scheduler no longer signals the process
  group of a reaped pid that owns no mutant slot. Minitest results for tests
  added by reopening a class in another file are attributed to the file that
  defines the method, so coverage-first selection no longer misses them. With
  the fork server active, calibrated timeouts keep the measured suite boot
  (served mutants still run `before(:suite)` hooks). The `fork_server` schema
  description and the remediation plan now state the real scope (RSpec and
  Minitest, any `jobs`).
- **`--incremental` no longer reuses stale survived verdicts for def-line
  mutants.** Their test selection is widened with name-matched tests that the
  survivor fingerprint does not cover, so survived verdicts for mutants on a
  method's def line always re-execute (killed reuse is unaffected: a kill by
  an unchanged covering test remains valid).
- **Output capture no longer delays or races on lingering grandchildren.**
  Closing a mutant child's captured stdout/stderr no longer waits up to 1 s
  per stream for EOF and no longer kills the drain thread mid-write (which
  could exceed the cap or write the truncation marker twice). The drain
  thread is stopped cooperatively through a stop pipe and takes what is
  already readable.
- **Fork-server lifecycle.** A server lost or stalled mid-run no longer turns
  its in-flight mutants into `runtime_error`: they are rerun through the
  per-mutant-boot fallback. Fallback runs use boot-inclusive timeouts. Mutant
  processes forked by the server are cleaned up on timeout, loss and teardown
  even before they lead a process group, and the connection and wake-pipe fds
  are no longer inherited by mutant processes. The parallel event loop no
  longer stalls on an exit event already buffered in the client, and the
  SIGTERM drain window always runs its full length.
- The "negated condition" mutant now negates the whole condition
  (`!(a > b)`), not just its left operand (`!a > b`).
- Source files are read as UTF-8 regardless of the process locale. With `LANG`
  unset or `C`, any non-ASCII source file used to abort subject resolution.
- Per-test coverage now narrows RSpec test selection. RSpec records test files
  as `./spec/x_spec.rb` while candidates arrive as `spec/x_spec.rb`, so the
  lookup never matched and every mutant ran all candidate files.
- `--since` and the dirty-source and survivor checks now work for a project in
  a sub-directory of its git repository and for non-ASCII file names.
- A corrupt or locked `mutation-history.sqlite3` no longer discards the run's
  reports. History recording and export now warn instead.
- Forked mutant children reset the INT, TERM, HUP and CHLD handlers inherited
  from the parent, so a draining SIGTERM is no longer ignored.
- A zero-example check no longer matches `10 examples, 0 failures`, nor a
  `No examples found.` or `0 examples, 0 failures` quoted in failure output;
  only the run's last summary line counts. Such kills were reported as
  `CompileError`.
- A run in which harness errors (`CompileError`) left no mutant to score now
  exits `1` with a warning instead of passing its threshold with nothing
  tested.
- Mutating an `elsif` condition no longer rewrites the whole `if` chain; only
  the condition changes.
- String parts of interpolated strings, symbols, backticks and regexps, and
  elements of `%w` arrays, are no longer mutated as standalone strings. Their
  replacement text changed the literal's syntax rather than its value.
- Operator replacements are parenthesised when spliced, so `a && b && c`
  mutated to `a || b` no longer reads as `a || (b && c)`.
- Two mutants at the same position with the same description no longer share
  one stable identity and history entry.
- `ReturnValue` mutates only the method's final expression, not every
  expression that happens to equal it.
- Subject expressions for predicate, bang, setter and operator methods, such
  as `Foo#empty?`, `Foo#save!`, `Foo#name=` and `Foo#==`, select their method
  instead of nothing.
- Mutants from different operators that produce the same program run once.
- The implicit value of a shorthand hash pair (`build(config:)`) is no longer
  mutated. Its replacement rewrote the key to `build(nil:)`.
- A mutant that removes the only assignment of a local variable read later in
  the method is no longer generated. Ruby parses the later read as a method
  call, so every such mutant failed with a `NameError` wherever it ran.
- Subjects are attributed to the right namespace. A `class ::Top` inside
  `module Outer` is `Top`, not `Outer::Top`. A `def Other.name` inside `Outer`
  belongs to `Other`, not `Outer`. Methods of `class << obj` or `def obj.name`
  for a non-constant `obj` are no longer reported as class methods of the
  enclosing class.
- "replaced method call with nil" on a call with a block replaces the call
  together with its block. Replacing only the call left `nil { ... }`, which
  does not parse, so these sites were never tested. Blocks attached to
  logger, output and debug calls stay arid.
- `RegexMutator` no longer drops the interpolations and later lines of a
  dynamic or multi-line regexp, which it now leaves unmutated. It skips
  escaped characters and the contents of character classes, so `[^0-9]` is
  no longer reported as a removed `^` anchor and `[+-]` no longer as a
  quantifier swap.

## [0.5.3] - 2026-08-26

### Fixed

- A timed-out Minitest baseline suite is now actually killed. Its child was
  spawned without `pgroup: true`, so the parent's group-wide `SIGTERM` named a
  process group that never existed, raised `ESRCH`, and left the suite running;
  the parent then blocked in `Process.wait` until the suite finished on its own
  — minutes past the timeout it had already reported, and long after the log
  tail quoted in the error had stopped describing reality. The suite child now
  leads its own group, as the RSpec baseline child already did, and post-run
  cleanup signals that group instead of the single pid, so a Rails test server
  or browser driver started by the suite is torn down with it.

## [0.5.2] - 2026-08-26

### Changed

- `test_excludes` now also applies to the coverage-bootstrap suite, not only to
  per-mutant test selection. Slow end-to-end or integration suites could be kept
  away from mutant children but still had to run in full during the baseline,
  where the fixed suite timeout aborts the run with
  `Henitai::CoverageError: Configured test suite failed while generating
  coverage` even though the suite itself was green. Excluded files are also
  dropped from the coverage freshness watch list, so a test that no longer
  contributes to the baseline no longer invalidates it. Lines covered only by
  excluded tests now count as uncovered and are not mutated — matching what
  already happened at execution time, where such mutants could never be killed.
  A `test_excludes` set that leaves no test file now aborts with
  `Henitai::ConfigurationError` instead of running an empty suite and then
  reporting missing coverage.

## [0.5.1] - 2026-08-25

### Changed

- `minitest` runtime dependency widened from `~> 5.25` to `>= 5.25, < 7`.
  The floor is unchanged; only the ceiling moved. `~> 5.25` capped the
  range below 6.0, so bundles resolving minitest 6.x could not install
  henitai even though the integration makes no 5.x-only assumptions.
  `spec/infra/gemspec_dependencies_spec.rb` now asserts both ends of the
  range so a regression fails the suite rather than shipping quietly

## [0.5.0] - 2026-08-21

### Security

- `sqlite3` requirement raised from `~> 1.7` to `>= 2.9.5, < 3`, excluding the
  vulnerable releases up to and including 2.9.4. This is a runtime major bump:
  applications pinned to `sqlite3` 1.x will need to upgrade before installing
  this version of henitai. The root bundle also moves to `json` 2.21.2, the
  patched release. `spec/infra/gemspec_dependencies_spec.rb` now asserts both
  floors so a regression fails the suite rather than shipping quietly

### Changed

- `coverage_criteria` now actually affects scoring. The block was documented,
  defaulted and validated since it was introduced, but nothing ever read it —
  `Result` hardcoded the `MS` numerator as `killed + timeout + runtime_error`,
  so flipping `coverage_criteria.timeout` silently did nothing. It is now
  consumed by `Result`, mapping `test_result` to `Killed`, `timeout` to
  `Timeout` and `process_abort` to `RuntimeError`.

  The shipped defaults for `timeout` and `process_abort` were `false`, which
  described behavior the scorer did not have. They are now `true`, so **scores
  do not move**: wiring the knob up with the old defaults intact would have
  dropped timeouts and process aborts out of every user's numerator. Turning a
  criterion off removes that status from the numerator only — the denominator is
  unaffected, and `MSI` remains `killed / total` by definition. Note that
  turning one off can move a run across its threshold and so change the exit
  code
- Minimum supported Ruby lowered from 4.0.0 to 3.3.6, making henitai usable by
  projects not yet on Ruby 4. The only Ruby 4-only API in use was
  `Enumerable#rfind`, replaced by `reverse_each.find`; `TargetRubyVersion` is
  now `3.3` (a 4.0 target made RuboCop's `Style/ReverseFind` demand the
  4.0-only form), and CI runs the floor alongside 4.0.2

### Fixed

- Forked mutant children no longer outlive a parent that dies without warning.
  Children run in their own process group, and all parent-side cleanup —
  timeout kills, graceful drain, signal traps — only runs while the parent's
  event loop is alive, so a `kill -9`, an OOM kill or a crash left children
  running with no signal delivered: they reparented to init and each kept a
  full Ruby and test-framework image resident (runs were observed leaving a
  dozen behind, several gigabytes in total). Each child now starts a watchdog
  that exits once its parent is gone. Set `HENITAI_CHILD_WATCHDOG=0` to
  disable it, or `HENITAI_CHILD_WATCHDOG_INTERVAL` to change the poll interval
  (default `1.5` seconds)
- The orphan watchdog no longer mistakes a live parent for a dead one when the
  project's own suite stubs `Process.kill` or `Process.ppid`. Both primitives
  are now captured as `Method` objects at load time, before any test double can
  replace them — a captured `Method` keeps pointing at the original definition
  even after the singleton method is redefined. This was not hypothetical: on
  henitai's own dogfood run a mutant child running specs that stub
  `Process.kill` to raise `ESRCH` concluded it had been orphaned and exited,
  which the scheduler recorded as `CompileError`. Fixing it turned two spurious
  `CompileError`s and one spurious `Timeout` back into `Killed` on a
  1019-mutant run
- A surviving child could also pin the reports-directory lock open, because
  `flock` is held on the open file description that parent and child share.
  Once the parent died, every later run in that directory failed with
  `ConcurrentRunError` naming a pid that no longer existed. Children now close
  the inherited handle immediately after forking
- `# henitai:disable HashKeyType` and `# henitai:disable
  EqualityIdentityOperator` no longer raise `ConfigurationError` and abort the
  run. The directive whitelist validated names against `full` rather than the
  operator registry, so the hard-set names 0.4.0 introduced — the very ones
  ADR-12 and the README tell users to suppress per site — were rejected as
  unknown operators. `# henitai:disable EqualityIdentityOperator` worked in
  0.3.1; this restores it

### Internal

- Test-suite coupling to private implementation details is now guarded by
  `spec/infra/private_method_reach_spec.rb`, a ratchet: every spec that reaches
  a private method through `send` or an instance-variable poke carries a
  documented budget, and a budget may only ever go down — beating one fails the
  suite until the number is lowered in the same commit. Twelve tickets tracking
  this debt had sat open while the debt itself moved into three *different*,
  unticketed files, because nothing measured it
- Nine collaborators extracted, each because a rule had no public seam rather
  than to satisfy the ratchet mechanically: `Integration::ChildDebugLog` and
  `Integration::LoadedFeatures` (replacing `Integration::ChildDebugSupport`,
  which declared `private` at the top of the module); `SlotScheduler::SlotTable`,
  `RetryPolicy`, `SlotDeadline`, `TestFileSelection` and `DrainVerdict`;
  `ExcludedTestFilter`; `EquivalenceDetector::OperandPredicates`;
  `DirtySourceDetector`, `SourceFileSelection`, `SubjectSelection` and
  `RunnerDependencies`. `SlotScheduler` and `Runner` both shed enough code to
  come back under their complexity budgets

## [0.4.0] - 2026-07-14

### Added

- `hard` operator set (`mutation.operators: hard` / `--operators hard`), a
  strict superset of `full` for usually-unkillable mutations (ADR-12):
  currently `EqualityIdentityOperator` and the new `HashKeyType`
  (`{ a: 1 }` -> `{ "a" => 1 }`) — framework key normalization (e.g.
  ActiveRecord `order`/`where`) makes key-type mutants frequently equivalent
- `HashLiteral` gains per-pair removal (`{ a: 1, b: 2 }` -> `{ b: 2 }`);
  single-pair hashes and double-splat entries are skipped

### Changed

- `full` now means "usually killable": the symbol-key -> string-key mutation
  moved from `HashLiteral` into the new hard-set `HashKeyType`, and
  `EqualityIdentityOperator` moved from `full` to `hard` — `full` runs emit
  fewer, higher-signal mutants

## [0.3.1] - 2026-07-13

### Fixed

- Per-mutant log capture no longer crashes with
  `Encoding::UndefinedConversionError` when the host app sets
  `Encoding.default_internal` (as Rails test environments do) and a child
  process prints multibyte output: the capped log streams are opened in
  binary mode, so pipe chunks are written byte-for-byte. Also keeps a
  multibyte character split across drain chunks (or truncated at the cap)
  from corrupting the file.

### Changed

- `--since REF` now includes the working tree: tracked files with
  uncommitted changes and untracked files count as changed, matching what
  actually gets tested. Previously only committed changes in `REF..HEAD`
  were considered, so pre-commit runs silently selected nothing.
- `--since REF` is test-aware: a changed test file selects the source files
  it covers, using the per-test coverage map from the previous run
  (`henitai_per_test.json`). Editing only a test now re-tests the subjects
  that test can kill. First run without a map: no expansion.
- An empty `--since` run now says why: the terminal summary appends
  `No mutants: no configured source files changed since REF.` instead of
  printing an unexplained all-zero table. `Result` gained a `since`
  attribute to carry the scope.

## [0.3.0] - 2026-07-13

### Added

- `henitai run --incremental`: verdict reuse from the history store. Killed
  verdicts are reused when the subject's source and every covering test file
  are byte-identical to what was recorded; Survived verdicts are additionally
  gated on the live per-test covering set (membership and content) plus a
  run-level dependency fingerprint over spec helpers, support files,
  fixtures/factories, `Gemfile.lock`, `.henitai.yml`, and `.rspec` (ADR-11).
  Reused mutants carry `fromCache: true` in the JSON report; the terminal
  prints the reused split and an executed-only MS/MSI line. `--force` bypasses
  reuse; every doubt (missing per-test map, ambiguous ids, legacy rows,
  timeout/error verdicts) resolves to re-execution
- Canonical report merge: scoped and partial runs (`--since`, subject
  patterns, `--survivors-from`) merge into `reports/mutation-report.json`
  keyed by `stableId` instead of overwriting it; full runs still replace it
- Checkpoint reporting: long runs persist partial JSON/HTML results
  incrementally, so a crashed or aborted run keeps its finished verdicts
- Reports-directory locking: concurrent runs against the same `reports_dir`
  fail fast with `ConcurrentRunError`; when the recorded owner pid is dead the
  error names the likely orphaned child and the `lsof` command to find it
- `henitai run --dry-run`: list the post-filter mutant set without executing
  any tests (always exits 0)
- `--strict-exit-codes` (opt-in): exit 3 when mutants timed out, 4 on
  runtime/compile errors; precedence 2 > 3 > 4 > 1 > 0
- Auto-calibrated per-mutant timeout from the measured test baseline
  (`--timeout-multiplier`, default 3.0) when `mutation.timeout` is unset
- Runtime-aware test ordering: per-test durations from the coverage pass
  prioritize fast tests within a mutant run
- Richer `# henitai:disable` directives: operator lists, reasons, and
  `begin`/`end` regions
- GitHub Actions annotation reporter
- `HENITAI_WORKER_SLOT` environment variable for per-worker resource
  isolation in parallel runs
- `EqualityIdentityOperator`: the hard-to-kill `==`/`eql?`/`equal?` pairing
  moved out of the default light set into its own operator (ADR-10)

### Fixed

- Mutants in `module_function` modules were unkillable: `module_function`
  copies the method onto the module's singleton and activation only replaced
  the instance side, so callers kept running original code and every such
  mutant falsely survived. Activation now re-copies the injected method when
  the pre-injection shape proves a `module_function` copy
- Per-test coverage attributed each line only to the first test that executed
  it; the map now credits every test whose run increments a line's hit count,
  fixing silent test under-selection (a latent false-Survived risk)
- Coverage freshness now watches the dependency file set as well: edits are
  detected by mtime, deletions via a recorded path manifest
  (`henitai_dependency_manifest.json`); `henitai clean` removes the sidecar
- Stable-id collisions between same-signature mutants are disambiguated with
  a site offset (`legacyStableId` is emitted temporarily so scoped runs
  replace pre-offset canonical entries instead of duplicating them)
- Child stdout/stderr capture is capped (`max_log_bytes`) so runaway mutants
  cannot exhaust memory on long runs
- Flaky-retry counter no longer inflates when a respawned child fails again

### Changed

- Terminal reporter renders original nodes from their source slice and reuses
  a memoized unparse of the mutated node shared with the JSON reporter
  (a dogfood profile spent 27% of wall time re-unparsing survivors)
- The survivor dependency fingerprint prunes generated artifact trees
  (fixture projects' `reports/`, `coverage/`, `mutation-logs/`) during the
  scan — only on evidence of actual output, never by directory name alone —
  cutting fingerprint time from ~0.7s to ~1.5ms and keeping smoke runs from
  invalidating survivor reuse
- Mutant children no longer emit unconditional debug lines, coverage-formatter
  warnings for deliberately suppressed coverage, or rspec-mocks `__send__`
  redefinition warnings into their logs

### Internal

- Architecture documentation gained §8.11 (incremental verdict reuse) and
  ADR-11 (content-fingerprint verdict reuse, not git scoping); new backlog
  tickets for CI warm verdict cache, child null formatter, and auto-`--since`
- Spec writes into the repository checkout are rejected wholesale — mutants
  that reroute CLI dispatch into `init` now count as kills instead of
  littering the working tree
- `.henitai-pi-agent/` session transcripts untracked

## [0.2.1] - 2026-06-25

### Fixed

- `henitai run` now exits 0 when a run evaluates no valid mutants, instead of
  failing a CI gate on a vacuous result
- Flaky-retry counts are now recorded on the parallel execution path (they were
  always reported as 0 regardless of actual retries)

### Changed

- `Result` and `Reporter::Json` take their IO as an injected dependency,
  restoring the domain/infrastructure boundary (no public API change)
- Decomposed the monolithic `integration.rb` into single-responsibility files
  and reparented `Integration::Minitest` off `Rspec` onto a shared
  `MutantRunSupport` mixin; restored class-size discipline across the codebase
- Narrowed broad rescues in `safe_unparse` and per-test coverage snapshotting

### Internal

- De-mocked runner specs, added `process_wakeup` and helper coverage, and
  removed sleep- and chdir-based flakiness from the suite
- Enabled full-operator dogfooding configuration and isolated the
  `minitest_simplecov` spec
- Reconciled README and consolidated plan-tree documentation

## [0.2.0] - 2026-04-30

### Added

- `--survivors-from <path>` flag on `henitai run` for survivor-only reruns:
  re-execute only the mutants that survived a prior full run without re-running
  the whole suite
- `SurvivorLoader` reads a Stryker-compatible JSON report and extracts survivor
  IDs, per-survivor coverage maps (`coveredBy`), and the anchoring git SHA
- `SurvivorSelector` filters the current mutant set to the survivor subset; emits
  a drift warning when more than 50% of loaded survivors are unmatched (source
  changed significantly since the prior run)
- `SurvivorTestFilter` skips survivors whose covering tests are unchanged since
  the prior report's git SHA, marking them `:survived` immediately without
  execution — same safety logic as StrykerJS incremental mode
- `MutantIdentity` module: stable SHA256 identity computed from expression,
  operator, description, location, and mutation signature; shared by
  `MutantHistoryStore` and `Mutant#stable_id`
- `Mutant#stable_id` exposes the stable identity; emitted as `stableId` in the
  JSON report so survivor reports remain useful across commits
- `Result` carries `session_id` (UUID) and optional `git_sha` (HEAD SHA at
  report time); both emitted in the Stryker-compatible JSON as `sessionId` /
  `gitSha`
- `Reporter::Json` writes an immutable per-session snapshot alongside the
  canonical report at `reports/sessions/<session_id>/mutation-report.json`,
  giving `--survivors-from` a stable reference path across runs
- `GitDiffAnalyzer#head_sha` — returns the current HEAD SHA; `nil` when git is
  unavailable (conservative fallback: all survivors are executed)
- `ProcessWorkerRunner` — flat process-slot scheduler for parallel mutant
  execution: each slot owns one OS process, slots are refilled as children
  finish, no thread per child
- Interrupt handling, spawn failure isolation, and in-slot retry added to
  `ProcessWorkerRunner` (PR 6)
- Timeout precision and two-phase process-group cleanup in
  `ProcessWorkerRunner` (PR 5)
- x86_64 platform added to gem platform list

### Changed

- JSON mutation report vendor extension now always includes `sessionId`
  (and `gitSha` when available) to support survivor-only reruns
- Terminal reporter labels partial reruns as "Partial survivor rerun" and
  shows matched / unmatched / skipped-by-diff counts
- History store skips `runs` row insertion for partial reruns to avoid
  distorting trend analytics; per-mutant `current_status` upsert still runs
- CLI exits 0 for partial reruns with a printed warning; threshold comparison
  is skipped (applying a partial score to a CI gate is misleading)
- `StaticFilter` merges per-test coverage into standard coverage so
  `coveredBy` data is available to both RSpec and Minitest survivor reports
- `.henitai.yml` default: operators set to `light`, timeout lowered to 10 s,
  `max_flaky_retries: 3` added

### Fixed

- Minitest autorun hook suppressed in mutation child processes to prevent
  spurious re-runs of the full suite inside each fork
- Coverage bootstrap RSpec subprocess ARGV leakage resolved — child processes
  no longer inherit the parent's `--format` / file arguments
- Survivor rerun state preserved across RSpec execution (was reset on each
  subprocess boot)
- `--survivors-from` now respects dirty worktrees: coverage and source file
  state are read from the working tree, not the index
- Recipe fast path skipped when source files changed since the cached run,
  preventing stale cache hits after edits

### Performance

- File discovery cached in the integration layer; repeated calls within one
  run no longer re-scan the filesystem
- Polling sleep removed from the scheduler hot loop; slots are refilled
  event-driven on child exit

## [0.1.10] - 2026-04-16

### Fixed

- RuboCop `RSpec/MultipleExpectations` offenses in `coverage_formatter_spec` and
  `per_test_coverage_collector_spec` resolved by splitting each two-assertion
  example into focused single-expectation examples

## [0.1.9] - 2026-04-16

### Fixed

- SimpleCov is now suppressed during Minitest mutant child runs: `SimpleCov.start`
  is turned into a no-op before test files are required, eliminating the
  "Stopped processing SimpleCov as a previous error has been detected" warning
  and avoiding unnecessary coverage instrumentation overhead in every mutant fork

## [0.1.8] - 2026-04-16

### Added

- Minitest integration now supports per-test coverage: a `MinitestCoverageReporter`
  snapshots `Coverage.peek_result` after each test and writes `henitai_per_test.json`,
  enabling targeted mutation runs that only execute the tests covering the mutated lines —
  the same efficiency that was previously available only to RSpec projects

### Fixed

- RSpec integration now respects `--exclude-pattern` entries in `.rspec` so excluded
  spec files are not passed to the runner during mutation runs
- Per-test source file filter corrected to check only the project-relative path prefix
  rather than scanning the full absolute path, preventing false exclusions when the
  project lives under a directory whose path contains `/spec/` or `/test/`

## [0.1.7] - 2026-04-14

### Added

- Committed integration smoke projects for RSpec and Minitest, runnable via
  `bundle exec rake smoke:integration:all`, to exercise `henitai` against
  small real projects that depend on the local source checkout

### Fixed

- Child-process stdout/stderr restoration after captured test runs now keeps
  the standard streams usable, preventing passing mutant executions from being
  misclassified because the child exited with a closed stdio handle
- Root `bundle exec rspec` no longer picks up the committed smoke fixture spec
  files, and `spec/spec_helper.rb` no longer auto-requires support specs during
  suite boot

## [0.1.6] - 2026-04-14

### Fixed

- Minitest is no longer required eagerly when `henitai/integration` loads, so
  projects that do not include Minitest in their bundle can still boot and use
  non-Minitest integrations without a parent-process `LoadError`

## [0.1.5] - 2026-04-14

### Fixed

- Steep type errors in `Runner` after removing targeted-run bootstrap scoping:
  updated `bootstrap_mutants` RBS signature to match the new single-argument
  form and removed stale signatures for `refresh_coverage_for_targeted_run`,
  `scoped_bootstrap_test_files`, `targeted_run?`, and `retry_full_bootstrap?`
- `RSpec/ExampleLength` offense in `coverage_bootstrapper_spec.rb` — extracted
  workspace setup and report writing into helper methods

### Changed

- Targeted-run coverage bootstrap no longer scopes the initial run to the
  subject's test files; the full suite is always used for the baseline,
  trading a minor performance optimisation for reliability

## [0.1.4] - 2026-04-14

### Fixed

- `StringLiteral` operator no longer generates no-op mutations where the
  replacement equals the original value (e.g. the spurious `"" → ""` mutant
  that was emitted for methods already returning an empty string literal)
- Terminal diff output now uses `display_unparse` for string literal nodes,
  making whitespace-only mutations unambiguous in the report
  (e.g. `""`, `" "`, and `"\n"` are now visually distinct)
- Targeted coverage bootstrap (`--since` / explicit subjects) now correctly
  retriggers a full suite run when the scoped bootstrap does not produce
  coverage for all configured source files; previously the run could raise
  `CoverageError` even though a fallback was available
- Coverage formatter specs now honor `HENITAI_REPORTS_DIR`, so the baseline
  coverage bootstrap no longer fails when the suite runs under the mutation
  runner's configured reports directory

### Changed

- `ScenarioExecutionResult.build` factory method consolidates status and
  exit-status derivation that was previously spread across `Integration`,
  reducing the mutation surface of the value object

## [0.1.3] - 2026-04-13

### Added

- Four new mutation operators: `UnaryOperator` (negates boolean and numeric
  unary expressions), `UpdateOperator` (swaps `+=`/`-=`/`*=` and targets
  compound-assignment nodes), `RegexMutator` (replaces regex literals with
  never-match and always-match equivalents), and `MethodChainUnwrap` (removes
  one step from a method chain to expose intermediate values)
- `AvailableCpuCount`: container-aware CPU detection via cgroup v1/v2 and
  cpuset files; the execution engine uses this to cap the default worker count
  to the number of CPUs actually available to the process
- `PerTestCoverageSelector`: narrows the candidate test set for each mutant
  using per-test line-coverage data, reducing the number of processes forked
  for targeted runs
- `CoverageReportReader`: dedicated reader for `.resultset.json` and
  `henitai_per_test.json`, giving `StaticFilter` and `PerTestCoverageSelector`
  a single, tested JSON-parsing seam
- Equivalence detection now covers logical identity patterns: `false || x`,
  `x || false`, `true && x`, `x && true` are suppressed as equivalent mutants

### Changed

- Per-line mutation cap (`max_mutants_per_line`) removed from the generator,
  configuration schema, and validator — see ADR-08. All syntactically valid
  mutations on a line are now generated unconditionally
- Default execution mode switched to linear (single-worker) as the
  conservative, predictable baseline; parallel mode is still available via
  configuration
- `ParallelExecutionRunner` and `RspecProcessRunner` extracted from
  `ExecutionEngine` and `Integration::Rspec` respectively, separating
  orchestration concerns from integration concerns
- `wait_with_timeout`, `cleanup_process_group`, and `reap_child` promoted to
  public helpers on `Integration::Base` so `RspecProcessRunner` can call them
  without reflection

### Performance

- Coverage bootstrap freshness check: the baseline RSpec run is skipped when
  `.resultset.json` is newer than every watched source and test file,
  eliminating ~83 % of bootstrap wall time on repeated runs within a session
- Overlapped bootstrap: the baseline run starts in a background thread
  immediately after subject resolution and runs concurrently with mutant
  generation; only Gate 3 (StaticFilter) blocks on completion
- Subject-scoped bootstrap: for targeted runs (`--since` / explicit subjects),
  only the tests that cover the selected subjects are bootstrapped; falls back
  to the full suite when the scoped set is empty
- Automatic retry of the full bootstrap when a scoped bootstrap yields no
  coverage candidates for a targeted run
- `SourceParser` parse cache: each source file is parsed at most once per
  pipeline run, removing duplicate parse calls between `SubjectResolver` and
  `MutantGenerator`
- `StaticFilter` path cache: `File.realpath` is called at most once per unique
  path per filter invocation
- `MutantGenerator::SubjectVisitor`: subject range boundaries are pre-computed
  at visitor construction time, eliminating one `Range` allocation per visited
  AST node

### Fixed

- Mutant child processes now run in isolated process groups (`setpgid`);
  `cleanup_process_group` sends `SIGTERM` to the entire group on timeout or
  error, preventing orphaned subprocesses
- Pipeline error handling hardened across `CoverageBootstrapper`,
  `ExecutionEngine`, `Runner`, and `SubjectResolver`: errors are surfaced
  with a structured result instead of being swallowed silently
- Report score thresholds now reflect the final aggregated result correctly
- Three regressions introduced during the performance work resolved (path
  normalisation, scoped bootstrap fallback, overlapped thread join order)
- RBS/Steep signatures updated for bootstrap options, integration helpers,
  result types, and the new operators

## [0.1.2] - 2026-04-07

### Added

- Method coverage is now enabled in both RSpec and Minitest bootstraps, and
  the static filter merges method-level coverage into the line map

### Fixed

- Coverage baseline regeneration now happens on every `henitai run`, so stale
  coverage state does not leak between runs
- Coverage handling now accepts symbol-keyed `Coverage.peek_result` output and
  canonicalizes source file keys in `henitai_per_test.json`
- Integration child processes isolate stdio correctly, and the integration
  pause signature was restored so captured output stays stable
- Coverage checks now consider the full mutant line range instead of only the
  starting line
- `Henitai::Mutant::Activator` now rewrites heredoc-backed method bodies from
  source slices instead of unparsing the whole body, eliminating timeouts on
  HTML reporter mutants
- `henitai run -v` now stops before the run pipeline starts

## [0.1.1] - 2026-04-03

### Added

- Minitest integration for Rails projects: injects SimpleCov for coverage
  collection, sets `RAILS_ENV=test` and `PARALLEL_WORKERS=1` in the baseline
  subprocess, preloads `config/environment.rb` before mutant activation, adds
  `test/` to `$LOAD_PATH` before forking, and excludes `test/system/` by default
- `simplecov` runtime dependency (required by the Minitest integration)

### Fixed

- `rspec/core` was unconditionally required at load time, causing a `LoadError`
  in projects that do not have RSpec installed — now loaded lazily only when the
  RSpec integration is used
- Coverage path normalisation now uses `File.realpath` so symlinked temp
  directories on macOS no longer cause false no-coverage results

## [0.1.0] - 2026-03-01

### Added

- Initial gem scaffold with Ruby 4.0.2 support
- Dev Container configuration (official `ruby:4.0.2-alpine` base image, Codex CLI preinstalled)
- CI pipeline (RuboCop + RSpec + incremental mutation testing on PRs)
- `.henitai.yml` configuration schema
- Module structure: `Configuration`, `Subject`, `Mutant`, `Operator`, `Runner`, `Reporter`, `Integration`, `Result`
- CLI critical path: `henitai run` now executes the full pipeline, supports `--since`, returns CI-friendly exit codes, and `henitai version` prints `Henitai::VERSION`
- RSpec per-test coverage output: `henitai/coverage_formatter` now writes `coverage/henitai_per_test.json`

[Unreleased]: https://github.com/martinotten/henitai/compare/v0.7.0...HEAD
[0.7.0]: https://github.com/martinotten/henitai/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/martinotten/henitai/compare/v0.5.3...v0.6.0
[0.5.3]: https://github.com/martinotten/henitai/compare/v0.5.2...v0.5.3
[0.5.2]: https://github.com/martinotten/henitai/compare/v0.5.1...v0.5.2
[0.5.1]: https://github.com/martinotten/henitai/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/martinotten/henitai/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/martinotten/henitai/compare/v0.3.1...v0.4.0
[0.3.1]: https://github.com/martinotten/henitai/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/martinotten/henitai/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/martinotten/henitai/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/martinotten/henitai/compare/v0.1.10...v0.2.0
[0.1.10]: https://github.com/martinotten/henitai/compare/v0.1.9...v0.1.10
[0.1.9]: https://github.com/martinotten/henitai/compare/v0.1.8...v0.1.9
[0.1.8]: https://github.com/martinotten/henitai/compare/v0.1.7...v0.1.8
[0.1.7]: https://github.com/martinotten/henitai/compare/v0.1.6...v0.1.7
[0.1.6]: https://github.com/martinotten/henitai/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/martinotten/henitai/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/martinotten/henitai/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/martinotten/henitai/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/martinotten/henitai/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/martinotten/henitai/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/martinotten/henitai/releases/tag/v0.1.0
