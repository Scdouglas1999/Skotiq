use super::*;

#[test]
fn frame_buffer_stats_match_the_four_pass_definition() {
    // Parity guard for the single-pass rewrite: min/max/mean/non-zero must
    // still be exactly what four separate iterator passes produced.
    let data: Vec<u16> = vec![0, 7, 65535, 0, 1234, 9, 0, 65535];
    let stats = FrameBufferStats::of(&data).expect("non-empty buffer");

    let sum: u64 = data.iter().map(|&x| x as u64).sum();
    assert_eq!(stats.min, data.iter().copied().min().unwrap());
    assert_eq!(stats.max, data.iter().copied().max().unwrap());
    assert_eq!(stats.mean, sum / data.len() as u64);
    assert_eq!(stats.non_zero, data.iter().filter(|&&x| x != 0).count());
}

#[test]
fn frame_buffer_stats_of_a_flat_frame_report_equal_bounds() {
    let stats = FrameBufferStats::of(&[4096; 16]).expect("non-empty buffer");
    assert_eq!(stats.min, stats.max);
    assert_eq!(stats.mean, 4096);
    assert_eq!(stats.non_zero, 16);
}

#[test]
fn frame_buffer_stats_of_an_empty_buffer_is_none() {
    // An empty buffer answers `None` rather than making the caller guard with
    // `if !data.is_empty()` before an `.expect("non-empty data")`.
    assert_eq!(FrameBufferStats::of(&[]), None);
}

// Reported model (no hardware required)

/// Fill an `ASICameraInfo` as the SDK would, with just the fields the model
/// accessor reads.
fn camera_info_named(model: &str, camera_id: c_int) -> ASICameraInfo {
    // SAFETY: `ASICameraInfo` is `#[repr(C)]` POD; zeroed is exactly the
    // state the real code hands to `ASIGetCameraProperty`.
    let mut info: ASICameraInfo = unsafe { std::mem::zeroed() };
    info.camera_id = camera_id;
    for (slot, byte) in info.name.iter_mut().zip(model.as_bytes()) {
        *slot = *byte as c_char;
    }
    info
}

/// `DeviceDriver::name()` must report the model, never the enumeration id.
///
/// This is the live-rig defect in one assertion. `native:zwo:1` is the ASI
/// enumeration index and it swapped from the ASI1600MM-Cool to the ASI178MM
/// across a replug; the device-identity check and the FITS `INSTRUME`
/// keyword both read `name()` expecting the model, so returning the id
/// labelled frames — and the connected-device list — with a number that
/// means a different camera tomorrow.
#[test]
fn name_reports_the_model_once_camera_info_is_loaded() {
    let mut camera = ZwoCamera::new(1);
    assert_eq!(
        camera.name(),
        "native:zwo:1",
        "before the SDK answers there is no model to report"
    );

    camera.camera_info = Some(camera_info_named("ZWO ASI1600MM-Cool", 1));
    camera.core.name = camera.camera_name();

    assert_eq!(camera.name(), "ZWO ASI1600MM-Cool");
    assert_ne!(
        camera.name(),
        camera.id(),
        "the model must not be the positional device id"
    );
}

// Connected-device registry (no hardware required)

/// Insert an EAF entry, verify it can be read back, then remove it.
#[test]
fn eaf_registry_insert_lookup_remove() {
    // Use an id unlikely to collide with any real hardware in CI.
    let id: i32 = 0xDEAD;

    {
        let mut reg = connected_eaf().lock().unwrap_or_else(|e| e.into_inner());
        reg.insert(
            id,
            ConnectedEafEntry {
                focuser_id: id,
                name: "Test EAF".to_string(),
                serial_number: Some("AABBCCDD".to_string()),
                sdk_version: Some("ZWO EAF SDK v1.0".to_string()),
            },
        );
    }

    // Lookup — must be present with correct data
    {
        let reg = connected_eaf().lock().unwrap_or_else(|e| e.into_inner());
        let entry = reg.get(&id).expect("entry must be present after insert");
        assert_eq!(entry.focuser_id, id);
        assert_eq!(entry.name, "Test EAF");
        assert_eq!(entry.serial_number.as_deref(), Some("AABBCCDD"));
    }

    {
        let mut reg = connected_eaf().lock().unwrap_or_else(|e| e.into_inner());
        let removed = reg.remove(&id);
        assert!(removed.is_some(), "remove must return the entry");
    }

    {
        let reg = connected_eaf().lock().unwrap_or_else(|e| e.into_inner());
        assert!(
            reg.get(&id).is_none(),
            "entry must not be present after remove"
        );
    }
}

/// Insert an EFW entry, verify it can be read back, then remove it.
#[test]
fn efw_registry_insert_lookup_remove() {
    let id: i32 = 0xBEEF;

    {
        let mut reg = connected_efw().lock().unwrap_or_else(|e| e.into_inner());
        reg.insert(
            id,
            ConnectedEfwEntry {
                filterwheel_id: id,
                name: "Test EFW".to_string(),
                slot_count: 7,
                serial_number: Some("11223344".to_string()),
                sdk_version: Some("ZWO EFW SDK v2.0".to_string()),
            },
        );
    }

    {
        let reg = connected_efw().lock().unwrap_or_else(|e| e.into_inner());
        let entry = reg.get(&id).expect("entry must be present after insert");
        assert_eq!(entry.filterwheel_id, id);
        assert_eq!(entry.name, "Test EFW");
        assert_eq!(entry.slot_count, 7);
        assert_eq!(entry.serial_number.as_deref(), Some("11223344"));
    }

    {
        let mut reg = connected_efw().lock().unwrap_or_else(|e| e.into_inner());
        let removed = reg.remove(&id);
        assert!(removed.is_some(), "remove must return the entry");
    }

    {
        let reg = connected_efw().lock().unwrap_or_else(|e| e.into_inner());
        assert!(
            reg.get(&id).is_none(),
            "entry must not be present after remove"
        );
    }
}

/// Discovery skip predicate: if the enumerated id is in the connected-EAF
/// registry, the cached name must match what was inserted (simulates the
/// check inside the discover_focusers loop without calling any SDK).
#[test]
fn eaf_discovery_skip_returns_cached_metadata() {
    let id: i32 = 0x1234;
    let expected_name = "ZWO EAF-S";

    // Pre-populate as if connect() had run.
    {
        let mut reg = connected_eaf().lock().unwrap_or_else(|e| e.into_inner());
        reg.insert(
            id,
            ConnectedEafEntry {
                focuser_id: id,
                name: expected_name.to_string(),
                serial_number: None,
                sdk_version: None,
            },
        );
    }

    // Simulate what the discovery loop does: check registry and clone entry.
    let maybe_entry: Option<ConnectedEafEntry> = {
        let reg = connected_eaf().lock().unwrap_or_else(|e| e.into_inner());
        reg.get(&id).cloned()
    };

    let entry = maybe_entry.expect("discovery loop must find the connected entry");
    assert_eq!(entry.name, expected_name, "cached name must match");
    // In the real loop this would `continue` without any SDK call.

    // Cleanup
    connected_eaf()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .remove(&id);
}

/// Discovery skip predicate for EFW: same verification as EAF above.
#[test]
fn efw_discovery_skip_returns_cached_metadata() {
    let id: i32 = 0x5678;
    let expected_name = "ZWO EFW 7-slot";

    {
        let mut reg = connected_efw().lock().unwrap_or_else(|e| e.into_inner());
        reg.insert(
            id,
            ConnectedEfwEntry {
                filterwheel_id: id,
                name: expected_name.to_string(),
                slot_count: 7,
                serial_number: Some("DEADBEEF".to_string()),
                sdk_version: None,
            },
        );
    }

    let maybe_entry: Option<ConnectedEfwEntry> = {
        let reg = connected_efw().lock().unwrap_or_else(|e| e.into_inner());
        reg.get(&id).cloned()
    };

    let entry = maybe_entry.expect("discovery loop must find the connected entry");
    assert_eq!(entry.name, expected_name);
    assert_eq!(entry.slot_count, 7);

    connected_efw()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .remove(&id);
}

/// The disconnected guard must short-circuit before any SDK call. We can
/// only assert the guard here — the live SDK path (`get_control_caps_async`)
/// requires real ASI hardware/driver, mirroring how `get_recommended_settings`
/// is unit-tested. This is the real-probe path's verifiable contract.
#[tokio::test]
async fn zwo_cooler_temp_range_requires_connection() {
    let camera = ZwoCamera::new(0);
    // Freshly constructed camera is disconnected.
    assert!(matches!(
        camera.get_cooler_temp_range().await,
        Err(DriverError::NotConnected)
    ));
}

/// `ASI_TARGET_TEMP` holds whole degrees: a set-point rounds to the nearest one
/// instead of truncating toward zero, so a cold request is not made warmer.
#[test]
fn zwo_cooler_set_point_rounds_to_whole_degrees() {
    assert_eq!(zwo_target_degrees(11.538), 12.0);
    assert_eq!(zwo_target_degrees(11.1), 11.0);
    assert_eq!(zwo_target_degrees(-10.7), -11.0);
    assert_eq!(zwo_target_degrees(-10.2), -10.0);
}

fn sub(start_x: u32, start_y: u32, width: u32, height: u32) -> SubFrame {
    SubFrame {
        start_x,
        start_y,
        width,
        height,
    }
}

/// The whole frame at a bin rounds down to the SDK's multiples (8 wide, 2 high)
/// and starts at the corner; the rig's ASI1600MM-Cool needs no rounding.
#[test]
fn full_frame_roi_rounds_to_the_sdk_multiples() {
    let roi = FrameRoi::within(4656, 3520, false, None).unwrap();
    assert_eq!((roi.x, roi.y, roi.width, roi.height), (0, 0, 4656, 3520));
    // ASI2600 at bin 2: 6248/2 = 3124 wide, 4176/2 = 2088 high.
    let roi = FrameRoi::within(3124, 2088, true, None).unwrap();
    assert_eq!((roi.width, roi.height), (3120, 2088));
}

#[test]
fn a_subframe_keeps_its_start_on_mono_and_starts_on_an_even_cell_on_color() {
    let mono = FrameRoi::within(64, 48, false, Some(&sub(3, 5, 21, 9))).unwrap();
    assert_eq!((mono.x, mono.y, mono.width, mono.height), (3, 5, 16, 8));
    let color = FrameRoi::within(64, 48, true, Some(&sub(3, 5, 21, 9))).unwrap();
    assert_eq!((color.x, color.y, color.width, color.height), (2, 4, 16, 8));
}

#[test]
fn a_subframe_that_leaves_the_frame_or_rounds_to_nothing_does_not_fit() {
    assert!(FrameRoi::within(64, 48, false, Some(&sub(56, 0, 16, 8))).is_none());
    assert!(FrameRoi::within(64, 48, false, Some(&sub(0, 44, 16, 8))).is_none());
    assert!(FrameRoi::within(64, 48, false, Some(&sub(0, 0, 7, 8))).is_none());
    assert!(FrameRoi::within(64, 48, false, Some(&sub(u32::MAX, 0, 8, 8))).is_none());
    assert!(FrameRoi::within(64, 48, false, Some(&sub(48, 40, 16, 8))).is_some());
}

/// Mirroring an even-sized mosaic moves its pattern by one column or row.
#[test]
fn a_mirrored_mosaic_names_the_moved_pattern() {
    use BayerPattern::*;
    for (pattern, columns, rows, both) in [
        (Rggb, Grbg, Gbrg, Bggr),
        (Grbg, Rggb, Bggr, Gbrg),
        (Gbrg, Bggr, Rggb, Grbg),
        (Bggr, Gbrg, Grbg, Rggb),
    ] {
        assert_eq!(mirrored(pattern, false, false), pattern);
        assert_eq!(mirrored(pattern, true, false), columns);
        assert_eq!(mirrored(pattern, false, true), rows);
        assert_eq!(mirrored(pattern, true, true), both);
    }
}

#[test]
fn accessory_serials_read_as_before() {
    assert_eq!(
        accessory_serial([0xEA, 0xF0, 1, 2, 0, 0, 0, 0]).as_deref(),
        Some("EAF00102")
    );
    assert_eq!(accessory_serial([0; 8]), None);
}

/// An id the SDK no longer knows means the device left the bus once it was
/// open, and a wrong id before it was opened.
#[test]
fn an_unknown_id_on_an_open_device_reads_as_disconnected() {
    let open_checks: [fn(c_int) -> Result<(), DriverError>; 3] = [
        check_open_camera_error,
        check_open_focuser_error,
        check_open_wheel_error,
    ];
    let opening_checks: [fn(c_int) -> Result<(), DriverError>; 3] =
        [check_asi_error, check_eaf_error, check_efw_error];
    for code in [1, 2] {
        for check in open_checks {
            assert!(
                matches!(check(code), Err(DriverError::Disconnected)),
                "code {code}"
            );
        }
        for check in opening_checks {
            assert!(
                matches!(check(code), Err(DriverError::InvalidDevice(_))),
                "code {code}"
            );
        }
    }
    for (open, opening) in open_checks.into_iter().zip(opening_checks) {
        for code in [0, 3, 4, 5, 9, 11, 16, 99] {
            assert_eq!(
                format!("{:?}", open(code)),
                format!("{:?}", opening(code)),
                "code {code}"
            );
        }
    }
}

/// The two errors the rig logged on 2026-11-16 after the camera's USB path
/// dropped for 4 s, in the words the run saw them, mean a broken session;
/// a timeout or a refused value does not.
#[test]
fn the_rig_errors_after_a_usb_drop_mean_a_broken_session() {
    assert!(crate::camera_session_broken(
        "Failed to check exposure status: SDK error: ZWO camera reported a failed exposure"
    ));
    assert!(crate::camera_session_broken(
        "Failed to start native SDK camera exposure on native:zwo:1: SDK error: \
         ASI_ERROR_GENERAL_ERROR: General error - camera may be in use by another application"
    ));
    let started = check_asi_error(16).unwrap_err();
    assert!(
        matches!(started, DriverError::SessionLost(_)),
        "{started:?}"
    );
    assert!(
        crate::camera_session_broken(&started.to_string()),
        "{started}"
    );
    assert!(matches!(check_asi_error(11), Err(DriverError::Timeout(_))));
    assert!(!crate::camera_session_broken(
        "Operation timeout: ASI_ERROR_TIMEOUT: Operation timed out"
    ));
    assert!(!crate::camera_session_broken(
        "Failed to download image: Injected simulator fault: the driver reported a failure"
    ));
}

/// Each ASI error code reads as the failure the SDK header names, in the
/// words recorded sessions and the broken-session check know.
#[test]
fn asi_error_codes_read_as_the_header_names_them() {
    let texts = [
        (3, "SDK error: ASI_ERROR_INVALID_CONTROL_TYPE: Invalid control type"),
        (6, "SDK error: ASI_ERROR_INVALID_PATH: Cannot find file path"),
        (7, "SDK error: ASI_ERROR_INVALID_FILEFORMAT: Invalid file format"),
        (8, "SDK error: ASI_ERROR_INVALID_SIZE: Invalid video format size"),
        (9, "SDK error: ASI_ERROR_INVALID_IMGTYPE: Unsupported image format"),
        (10, "SDK error: ASI_ERROR_OUTOF_BOUNDARY: Start position out of boundary"),
        (11, "Operation timeout: ASI_ERROR_TIMEOUT: Operation timed out"),
        (12, "SDK error: ASI_ERROR_INVALID_SEQUENCE: Invalid operation sequence - stop capture first"),
        (13, "SDK error: ASI_ERROR_BUFFER_TOO_SMALL: Buffer size is too small"),
        (14, "SDK error: ASI_ERROR_VIDEO_MODE_ACTIVE: Camera is in video mode - may be in use by another application"),
        (15, "SDK error: ASI_ERROR_EXPOSURE_IN_PROGRESS: Exposure in progress"),
        (16, "SDK error: ASI_ERROR_GENERAL_ERROR: General error - camera may be in use by another application (NINA, SharpCap, etc.)"),
        (17, "SDK error: ASI_ERROR_INVALID_MODE: Invalid mode"),
        (18, "SDK error: ASI_ERROR_GPS_NOT_SUPPORTED: Camera does not support GPS"),
        (23, "SDK error: Unknown ASI error code: 23"),
        (-1, "SDK error: Unknown ASI error code: -1"),
    ];
    for (code, text) in texts {
        assert_eq!(
            check_asi_error(code).unwrap_err().to_string(),
            text,
            "{code}"
        );
    }
    assert!(check_asi_error(0).is_ok());
    assert_eq!(
        check_asi_error(1).unwrap_err().to_string(),
        "Invalid device: ASI_ERROR_INVALID_INDEX: No camera connected or camera index out of bounds"
    );
    assert_eq!(
        check_asi_error(2).unwrap_err().to_string(),
        "Invalid device: ASI_ERROR_INVALID_ID: Invalid camera ID - camera may have been disconnected"
    );
    assert!(matches!(check_asi_error(4), Err(DriverError::NotConnected)));
    assert!(matches!(check_asi_error(5), Err(DriverError::Disconnected)));
}
