// Ending the imaging session parks the mount only after the session has
// ended, and only when asked; a session that fails to end parks nothing.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/services/command_action_result.dart';
import 'package:skotiq_app/services/mount_command_service.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

final _log = <String>[];

class _Session extends SessionStateNotifier {
  _Session(super.ref, {this.fails = false});

  final bool fails;

  @override
  Future<void> endSession({
    SessionStatus status = SessionStatus.completed,
  }) async {
    if (fails) throw StateError('database closed');
    _log.add('end');
  }
}

class _Mount extends MountCommandService {
  _Mount(super.ref);

  @override
  Future<CommandActionResult> park() async {
    _log.add('park');
    return CommandActionResult.ok;
  }
}

ProviderContainer _container({bool endFails = false}) {
  _log.clear();
  final container = ProviderContainer(
    overrides: [
      sessionStateProvider
          .overrideWith((ref) => _Session(ref, fails: endFails)),
      mountCommandServiceProvider.overrideWith(_Mount.new),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  test('the mount parks after the session ends', () async {
    final container = _container();
    final result = await container
        .read(mountCommandServiceProvider)
        .endSessionThenPark(park: true);
    expect(result?.isSuccess, isTrue);
    expect(_log, ['end', 'park']);
  });

  test('no park unless asked', () async {
    final container = _container();
    final result = await container
        .read(mountCommandServiceProvider)
        .endSessionThenPark(park: false);
    expect(result, isNull);
    expect(_log, ['end']);
  });

  test('a session that does not end parks nothing', () async {
    final container = _container(endFails: true);
    await expectLater(
      container
          .read(mountCommandServiceProvider)
          .endSessionThenPark(park: true),
      throwsStateError,
    );
    expect(_log, isEmpty);
  });
}
