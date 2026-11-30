import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/bridge_events.dart' show PolarAlignStep;
import 'package:skotiq_app/screens/polar_alignment/polar_alignment_activity.dart';

typedef _Row = (PolarAlignStep?, String, int, String, int);

/// Every measuring status a three-point run publishes, with the step and
/// point it carries, and the activity line and progress point the screen
/// shows for it.
const _measuring = <_Row>[
  (
    PolarAlignStep.slewToPole,
    'Slewing to pole region (RA 22.48h, Dec 60°)...',
    0,
    'Slewing to the pole region',
    0,
  ),
  (
    PolarAlignStep.capture,
    'Capturing point 1/3...',
    1,
    'Capturing point 1 of 3',
    1
  ),
  (
    PolarAlignStep.solve,
    'Plate solving point 1/3...',
    1,
    'Plate solving point 1 of 3',
    1
  ),
  (
    PolarAlignStep.rotate,
    'Slewing to point 2...',
    1,
    'Slewing to point 2 of 3',
    2
  ),
  (
    PolarAlignStep.rotateByHand,
    'Rotate mount 30° and wait...',
    1,
    'Rotating to point 2 of 3',
    2
  ),
  (
    PolarAlignStep.capture,
    'Capturing point 2/3...',
    2,
    'Capturing point 2 of 3',
    2
  ),
  (
    PolarAlignStep.solve,
    'Plate solving point 2/3...',
    2,
    'Plate solving point 2 of 3',
    2
  ),
  (
    PolarAlignStep.rotate,
    'Slewing to point 3...',
    2,
    'Slewing to point 3 of 3',
    3
  ),
  (
    PolarAlignStep.rotateByHand,
    'Rotate mount 30° and wait...',
    2,
    'Rotating to point 3 of 3',
    3
  ),
  (
    PolarAlignStep.capture,
    'Capturing point 3/3...',
    3,
    'Capturing point 3 of 3',
    3
  ),
  (
    PolarAlignStep.solve,
    'Plate solving point 3/3...',
    3,
    'Plate solving point 3 of 3',
    3
  ),
  (null, 'Starting polar alignment...', 0, 'Point 0 of 3', 0),
  (null, 'Stopping polar alignment…', 2, 'Point 2 of 3', 2),
];

void main() {
  test('each measuring status reads as its activity and point', () {
    for (final (step, status, point, label, at) in _measuring) {
      expect(polarRunActivityLabel(step, point), label, reason: status);
      expect(polarRunEffectivePoint(step, point), at, reason: status);
    }
  });
}
