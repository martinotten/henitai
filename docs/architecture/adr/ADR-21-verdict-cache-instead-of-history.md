# ADR-21: A Verdict Cache Instead of a Mutation History

Status: accepted (2026-12-22)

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

The database is a verdict cache. Next to it, it holds only the small metrics
history of ADR-22.

### 1. Remove the history

- Remove the `runs` and `subject_scans` tables, the status history, the
  first/last-seen and age columns, and `mutation-history.json`. Latent mutants
  are no longer tracked; trends per file and for the repository replace them
  (ADR-22).
- `MutantHistoryStore` becomes `VerdictStore`, in `henitai.sqlite3`, and
  `HistoryCheckpointer` becomes `VerdictCheckpointer`. The
  old file is not migrated: the henitai version is part of the reuse context,
  so an upgrade invalidates its verdicts anyway. `henitai clean` removes both
  old files.
- A mutant has a row only while its latest verdict is reusable.
- Verdicts not confirmed for 90 days are deleted at the end of an
  authoritative run. A cache hit counts as confirmation.

### 2. Bind a verdict to the production code its tests run

A verdict is reusable only if all of these are unchanged:

| Input | `Killed` | `Survived` |
|---|---|---|
| Source of the mutated method | yes | yes |
| Test files | the killing test file | the full covering set, compared with the live map (as today) |
| Production files the mutant's run reached | yes | yes |
| Load-time code those files and tests depend on | yes | yes |
| The set of files that load-time code comes from, compared with the live set | yes | yes |
| Reuse context | yes | yes |

- **Only the killing test counts for `Killed`.** If that test and everything
  it reaches are unchanged, it still fails, whatever the others do. Without a
  known killing test, all selected tests count.
- **Files reached are recorded in the mutant's own process**, with
  `Coverage.setup(oneshot_lines: true)`, not taken from the baseline map. A
  mutation can send a test into a file the baseline never touched, and only the
  child sees that. Coverage is cleared after boot, so a file that is merely
  loaded does not count as reached. A file loaded lazily during a test does.
- **Methods that run during boot** (`RATES = build_rates`) count as reached by
  every verdict.
- **Load-time code** is a file's syntax tree without its method bodies, plus
  its magic comments: constants, class bodies, `validates`, method signatures.
  Ruby runs it once while loading, so coverage cannot tell which test depends
  on it. Names can: a verdict depends on the load-time code of every file that
  defines a constant named in its test files, their helpers or the files it
  reached, and on the files named by *that* load-time code in turn. Names are
  matched by their last segment, which includes too many files rather than too
  few.
- **The set of defining files is recomputed on every run** and must equal the
  stored one; hashing only the stored paths is not enough. Otherwise a new
  `lib/tax_patch.rb` that reopens `Tax` and redefines `add` would change the
  behaviour while every stored file stays the same. The same holds for an
  existing file that starts to define `Tax`. Once the stored hashes match, the
  names are read again from all stored files: tests, their helpers, reached
  files and the load-time code of the defining files. An index of which file
  defines which constant turns them into the live set. The index covers all
  Ruby files of the project, not only those in `includes`.
- `ExecutionProvenance` (ADR-19) also checks these files before a verdict is
  stored. A child that reports no coverage yields no cached verdict.

#### Measurements (2026-12-22)

*Recording reached files.* Simulated child on Ruby 3.3.6: fork, load `rdoc`,
`optparse` and `csv` (198 files), run a pure-Ruby workload, medians.

| Run | No coverage | `lines` | `oneshot_lines` |
|---|---|---|---|
| short (15 runs) | 878 ms | +27 % | +1 % |
| long (7 runs) | 4348 ms | +34 % | +1 % |

This was not a henitai run and not a Rails application, which loads far more
code. Repeat it in step 3 on the oracle corpus and the Rails smoke application.

*Invalidating by load-time code.* 228 of the 253 non-merge commits that
changed a Ruby file in `lib` (other than `version.rb`) changed load-time code. A first draft let any such change invalidate every
verdict. Share of spec files affected per commit, last 60 commits touching
`lib`, estimated from constant names:

| Rule | Median | Mean |
|---|---|---|
| any load-time change invalidates everything (first draft) | 100 % | 95 % |
| this decision, lower bound (files named by the spec) | 28 % | 26 % |
| this decision, upper bound (everything reachable by name) | 53 % | 59 % |

A commit is coarser than one edit, and this is one repository.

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
input_sets  input_set_id, path, kind (see below), content_hash
            PK (input_set_id, path, kind)
```

`kind` is `test`, `reached` or `load_time`. Helpers that a test file loads are
stored as `test`, unless the reuse context already covers them. The `load_time` rows are the stored
set of defining files that section 2 compares with the live one; their hash
covers load-time code only.

The ID of an input set is the hash of its content, so mutants with the same
inputs share one set. The filter loads all verdicts and hashes each file once
per run, instead of opening the database once per mutant (REV-10).

This also lets `--incremental` say why a mutant runs again, for example
`40 mutants re-executed: lib/tax.rb changed`.

## What stays unproven

The README will name these cases instead of promising that reuse "never
happens on doubt". `--force` bypasses reuse.

- **Load-time code used without its constant name**, for example through
  `const_get`, a class that reopens another library's class, or a Rails
  association such as `has_many :orders`. For Rails, symbols and strings that
  camelize to a known class count as names too. A file that defines no constant
  of its own, such as an initializer, joins the reuse context. Test files do
  not, although most define no constant; the `test` rows cover them.
- **Files that are not Ruby:** templates, YAML, locales, the database schema.
  Follow-up: let users add their own dependency globs.
- Test order, environment variables and time, as in ADR-11.

## Execution paths

No new mode or option. `VerdictCheckpointer` and the end-of-run write keep
sharing one writer; `--incremental` and `--survivors-from` keep sharing
`IncrementalFilter`.

## Rejected alternatives

- **Keep the history and build `henitai stats trend` on it.** No known need.
  The proposed `stats operators` would read `mutation-report.json` and is not
  affected.
- **Replace SQLite with a JSON-lines file.** It would drop a native dependency
  and the locking, but crash-safe batches, updates and compaction would have
  to be rebuilt.
- **Invalidate everything on any source change.** Sound, but useless for the
  normal edit-and-rerun loop.
- **Invalidate everything on any load-time change.** Simple and stricter, but
  see the measurements: the cache would be empty after almost every commit.
- **Use reached files only, without the load-time rule.** Misses a constant, or
  a `validates` line in a model without methods, because no test runs a line of
  that file.
- **Take reached files from the baseline map.** No cost at all, but it misses
  files reached only because of the mutation, and the measured cost of closing
  that gap is small.

## Consequences

- Fewer verdicts are reused, most noticeably survivors covered by broad
  integration tests. Correctness takes precedence.
- Breaking: `mutation-history.json` and `mutation-history.sqlite3` disappear,
  and henitai no longer tracks latent mutants.
- Every mutant child runs with coverage enabled.
- The first run after the upgrade starts with an empty cache.

## Implementation order

1. Remove the history; rename the store. (done)
2. Extend `rake oracle:reuse` with edits that must invalidate verdicts: a
   called method, a constant in another file, a boot-time method, a file
   that only the mutant reaches, and a new file that reopens a class. They fail before step 3.
3. Record reached files in the child; input sets and load-time code. Repeat the
   cost measurement; if a real run slows down by more than 5 %, reconsider.
4. Settings instead of the config file; an oracle edit of `thresholds` that
   must keep every verdict.
5. Measure the reuse rate on a real project. Only then decide on several
   verdicts per mutant (branch switches) and on running the known killing test
   first.

## Related documents

- [ADR-09](ADR-09-survivor-only-reruns-with-stable-mutant-identity.md)
- [ADR-11](ADR-11-verdict-reuse-fingerprints-over-git-scoping.md)
- [ADR-19](ADR-19-resumable-runs-via-history-checkpoints.md)
