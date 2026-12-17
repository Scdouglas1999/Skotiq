import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_updater/skotiq_updater.dart';

class _MockUpdateService extends Mock implements UpdateService {}

/// The host serves /api/system/update/* only when the controller's start-up
/// read completes, so a fault reading one leftover file must not end the
/// update service for the session.
void main() {
  late Directory dataDir;
  late _MockUpdateService service;

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('skotiq_ctrl_bootstrap_');
    service = _MockUpdateService();
    when(() => service.getStagedUpdate()).thenAnswer((_) async => null);
    when(() => service.readStagedManifest()).thenAnswer((_) async => null);
    when(() => service.hasUpdateSource).thenReturn(true);
    when(() => service.dispose()).thenReturn(null);
  });

  tearDown(() => dataDir.delete(recursive: true));

  test('a pending marker that cannot be read leaves the controller '
      'working and says why', () async {
    when(() => service.verifyPendingInstall()).thenThrow(
      const PathNotFoundException(
        r'C:\Users\x\AppData\Roaming\Skotiq\Skotiq\updates\pending_install.json',
        OSError('The system cannot find the file specified', 2),
        'Cannot delete file',
      ),
    );
    final controller = UpdateController(
      service: service,
      currentVersion: '9.9.0',
      currentBuildNumber: 60,
      stateDirectory: () async => dataDir,
    );
    addTearDown(controller.dispose);

    await controller.bootstrap();

    expect(controller.status.state, UpdateLifecycleState.failed);
    expect(
      controller.status.message,
      'The previous update handoff could not be verified.',
    );
    expect(controller.status.lastError, contains('pending_install.json'));
  });
}
