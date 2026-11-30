# Sequencer Instruction Nodes

How the Rust sequencer's node tree runs a step, and how to add a new
instruction.

## Module layout

```text
sequencer/src/
  node.rs                   module entry; re-exports public surface
  node/
    context.rs              ExecutionContext (Clone-able)
    progress.rs             ProgressUpdate + ProgressDetail (structured)
    registry.rs             the NodeType match that runs each leaf
    runtime.rs              RuntimeNode + Node trait; settles each leaf's result
    instructions/           a leaf's own code where it is more than one
                            procedure call, and each leaf's saved config
                            (`<node>/wire.rs`)
    logic/                  container / flow nodes
      target_header.rs
      loop_node.rs
      parallel.rs
      conditional.rs
      recovery.rs
      sequential.rs         shared execute_children_sequential helper
```

## How a leaf runs

`RuntimeNode::execute` dispatches containers (`TargetHeader`, `Loop`,
`Parallel`, `Conditional`, `Recovery`, `TargetScheduler`) to `node/logic/`,
which need `&mut self.children`. Every other variant goes through
`registry::execute_instruction`, one exhaustive match from `NodeType` to the
code that runs it. A leaf returns an `InstructionResult`; the runtime settles
it once, under `NodeType::display_name`: the run's policy over the result's
`Setback` (quality problems carry on), the failure report the run records,
and a lost device's recovery and retry. A leaf never settles itself.

A node that runs other steps inside itself (Smart Exposure's filter changes,
dithers and bursts; a photometry frame) runs each through
`runtime::run_sub_step`, which settles that step under its own name and hands
back what the node needs: the step's status, whether it lost a device (so the
node is retried after the recovery) and the frames it saved.

### `ExecutionContext` (`node/context.rs`)

`#[derive(Clone)]`: every non-Copy field is an `Arc`, so a parallel branch
takes `context.clone()`.

## Structured progress

`ProgressUpdate` carries a typed `ProgressDetail`:

```rust
pub enum ProgressDetail {
    Generic(String),
    Exposure { frame: u32, total: u32, duration_secs: f64 },
    Filter { name: String, position: Option<i32> },
    Slew { target_ra_hours: Option<f64>, target_dec_degrees: Option<f64> },
    Center { attempt: u32, max_attempts: u32, last_separation_arcsec: Option<f64> },
    Autofocus { step: u32, total_steps: u32, current_hfr: Option<f64> },
    // ...
}
```

Instructions populate the structured fields directly; the executor's
progress callback reads them with no parsing. The bridge publishes each
update once, as `SequencerEvent::InstructionProgress` with the step's words
(`ProgressDetail::detail_text`), the variant name and its fields as JSON. A
new variant needs no FRB regen; the app decodes the kinds it reads in
`instruction_progress_detail.dart`.

## How to add a new instruction

1. **Add the config** in `sequencer/src/node/instructions/my_new_thing/wire.rs`
   (declared `pub(crate) mod wire;` in `node/instructions/my_new_thing.rs`,
   which `node/instructions/mod.rs` declares), re-export it from
   `sequencer/src/lib.rs`, and add the enum variant to `NodeType` there, with
   its `wire_name` and `display_name`.

2. **Add the procedure** in `sequencer/src/instructions/`:

   ```rust
   pub async fn execute_my_new_thing(
       config: &MyNewConfig,
       ctx: &InstructionContext,
       progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
   ) -> InstructionResult { /* ... */ }
   ```

   Return `InstructionResult::failure_because(message, setback)` when the run
   should treat the shortfall by its policy (see `Setback`), and
   `.caused_by(&device_error)` so a lost device is recovered.

3. **Run it from the registry** (`node/registry.rs`): the match fails to
   compile until the variant has an arm. A leaf that only calls its procedure
   is written in the arm:

   ```rust
   NodeType::MyNewThing(config) => {
       let ctx = context.to_instruction_context(node_id).await;
       let report = step_progress::<String>(progress, node_id, "My New Thing");
       run::execute_my_new_thing(config, &ctx, Some(&report)).await
   }
   ```

   A leaf with more to do (cursor write-backs, events of its own) gets
   `pub(crate) async fn execute(node_id, config, context) -> InstructionResult`
   in its node file, and the arm calls it.

4. **(Optional)** If your instruction reports rich progress, add a variant to
   `ProgressDetail` in `node/progress.rs` and a `detail_text()` arm.
   Otherwise `ProgressDetail::Generic(String)` works.
