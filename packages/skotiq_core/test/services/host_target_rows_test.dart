// A host target row without a sky coordinate is left out of every read of
// the host's library, never shown or matched at 0h/+0°, and the other rows
// still read.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/src/backend/network_backend/host_data/remote_host_records.dart';
import '../harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _PinnedBackend extends BackendNotifier {
  _PinnedBackend(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

final _stamp = DateTime.utc(2026, 11, 30).toIso8601String();

Map<String, dynamic> _row(int id, String name, {bool coordinates = true}) => {
  'id': id,
  'name': name,
  if (coordinates) 'ra': 5.5,
  if (coordinates) 'dec': 22.0,
  'createdAt': _stamp,
  'updatedAt': _stamp,
};

void main() {
  final rows = [_row(1, 'M1'), _row(2, 'Broken', coordinates: false)];

  test('the host library list leaves out a row without RA/Dec', () async {
    final backend = _MockNetworkBackend();
    when(
      () => backend.host.imagingRecords.getAllTargets(),
    ).thenAnswer((_) async => rows);
    final records = RemoteHostRecords(
      backend,
      records: backend.host.imagingRecords,
      sequences: backend.host.sequences,
    );
    addTearDown(records.dispose);

    expect([for (final t in await records.getAllTargets()) t.name], ['M1']);
    expect(
      [for (final t in await records.watchAllTargets().first) t.name],
      ['M1'],
    );
  });

  test('a target search on the host keeps the rows it can read', () async {
    final backend = _MockNetworkBackend();
    when(
      () => backend.host.imagingRecords.searchTargets('M'),
    ).thenAnswer((_) async => rows);
    final container = ProviderContainer(
      overrides: [
        backendProvider.overrideWith((ref) => _PinnedBackend(ref, backend)),
      ],
    );
    addTearDown(container.dispose);

    final found = await container
        .read(targetLibraryServiceProvider)
        .searchTargets('M');

    expect([for (final t in found) t.name], ['M1']);
  });

  test('a row with a malformed field is left out, not the whole list', () {
    final read = targetsFromHostRows([
      _row(1, 'M1'),
      {..._row(2, 'Counted'), 'capturedSubs': 'twelve'},
    ]);

    expect([for (final t in read) t.name], ['M1']);
  });
}
