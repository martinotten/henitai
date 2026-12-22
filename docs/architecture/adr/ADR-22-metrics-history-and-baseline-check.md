# ADR-22: Metrics History and a Baseline Check Next to the Fixed Threshold

Status: accepted (2026-12-22)

## Context

ADR-21 removes the per-mutant history. What remains useful is smaller: how the
numbers of a file and of the repository develop.

The only quality gate is a global threshold on MS. It has two weaknesses:

- A legacy project far below the limit cannot use it, and a project far above
  it can get worse for a long time unnoticed.
- MS leaves out `NoCoverage`, so deleting tests can raise the gated score
  (REV-02).

## Decision

### 1. Record metrics per file and namespace

An authoritative, unsampled run writes one row per source file and namespace
(the class or module a mutant's subject belongs to) into `henitai.sqlite3`,
but only for rows whose numbers changed. A file rarely holds more than a few
namespaces, and a namespace may span several files, so both are needed:

```text
metrics  recorded_at, git_sha, path, namespace,
         killed, survived, timeout, runtime_error, no_coverage, compile_error
```

Counts are stored, not percentages, so they can be added up for a file, a
namespace, a directory or the repository. A file or namespace that no longer
exists gets a final row of zeros, or the totals would count it forever. The
operator set and henitai version are stored per run, because changing either
breaks comparability.

### 2. Show the trend

The HTML report shows a line chart for the repository, one per file and one
per configured module, drawn as inline SVG without a library. A change of
operator set or version is marked as a break in the line.

### 3. Baseline check: fail when it gets worse

```yaml
baseline:
  file: .henitai-baseline.json
  update_on_improvement: true
  check:
    repo: true
    files: true
    modules:
      - Billing                      # only the class or module Billing
      - Billing*                     # Billing and everything below it
      - source:app/services/**/*.rb  # files, by glob
```

- **Modules** are namespace expressions or, with the prefix `source:`, file
  globs. This is the syntax of the mutant gem's `subjects` setting, so it is
  familiar to Ruby users. The meaning of `source:` differs slightly: mutant
  selects the top-level constants defined in the matching files, henitai the
  files themselves. Namespaces are the recommended form; globs cover
  directories that are not a namespace, such as `app/services` in Rails.
  Expressions are matched by the code that already handles `henitai run
  'Billing*'`, not by a second parser. A module that matches nothing is a
  configuration error, so a typo cannot disable a check. Modules may overlap;
  each is judged on its own.
- The baseline is a **committed file**. It cannot come from the database:
  `reports/` is not committed, so CI would have nothing to compare with. As a
  committed file, accepting a worse result is visible in review.
- It holds one **limit per scope**: one for the repository, one for each file
  and one for each configured module, plus the operator set, henitai
  version and `coverage_criteria`. A limit consists of the counts detected, undetected and timeout.
  Module and repository limits are entries of their own, not sums of file
  limits: files are updated separately, so a sum could describe a state that
  never existed and fail the very run that wrote it.
- *Undetected* is `survived + no_coverage + compile_error`. A mutant henitai
  could not run is not evidence of a good test. Without this, survivors that
  turn into compile errors would look like an improvement. For the same reason,
  a status switched off in `coverage_criteria` counts as undetected.
  *Detection rate* is `detected / (detected + undetected)`.
- A scope (repository, file or module) fails only when its detection rate
  falls **and** its undetected count rises. Either one alone gives false
  alarms: deleting well-tested code lowers the rate, and adding mostly tested
  code raises the count.
- A file without a limit, new or renamed, is judged by its detection rate
  against `thresholds.low`. The mutation score would not do: it ignores
  `NoCoverage`, so one kill and 99 uncovered mutants would score 100 %. A new
  file can pass this and still fail the run, if it pulls the repository or a
  module below its limit.
- A module without a limit, newly configured, passes and gets one. CI does not
  write the file, so every run prints the scopes that have no limit yet.
- Without a baseline file, a full local run creates it. In CI a missing file is
  a configuration error, or the check would pass without checking anything.
- A file without scoreable mutants is treated like a deleted one.
- **Scoped runs such as `--since` check files only**, namely those they mutated
  completely (`completeFiles`). Modules and the repository need results for
  every file, so only an authoritative run checks them; the output says so.
  Even for files a scoped run sees only what it ran: if a change in one file
  weakens the tests of an unchanged file, only a full run notices. Run one
  regularly, for example nightly.
- Sampled runs, or a baseline with another operator set, henitai version or
  `coverage_criteria`, abort with a clear message instead of comparing unlike numbers.
- A failing check exits `1` and names each scope with old and new numbers.

### 4. Update the baseline on improvement

With `update_on_improvement: true`, the default, an improvement becomes the
new limit:

- Only an authoritative, unsampled run that passes the check rewrites the
  file.
- Each scope is updated on its own, and only if it **improved**: its detection
  rate is not lower, its undetected count is not higher, and at least one of
  them is better. A file that grew from 80 detected and 20 undetected to 130
  and 25 passes the check but keeps its old limit. Otherwise a later 80 and 25
  would pass too.
- New files and modules get a limit, and limits of deleted files and removed
  modules are dropped. No existing limit is loosened.
- **Timeouts do not count as an improvement.** A timeout can depend on machine
  load, and a slow machine must not set a limit that a fast one cannot meet.
  Timeouts beyond the number in the limit are therefore counted as undetected,
  both when deciding whether a scope improved and in the limit written.
  - The limit stores the smaller of the old and new number of timeouts, so
    repeating a run changes nothing.
  - A run that passes lowers this number even if nothing else improved. An
    unused allowance would otherwise let later timeouts pass as kills.
  - A first limit, and one written by `henitai baseline`, takes the timeouts as
    measured.
- **Invariant:** a run that updates the baseline passes against the new one
  with the same result. The implementation covers this with a property test.
- **CI never writes the file** (`CI` is set). It would be lost with the
  checkout. The run prints that the baseline can be updated and how.
- `henitai baseline` writes the current state. It is the only way to loosen a
  limit, and the only way to raise one with `update_on_improvement: false`.

The change is committed like any other, so a review sees every new limit.

The global threshold stays and works as before. Without a `baseline` section
nothing changes.

### 5. `Billing` means only `Billing`

Today `Billing` and `Billing*` both match everything below `Billing`. A user
cannot select a class without its nested classes, and the `*` has no effect.
This changes for modules above and for `henitai run` alike, since both use the
same matcher:

| Pattern | Matches |
|---|---|
| `Billing` | methods of `Billing` itself, in every file that reopens it |
| `Billing*` | `Billing` and everything below it, but not `BillingReport` |

The mutant gem makes the same distinction.

The README and the CLI help only ever show the form with `*`, so few users
should be affected. Still, this is a breaking change that would otherwise go unnoticed,
because `henitai run Billing` would simply test less. So when an exact pattern
leaves out nested namespaces, henitai says so: `Billing matches only Billing
itself; use 'Billing*' to include 12 nested classes and modules`. This also
covers a plain namespace module that has no methods of its own and matches
nothing.

## Execution paths

None added. The check evaluates a finished result.

## Rejected alternatives

- **Compare with the previous run in the database.** Not available in CI, and
  many small losses would each pass.
- **Accept losses automatically.** Only improvements are taken over.
- **Update only on request.** Vitest's comparable `thresholds.autoUpdate` is
  off by default. Here, forgotten updates would let a file fall back to its
  old level unnoticed, so it is on, and can be switched off.
- **Namespaces only, or globs only.** Namespaces miss directories such as
  `app/services`; globs miss a class that is spread over several files.
- **A fixed threshold per file.** Someone would have to maintain a number for
  every file.

## Consequences

- A project can start with the check at any score.
- The baseline must be renewed after an upgrade or a change of operator set.
- A teammate can merge a loss by committing a new baseline. That is
  deliberate.
- Local full runs can change `.henitai-baseline.json`, which shows up in `git
  status`.
- In CI, the trend chart needs `reports/henitai.sqlite3` to be cached; the
  baseline check does not.

## Implementation order

After step 1 of ADR-21: exact namespace patterns (section 5), metrics table,
then the baseline check, then the chart.
