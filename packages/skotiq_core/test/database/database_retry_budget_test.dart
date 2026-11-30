// The retry budget of every database write that asks again, held to the
// numbers each site used before the retry moved into the database layer.
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/daos/delivery_journal_dao.dart';
import 'package:skotiq_core/src/database/daos/delivery_targets_dao.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/database/sqlite_busy.dart';
import 'package:skotiq_core/src/models/darkroom/darkroom_job.dart';
import 'package:skotiq_core/src/services/darkroom_autopilot/dawn_autopilot_service.dart';
import 'package:skotiq_core/src/services/darkroom_delivery/delivery_service.dart';

SqliteException _busy() =>
    SqliteException(extendedResultCode: 5, message: 'database is locked');

/// Runs a write that is always refused with [error] under [policy] on fake
/// time; returns the attempts made, the waits between them, and what escaped.
({int attempts, List<Duration> waits, Object? escaped}) _spend(
  DatabaseRetryPolicy policy,
  Object error,
) {
  var attempts = 0;
  final waits = <Duration>[];
  Object? escaped;
  fakeAsync((async) {
    var last = async.elapsed;
    retryDatabaseWrite<void>(() async {
      attempts++;
      if (attempts > 1) waits.add(async.elapsed - last);
      last = async.elapsed;
      throw error;
    }, policy: policy).catchError((Object e) {
      escaped = e;
    });
    async.elapse(const Duration(minutes: 1));
  });
  return (attempts: attempts, waits: waits, escaped: escaped);
}

const _ms = Duration(milliseconds: 1);

void main() {
  test('a DAO write: contention only, 3 attempts 250 ms apart', () {
    final busy = _spend(DatabaseRetryPolicy.busy, _busy());
    expect(busy.attempts, 3);
    expect(busy.waits, [_ms * 250, _ms * 250]);
    expect(busy.escaped, isA<SqliteException>());

    final other = _spend(DatabaseRetryPolicy.busy, StateError('constraint'));
    expect(other.attempts, 1);
  });

  test('a dawn job mark: 6 attempts, 250 ms doubling, job errors once', () {
    const policy = DawnAutopilotService.markRetryPolicy;
    final refused = _spend(policy, StateError('disk I/O error'));
    expect(refused.attempts, 6);
    expect(refused.waits, [
      _ms * 250,
      _ms * 500,
      _ms * 1000,
      _ms * 2000,
      _ms * 4000,
    ]);
    expect(refused.escaped, isA<StateError>());
    expect(_spend(policy, _busy()).attempts, 6);

    expect(_spend(policy, const DarkroomJobMissingException(7)).attempts, 1);
    expect(
      _spend(
        policy,
        const DarkroomJobTransitionException(
          7,
          DarkroomJobState.done,
          DarkroomJobState.running,
        ),
      ).attempts,
      1,
    );
  });

  test('a delivery journal write: any error, 3 attempts 200 ms apart', () {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final service = DeliveryService(
      targets: DeliveryTargetsDao(db),
      journal: DeliveryJournalDao(db),
      transportFactory: (_, __) => throw UnimplementedError(),
    );
    final refused = _spend(service.journalWriteRetry, StateError('refused'));
    expect(refused.attempts, 3);
    expect(refused.waits, [_ms * 200, _ms * 200]);
    expect(refused.escaped, isA<StateError>());
  });
}
