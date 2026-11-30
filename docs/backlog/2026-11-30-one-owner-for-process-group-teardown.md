# One Owner For Process-Group Teardown

Date: 2026-11-30
Severity: Medium (same concern implemented twice; a fix to one copy silently
misses the other)
Source: coverage batch 2 (`spec/henitai/slot_scheduler/process_control_spec.rb`)
while pinning the EPERM paths. Rule 7 of `CODE_PRINCIPLES.md`: one owner per
concern.

## Summary

"Signal the process group, poll until it is empty, escalate to SIGKILL" exists
in two places with the same poll shape and the same errno handling:

- `Integration::Base#cleanup_process_group` / `#group_members_remain?`
  (`lib/henitai/integration/base.rb`, used by the baseline suite and the
  synchronous wait)
- `SlotScheduler::ProcessControl#tear_down_process_group` /
  `#group_members_remain?` (`lib/henitai/slot_scheduler/process_control.rb`,
  used for mutant children and draining)

A third class, `ForkServer::GroupKiller.kill`, sends a single group signal
(no poll, no escalation); check whether it should call the owner instead.

## Observed behaviour worth deciding on, not changing silently

- EPERM on the existence probe (`kill 0`) counts as "members remain", so every
  teardown of such a group polls the full grace window (10 x 20 ms) and then
  sends a SIGKILL that is refused the same way.
- `reap_pid` swallows `ECHILD`, so a child that did finish can be recorded as
  `forced_outcome || :timeout` when something else already reaped it.

## Proposal

1. Extract one collaborator (for example `ProcessGroupTeardown`) taking the
   kernel seam (`Process.kill`, clock, sleep) as an argument; both call sites
   delegate to it.
2. Until then, keep both covered by one shared contract spec
   (`it_behaves_like`) so they cannot drift.
3. Decide the EPERM semantics once, in the owner.

## Done when

`grep -rn "group_members_remain?" lib` has one definition and the two call
sites share one spec for the signal/poll/escalate sequence.
