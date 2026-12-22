# ADR-21: A Verdict Cache Instead of a Mutation History

Status: proposed (2026-12-22)

Amends ADR-11 (what a verdict's fingerprint covers) and ADR-19 (what a
checkpoint writes). Replaces the latent-mutant history of ADR-09.

## Context

`reports/mutation-history.sqlite3` does two unrelated jobs:

- **Verdict cache.** One status with fingerprints per mutant. It is what
  `--incremental`, `--survivors-from` and resuming an aborted run depend on.
- **Trend history.** Scores per run, a status history and an age per mutant,
  exported to `mutation-history.json`. Nothing in henitai reads it back, no
  user of it is known, and each mutant's history grows with every run.

The cache, the part that matters, has two problems.

**It reuses outdated verdicts.** A verdict is bound to the mutated method and
its covering test files, not to the production code those tests run. With a
stored verdict for `Price#total`, rewriting `Tax.add`, which it calls, still
reuses both `Killed` and `Survived` (REV-01). ADR-11 lists this gap and calls
its fix cheap "because the per-test map already records loaded files". That is
not quite right: the map records lines executed *during a test*. Constants,
class bodies and everything else that runs while a file loads are missing.

**It forgets too much.** `.henitai.yml` is hashed as a whole, so changing
`thresholds` or `reporters` invalidates every verdict.

## Decision

The database is a verdict cache and nothing else.

### 1. Remove the history

- Remove the `runs` and `subject_scans` tables, the status history, the
  first/last-seen and age columns, and `mutation-history.json`.
- `MutantHistoryStore` becomes `VerdictStore`, in `verdict-cache.sqlite3`. The
  old file is not migrated: the henitai version is part of the reuse context,
  so an upgrade invalidates its verdicts anyway. `henitai clean` removes both
  old files.
- Verdicts not confirmed for 90 days are deleted at the end of an
  authoritative run.

### 2. Bind a verdict to the production code its tests run

A verdict is reusable only if all of these are unchanged:

| Input | `Killed` | `Survived` |
|---|---|---|
| Source of the mutated method | yes | yes |
| Test files | the killing test file | the full covering set, compared with the live map (as today) |
| Production files those tests reach, by content | yes | yes |
| Load-time code of all configured sources | yes | yes |
| Reuse context | yes | yes |

- **Only the killing test counts for `Killed`.** If that test and everything
  it reaches are unchanged, it still fails, whatever the others do. This keeps
  a broad integration test that merely covers a mutant from invalidating its
  kill. Without a known killing test, all covering tests count.
- **Files reached** come from the per-test map
  (`PerTestCoverage#source_files_covered_by`). A missing or stale map means
  the verdict is not cached.
- **Load-time code** is a file's syntax tree without its method bodies, plus
  its magic comments. Its hash over all configured sources joins the reuse
  context. Changing a constant, a class body, a `scope` or a method signature
  therefore invalidates everything; changing a method body does not.
- **Methods that run while the application boots** (`RATES = build_rates`)
  count as load-time code. The collector records a coverage snapshot when the
  first test starts, which identifies them.
- `ExecutionProvenance` (ADR-19) also checks the reached production files
  before a verdict is stored.

### 3. Hash settings, not the config file

`.henitai.yml` leaves `DEPENDENCY_GLOBS`. `ReuseContext` lists the settings
that can change a verdict: `integration`, `operators`, `test_excludes`,
`coverage_criteria`, `control_runs`, `fork_server`, the timeout settings and
the flaky-test settings. Reporters, thresholds, `jobs`, sampling, includes and
`ignore_patterns` do not count: they select mutants or present results. A spec
requires every setting to be classified, so a new one cannot be forgotten.

### 4. Schema

```text
verdicts    mutant_id (PK), status, subject_hash, context_hash,
            input_set_id, confirmed_at
input_sets  input_set_id, path, kind (test | source), content_hash
            PK (input_set_id, path)
```

The ID of an input set is the hash of its content, so mutants with the same
inputs share one set. The filter loads all verdicts and hashes each file once
per run, instead of opening the database once per mutant (REV-10).

This also lets `--incremental` say why a mutant runs again, for example
`40 mutants re-executed: lib/tax.rb changed`.

## What stays unproven

The README will name these cases instead of promising that reuse "never
happens on doubt". `--force` bypasses reuse.

- **Files reached only by the mutant.** A mutation can send a test down a path
  the baseline never took. Such a file is not in the map, so changing it does
  not invalidate the verdict. Closing this needs coverage inside every mutant
  child, which costs run time. Measure before deciding.
- **Files outside the map:** templates, YAML, locales, the database schema.
  Follow-up: let users add their own dependency globs.
- **Methods run while a file is loaded lazily** during a test. Only the test
  that triggered the load is known to depend on them.
- Test order, environment variables and time, as in ADR-11.

## Execution paths

No new mode or option. `HistoryCheckpointer` and the end-of-run write keep
sharing one writer; `--incremental` and `--survivors-from` keep sharing
`IncrementalFilter`.

## Rejected alternatives

- **Keep the history and build `henitai stats trend` on it.** No known need.
  The more useful `stats operators` reads `mutation-report.json` and is not
  affected.
- **Replace SQLite with a JSON-lines file.** It would drop a native dependency
  and the locking, but crash-safe batches, updates and compaction would have
  to be rebuilt.
- **Invalidate everything on any source change.** Sound, but useless for the
  normal edit-and-rerun loop.
- **Hash whole files for every covering test, without the load-time rule.**
  Misses a constant read by a test that runs no line of the file defining it.

## Consequences

- Fewer verdicts are reused, most noticeably survivors covered by broad
  integration tests. Correctness takes precedence.
- Breaking: `mutation-history.json` and `mutation-history.sqlite3` disappear,
  and henitai no longer tracks latent mutants.
- The first run after the upgrade starts with an empty cache.
- The per-test map now decides `Killed` reuse too. Without it, nothing is
  cached.

## Implementation order

1. Remove the history; rename the store.
2. Extend `rake oracle:reuse` with edits that must invalidate verdicts: a
   called method, a constant in another file, and a boot-time method. They
   fail before step 3.
3. Input sets and load-time code.
4. Settings instead of the config file; an oracle edit of `thresholds` that
   must keep every verdict.
5. Measure the reuse rate on a real project. Only then decide on several
   verdicts per mutant (branch switches) and on running the known killing test
   first.

## Related documents

- [ADR-09](ADR-09-survivor-only-reruns-with-stable-mutant-identity.md)
- [ADR-11](ADR-11-verdict-reuse-fingerprints-over-git-scoping.md)
- [ADR-19](ADR-19-resumable-runs-via-history-checkpoints.md)
