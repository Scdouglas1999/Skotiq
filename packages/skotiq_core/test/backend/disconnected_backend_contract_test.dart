import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/src/errors/skotiq_exception.dart'
    show ConnectionException;

/// `DisconnectedBackend.noSuchMethod` answers with a failed future, which is
/// only a valid answer for members that return a future. Every other member
/// of the backend contract needs its own override.
void main() {
  final notConnected = throwsA(
    isA<ConnectionException>()
        .having(
          (e) => e.message,
          'message',
          'Not connected to server. Please connect to a Skotiq Headless '
              'Server first.',
        )
        .having(
          (e) => e.userMessage,
          'userMessage',
          'Not connected to a Skotiq Headless Server',
        ),
  );

  test('operations across every role fail with the not-connected error', () {
    final backend = DisconnectedBackend();
    addTearDown(backend.dispose);

    expect(backend.discoverDevices(DeviceType.camera), notConnected);
    expect(backend.mountPark('mount'), notConnected);
    expect(backend.focuserHalt('focuser'), notConnected);
    expect(backend.autofocusCancel(), notConnected);
    expect(backend.guiderGetStatus(), notConnected);
    expect(backend.sequencerStart(), notConnected);
    expect(backend.sequencerGetStatus(), notConnected);
    expect(backend.getProfiles(), notConnected);
    expect(backend.getImageThumbnail(1), notConnected);
    expect(backend.depthLockStatus(), notConnected);
  });

  test('a failing operation fails through its future, never synchronously', () {
    final backend = DisconnectedBackend();
    addTearDown(backend.dispose);

    late Future<void> pending;
    expect(() => pending = backend.mountPark('mount'), returnsNormally);
    expect(pending, notConnected);
  });

  test('members that are not futures keep their own behavior', () {
    final backend = DisconnectedBackend();
    expect(backend.dispatchPluginNodesLocally, isTrue);
    expect(backend.eventStream, isA<Stream<SkotiqEvent>>());
    expect(backend.polarAlignmentEvents, isA<Stream<Map<String, dynamic>>>());
    expect(
      () => backend.autoStretchImage(width: 1, height: 1, data: const [0]),
      notConnected,
    );
    backend.dispose();
  });

  // Both backends answer unknown members through noSuchMethod (their shared
  // NoHostBackend), so every member that is not a future needs an override in
  // the backend or in that base.
  String noHostBase() =>
      File('lib/src/backend/no_host_backend.dart').readAsStringSync();
  final catchAllBackends = <String, String Function()>{
    'DisconnectedBackend': () => [
      File('lib/src/backend/disconnected_backend.dart').readAsStringSync(),
      noHostBase(),
    ].join('\n'),
    'DemoBackend': () => [
      noHostBase(),
      for (final f in Directory(
        'lib/src/backend/demo_backend',
      ).listSync().whereType<File>().where((f) => f.path.endsWith('.dart')))
        f.readAsStringSync(),
    ].join('\n'),
  };

  for (final MapEntry(key: backendName, value: readSource)
      in catchAllBackends.entries) {
    test('every non-future member of the contract is overridden in '
        '$backendName', () {
      final sources = [
        ...Directory(
          'lib/src/backend/roles',
        ).listSync().whereType<File>().where((f) => f.path.endsWith('.dart')),
        File('lib/src/backend/skotiq_backend.dart'),
      ];
      final implementation = readSource();
      final roleSources = {
        for (final source in sources) source.path: source.readAsStringSync(),
      };

      // Only the interfaces this backend implements reach its noSuchMethod;
      // an optional capability it does not implement (callers test for it
      // with `is`) is never called on it.
      final header = RegExp(
        r'class (\w+)\b[^{;]*?\bimplements\b([^{]*)\{',
        dotAll: true,
      );
      Iterable<String> implementedBy(String text, String name) => [
        for (final match in header.allMatches(text))
          if (match.group(1) == name)
            ...RegExp(r'\w+').allMatches(match.group(2)!).map((m) => m[0]!),
      ];
      final implemented = <String>{};
      final pending = implementedBy(implementation, backendName).toList();
      while (pending.isNotEmpty) {
        final name = pending.removeLast();
        if (!implemented.add(name)) continue;
        for (final text in roleSources.values) {
          pending.addAll(implementedBy(text, name));
        }
      }
      expect(implemented, contains('SkotiqBackend'));

      // An abstract member: a declaration at class-member indent that ends
      // in `;` with no body. Fields and constructors of the data classes
      // that share these files are not at this indent with this shape.
      final member = RegExp(
        r'^  (?!static |final |const |factory |return |//)'
        r'([A-Za-z_][\w<>?,. ()]*?)\s+(?:get\s+)?(\w+)\s*(?:\(|;|=>)',
        multiLine: true,
      );
      final missing = <String>[];
      var abstractMembers = 0;
      for (final text in roleSources.values) {
        for (final interface in RegExp(
          r'abstract (?:interface )?class (\w+)[^{]*\{(.*?)^\}',
          multiLine: true,
          dotAll: true,
        ).allMatches(text)) {
          if (!implemented.contains(interface.group(1))) continue;
          for (final match in member.allMatches(interface.group(2)!)) {
            final returnType = match.group(1)!.trim();
            final name = match.group(2)!;
            abstractMembers++;
            if (returnType.startsWith('Future<')) continue;
            if (!RegExp('\\b$name\\b').hasMatch(implementation)) {
              missing.add('${interface.group(1)}.$name returns $returnType');
            }
          }
        }
      }

      expect(
        abstractMembers,
        greaterThan(150),
        reason: 'the scan found the roles',
      );
      expect(
        missing,
        isEmpty,
        reason:
            'noSuchMethod returns a failed Future; give these members an '
            'explicit override in $backendName',
      );
    });
  }
}
