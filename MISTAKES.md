# Mistakes

What went wrong, why, and what stops it recurring. Newest first.

## 2026-11-12 — Two mutant execution drivers grew side by side

**What happened.** While sizing the Ruby/Rails compatibility matrix it turned
out that mutants run through two drivers: a synchronous one for `jobs: 1`
(`ExecutionEngine#run_linear`, `Integration::Base#wait_with_timeout`,
`FlakyMutantRetrier`) and the event-loop `SlotScheduler` for `jobs > 1`
(with its own timeouts and `RetryPolicy`). The fork server (ADR-15) was then
built once per driver (`MutantRunner#run_mutant` vs. `#spawn_mutant` +
`ForkServer::Runtime`). `jobs > 1` even falls back to the synchronous driver
when only one mutant is pending. Result: four execution modes that each need
end-to-end testing, two retry implementations, and signal traps in only one
of them — while `AGENTS.md` stated that `SlotScheduler` owns timeouts and
reaping.

**Root cause.** Parallel execution was added as a second driver next to the
linear one instead of treating `jobs: 1` as a scheduler with one slot.
Every later feature then followed the existing shape and was implemented per
driver. No rule asked whether a new path duplicates an owned concern, and
ADRs did not have to state how many code paths an option adds.

**Prevention.** `CODE_PRINCIPLES.md` design rules 7–9 (one owner per
concern, vary only the difference, quantities are not modes);
"No Parallel Implementations" in `AGENTS.md` (binding ownership statements,
search for an existing owner first, unify before implementing a feature
twice, shared contract specs when unification is postponed, review
findings); ADRs that add a mode carry an Execution paths section. The
existing duplication is
`docs/backlog/2026-11-12-unify-execution-paths-on-slot-scheduler.md`.

## 2026-10-18 — A full RSpec run left a partial coverage result

**What happened.** After a full `bundle exec rspec`, `coverage/.resultset.json`
held only ~25 lib files under two command names (`"RSpec"` and
`"Unknown Test Framework"`). Line coverage read about 69 %, and clearly
executed code such as `Henitai::Mutant#initialize` showed as missed.

**Root cause.** Three separate issues combined:
1. The parent RSpec process never wrote its own coverage at exit because
   `SimpleCov.external_at_exit` was flipped to `true` in-process during the
   suite: `MinitestTestRunner#call` called
   `CoverageRuntimeSuppressors.suppress_simplecov!` directly (invoked in-process
   by `minitest_test_runner_spec.rb`), and `rspec_spec.rb` / `minitest_spec.rb`
   stubbed `Process.fork` to run `MutantRunSupport#run_in_child` in-process
   without stubbing `CoverageRuntimeSuppressors`.
2. Forked child processes in `rspec_process_runner_process_spec.rb` (which
   stubbed `run_in_child` on an `instance_double`, bypassing child SimpleCov
   suppression) and `process_worker_runner_process_spec.rb` exited with
   `Process.exit(0)`, running the parent's inherited SimpleCov `at_exit` hook
   mid-suite and writing the ~20 files loaded at that point under `"RSpec"`.
3. `smoke:integration:dogfood_rspec` ran `ruby -r henitai/rspec_coverage_formatter -e ...`
   in the repo root without isolating `HENITAI_COVERAGE_DIR`; because `$0` was
   `"-e"`, `SimpleCov::CommandGuesser` fell back to `"Unknown Test Framework"`
   and wrote the 25 files loaded by `spec/henitai/cli_spec.rb` into `coverage/`.

**Prevention.** `MinitestTestRunner#call` no longer calls
`suppress_simplecov!` (forked mutant children already suppress coverage in
`MutantRunSupport#run_in_child`). Specs that stub `Process.fork` in-process
stub `CoverageRuntimeSuppressors` alongside `OrphanWatchdog`, and specs that
fork real child processes either suppress SimpleCov or exit with
`Process.exit!`. `DogfoodRspec` isolates `HENITAI_COVERAGE_DIR` and
`HENITAI_REPORTS_DIR` in a temp directory, and
`spec/infra/shared_coverage_process_spec.rb` guards against regressions.

## 2026-10-08 — The dogfood run could not see the activation bugs it was meant to catch

**What happened.** Henitai scores itself, and the dogfood score stayed above
90 %. Meanwhile mutants on user projects were systematically misclassified.
A NameError from loading a subject file whose superclass lives in another
file counted as a kill. So did a lost constant scope, and so did `super` or
`yield` inside `define_method`. On an assertion-free test suite, 0.5.3
reported 130 of 137 mutants as killed.

**Root cause.** The activator evaluates the mutant with a string
`class_eval` inside `Henitai::Mutant::Activator`, so Henitai's own namespace
leaks into constant lookup. In the dogfood run every subject is a
`Henitai::*` constant and Henitai is already loaded in the parent, so both
failure modes are mostly invisible there. Only constants of intermediate
namespaces fail to resolve, for example `ConfigurationValidator::VALID_OPERATORS`
from inside `ConfigurationValidator::Scalars`. Those failures were credited as
kills: Phase A's control runs reclassified 63 of them in the dogfood run. The status of a run was guessed from the
child's exit code, which turns any harness exception into a kill. No test
measured whether a reported kill was caused by the mutation.

**Prevention.** Detected verdicts now need positive evidence (ADR-14): a
fidelity check before execution, an explicit report from the child, and an
unmutated control run. `rake oracle` runs in CI against a corpus outside
Henitai's own namespace, with an assertion-free suite in which every kill is
by construction false. Never treat the dogfood score as evidence of
correctness for user projects: it shares the tool's namespace and load state.

## 2026-08-21 — `git add -A` committed an untracked tool artifact

**What happened.** The release plan said explicitly: "Untracked `.pi/` in the
working tree is an unrelated tool artifact — do not commit it." Several commits
later I staged with `git add -A` and swept `.pi/extensions/rtk.ts` (80 lines of
local agent tooling) into the commit that followed the release commit. Caught
only when asked whether anything was broken, by diffing the branch against the
release commit rather than trusting `git status`.

**Root cause.** `git add -A` stages everything untracked, including the exact
file I had been told to leave alone. `git status` looked clean *afterwards*,
which is the trap: a clean status means nothing is unstaged, not that nothing
wrong is staged.

**Prevention.** Stage explicit paths, not `-A`, whenever the working tree has
untracked files that are not part of the change. Before committing on a release
branch, run `git diff <last-known-good> HEAD --stat` and read the file list —
`git status` cannot show what a previous commit already absorbed. And when a
plan names a file to exclude, gitignore it at that moment instead of relying on
remembering; `.pi/` is now in `.gitignore`.

## 2026-08-21 — A ported spec can be vacuous even though it was green before

**What happened.** The 0.5.0 collaborator extractions moved examples out of
host specs into specs for the new classes. Six of the ported examples proved
nothing once moved, and at least one had proved nothing where it started:

- `LoadedFeatures#normalize`'s `rescue StandardError` — the original example
  used a feature string that matched a candidate *raw*, so `||` short-circuited
  and `#normalize` never ran. The example passed with the rescue deleted, in the
  old code as well as the new.
- `ChildDebugLog#mutant_meta` and `#activation_check` early returns — `#write`
  gates on `enabled?` internally, so an output-only assertion passed with the
  guard removed.
- `ChildDebugLog#write` reading `$stdout` late — `output(...).to_stdout` swaps
  the global *before* the block runs, so the example passed with the stream
  captured at construction, which is the actual bug it was written to prevent.
- `RunnerDependencies#progress_reporter` "passes `full_run` on every call" — the
  stub returned `nil`, and an `||=` memoization re-evaluates on `nil`, so the
  example passed with the method memoized.
- `SourceFileSelection#call` exclude/narrow ordering — I documented the ordering
  as load-bearing. It is not: both stages are filters over the same list and
  they commute. The comment asserted a guarantee that did not exist.

**Root cause.** Green is not evidence that a spec constrains anything. A
passing example proves the code and the assertion agree today, not that the
assertion would notice if the code changed. Short-circuit operators, internally
gated helpers, nil-returning stubs and matchers that mutate global state before
the block runs all produce examples that cannot fail.

**Prevention — falsify every new or moved spec.** Break the implementation on
purpose, one mutation at a time, and confirm the spec goes red. Cheaply:

```sh
cp lib/henitai/thing.rb /tmp/thing.bak
perl -pi -e 's/<the rule>/<a plausible mutation>/' lib/henitai/thing.rb
bundle exec rspec --options /dev/null -r ./spec/spec_helper.rb spec/henitai/thing_spec.rb
cp /tmp/thing.bak lib/henitai/thing.rb
```

`--options /dev/null -r ./spec/spec_helper.rb` skips `.rspec`'s whole-tree
pattern, which makes the loop seconds instead of half a minute.

When a mutation does not go red, decide which it is and say so in writing:

- **A coverage gap** — fix the spec. Assert the *work not done*, not just the
  absent output: "the mutant is never interrogated", "`RSpec.world` is never
  called", "`File.expand_path` is never called".
- **A genuinely equivalent mutation** — record it in the ticket so the survivor
  is not mistaken for a gap later. Two shipped in 0.5.0:
  `SlotDeadline`'s `remaining.positive?` versus `remaining >= 0` (identical at
  the boundary), and `TestFileSelection`'s `key?` versus truthiness (differ only
  for an explicitly-nil resolver no caller produces).
- **A wrong comment** — fix the comment, not the code.

This is the substitute for the per-step mutation-score gate whenever that gate
cannot run.

## 2026-08-21 — A default-on child watchdog trusted primitives the host suite stubs

**What happened.** `OrphanWatchdog` decides it has been orphaned via
`Process.ppid` and `Process.kill(0, pid)`. A mutant child runs the *host
project's own suite*, and henitai's suite stubs `Process.kill` to raise `ESRCH`
in several places. When the watchdog's poll landed inside such an example, it
concluded the parent was dead and called `exit!(2)` — which the scheduler
records as `CompileError`.

Measured on a 1019-mutant dogfood run: two mutants were misreported as
`CompileError` and one as `Timeout`; all three are `Killed`. The watchdog fired
seven times, four of them false positives.

**Root cause.** Any Ruby-level call in code that runs inside the mutant child is
stubbable by the suite under test. A watchdog whose decision depends on such a
call is not measuring the OS, it is measuring the suite.

**Prevention.** Capture the primitive at load time:
`KILL = Process.method(:kill)`, `PPID = Process.method(:ppid)`. A `Method` object
keeps pointing at the original definition after the singleton method is
redefined, so `allow(Process).to receive(:kill)` cannot reach it. Both are now
spec'd directly ("is not fooled by a stubbed `Process.kill`"), and the injection
point moved from a stub to a keyword argument so the error branches stay
testable.

Generally: **anything running inside the mutant child must not depend on
stubbable global state.** The gate cannot catch this — the unit suite is exactly
the thing doing the stubbing. It took an instrumented dogfood run (temporary
`on_orphan` that logged every firing with its mutant id) to see it at all.

## 2026-08-21 — Scoped `henitai run` silently reports zero mutants

**What happened.** The 0.5.0 plan gated every extraction on a scoped mutation
score: capture `henitai run 'Henitai::Thing#*'` before, compare after. Every
scoped run returned `MS n/a`, 0 killed, 0 survived, 0 no-coverage. I first
suspected the `sampling.ratio: 0.05` in `.henitai.yml` and re-ran with sampling
forced to `1.0`; still zero.

**Root cause.** Part 2 of
`docs/backlog/2026-07-08-per-test-coverage-completeness-check.md`, still open:
`reports/henitai_per_test.json` is scope-replacing, not additive, and
`per_test_coverage_ready?` gates on mtime freshness plus mere existence. A
per-test map left by an earlier scoped run reads as fresh and available for a
completely different scope, so the bootstrap is skipped and every mutant is
classified `NoCoverage` — in under a second, with no warning.

**Prevention.** A scoped run that finishes suspiciously fast with an all-`n/a`
summary is not a passing gate, it is a broken one. Either `henitai clean` first
and accept the full bootstrap, or state plainly that the gate could not run and
name the substitute. Do not report an empty result as a pass.

## 2026-08-21 — A new default-on child behavior killed the suite with no output

**What happened.** After wiring `OrphanWatchdog` into the fork site,
`bundle exec ruby bin/verify-process-free-specs` exited 2 with no failure list
and no example summary. The plain `bundle exec rspec` was green.

**Root cause.** `spec/henitai/integration/rspec_spec.rb` and its Minitest
sibling stub `Process.fork` to run the block *in-process* (21 call sites), so
`ChildBootstrap.after_fork!` executed inside the test process with
`parent_pid` set to that process's own pid. `Process.ppid != parent_pid` was
therefore true, the watchdog concluded it had been orphaned, and `exit!(2)`
took RSpec down before it could report anything.

**Prevention.** Any new behavior installed in the fork child has to be checked
against the specs that execute the fork block in-process — grep for
`stub_process_fork` and `allow(Process).to receive(:fork)`. And run the guarded
lane (`bin/verify-process-free-specs`), not only `bundle exec rspec`: only the
guarded lane caught this.

## 2026-08-26 — A teardown spec that asserted the end state, not the timing

**What happened.** The Minitest baseline suite was spawned without
`pgroup: true`, so `cleanup_process_group`'s `Process.kill(:SIGTERM, -pid)`
named a group that never existed, raised `ESRCH`, and cleaned up nothing. The
first process spec written for the fix — spawn a suite that sleeps, force a
timeout, assert the tree is dead afterwards — passed against the *unfixed*
code.

**Root cause.** After the failed kill, `handle_timeout` still calls
`reap_child`, which blocks in `Process.wait` until the suite exits on its own.
By the time `run_suite` returned, the sleeping child and its grandchild had
finished naturally, so "is the tree dead?" was true — 120 seconds late. The
assertion could not tell teardown apart from waiting it out. In the field this
is what left a Rails suite running for twenty more minutes after henitai had
already reported a timeout and quoted a log that kept growing.

**Prevention.** A spec for killing something must assert *when*, not only
*whether*. Measure the elapsed time and bound it well below the point where the
process would have exited by itself. And confirm the red: revert the fix and
watch the spec fail before trusting it — this one passed both ways, and only
the runtime (120s vs 2s) gave it away.

## 2026-10-15 — Visibility restored on the singleton of the singleton

**What happened.** The def-injection activator (ADR-13) read and restored the
visibility of a class method on `target.singleton_class`, but `target_for`
already returns the singleton class for class methods. The lookup therefore
asked the singleton's singleton, found nothing, and every
`private_class_method` became public once its mutant was injected.

**Root cause.** Two helpers each applied the "class method means singleton
class" rule, and the visibility spec only covered an instance method, where
the double application is invisible.

**Prevention.** Apply a target transformation in exactly one place and name
the variable after what it holds. When a behavior has an instance and a class
variant, spec both.

## 2026-12-22 — A flaky oracle that was reporting a real defect

**What happened.** `rake oracle:resume` failed now and then in CI, each time in
a different scenario, with all 134 verdicts appearing at once and no resume
hint. Several runs were simply re-run until they passed.

**Root cause (very likely; the old logs contain no stderr).** The check polls the history database while henitai writes to
it. `MutantHistoryStore` opened SQLite without a busy timeout, so a write that
met a poll raised `SQLite3::BusyException`, and `HistoryCheckpointer` stopped
checkpointing for the rest of the run. Henitai printed that warning, but the
check discarded the interrupted run's stderr.

**Prevention.** An end-to-end check must print the output of the process it
judges. Treat a failure that moves between scenarios but keeps one signature as
one defect, and explain it before re-running the job.
