use crate::json_call::{self, JsonCallError};
use crate::post_session::args::IntegrateSessionArgs;
use crate::post_session::calibration_master::{
    build_calibration_master_impl, BuildCalibrationMasterArgs,
};
use crate::post_session::cancel::{cancel_op, PostSessionCancelArgs};
use crate::post_session::integrate::run_integration;
use crate::post_session::masters::{
    build_master_flat_impl, master_add, master_create, master_finalize, master_info,
    save_fits_master_impl, BuildMasterFlatArgs, MasterOp, SaveFitsMasterArgs,
};
use crate::post_session::multi_night;
use crate::post_session::telemetry::{emit_pass_telemetry, PassKind};

/// The work behind the bridge's `api_integrate_session`, which describes the request
/// and the reply.
pub fn integrate_session(args_json: String) -> Result<String, JsonCallError> {
    let args: IntegrateSessionArgs = json_call::decode("integrate", &args_json)?;
    let run_id = args.run_id.clone();
    let lane = args.telemetry.lane.clone();
    let result = run_integration(args);
    match &result {
        Ok(r) => tracing::info!(
            "integration {run_id:?} finished: {} subs integrated, {} rejected",
            r.frames_integrated,
            r.frames_rejected
        ),
        Err(e) => tracing::warn!("integration {run_id:?} failed: {e}"),
    }
    emit_pass_telemetry(
        &run_id,
        PassKind::RunEnded,
        serde_json::json!({
            "lane": lane,
            "ok": result.is_ok(),
            "error": result.as_ref().err(),
        }),
    );
    let result = result?;
    json_call::encode(&result)
}

/// The work behind the bridge's `api_master_accumulate`, which describes the request
/// and the reply.
pub fn master_accumulate(args_json: String) -> Result<String, JsonCallError> {
    let op: MasterOp = json_call::decode("accumulate", &args_json)?;
    timed(&format!("accumulating master {}", op.op), || {
        match op.op.as_str() {
            "create" => encode(master_create(&args_json)),
            "add" => encode(master_add(&args_json)),
            "finalize" => encode(master_finalize(&args_json)),
            "info" => encode(master_info(&args_json)),
            other => Err(JsonCallError::Args(format!(
                "unknown master op '{other}'; expected create/add/finalize/info"
            ))),
        }
    })
}

/// The work behind the bridge's `api_master_build`, which describes the request
/// and the reply.
pub fn master_build(args_json: String) -> Result<String, JsonCallError> {
    timed("master build", || {
        encode(multi_night::master_build(&args_json))
    })
}

/// The work behind the bridge's `api_check_build_calibration`, which describes
/// the request and the reply.
pub fn check_build_calibration(args_json: String) -> Result<String, JsonCallError> {
    timed("build calibration check", || {
        encode(multi_night::check_build_calibration(&args_json))
    })
}

/// The work behind the bridge's `api_deliver_uniform_masters`, which describes
/// the request and the reply.
pub fn deliver_uniform_masters(args_json: String) -> Result<String, JsonCallError> {
    timed("uniform delivery", || {
        encode(super::uniform_delivery::deliver(&args_json))
    })
}

/// The work behind the bridge's `api_registration_preview`, which describes the
/// request and the reply.
pub fn registration_preview(args_json: String) -> Result<String, JsonCallError> {
    timed("registration preview", || {
        encode(super::registration_preview::registration_preview(
            &args_json,
        ))
    })
}

/// The request token of the rejector an integration of `sub_count` subs runs
/// when its settings name `reject` (`auto` resolves by the sub count).
pub fn resolved_rejection(reject: &str, sub_count: usize) -> Result<String, String> {
    let choice = skotiq_imaging::integration::RejectChoice::from_token(reject)
        .ok_or_else(|| format!("unknown reject algorithm '{}'", reject.trim()))?;
    Ok(choice
        .resolve(sub_count, Default::default())
        .choice()
        .token()
        .to_string())
}

fn encode<T: serde::Serialize>(result: Result<T, String>) -> Result<String, JsonCallError> {
    let value = result?;
    serde_json::to_string(&value)
        .map_err(|e| JsonCallError::Encode(format!("failed to encode result: {e}")))
}

fn timed(
    what: &str,
    run: impl FnOnce() -> Result<String, JsonCallError>,
) -> Result<String, JsonCallError> {
    let started = std::time::Instant::now();
    let result = run();
    let seconds = started.elapsed().as_secs_f64();
    match &result {
        Ok(_) => tracing::info!("{what} finished in {seconds:.1} s"),
        Err(e) => tracing::warn!("{what} failed after {seconds:.1} s: {e}"),
    }
    result
}

/// The work behind the bridge's `api_build_master_flat`, which describes the request
/// and the reply.
pub fn build_master_flat(args_json: String) -> Result<String, JsonCallError> {
    let args: BuildMasterFlatArgs = json_call::decode("flat", &args_json)?;
    let output = args.output_path.clone();
    let result = build_master_flat_impl(args).inspect_err(|e| {
        tracing::warn!("master flat '{output}' failed: {e}");
    })?;
    tracing::info!(
        "master flat '{output}' built from {} flats ({} left out)",
        result.frame_count,
        result.excluded.len()
    );
    json_call::encode(&result)
}

/// The work behind the bridge's `api_build_calibration_master`, which describes the request
/// and the reply.
pub fn build_calibration_master(
    args_json: String,
) -> Result<String, skotiq_imaging::calibration_master_stream::MasterBuildError> {
    use skotiq_imaging::calibration_master_stream::MasterBuildError;
    let args: BuildCalibrationMasterArgs = serde_json::from_str(&args_json)
        .map_err(|e| MasterBuildError::Refused(format!("invalid calibration master args: {e}")))?;
    let result = build_calibration_master_impl(args)
        .inspect_err(|e| tracing::warn!("calibration master not built: {e}"))?;
    serde_json::to_string(&result)
        .map_err(|e| MasterBuildError::Failed(format!("failed to encode result: {e}")))
}

/// The work behind the bridge's `api_save_fits_master`, which describes the request
/// and the reply.
pub fn save_fits_master(args_json: String) -> Result<String, JsonCallError> {
    json_call::json_call::<SaveFitsMasterArgs, _>("save", &args_json, save_fits_master_impl)
}

/// The work behind the bridge's `api_post_session_cancel`, which describes the request
/// and the reply.
pub fn post_session_cancel(args_json: String) -> Result<String, JsonCallError> {
    json_call::json_call::<PostSessionCancelArgs, _>("cancel", &args_json, cancel_op)
}

#[cfg(test)]
mod resolved_rejection_tests {
    use super::resolved_rejection;
    use crate::post_session::args::IntegrationArgs;
    use crate::post_session::helpers::build_integration_config;

    #[test]
    fn auto_names_the_rejector_the_engine_runs() {
        for (subs, token) in [
            (3, "percentile"),
            (7, "percentile"),
            (8, "winsorizedSigma"),
            (19, "winsorizedSigma"),
            (20, "generalizedEsd"),
            (30, "generalizedEsd"),
        ] {
            assert_eq!(
                resolved_rejection("auto", subs).unwrap(),
                token,
                "{subs} subs"
            );
            let ran = build_integration_config(&IntegrationArgs::default(), subs)
                .unwrap()
                .reject;
            assert_eq!(ran.choice().token(), token, "{subs} subs");
        }
        assert_eq!(resolved_rejection("sigmaClip", 40).unwrap(), "sigmaClip");
        assert!(resolved_rejection("bogus", 10).is_err());
    }
}
