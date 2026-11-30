# Parse `.rspec` Exclude Patterns Like RSpec

Date: 2026-11-30
Severity: High (unsound test selection: files RSpec never runs can kill mutants)
Source: coverage batch 4; pending example "honours a quoted .rspec exclude
pattern the way RSpec does" in `spec/henitai/integration/rspec_select_tests_spec.rb`.

## Summary

RSpec shell-splits every `.rspec` line and expands comma-separated patterns
into a brace glob. `Integration::Rspec#rspec_exclude_patterns` passes the raw
value to `Dir.glob`, so `--exclude-pattern "spec/fixtures/**/*_spec.rb"` and
comma-separated lists exclude nothing. Henitai then selects spec files RSpec
never runs; an excluded failing spec can turn into a false kill.

Also not read: `~/.rspec`, `.rspec-local`, `--options FILE`, ERB, and
`config.exclude_pattern` set in `spec_helper`.

## Proposal

1. Shell-split each `.rspec` line (`Shellwords`) and expand comma lists the way
   `RSpec::Core::Configuration#file_glob_from` does.
2. Decide whether to read the other option sources or to warn when they exist.
3. Turn the pending example green; add one for the comma-separated form.

## Done when

The pending example passes and is no longer marked `pending`.
