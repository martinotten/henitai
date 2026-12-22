# ADR-22: Metrics History and a Ratchet Instead of Only a Fixed Threshold

Status: proposed (2026-12-22)

## Context

ADR-21 removes the per-mutant history. What remains useful is smaller: how the
numbers of a file and of the repository develop.

The only quality gate is a global threshold on MS. It has two weaknesses:

- A legacy project far below the limit cannot use it, and a project far above
  it can get worse for a long time unnoticed.
- MS leaves out `NoCoverage`, so deleting tests can raise the gated score
  (REV-02).

## Decision

### 1. Record metrics per file

An authoritative, unsampled run writes one row per source file into
`henitai.sqlite3`, but only for files whose numbers changed:

```text
metrics  recorded_at, git_sha, path,
         killed, survived, timeout, runtime_error, no_coverage, compile_error
```

Counts are stored, not percentages, so they can be added up for a directory or
the repository. The operator set and henitai version are stored per run, because
changing either breaks comparability.

### 2. Show the trend

The HTML report shows a line chart for the repository and one per file, drawn
as inline SVG without a library. A change of operator set or version is marked
as a break in the line.

### 3. Ratchet: fail when it gets worse

```yaml
ratchet:
  baseline: .henitai-baseline.json
  scopes:
    - repo
    - file
    - "lib/billing/**"   # a module: its files added up
```

- The baseline is a **committed file**, written only by `henitai baseline`. It
  cannot come from the database: `reports/` is not committed, so CI would have
  nothing to compare with. As a committed file, accepting a worse result is
  visible in review.
- *Undetected* is `survived + no_coverage`. *Detection rate* is
  `detected / (detected + undetected)`, with the detected statuses of
  `coverage_criteria`.
- A scope fails only when its detection rate falls **and** its undetected count
  rises. Either one alone gives false alarms: deleting well-tested code lowers
  the rate, and adding mostly tested code raises the count.
- A file missing from the baseline, new or renamed, is judged by
  `thresholds.low`.
- Scoped runs such as `--since` judge only the files they mutated completely
  (`completeFiles`), never `repo` or a module.
- Sampled runs, or a baseline with another operator set or henitai version,
  abort with a clear message instead of comparing unlike numbers.
- A failing ratchet exits `1` and names each scope with old and new numbers.

The global threshold stays and works as before. Without a `ratchet` section
nothing changes.

## Execution paths

None added. The ratchet evaluates a finished result.

## Rejected alternatives

- **Compare with the previous run in the database.** Not available in CI, and
  many small losses would each pass.
- **Update the baseline automatically.** It would accept losses silently.
- **A fixed threshold per file.** Someone would have to maintain a number for
  every file.

## Consequences

- A project can start with the ratchet at any score.
- The baseline must be renewed after an upgrade or a change of operator set.
- A teammate can merge a loss by committing a new baseline. That is deliberate.
- In CI, the trend chart needs `reports/henitai.sqlite3` to be cached; the
  ratchet does not.

## Implementation order

After step 1 of ADR-21: metrics table, then the ratchet, then the chart.
