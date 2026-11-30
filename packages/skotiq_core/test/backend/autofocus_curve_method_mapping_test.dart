import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/backend/ffi_backend.dart';

void main() {
  test('autofocus curve labels map to the native curves', () {
    expect(
      autofocusCurveMethodForNativeBridge('Hyperbolic'),
      bridge.AutofocusMethod.hyperbolic,
    );
    for (final label in ['Parabolic', 'Quadratic', ' quadratic ']) {
      expect(
        autofocusCurveMethodForNativeBridge(label),
        bridge.AutofocusMethod.quadratic,
        reason: label,
      );
    }
    for (final label in ['Trend Lines', 'V-Curve', 'VCurve', 'v_curve', '']) {
      expect(
        autofocusCurveMethodForNativeBridge(label),
        bridge.AutofocusMethod.vCurve,
        reason: label,
      );
    }
  });

  test('an unknown curve label is refused as an invalid parameter rather '
      'than run as a V-curve', () {
    expect(
      () => autofocusCurveMethodForNativeBridge(' Mystery '),
      throwsA(
        isA<bridge.SkotiqError>()
            .having((e) => e.kind, 'kind', bridge.ErrorKind.invalidParameter)
            .having(
              (e) => e.message,
              'message',
              "Unknown autofocus method 'mystery' "
                  '(expected VCurve, Hyperbolic, or Parabolic)',
            )
            .having((e) => e.retryable, 'retryable', isFalse),
      ),
    );
  });
}
