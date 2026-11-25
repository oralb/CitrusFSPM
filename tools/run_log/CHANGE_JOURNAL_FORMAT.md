# Execution command and change journal, version1

`run_logged.jl` is a thin Julia companion to `run.jl`. It
records what was requested and separately verifies what Julia reported. It does
not replace model equations, remove guards, select a physiological coefficient,
or treat an LLM's description as evidence that a calculation ran.

## Commands

Run from the source root. These commands use the included 48-hour sample. Install the pinned packages before checking or running. Plan mode uses standard libraries.

```sh
# Prepare intent and portable command ONLY. No input check or calculation runs.
julia +1.12.7 --startup-file=no run_logged.jl \
  --mode plan --log-dir runs/logs/plan_001 \
  --journal tools/run_log/change_journal_example.toml -- \
  --weather data/samples/namwon_2015-01-01_48h.csv \
  --start-date 2015-01-01 --days 2 --rays 96 --threads 4 --output runs/two_days

# Explicit input check. This does not authorize or start a crop calculation.
julia +1.12.7 --startup-file=no run_logged.jl \
  --mode check --log-dir runs/logs/check_001 \
  --journal tools/run_log/change_journal_example.toml -- \
  --weather data/samples/namwon_2015-01-01_48h.csv \
  --start-date 2015-01-01 --days 2 --rays 96 --threads 4 --output runs/two_days

# Execute only when the user requests the calculation.
julia +1.12.7 --startup-file=no run_logged.jl \
  --mode run --log-dir runs/logs/run_001 \
  --journal tools/run_log/change_journal_example.toml -- \
  --weather data/samples/namwon_2015-01-01_48h.csv \
  --start-date 2015-01-01 --days 2 --rays 96 --threads 4 --output runs/two_days
```

`--mode plan` is the default. Every invocation requires a **new log directory**.
Keep it outside the model output directory. Run/export/resume require explicit
`--output`; no output name is guessed. Existing CLI flags go after the `--`
separator. The journal is optional. If using a directly installed Julia binary,
replace `julia +1.12.7` with that Julia1.12.7 executable.

`--check-inputs` after the separator always remains an input check, even with
`--mode run`. Check mode rejects export requests. The wrapper rejects explicit
`--light-source` together with `--light-csv` and rejects irrelevant simulation
flags in an export-only request. It does not silently turn an ignored flag into
an applied setting. The original runtime/Manifest check remains authoritative.

## Journal schema

The supplied TOML contains `schema_version=1`, a nonempty `title`, `author`, and
`recorded_at_utc` (ISO UTC, ending in `Z`). Optional `baseline_cli_sha256` pins the
specific CLI source that the author reviewed. All listed changes use strings:

```toml
[[changes]]
option = "days"             # No leading --.
expected_default = "1461"
requested = "2"
reason = "Use the included two-day fixture for a numerical smoke test."
```

Every listed option must be present in the actual command, its requested value
must match exactly, and its expected default must match the current CLI. A stale
default, duplicate entry, missing command flag, or conflicting value fails before
execution. The journal can describe a subset of supplied settings; unprovided
reasons remain `NOT_PROVIDED`, never fabricated. All options, defaults, explicit
values, units and applicability are recorded automatically in `request.toml`.
Date/year duration options are resolved to a requested exclusive endpoint;
they are not represented as an observed result.

Unsupported physiology belongs in a separate **non-executable proposal**:

```toml
[[proposals]]
id = "candidate-review"
description = "Describe the proposed mechanism or coefficient here."
reason = "Explain which evidence or decision is still needed."
status = "PENDING_NOT_EXECUTABLE"
```

Proposals do not alter any command, become an approval, or bypass validation.
Unknown CLI flags still fail. A journal cannot supply applied values or success
status. LLM-generated text should remain a plan until the user requests a check
or run; creating the journal or command is not that authorization.

## Records and states

| Artifact | Meaning |
|---|---|
| `request.toml` | Immutable original arguments, declared defaults, request-derived expectations, changes/reasons/units, author timestamp, software/runtime/source hashes and input hashes available when recorded. |
| `portable_command.toml` | Authoritative argument vector plus POSIX/PowerShell command templates. Replace the new-log placeholder and confirm paths; the text never executes itself. |
| `supplied_change_journal.toml` | Unchanged copy of the optional intent journal. |
| `status_events/NNNN.toml` | Append-only, UTC-timestamped lifecycle events. |
| `status.toml` | Atomic current lifecycle state for this invocation only. |
| `executed_command.toml` | Exact subprocess executable, arguments and working directory, when execution was explicitly selected. |
| `stdout.log`, `stderr.log` | Original child output, including errors. |
| `applied_options.toml` | Options observed from a successful Julia check or verified completed run; never generated by plan mode. |
| `requested_vs_applied.toml` | Verified comparison and its observation scope; original `--threads auto` remains in the request while actual thread count comes from Julia. |

`VERSION` identifies a distributed release when present. In the source tree the
model's Project version is a labelled fallback; CLI, companion and Manifest
hashes identify the specific code. The wrapper reads literal defaults from the
existing CLI source. Declared defaults and request interpretations are explicitly
distinct from runtime observations.

Lifecycle states are `PENDING`, `RUNNING_CHECK`, `RUNNING_SIMULATION`,
`RUNNING_EXPORT`, `CHECK_PASSED`, `RUN_COMPLETE`, `EXPORT_GENERATED`, `FAILED`, and
`FAILED_VERIFICATION`. A pending plan has not run anything. A check verifies
input coverage/settings only, not crop completion or resume-checkpoint
compatibility. An interrupted process may leave a RUNNING state: its final
outcome is unknown, not completed. Use a new log for a later invocation.

`RUN_COMPLETE` requires child exit0, matching applied options and run receipt,
the requested physical/calendar endpoint and checkpoint interval, and required
CSV/viewer files. The observed checkpoint interval is retained in the final
status event; input-check output alone cannot establish that a run used it.
An exit0 without these witnesses becomes `FAILED_VERIFICATION`. A nonzero exit
remains `FAILED` even when a partial viewer or an earlier simulation receipt
exists. Failure records retain available output hashes and any saved options,
with an explicit warning that an unsuccessful resume's options may belong to
the previous invocation. `EXPORT_GENERATED` means display files were generated;
it does not mean a crop run or browser validation occurred.

Neither numerical success nor a completed log is biological validation.
The interactive CLI uses raw weather by default and separately defaults
`--fruit-saturation-pressure` to `ashrae_hyland_wexler`. An explicit
`fishman_1998` request selects the original approximation and its domain guard.
The logger records this choice and compares `fruit_saturation_pressure_model`
with the observed check/run output; a missing or different applied model fails
verification. It does not silently change weather, physiology or guard policy.
See [temperature provenance](../../evidence/fruit_temperature_provenance.toml). A change of
version, sources or pressure option requires a new run, not reuse of an older
checkpoint. The journal schema remains version1; a new supported option is an
additional named setting, not a different record format.
