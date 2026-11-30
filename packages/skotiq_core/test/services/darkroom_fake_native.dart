import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:skotiq_core/services.dart' show DarkroomNativeOp;

import '../harness/args_fixture.dart';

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
          throw '{"kind":"cancelled","runId":"x","stage":"registering"}';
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
          throw '{"kind":"cancelled","runId":"x","stage":"registering"}';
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
        // built, and the LRGB one when L is too. Each master's filter arrives
        // as a file-safe key, `<filter>-<hash>`.
        final filters = {
          for (final m in args['masters'] as List)
            '${m['filter']}'.split('-').first,
        };
        Map<String, dynamic>? composites;
        if (filters.containsAll(['R', 'G', 'B'])) {
          composites = {};
          for (final kind in ['RGB', if (filters.contains('L')) 'LRGB']) {
            final stem = '${args['outputDir']}/${kind}_linear';
            await File('$stem.fits').writeAsString('linear rgb');
            final key = kind.toLowerCase();
            composites['${key}Path'] = '$stem.fits';
            composites['${key}XisfPath'] = '$stem.xisf';
            composites['${key}PreviewPath'] = '$stem.png';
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
