//! Running an external script, and stopping its whole process group.

use super::*;

// Script instruction

/// Effective timeout applied to a Run Script node that carries no explicit
/// `timeout_secs`.
///
/// This is the single source of truth for "how long may an unconfigured script
/// run". The Dart node editor renders the same 300 s as the field's value, so
/// the number the operator reads is the number the executor enforces; the
/// duration estimator and the node's Timing card must use this value too.
pub const DEFAULT_SCRIPT_TIMEOUT_SECS: u32 = 300;

/// Execute script. expanded the env-var contract: every variable
/// declared in `expressions::catalog` is exposed as `SKOTIQ_<NAME>`
/// where `NAME` is the dotted variable converted to UPPER_SNAKE
/// (e.g. `target.alt` → `SKOTIQ_TARGET_ALT`). Variables that fail to
/// resolve are simply omitted (a missing env var is a normal "no data"
/// signal to a shell script, unlike a `${...}` template inside an
/// argument which is a hard failure).
pub async fn execute_script(
    config: &ScriptConfig,
    ctx: &InstructionContext,
    exec_ctx: &crate::node::context::ExecutionContext,
    frame: &crate::expressions::EvaluationFrame,
) -> InstructionResult {
    tracing::info!(
        "Running script: {} {:?}",
        config.script_path,
        config.arguments
    );

    if let Some(result) = ctx.check_cancelled() {
        return result;
    }

    // Set timeout. An absent timeout is NOT an unsafe state: the bounded
    // [`DEFAULT_SCRIPT_TIMEOUT_SECS`] fallback is itself fail-closed (the child
    // is still killed and reaped), and it is the value the node editor shows as
    // the effective timeout. Rejecting `None` outright — as the 2026-02
    // fail-closed sweep did — made every freshly added Run Script node refuse to
    // run with "timeout_secs is required" while the panel displayed 300, so the
    // node was unusable until the operator retyped the number it already showed.
    // An explicit zero stays an error: that is a real contradiction (run the
    // script, but kill it immediately), not a missing value.
    let timeout = match config.timeout_secs {
        Some(v) if v > 0 => u64::from(v),
        Some(_) => {
            return InstructionResult::failure(
                "Script timeout_secs must be greater than zero".to_string(),
            )
        }
        None => u64::from(DEFAULT_SCRIPT_TIMEOUT_SECS),
    };

    let mut cmd = match skotiq_process::Program::new(&config.script_path) {
        Ok(program) => program,
        Err(e) => return InstructionResult::failure(format!("Failed to run script: {}", e)),
    };
    cmd.args(&config.arguments);

    // Expose every catalog variable as an env var. Anything that does not
    // resolve (e.g. `target.alt` without an observer location) is silently
    // skipped — the script can detect missing data via `env -u` semantics.
    // We deliberately do NOT propagate InterpolationError here: an env-var
    // contract is "this MAY be present", whereas an argument template's
    // contract is "this MUST resolve".
    for entry in crate::expressions::variable_catalog() {
        if let Ok(value) = crate::expressions::resolve_variable(entry.name, 0, exec_ctx, frame) {
            let env_name = format!(
                "SKOTIQ_{}",
                crate::expressions::catalog_name_to_env(entry.name)
            );
            cmd.env(
                env_name,
                crate::expressions::format_variable_for_env(&value),
            );
        }
    }

    // skotiq_process runs the script in its own process group and reports
    // its exit code even when the host's reaper collects it first. On a
    // timeout or a cancel the whole group is killed, so nothing the script
    // backgrounded (`some_cmd &`) outlives it.
    let running = match cmd.spawn() {
        Ok(running) => running,
        Err(e) => return InstructionResult::failure(format!("Failed to run script: {}", e)),
    };
    let limit = Duration::from_secs(timeout);
    let stop = ctx.cancellation_token.clone();
    let finished =
        tokio::task::spawn_blocking(move || running.wait_or_stop(Some(limit), &stop)).await;

    match finished {
        Ok(Ok(skotiq_process::Finished::Exited(output))) => {
            if output.status.success() {
                let stdout = String::from_utf8_lossy(&output.stdout);
                tracing::info!("Script output: {}", stdout);
                InstructionResult {
                    setback: None,
                    status: NodeStatus::Success,
                    message: Some(format!("Script {} completed", config.script_path)),
                    data: Some(serde_json::json!({
                        "stdout": stdout.to_string(),
                        "stderr": String::from_utf8_lossy(&output.stderr).to_string(),
                        "exit_code": output.status.code(),
                    })),
                    hfr_values: Vec::new(),
                    frames: Vec::new(),
                }
            } else {
                let stderr = String::from_utf8_lossy(&output.stderr);
                InstructionResult::failure(format!("Script failed: {}", stderr))
            }
        }
        Ok(Ok(skotiq_process::Finished::TimedOut)) => {
            InstructionResult::failure(format!("Script timed out after {} seconds", timeout))
        }
        Ok(Ok(skotiq_process::Finished::Stopped)) => {
            InstructionResult::cancelled("Script cancelled")
        }
        Ok(Err(e)) => InstructionResult::failure(format!("Failed to run script: {}", e)),
        Err(e) => InstructionResult::failure(format!("Failed to run script: {}", e)),
    }
}
