/// The guide RMS PHD2 shows under its graph, computed the way PHD2 computes
/// it so Skotiq's number and PHD2's agree for the same steps. The Rust twin
/// is `skotiq_phd2::GuideRmsWindow`; both are checked against
/// `test_fixtures/guide_rms/phd2_graph_window.json`.
///
/// PHD2 (OpenPHDGuiding/phd2 `src/graph.cpp`, `src/guiding_stats.cpp`):
/// - each axis is the population standard deviation (mean removed) of the
///   step's mount-axis offset, `RADistanceRaw` / `DECDistanceRaw`, in guide
///   camera pixels; one sample or none reads 0;
/// - the total is `hypot(ra, dec)`;
/// - the window is the last `/graph/length` accepted steps, 100 unless the
///   user changed the graph's x-axis length (a setting the event server does
///   not expose);
/// - the first step after a dither, and every step while PHD2 settles, is
///   left out;
/// - the window is kept across guiding stops and starts.
library;

import 'dart:collection';
import 'dart:math' as math;

/// The graph length PHD2 uses until the user changes it.
const int phd2DefaultGraphLength = 100;

class GuideRmsWindow {
  GuideRmsWindow({this.length = phd2DefaultGraphLength}) : assert(length > 0);

  final int length;
  final Queue<double> _ra = Queue<double>();
  final Queue<double> _dec = Queue<double>();
  bool _ditherStarted = false;
  bool _settling = false;

  void guideStep(double raPx, double decPx) {
    if (_ditherStarted) {
      _ditherStarted = false;
      return;
    }
    if (_settling || !raPx.isFinite || !decPx.isFinite) return;
    _ra.addLast(raPx);
    _dec.addLast(decPx);
    if (_ra.length > length) {
      _ra.removeFirst();
      _dec.removeFirst();
    }
  }

  void dithered() => _ditherStarted = true;

  void settleBegan() => _settling = true;

  /// The settle ended, settled or not.
  void settleDone() => _settling = false;

  void clear() {
    _ra.clear();
    _dec.clear();
    _ditherStarted = false;
    _settling = false;
  }

  int get samples => _ra.length;

  double get raPx => _populationSigma(_ra);

  double get decPx => _populationSigma(_dec);

  double get totalPx {
    final ra = raPx;
    final dec = decPx;
    return math.sqrt(ra * ra + dec * dec);
  }

  /// The largest offset from the lock position in the window, per axis.
  double get peakRaPx => _peak(_ra);

  double get peakDecPx => _peak(_dec);

  static double _populationSigma(Queue<double> values) {
    final n = values.length;
    if (n < 2) return 0;
    final mean = values.fold<double>(0, (sum, v) => sum + v) / n;
    final variance =
        values.fold<double>(0, (sum, v) => sum + (v - mean) * (v - mean)) / n;
    return math.sqrt(variance);
  }

  static double _peak(Queue<double> values) =>
      values.fold<double>(0, (worst, v) => math.max(worst, v.abs()));
}
