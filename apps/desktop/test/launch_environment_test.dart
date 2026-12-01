// How the launch reads its environment variables.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_desktop/launch_arguments.dart';

void main() {
  group('trimToNull', () {
    test('null, empty and blank input is null', () {
      expect(trimToNull(null), isNull);
      expect(trimToNull(''), isNull);
      expect(trimToNull('   '), isNull);
      expect(trimToNull('\t \n'), isNull);
    });

    test('a real value is trimmed and keeps its inside', () {
      expect(trimToNull('  hello  '), 'hello');
      expect(trimToNull('\ttoken\n'), 'token');
      expect(trimToNull('value'), 'value');
      expect(trimToNull('  a b  '), 'a b');
    });
  });

  group('environmentFlag', () {
    test('1, true and yes are on, in any case and with spaces', () {
      for (final value in ['1', 'true', 'TRUE', ' yes ', 'Yes']) {
        expect(
          LaunchOption.tls.environmentFlag({'SKOTIQ_TLS': value}),
          isTrue,
          reason: value,
        );
      }
    });

    test('anything else, or no variable, is off', () {
      for (final value in ['0', 'false', 'no', '', 'on']) {
        expect(
          LaunchOption.tls.environmentFlag({'SKOTIQ_TLS': value}),
          isFalse,
          reason: value,
        );
      }
      expect(LaunchOption.tls.environmentFlag(const {}), isFalse);
      expect(LaunchOption.requireAuth.environmentFlag(const {}), isFalse);
    });
  });

  test(
    'firstValue takes the command line first, then a non-empty variable',
    () {
      const env = {'SKOTIQ_REMOTE_HOST': 'from-env'};
      expect(
        LaunchOption.remoteHostAddress.firstValue([
          '--remote-host=a',
          '--remote-host=b',
        ], env),
        'a',
      );
      expect(
        LaunchOption.remoteHostAddress.firstValue(const [], env),
        'from-env',
      );
      expect(
        LaunchOption.remoteHostAddress.firstValue(const [], {
          'SKOTIQ_REMOTE_HOST': '',
        }),
        isNull,
      );
    },
  );
}
