// The demo rig rows are shown only in the phone app, so only the phone's
// Settings search offers them; a computer's search would send to a row its
// page never shows.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/settings_search_terms.dart';
import 'package:skotiq_core/utils.dart' show DeviceTraits;

const _demoRigRows = ['Testing', 'Demo rig (testing)'];

void main() {
  tearDown(() => DeviceTraits.debugOverride = null);

  test('a computer\'s search does not offer the demo rig rows', () {
    final terms = settingsSearchTerms('replay-debug');
    for (final row in _demoRigRows) {
      expect(terms, isNot(contains(row)));
    }
    expect(terms, contains('Replay decision logging'));
  });

  test('the phone\'s search offers them in Replay & debug', () {
    DeviceTraits.debugOverride = DeviceTraits.phone;
    final terms = settingsSearchTerms('replay-debug');
    for (final row in _demoRigRows) {
      expect(terms, contains(row));
    }
    expect(settingsSearchKeys(), contains('replay-debug'));
  });
}
