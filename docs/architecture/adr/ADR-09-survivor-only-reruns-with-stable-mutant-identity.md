# ADR-09: Survivor-Only Reruns with Stable Mutant Identity

**Status:** Accepted  
**Date:** 2026-04-17

Partly replaced by [ADR-21](ADR-21-verdict-cache-instead-of-history.md): latent mutants are no longer tracked.

## Context

Henitai now supports rerunning only the mutants that survived a prior run.
The feature needs a stable identity that survives ordinary source edits, plus
clear rules for how a partial rerun should behave in reports, history, and CI.

The existing `MutantHistoryStore` already needed a stable SHA-256 mutant ID for
trend persistence. Reusing that identity for survivor reruns keeps the feature
internally consistent and avoids introducing a second matching scheme.

Several trade-offs were considered:

- A dedicated `rerun-survivors` command would make the partial scope obvious,
  but it would duplicate the existing `run` setup and option parsing.
- Scope validation based on file overlap is only a heuristic, but it catches
  the common mistake of pointing at a report from the wrong project without
  adding a heavier dependency or a new query surface.
- A partial rerun score is not directly comparable to a full-run score, so
  threshold-based exit checks are misleading in that mode.

## Decision

Implement survivor reruns as a `henitai run --survivors-from <path>` option and
use the Stryker-compatible JSON report as the source of truth.

Concretely:

- extract the stable identity calculation into `MutantIdentity`
- expose the value as `Mutant#stable_id`
- write `stableId` into the JSON report as a vendor-extension field
- load surviving `stableId` values from a prior JSON report
- validate the loaded report shallowly by checking `schemaVersion` and file
  overlap with the configured includes
- filter the current mutant set to the matching survivor subset before mutant
  execution
- mark the result as `partialRerun` and carry survivor selection metadata
  through `Result`
- skip the `runs` table insert in `MutantHistoryStore` for partial reruns
- make partial reruns exit `0` without evaluating the configured threshold

## Consequences

- survivor reruns stay aligned with the canonical JSON report format
- developer workflows can iterate on surviving mutants without rerunning the
  entire project
- trend analytics remain focused on full runs, not partial reruns
- the architecture accepts a shallow scope check instead of a perfect project
  identity check; that trade-off is documented and intentional
- CI users must read the report metadata, not the exit code alone, to interpret
  partial reruns correctly

## Amendment (Phase D, 2026-10)

- **Complete files replace, partial runs merge.** A non-authoritative run that
  mutated every subject of a file lists it under the top-level `completeFiles`.
  `CanonicalReportMerger` replaces such a file's prior entry wholesale, and
  removes it when the run produced no mutants for it. Other files are merged by
  `stableId`, so stale mutants of changed or deleted code no longer linger.
- **Per-file provenance.** File entries carry `sessionId` and `gitSha`. A file
  merged from several sessions has none. `--survivors-from <canonical report>`
  redirects to the session snapshot only when every file entry carries the
  report's `sessionId`; otherwise the report is used as is.
- **Trend history only for authoritative runs.** `--since`, subject-scoped and
  survivor-rerun results add no `runs` row.
- **Recipe identity.** The history store uses `mutant.stable_id`, which is
  precomputed for recipe stubs, and recipes persist the `replacement` source.
- Survivor reruns no longer skip survivors on a git heuristic; they use the
  reuse rules of ADR-11 (`SurvivorTestFilter` was removed).

## Amendment (report trust boundary)

Survivor reruns always select by stable ID from mutants generated from the
current project. Henitai no longer writes or reads activation recipes. A
companion recipe could supply Ruby source, its lexical owner, and a source
file path, while the Git change check only measured project source drift.
Canonical reports can still select an existing session snapshot, which
provides survivor IDs through the same data-only loader.

## Related Documents

- [Architecture overview](../architecture.md)
- [Survivor-only rerun plan](../../backlog/2026-04-07-survivor-only-rerun.md)
