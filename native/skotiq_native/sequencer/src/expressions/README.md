# Sequencer Variable Interpolation Engine

This module powers `${...}` template interpolation across the sequencer.

## Where templates are honoured

| Surface | Field | Behaviour |
| --- | --- | --- |
| `RunScript` | `script_path`, every `arguments[i]` | Interpolated before the child process is spawned. Failures abort the node. |
| `RunScript` | (env vars) | Every catalog variable is exported as `SKOTIQ_<UPPER_SNAKE>` to the child process. Missing data → variable simply not set. |
| `Notification` | `title`, `message` | Interpolated before the notification fires. Failures abort the node. |
| `TakeExposure` | `save_to` | Interpolated per-frame; result is a relative or absolute path (directories created on demand). Default template `${target.name}/${target.name}_${filter}_${frame:04}.fits`: a folder per target under the save path. In a save path, `${frame}` is the next number not yet on disk for that name (in the folder or its Reject folder), so numbering continues across bursts, Smart Exposure visits and resumed runs. |
| All nodes | `name` (display label) | Best-effort interpolation for Run Dashboard / tree labels. Failures fall back to the raw template (non-fatal). |

## Syntax

```
${path}              → resolve "path" using the variable catalog
${path:spec}         → resolve "path" then apply format spec
                       (e.g. ${frame:04}, ${target.alt:.1f})
$${                  → literal "${" (the doubled $ escapes interpolation)
```

Format specs supported:
- `0N` (e.g. `04`) — integer zero-pad to width N.
- `.Nf` (e.g. `.1f`) — fixed-point with N decimal places.

Bare `$` not followed by `{` is a literal `$`. A trailing `${` without `}` is a syntax error.

## Variable catalog

Single source of truth: [`catalog.rs`](./catalog.rs), pinned in
`test_fixtures/interpolation_catalog/catalog.json`. The app's list
(`packages/skotiq_core/lib/src/models/sequence/interpolation_variables.g.dart`) is generated from that file.

## Error handling

Unknown variables produce a typed `InterpolationError::UnknownVariable`. There is no silent fallback to empty string anywhere in the engine. Callers (run_script, notification, expose) translate the error into a hard `NodeStatus::Failure` so the user is forced to fix their template rather than discover hours later that frames were saved with `image__0001.fits` filenames.

For the cosmetic display-name path (Run Dashboard labels), interpolation failure logs at `debug!` and falls back to the raw template — a broken label is annoying but never load-bearing.

## Adding a new variable

1. Append a `VariableEntry { name, description, group, example, supports_format, resolve }` to the catalog in `catalog.rs`; `resolve` reads the value.
2. Regenerate `test_fixtures/interpolation_catalog/catalog.json` with `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_sequencer catalog_fixture`.
3. In `packages/skotiq_core`, run `dart run tool/generate_interpolation_catalog.dart`.
