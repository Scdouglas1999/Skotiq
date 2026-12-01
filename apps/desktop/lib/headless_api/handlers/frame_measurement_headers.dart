// Which HFR a frame-preview response is carrying.
//
// The live-preview HFR (`CapturedImageResult.stats.hfr`, built native-side by
// `frame_stats_result`) is the frame's one shape measurement (`frame_shape`):
// the number the grader judges, `captured_images.hfr` holds, and
// `/api/run-watch/frame-thumbnail` and `/api/camera/last-image*` publish on
// `x-frame-hfr`. Every preview response names that measurement on
// [kFrameHfrBasisHeader], and the clients render the name beside the number.

/// Response header naming which HFR measurement `x-frame-hfr` carries.
const String kFrameHfrBasisHeader = 'x-frame-hfr-basis';

/// Value of [kFrameHfrBasisHeader] on every live-preview response. The spelling
/// is wire: the run-watch page matches it.
const String kFrameHfrBasisLivePreview = 'live-preview-median-brightest-half';
