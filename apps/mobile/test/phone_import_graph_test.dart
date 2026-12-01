import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The phone is a remote control (owner rule): its build must not compile the
/// host's push delivery (APNs/FCM, JWT signing), the LAN alert broadcaster,
/// mDNS registration, the shared viewing session or the pairing database.
void main() {
  final graph = _ImportGraph.load();
  final reached = graph.closureOf(p.absolute('lib/main.dart'));

  test('the phone build reaches no host runtime file', () {
    final reachedPaths = reached.keys
        .map(graph.packagePath)
        .whereType<String>()
        .toSet();
    expect(
      reachedPaths,
      containsAll([
        'skotiq_remote_protocol/client.dart',
        'skotiq_app/screens/settings/settings_catalog.dart',
      ]),
    );
    final hostFiles = reachedPaths.where(_isHostRuntime).toList()..sort();
    expect(hostFiles, isEmpty);
  });

  // The pairing database and push configuration are the host's files; shared
  // screens reach them through the host's pairing store role.
  test('nothing the phone builds brings the host stores in', () {
    final importers = <String>{};
    for (final entry in graph.edges.entries) {
      if (!reached.containsKey(entry.key)) continue;
      for (final target in entry.value) {
        if (graph.packagePath(target) ==
            'skotiq_remote_protocol/host_stores.dart') {
          importers.add(graph.packagePath(entry.key) ?? entry.key);
        }
      }
    }
    expect(importers, isEmpty);
  });
}

bool _isHostRuntime(String path) =>
    path == 'skotiq_remote_protocol/host.dart' ||
    path == 'skotiq_remote_protocol/host_stores.dart' ||
    path.startsWith('skotiq_remote_protocol/src/database/') ||
    path == 'skotiq_remote_protocol/src/pairing/pairing_database_store.dart' ||
    path == 'skotiq_remote_protocol/src/push/push_config.dart' ||
    path.startsWith('skotiq_remote_protocol/src/collaboration/') ||
    path.startsWith('skotiq_remote_protocol/src/discovery/mdns_') ||
    path == 'skotiq_remote_protocol/src/push/lan_push_broadcaster.dart' ||
    path == 'skotiq_remote_protocol/src/push/push_jwt.dart' ||
    path == 'skotiq_remote_protocol/src/push/push_token_store.dart' ||
    path == 'skotiq_remote_protocol/src/push/remote_push_delivery.dart';

/// Imports, exports and parts between the workspace's own Dart files. Packages
/// outside the workspace are not followed.
class _ImportGraph {
  _ImportGraph(this._packageRoots);

  factory _ImportGraph.load() {
    final configFile = File('.dart_tool/package_config.json').absolute;
    final config = jsonDecode(configFile.readAsStringSync()) as Map;
    final roots = <String, String>{};
    for (final package in (config['packages'] as List).cast<Map>()) {
      final name = package['name'] as String;
      if (!name.startsWith('skotiq')) continue;
      final rootUri = package['rootUri'] as String;
      final root = configFile.parent.uri.resolve(
        rootUri.endsWith('/') ? rootUri : '$rootUri/',
      );
      final lib = root.resolve((package['packageUri'] as String?) ?? 'lib/');
      roots[name] = p.normalize(lib.toFilePath());
    }
    return _ImportGraph(roots);
  }

  final Map<String, String> _packageRoots;
  final Map<String, Set<String>> edges = {};

  static final _directive = RegExp(
    r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]([^;]*);''',
    multiLine: true,
  );
  static final _conditional = RegExp(r'''if\s*\([^)]*\)\s*['"]([^'"]+)['"]''');

  /// Every file reachable from [start], mapped to the file that first
  /// reached it.
  Map<String, String?> closureOf(String start) {
    final parents = <String, String?>{start: null};
    final pending = [start];
    while (pending.isNotEmpty) {
      final file = pending.removeLast();
      final targets = edges[file] = _targetsOf(file);
      for (final target in targets) {
        if (parents.containsKey(target)) continue;
        parents[target] = file;
        pending.add(target);
      }
    }
    return parents;
  }

  /// `package/path` under the package's `lib/`, or null outside the workspace
  /// packages' libraries.
  String? packagePath(String file) {
    for (final entry in _packageRoots.entries) {
      if (p.isWithin(entry.value, file)) {
        return '${entry.key}/${p.posix.joinAll(p.split(p.relative(file, from: entry.value)))}';
      }
    }
    return null;
  }

  Set<String> _targetsOf(String file) {
    final source = File(file);
    // A conditional import may name a platform file that is not generated.
    if (!source.existsSync()) return const {};
    final targets = <String>{};
    for (final match in _directive.allMatches(source.readAsStringSync())) {
      final uris = [
        match.group(1)!,
        for (final c in _conditional.allMatches(match.group(2)!)) c.group(1)!,
      ];
      for (final uri in uris) {
        final resolved = _resolve(file, uri);
        if (resolved != null) targets.add(resolved);
      }
    }
    return targets;
  }

  String? _resolve(String from, String uri) {
    if (uri.startsWith('dart:')) return null;
    if (uri.startsWith('package:')) {
      final rest = uri.substring('package:'.length);
      final slash = rest.indexOf('/');
      final root = _packageRoots[rest.substring(0, slash)];
      if (root == null) return null;
      return p.normalize(p.join(root, rest.substring(slash + 1)));
    }
    return p.normalize(p.join(p.dirname(from), uri));
  }
}
