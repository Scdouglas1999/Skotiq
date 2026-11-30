//! The cards that say what a frame or product is: the master cards every
//! master builder writes, what a reader can tell from them, how the frame was
//! taken, and whether it was already calibrated.
//!
//! Builders and readers disagree today on spelling and strictness; each passes
//! its own spelling or reading here so the differences are visible in one
//! place.

use crate::{copy_header_cards, is_instrument_keyword, FitsHeader, MasterFrameKind};
use skotiq_frame::{Acquisition, CardReading, FrameKind};

/// The identification cards of a master or other product, written
/// in this order: `IMAGETYP`, `FRAMETYP = MASTER`, `CALSTAT`, `NFRAMES`,
/// `NCOMBINE`. A card left `None` (or `frame_type` false) is not written.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ProductCards<'a> {
    /// The `IMAGETYP` spelling this product is written with.
    pub image_type: &'a str,
    /// Whether `FRAMETYP = MASTER` is written.
    pub frame_type: bool,
    /// The `CALSTAT` label naming the step that made it.
    pub calstat: Option<&'a str>,
    /// `NFRAMES`, the frames behind it.
    pub frames: Option<i64>,
    /// `NCOMBINE`, the frames combined into it.
    pub combined: Option<i64>,
}

impl<'a> ProductCards<'a> {
    /// A file named only by its `IMAGETYP` (a coverage or rejection map, a
    /// registration reference).
    pub fn image_type(image_type: &'a str) -> ProductCards<'a> {
        ProductCards {
            image_type,
            frame_type: false,
            calstat: None,
            frames: None,
            combined: None,
        }
    }

    /// A Skotiq product made from a master (a finishing step, an atlas
    /// cutout): `IMAGETYP` and `CALSTAT`.
    pub fn product(image_type: &'a str, calstat: &'a str) -> ProductCards<'a> {
        ProductCards {
            image_type,
            frame_type: false,
            calstat: Some(calstat),
            frames: None,
            combined: None,
        }
    }

    /// A Skotiq master of `kind`: `IMAGETYP` in
    /// [`MasterFrameKind::image_type`]'s spelling and `FRAMETYP = MASTER`.
    pub fn master(kind: MasterFrameKind) -> Self {
        ProductCards {
            frame_type: true,
            ..ProductCards::image_type(kind.image_type())
        }
    }

    /// `CALSTAT`, naming the step that made it.
    pub fn with_calstat(self, label: &'a str) -> Self {
        Self {
            calstat: Some(label),
            ..self
        }
    }

    pub fn with_frames(self, frames: i64) -> Self {
        Self {
            frames: Some(frames),
            ..self
        }
    }

    pub fn with_combined(self, combined: i64) -> Self {
        Self {
            combined: Some(combined),
            ..self
        }
    }

    pub fn write_to(&self, header: &mut FitsHeader) {
        header.set_string("IMAGETYP", self.image_type);
        if self.frame_type {
            header.set_string("FRAMETYP", "MASTER");
        }
        if let Some(label) = self.calstat {
            header.set_string("CALSTAT", label);
        }
        if let Some(frames) = self.frames {
            header.set_int("NFRAMES", frames);
        }
        if let Some(combined) = self.combined {
            header.set_int("NCOMBINE", combined);
        }
    }
}

/// The header of a Skotiq light master: its identification cards and what the
/// frames behind it state that stays true of it. Every writer names every
/// field, so what one master carries and another does not is visible here.
/// A field left `None` is not written; the writer adds its own cards,
/// comments, `HISTORY` and WCS afterward.
#[derive(Debug, Clone, Copy)]
pub struct MasterHeader<'a> {
    pub cards: ProductCards<'a>,
    /// A frame whose camera, telescope, site and field cards
    /// ([`copy_optics_cards`]) describe the master. They are written first,
    /// so a field below overrides the frame's own card.
    pub optics: Option<&'a FitsHeader>,
    /// `EXPTIME`, the summed integration seconds.
    pub integration_s: Option<f64>,
    /// `FILTER`.
    pub filter: Option<&'a str>,
    /// `OBJECT`.
    pub object: Option<&'a str>,
    /// `INSTRUME`.
    pub instrument: Option<&'a str>,
    /// `DATE-OBS`, when the first frame was taken.
    pub date_obs: Option<&'a str>,
    /// `SUBEXP`, the exposure of each frame when they all agree.
    pub sub_exposure_s: Option<f64>,
    /// `REJECTM`, the rejection that ran.
    pub rejection: Option<&'a str>,
    /// `CALWARN`, whether a calibration step was missing or fell back.
    pub calibration_warns: Option<bool>,
}

impl MasterHeader<'_> {
    pub fn header(&self) -> FitsHeader {
        let mut header = FitsHeader::new();
        if let Some(source) = self.optics {
            copy_optics_cards(&mut header, source);
        }
        self.cards.write_to(&mut header);
        if let Some(seconds) = self.integration_s {
            header.set_float("EXPTIME", seconds);
        }
        for (key, value) in [
            ("FILTER", self.filter),
            ("OBJECT", self.object),
            ("INSTRUME", self.instrument),
            ("DATE-OBS", self.date_obs),
        ] {
            if let Some(value) = value {
                header.set_string(key, value);
            }
        }
        if let Some(seconds) = self.sub_exposure_s {
            header.set_float("SUBEXP", seconds);
        }
        if let Some(rejection) = self.rejection {
            header.set_string("REJECTM", rejection);
        }
        if let Some(warns) = self.calibration_warns {
            header.set_bool("CALWARN", warns);
        }
        header
    }
}

/// Copy onto `header` the cards of `source` that stay true of a master or
/// composite made from it: the instrument and site, where the field is, and
/// when its first frame was taken.
pub fn copy_optics_cards(header: &mut FitsHeader, source: &FitsHeader) {
    copy_header_cards(header, source, |key| {
        is_instrument_keyword(key)
            || matches!(key, "OBJCTRA" | "OBJCTDEC" | "RA" | "DEC" | "DATE-OBS")
    });
}

/// What a header's master cards say, as read back from any writer.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct MasterProvenance {
    /// `IMAGETYP`.
    pub image_type: Option<String>,
    /// `FRAMETYP`.
    pub frame_type: Option<String>,
    /// `NFRAMES`.
    pub frames: Option<i64>,
    /// `NCOMBINE`.
    pub combined: Option<i64>,
}

impl MasterProvenance {
    pub fn from_header(header: &FitsHeader) -> Self {
        let text = |key: &str| header.get_string(key).map(str::to_string);
        Self {
            image_type: text("IMAGETYP"),
            frame_type: text("FRAMETYP"),
            frames: header.get_int("NFRAMES"),
            combined: header.get_int("NCOMBINE"),
        }
    }

    /// Whether `FRAMETYP` says master, read the way `reading` says.
    pub fn frame_type_says_master(&self, reading: CardReading) -> bool {
        self.frame_type
            .as_deref()
            .is_some_and(|card| FrameKind::card_says_master(card, reading))
    }

    /// The kind of frame `IMAGETYP` names, read by
    /// [`FrameKind::from_imagetyp`].
    pub fn kind(&self) -> Option<FrameKind> {
        self.image_type
            .as_deref()
            .and_then(FrameKind::from_imagetyp)
    }

    /// Whether the frame is a master: `FRAMETYP = MASTER`, or an `IMAGETYP`
    /// naming a master of some kind.
    pub fn says_master(&self) -> bool {
        self.frame_type_says_master(CardReading::Exact)
            || self.kind().is_some_and(|kind| kind.master)
    }

    /// Whether any card says the frame was integrated from several: `FRAMETYP`
    /// or `IMAGETYP` contains "master", or `NCOMBINE` or `NFRAMES` is above one.
    pub fn any_card_says_integrated(&self) -> bool {
        let says_master = |card: &Option<String>| {
            card.as_deref()
                .is_some_and(|card| FrameKind::card_says_master(card, CardReading::Contains))
        };
        says_master(&self.frame_type)
            || says_master(&self.image_type)
            || self.combined.is_some_and(|n| n > 1)
            || self.frames.is_some_and(|n| n > 1)
    }
}

/// How a frame was taken, from the cards that state it: `EXPTIME` (else
/// `EXPOSURE`), `SET-TEMP` (else `SET_TEMP`), `CCD-TEMP` (else `CCD_TEMP`),
/// `READOUTM`, `INSTRUME`, `FILTER`, and the numeric `GAIN`, `OFFSET`,
/// `XBINNING`, `YBINNING`. A number reads from an integer or a float card,
/// and gain, offset and binning read rounded to the nearest whole number; text
/// reads trimmed, and a blank card states nothing. Dart's `FrameHeader`
/// reads them the same way; `test_fixtures/acquisition_cards/` holds the cases
/// both read.
pub fn acquisition(header: &FitsHeader) -> Acquisition {
    let text = |key: &str| {
        header
            .get_string(key)
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_string)
    };
    let first_number = |keys: &[&str]| keys.iter().find_map(|key| header.get_float(key));
    let whole = |key: &str| header.get_float(key).map(f64::round);
    Acquisition {
        instrument: text("INSTRUME"),
        filter: text("FILTER"),
        exposure_s: first_number(&["EXPTIME", "EXPOSURE"]),
        set_point_c: first_number(&["SET-TEMP", "SET_TEMP"]),
        read_mode: text("READOUTM"),
        gain: whole("GAIN"),
        offset: whole("OFFSET"),
        bin_x: whole("XBINNING"),
        bin_y: whole("YBINNING"),
        sensor_temp_c: first_number(&["CCD-TEMP", "CCD_TEMP"]),
    }
}

/// The marks a header can carry that its frame was already calibrated.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CalibrationMarks {
    /// A `CALSTAT` card with text (Skotiq and MaxIm DL write one).
    pub calstat_text: bool,
    /// The HISTORY line PixInsight's ImageCalibration writes.
    pub pixinsight_history: bool,
}

impl CalibrationMarks {
    pub fn from_header(header: &FitsHeader) -> Self {
        let calstat = header.get_string("CALSTAT");
        Self {
            calstat_text: calstat.is_some_and(|value| !value.trim().is_empty()),
            pixinsight_history: header
                .history
                .iter()
                .any(|line| line.starts_with("Calibration with ImageCalibration")),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use skotiq_frame::FrameType;

    #[test]
    fn master_cards_are_written_in_order_and_read_back() {
        let mut header = FitsHeader::new();
        ProductCards::master(MasterFrameKind::Flat)
            .with_calstat("Skotiq master flat")
            .with_frames(20)
            .with_combined(20)
            .write_to(&mut header);
        let written: Vec<_> = header.cards().map(|(key, _, _)| key.to_string()).collect();
        assert_eq!(
            written,
            ["IMAGETYP", "FRAMETYP", "CALSTAT", "NFRAMES", "NCOMBINE"]
        );
        let read = MasterProvenance::from_header(&header);
        assert!(read.frame_type_says_master(CardReading::Exact));
        assert!(read.any_card_says_integrated());
        assert_eq!(
            read.kind(),
            Some(FrameKind {
                base: FrameType::Flat,
                master: false
            })
        );
        assert!(read.says_master());
        assert_eq!((read.frames, read.combined), (Some(20), Some(20)));
    }

    #[test]
    fn every_master_reads_back_as_its_kind_and_as_a_master() {
        for kind in MasterFrameKind::ALL {
            let mut header = FitsHeader::new();
            ProductCards::master(kind).write_to(&mut header);
            let read = MasterProvenance::from_header(&header);
            let base = match kind {
                MasterFrameKind::Light => FrameType::Light,
                MasterFrameKind::Bias => FrameType::Bias,
                MasterFrameKind::Dark => FrameType::Dark,
                MasterFrameKind::Flat => FrameType::Flat,
            };
            assert_eq!(read.kind().map(|k| k.base), Some(base), "{kind:?}");
            assert!(read.says_master(), "{kind:?}");
        }
    }

    #[test]
    fn a_streamed_dark_of_earlier_releases_says_integrated_by_its_type_only() {
        let mut header = FitsHeader::new();
        ProductCards::image_type("Master Dark").write_to(&mut header);
        let read = MasterProvenance::from_header(&header);
        assert!(!read.frame_type_says_master(CardReading::Exact));
        assert!(read.any_card_says_integrated());
        assert!(read.says_master());
        assert_eq!(read.kind().map(|kind| kind.base), Some(FrameType::Dark));
    }

    #[test]
    fn the_sensor_temperature_reads_under_either_spelling() {
        let mut header = FitsHeader::new();
        header.set_float("CCD_TEMP", -9.6);
        assert_eq!(acquisition(&header).sensor_temp_c, Some(-9.6));
        header.set_float("CCD-TEMP", -10.1);
        assert_eq!(acquisition(&header).sensor_temp_c, Some(-10.1));
    }

    #[test]
    fn text_cards_read_trimmed_and_a_blank_one_states_nothing() {
        let mut header = FitsHeader::new();
        header.set_string("INSTRUME", " ZWO ASI2600MM Pro");
        header.set_string("FILTER", "  ");
        header.set_string("READOUTM", " Normal ");
        let taken = acquisition(&header);
        assert_eq!(taken.instrument.as_deref(), Some("ZWO ASI2600MM Pro"));
        assert_eq!(taken.filter, None);
        assert_eq!(taken.read_mode.as_deref(), Some("Normal"));
    }

    #[test]
    fn calibration_marks_tell_an_empty_calstat_from_a_label() {
        let mut header = FitsHeader::new();
        assert_eq!(
            CalibrationMarks::from_header(&header),
            CalibrationMarks {
                calstat_text: false,
                pixinsight_history: false
            }
        );
        header.set_string("CALSTAT", " ");
        let marks = CalibrationMarks::from_header(&header);
        assert!(!marks.calstat_text);
        header.add_history("Calibration with ImageCalibration process");
        assert!(CalibrationMarks::from_header(&header).pixinsight_history);
    }

    #[test]
    fn the_image_size_needs_two_positive_axes() {
        let mut header = FitsHeader::new();
        assert_eq!((header.image_size(), header.planes()), (None, 1));
        header.set_int("NAXIS1", 4);
        assert_eq!(header.image_size(), None);
        header.set_int("NAXIS2", 3);
        header.set_int("NAXIS3", 0);
        assert_eq!((header.image_size(), header.planes()), (Some((4, 3)), 1));
        header.set_int("NAXIS3", 3);
        header.set_int("NAXIS1", -4);
        assert_eq!((header.image_size(), header.planes()), (None, 3));
    }
}
