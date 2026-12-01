import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/services.dart';
import 'package:drift/native.dart';
import 'package:skotiq_core/src/database/database.dart';
import '../../harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

// A catalog suggestion that was never saved has no row id. The host refuses
// an id below 1.
SkotiqDatabase _db() => SkotiqDatabase.forTesting(NativeDatabase.memory());

void main() {
  test('an unsaved target has no goals and the host is not asked', () async {
    final remote = _MockNetworkBackend();
    final service = IntegrationGoalService(_db(), remote: remote.host.planning);

    expect(await service.progressForTarget(0), isEmpty);
    verifyNever(
      () => remote.host.planning.getIntegrationGoals(
        targetId: any(named: 'targetId'),
      ),
    );
  });

  test('a saved target still asks the host', () async {
    final remote = _MockNetworkBackend();
    when(
      () => remote.host.planning.getIntegrationGoals(targetId: 7),
    ).thenAnswer((_) async => const []);
    final service = IntegrationGoalService(_db(), remote: remote.host.planning);

    expect(await service.listForTarget(7), isEmpty);
    verify(
      () => remote.host.planning.getIntegrationGoals(targetId: 7),
    ).called(1);
  });
}
