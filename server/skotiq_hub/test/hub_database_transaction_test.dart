import 'package:skotiq_hub/src/db/hub_database.dart';
import 'package:test/test.dart';

void main() {
  late HubDatabase hub;

  setUp(() {
    hub = HubDatabase.open(':memory:');
    hub.db.execute('CREATE TABLE t (v INTEGER);');
  });
  tearDown(() => hub.dispose());

  int count() =>
      hub.db.select('SELECT count(*) AS n FROM t;').first['n'] as int;

  test('commits what the body wrote and returns its result', () {
    final result = hub.transaction(() {
      hub.db.execute('INSERT INTO t VALUES (1);');
      return 'done';
    });
    expect(result, 'done');
    expect(count(), 1);
    expect(hub.db.autocommit, isTrue);
  });

  test('a throwing body rolls back and the error propagates', () {
    expect(
      () => hub.transaction<void>(() {
        hub.db.execute('INSERT INTO t VALUES (1);');
        throw StateError('refused');
      }),
      throwsStateError,
    );
    expect(count(), 0);
    expect(hub.db.autocommit, isTrue);
  });

  test('a result commitIf refuses rolls back and is still returned', () {
    final result = hub.transaction(() {
      hub.db.execute('INSERT INTO t VALUES (1);');
      return false;
    }, commitIf: (ok) => ok);
    expect(result, isFalse);
    expect(count(), 0);
    expect(hub.db.autocommit, isTrue);
  });
}
