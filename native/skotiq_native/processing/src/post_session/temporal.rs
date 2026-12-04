//! Fit the detector on alternate lights and apply each fit only to the other half.
use super::cancel::check_stage;
use super::light_calibration::{LightCalibration, LIGHT_DEMOSAIC};
use super::multi_night::{read_calibrated, BuildGroupArgs, Mosaic};
use crate::run_cancel::CancelToken;
use skotiq_imaging::registration::{
    solve_registration_against, ReferenceStars, RegistrationConfig,
};
use skotiq_imaging::stacking::debayer_cfa_to_rgb;
use skotiq_imaging::temporal_flats::{TemporalFlatPose, TemporalFlats};

pub(crate) struct TemporalBatch {
    models: [TemporalFlats; 2],
}

impl TemporalBatch {
    pub(crate) fn fit(
        group: &BuildGroupArgs,
        masters: &LightCalibration,
        stars: &ReferenceStars,
        registration: &RegistrationConfig,
        cancel: &CancelToken,
    ) -> Result<Option<Self>, String> {
        if group.temporal_flats == Some(false) {
            return Ok(None);
        }
        let Some(flat) = &masters.flat else {
            return Ok(None);
        };
        let mut fits = None;
        for (i, light) in group.lights.iter().enumerate() {
            check_stage(cancel, "calibrating", None, None)?;
            let Ok((data, header)) =
                read_calibrated(&light.path, Some(light.exposure_sec), masters, Mosaic::Keep)
            else {
                continue;
            };
            if data.already_calibrated {
                continue;
            }
            let cfa = skotiq_imaging::read_color_filter_array(&header);
            let detection;
            let image = if let Some(cfa) = cfa.filter(|_| data.image.channels == 1) {
                detection = debayer_cfa_to_rgb(&data.sixteen_bit, cfa, LIGHT_DEMOSAIC)?;
                &detection
            } else {
                &data.sixteen_bit
            };
            let Ok((pose, _)) = solve_registration_against(stars, image, registration) else {
                continue;
            };
            if fits.is_none() {
                let first = TemporalFlats::from_reference(&flat.image, cfa)?;
                let second = first.independent_fit();
                fits = Some(Self {
                    models: [first, second],
                });
            }
            let m = pose.matrix;
            if let Some(fit) = &mut fits {
                fit.models[i % 2].observe_calibrated(
                    &data.image,
                    TemporalFlatPose {
                        shift_x_px: m[0][2],
                        shift_y_px: m[1][2],
                        rotation_deg: m[1][0].atan2(m[0][0]).to_degrees(),
                    },
                )?;
            }
        }
        Ok(fits)
    }

    pub(crate) fn for_light(&self, index: usize) -> &TemporalFlats {
        &self.models[1 - index % 2]
    }
}
