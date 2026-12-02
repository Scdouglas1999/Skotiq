import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:skotiq_bridge/skotiq_bridge.dart' show ErrorKind, SkotiqError;
import 'package:skotiq_core/services.dart' show DarkroomNativeOp;
import 'package:skotiq_core/src/errors/bridge_error_message.dart'
    show bridgeJsonReply;

import '../harness/args_fixture.dart';

/// A stopped run as the bridge entry point reports it: a canceled error whose
/// message is the outcome that says where it stopped. The fake throws it
/// through [bridgeJsonReply], the reader the app's calls go through.
const _cancelled = SkotiqError(
  kind: ErrorKind.cancelled,
  message: '{"kind":"cancelled","runId":"x","stage":"registering"}',
  retryable: false,
);

/// A native stand-in that records requests and writes the files a real build
/// would.
class FakeDarkroomNative {
  FakeDarkroomNative(this.lights);
  final Map<String, String> lights;
  final requests = <Map<String, dynamic>>[];
  final built = <String>[];
  final failFilters = <String>{};
  final cancelFilters = <String>{};

  /// The pre-pass answers as a run the operator stopped.
  bool cancelPreview = false;
  double retained = .9;
  List<Map<String, dynamic>> limiting = const [];

  /// The composite color role of a filter the native export reads in a
  /// longer name (`Baader_R` -> `R`). The bare `L`, `R`, `G` and `B` need no
  /// entry.
  Map<String, String> colorRoles = const {};

  /// File names the pre-pass reports as under the overlap minimum, so the
  /// build leaves them out.
  Set<String> underOverlap = const {};

  /// When set, every build waits for it, so a test can act mid-build.
  Completer<void>? buildGate;

  /// Completed when a build has started.
  Completer<void> buildStarted = Completer<void>();

  Future<Map<String, dynamic>> call(
    DarkroomNativeOp op,
    Map<String, dynamic> request,
  ) async {
    final args = <String, dynamic>{'op': op.name, ...request};
    requests.add(jsonDecode(jsonEncode(args)) as Map<String, dynamic>);
    expectNativeReadsEveryKeyAtEnd(request, [
      _argsFixtures[op.name]!,
    ], notRead: _passedBack(args));
    switch (args['op']) {
      case 'checkCalibration':
        return {};
      case 'registrationPreview':
        if (cancelPreview) {
          await bridgeJsonReply(() async => throw _cancelled);
        }
        final frames = [
          for (final g in args['groups'] as List)
            for (final l in g['lights'] as List)
              {
                'path': l['path'],
                'group': g['label'],
                'side': l['side'],
                'corners': [
                  [2, 2],
                  [97, 2],
                  [97, 77],
                  [2, 77],
                ],
                'overlap': underOverlap.contains(_name(l['path'])) ? .4 : 1.0,
                'included': !underOverlap.contains(_name(l['path'])),
                if (underOverlap.contains(_name(l['path'])))
                  'reason': 'Overlap 40% is under the 75% minimum',
              },
        ];
        return {
          'width': 100,
          'height': 80,
          'frames': frames,
          'crop': [2, 2, 97, 77],
          'retainedArea': retained,
          'minRetainedArea': args['minRetainedArea'],
          'meetsMinimum': retained >= (args['minRetainedArea'] as num),
          'limiting': limiting,
        };
      case 'build':
        final f = args['filter'] as String;
        built.add(f);
        if (!buildStarted.isCompleted) buildStarted.complete();
        if (buildGate != null) await buildGate!.future;
        if (cancelFilters.remove(f)) {
          await bridgeJsonReply(() async => throw _cancelled);
        }
        if (failFilters.contains(f)) {
          throw StateError('none of the subs could be folded');
        }
        for (final key in [
          'masterFitsPath',
          'coverageFitsPath',
          'previewPngPath',
        ]) {
          await File(args[key] as String).writeAsString('artifact');
        }
        return {
          'filter': f,
          'masterPath': args['masterFitsPath'],
          'coveragePath': args['coverageFitsPath'],
          'frameCount': 1,
          'totalIntegrationSec': 90.0,
          'folded': [
            for (final g in args['groups'] as List)
              for (final l in g['lights'] as List) {'path': l['path']},
          ],
          'skipped': [],
        };
      case 'deliverUniform':
        await Directory(args['outputDir'] as String).create();
        final files = <Map<String, dynamic>>[];
        for (final m in args['masters'] as List) {
          final file = File('${args['outputDir']}/${m['filter']}.fits');
          await file.writeAsString('linear');
          files.add({
            'path': file.path,
            'previewPath': '${file.path}.png',
            'channels': 1,
          });
        }
        // The native export writes the RGB composite when R, G and B are all
        // built, and the LRGB one when L is too, from the first master of
        // each role, and names the masters each one combines. Each master's
        // filter arrives as a file-safe key, `<filter>-<hash>`.
        final byRole = <String, String>{};
        for (final m in args['masters'] as List) {
          final key = '${m['filter']}';
          final name = key.split('-').first;
          final role =
              colorRoles[name] ??
              (const {'L', 'R', 'G', 'B'}.contains(name) ? name : null);
          if (role != null) byRole.putIfAbsent(role, () => key);
        }
        Map<String, dynamic>? composites;
        if (byRole.keys.toSet().containsAll(['R', 'G', 'B'])) {
          composites = {};
          for (final kind in ['RGB', if (byRole.containsKey('L')) 'LRGB']) {
            final stem = '${args['outputDir']}/${kind}_linear';
            await File('$stem.fits').writeAsString('linear rgb');
            final key = kind.toLowerCase();
            composites['${key}Path'] = '$stem.fits';
            composites['${key}XisfPath'] = '$stem.xisf';
            composites['${key}PreviewPath'] = '$stem.png';
            composites['${key}Filters'] = [
              for (final role in kind.split('')) byRole[role],
            ];
          }
        }
        return {
          'masters': files,
          'width': 95,
          'height': 75,
          'crop': [2, 2, 97, 77],
          'retainedArea': retained,
          'composites': composites,
        };
    }
    throw StateError('unexpected op ${args['op']}');
  }
}

String _name(Object? path) => '$path'.split('/').last;

/// The `ffi_args` fixture of each master_accumulate op the build service sends.
const _argsFixtures = {
  'checkCalibration': 'master_accumulate_check_calibration',
  'registrationPreview': 'master_accumulate_registration_preview',
  'build': 'master_accumulate_build',
  'deliverUniform': 'master_accumulate_deliver_uniform',
};

/// Keys the build service sends that the native side drops, by op.
///
/// The plan's groups go to the build whole, so the plan's own bookkeeping
/// (`groupId`, `filter`, `warnings`, a light's `id`) rides along unread; the
/// build also drops a light's pier `side`, which only the framing pre-pass
/// reads. A light's `known` footprint is the pre-pass's own reply record,
/// passed back whole, of which the native side reads only the measured
/// fields. Each is listed when the request carries it.
const _dropped = {
  'build': {
    'groups[].groupId',
    'groups[].filter',
    'groups[].warnings',
    'groups[].lights[].id',
    'groups[].lights[].side',
  },
  'registrationPreview': {
    'groups[].lights[].known.path',
    'groups[].lights[].known.group',
    'groups[].lights[].known.side',
    'groups[].lights[].known.overlap',
    'groups[].lights[].known.included',
    'groups[].lights[].known.reason',
  },
};

Set<String> _passedBack(Map<String, dynamic> args) {
  final dropped = _dropped[args['op']];
  if (dropped == null) return const {};
  return unreadArgKeys(args, [
    'master_accumulate_op',
    _argsFixtures[args['op']]!,
  ]).intersection(dropped);
}
