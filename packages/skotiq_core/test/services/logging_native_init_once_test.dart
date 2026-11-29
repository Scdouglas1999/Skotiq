// The logging service never starts the native side: a host starts it, file
// log included, in `api_init_host` before the service exists. Where no native
// library is loaded (the phone, this test) the service still writes its own
// file and says so.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/utils.dart';

void main() {
  late Directory dataRoot;

  setUp(() => dataRoot = Directory.systemTemp.createTempSync('sk-log-once'));
  tearDown(() => dataRoot.deleteSync(recursive: true));

  test('without a native library the service logs to its own file', () async {
    final service = LoggingService(
      applicationSupportDirectoryProvider: () async => dataRoot,
      environment: const <String, String>{},
      currentLogFileProvider: () => null,
    );
    addTearDown(service.dispose);
    await service.initialize();

    final logged = [
      for (final entry in service.getRecentLogs())
        if (entry.source == 'LoggingService') entry.message,
    ];
    expect(logged, [
      'Logging service initialized',
      'Log directory: ${dataRoot.path}${Platform.pathSeparator}logs',
    ]);
  });
}
