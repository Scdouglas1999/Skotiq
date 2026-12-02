import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/night_control/panel/focus/focus_panel_vm.dart';

void main() {
  test('a canceled autofocus is canceled, not a failure and not idle', () {
    expect(
      nightAutofocusStatus(
        isRunning: false,
        hasError: false,
        hasResult: false,
        canceled: true,
      ),
      NightAutofocusStatus.canceled,
    );
    expect(
      nightAutofocusStatus(
        isRunning: false,
        hasError: true,
        hasResult: false,
        canceled: false,
      ),
      NightAutofocusStatus.failed,
    );
    expect(
      nightAutofocusStatus(
        isRunning: false,
        hasError: false,
        hasResult: false,
        canceled: false,
      ),
      NightAutofocusStatus.idle,
    );
  });
}
