//! Header cards an exported master carries so PixInsight and other tools can
//! use it without re-entering the optics or re-solving the field.

use skotiq_imaging::{
    copy_header_cards, is_instrument_keyword, read_frame_header, replace_astrometry_headers,
    FitsHeader, PlateSolveResult, SipWcs,
};
use std::path::Path;

/// The typed header of `path` in any format the app reads, or `None` for a
/// file that is no frame or cannot be read.
pub(crate) fn fits_header_of(path: &str) -> Option<FitsHeader> {
    let p = Path::new(path.trim());
    skotiq_imaging::is_frame_path(p)
        .then(|| read_frame_header(p).ok())
        .flatten()
}

/// Copy onto `header` the cards of `source` that stay true of a master or
/// composite made from it: the instrument and site, where the field is, and
/// when its first frame was taken.
pub(crate) fn copy_optics_cards(header: &mut FitsHeader, source: &FitsHeader) {
    copy_header_cards(header, source, |key| {
        is_instrument_keyword(key)
            || matches!(key, "OBJCTRA" | "OBJCTDEC" | "RA" | "DEC" | "DATE-OBS")
    });
}

/// Whether `header` holds a celestial WCS a master can use: `CTYPE1` names
/// RA and the cards make a whole solution (a reference point and a linear
/// part) that [`SipWcs::from_header`] reads.
pub(crate) fn has_wcs(header: &FitsHeader) -> bool {
    celestial_wcs(header).is_some()
}

/// The celestial WCS [`has_wcs`] accepts, read from `header`.
pub(crate) fn celestial_wcs(header: &FitsHeader) -> Option<SipWcs> {
    header
        .get_string("CTYPE1")
        .is_some_and(|t| t.contains("RA"))
        .then(|| SipWcs::from_header(header))
        .flatten()
}

pub(crate) struct WcsAttachment {
    pub(crate) description: String,
    pub(crate) inherited: bool,
}

/// Give a master on the grid of `grid_path` a WCS, and say where it came from.
///
/// Every master is resampled onto the grid reference, so the reference's own
/// solve describes it: from the reference's header, or from the `.wcs` file
/// ASTAP writes beside a solved frame. Failing both, the written master is
/// solved with ASTAP when it is installed, one solver process at a time with
/// every other solve in the app. `None` when no WCS could be found.
pub(crate) fn attach_wcs(
    header: &mut FitsHeader,
    grid_path: &str,
    master_path: &Path,
    size: (u32, u32),
) -> Option<WcsAttachment> {
    attach_wcs_solved_by(header, grid_path, master_path, size, solve_with_astap)
}

/// ASTAP's solve of `path` near the `RA`/`DEC` hint, or `None` when ASTAP
/// is not installed.
fn solve_with_astap(path: &Path, ra: Option<f64>, dec: Option<f64>) -> Option<PlateSolveResult> {
    let solver = skotiq_platesolve::AstapSolver::with_default_config()?;
    Some(solver.solve(path, ra, dec, None))
}

/// [`attach_wcs`], with `solve` standing in for the solver.
fn attach_wcs_solved_by(
    header: &mut FitsHeader,
    grid_path: &str,
    master_path: &Path,
    size: (u32, u32),
    solve: impl FnOnce(&Path, Option<f64>, Option<f64>) -> Option<PlateSolveResult>,
) -> Option<WcsAttachment> {
    if let Some(grid) = fits_header_of(grid_path).filter(has_wcs) {
        replace_astrometry_headers(header, &grid);
        return Some(WcsAttachment {
            description: format!("WCS of the grid reference {}", grid_path.trim()),
            inherited: true,
        });
    }
    let sidecar = Path::new(grid_path.trim()).with_extension("wcs");
    if let Some(solve) = read_frame_header(&sidecar).ok().filter(has_wcs) {
        replace_astrometry_headers(header, &solve);
        return Some(WcsAttachment {
            description: format!("WCS from {}", sidecar.display()),
            inherited: true,
        });
    }
    let hint = |key: &str| header.get_float(key);
    let result = {
        let _gate = skotiq_platesolve::acquire_solve_gate_blocking("master");
        solve(master_path, hint("RA"), hint("DEC"))?
    };
    if !result.success || result.cd1_1 == 0.0 {
        tracing::info!(
            error = ?result.error,
            "no WCS for '{}': ASTAP could not solve it",
            master_path.display()
        );
        return None;
    }
    let (w, h) = size;
    skotiq_imaging::SipWcs::from_plate_solve(&result, w, h)?.write_to_header(header);
    Some(WcsAttachment {
        description: "ASTAP solve of the integrated master".to_string(),
        inherited: false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A master on a solved reference's grid takes the reference's whole
    /// solution, reference system and projection parameters included, and
    /// none of an earlier one.
    #[test]
    fn a_master_takes_the_whole_solution_of_its_reference() {
        let mut reference = FitsHeader::new();
        reference.set_int("WCSAXES", 2);
        reference.set_string("CTYPE1", "RA---TAN");
        reference.set_string("CTYPE2", "DEC--TAN");
        reference.set_string("RADECSYS", "FK5");
        for (key, value) in [
            ("CRVAL1", 10.0),
            ("CRVAL2", 41.0),
            ("CRPIX1", 2072.5),
            ("CRPIX2", 1411.5),
            ("CD1_1", -2.8e-4),
            ("CD1_2", 0.0),
            ("CD2_1", 0.0),
            ("CD2_2", 2.8e-4),
            ("PV1_1", 0.0),
        ] {
            reference.set_float(key, value);
        }
        reference.set_string("TELESCOP", "Esprit 100");
        reference.set_float("XPIXSZ", 3.76);
        reference.set_float("AIRMASS", 1.2);
        reference.set_float("EXPOSURE", 300.0);

        let mut master = FitsHeader::new();
        master.set_float("PC1_1", 1.0);
        master.set_float("A_2_0", 1e-6);
        master.set_float("EXPTIME", 7200.0);
        copy_optics_cards(&mut master, &reference);
        replace_astrometry_headers(&mut master, &reference);

        for key in [
            "WCSAXES", "RADECSYS", "PV1_1", "CD1_1", "TELESCOP", "XPIXSZ",
        ] {
            assert!(master.get(key).is_some(), "{key}");
        }
        for key in ["PC1_1", "A_2_0", "AIRMASS", "EXPOSURE"] {
            assert!(master.get(key).is_none(), "{key}");
        }
        assert_eq!(master.get_float("EXPTIME"), Some(7200.0));
    }

    /// A grid reference whose header names a reference point but no linear
    /// part has no WCS a master can use, so the master is solved instead of
    /// taking it; a whole solution is taken without a solve.
    #[test]
    fn a_reference_without_a_linear_part_is_not_inherited() {
        let dir = std::env::temp_dir().join(format!("skotiq-mc-wcs-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let grid = dir.join("grid.fits");
        let mut reference = FitsHeader::new();
        reference.set_string("CTYPE1", "RA---TAN");
        reference.set_string("CTYPE2", "DEC--TAN");
        reference.set_float("CRVAL1", 10.0);
        reference.set_float("CRVAL2", 41.0);
        let image = skotiq_imaging::ImageData::from_u16(16, 16, 1, &[100; 256]);
        let attach = |reference: &FitsHeader| {
            skotiq_imaging::write_fits(&grid, &image, reference).unwrap();
            let mut asked = false;
            let mut header = FitsHeader::new();
            let attached = attach_wcs_solved_by(
                &mut header,
                grid.to_str().unwrap(),
                &dir.join("master.fits"),
                (16, 16),
                |_, _, _| {
                    asked = true;
                    None
                },
            );
            (attached.map(|a| a.inherited), asked)
        };
        assert_eq!(attach(&reference), (None, true), "no CD: solved");
        reference.set_float("CD1_1", -2.8e-4);
        reference.set_float("CD2_2", 2.8e-4);
        assert_eq!(attach(&reference), (Some(true), false), "CD: inherited");
        let mut written = FitsHeader::new();
        SipWcs::from_pointing(10.0, 41.0, 12.0, 1.5, 16, 16).write_to_header(&mut written);
        assert_eq!(
            attach(&written),
            (Some(true), false),
            "a solution Skotiq wrote: inherited"
        );

        // A grid reference with no WCS of its own takes the solve ASTAP wrote
        // beside it.
        skotiq_imaging::write_fits(&grid, &image, &FitsHeader::new()).unwrap();
        for sidecar in [
            "solver-wcs-2026-11-12/astap-sip.wcs",
            "rig-2026-09-14/solve-verify.wcs",
        ] {
            std::fs::copy(
                skotiq_wire_fixtures::real_fixture(sidecar),
                dir.join("grid.wcs"),
            )
            .unwrap();
            let mut asked = false;
            let mut header = FitsHeader::new();
            let attached = attach_wcs_solved_by(
                &mut header,
                grid.to_str().unwrap(),
                &dir.join("master.fits"),
                (16, 16),
                |_, _, _| {
                    asked = true;
                    None
                },
            );
            assert_eq!(
                (attached.map(|a| a.inherited), asked),
                (Some(true), false),
                "{sidecar}"
            );
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// The master's own solve holds the app's one-solver gate: a solve asked
    /// for while it runs waits until it returns.
    #[test]
    fn a_master_solve_holds_the_solver_gate() {
        use std::sync::mpsc::channel;
        use std::time::Duration;
        let (started_tx, started) = channel();
        let (finish_tx, finish) = channel::<()>();
        let master = std::thread::spawn(move || {
            let mut header = FitsHeader::new();
            attach_wcs_solved_by(
                &mut header,
                "",
                Path::new("master.fits"),
                (16, 16),
                |_, _, _| {
                    started_tx.send(()).unwrap();
                    finish.recv().unwrap();
                    None
                },
            )
        });
        started.recv_timeout(Duration::from_secs(5)).unwrap();
        let (solved_tx, solved) = channel();
        let other = std::thread::spawn(move || {
            let _gate = skotiq_platesolve::acquire_solve_gate_blocking("other");
            solved_tx.send(()).unwrap();
        });
        assert!(
            solved.recv_timeout(Duration::from_millis(300)).is_err(),
            "another solve ran while the master was being solved"
        );
        finish_tx.send(()).unwrap();
        solved.recv_timeout(Duration::from_secs(5)).unwrap();
        assert!(master.join().unwrap().is_none());
        other.join().unwrap();
    }
}
