// User-facing text, comments and docs are American English (owner rule):
// color, center, behavior, gray, canceled, license, catalog,
// organize/customize/optimize, analyze, theater, program, dialog.
//
// Scope: string literals in the Dart sources under every lib/ folder;
// comments in hand-written Dart, Rust, JS, CSS, HTML, Python, shell and YAML
// sources; Markdown prose outside code. Test folders, fixtures, generated
// code, third-party code and the audit registers are not scanned.
// Identifiers, wire values and quoted code are not English prose, so
// backticked text, [references], quoted text, URLs and words glued to code
// characters (`_`, `.member`, `::`, `(`) are skipped.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'source_literals.dart';

/// The repository root, from this package's folder.
const _root = '../..';

const _iseStems =
    'normal|serial|recogn|initial|raster|general|material|quant|parameter|'
    'parametr|synthes|memo|ellips|summar|ideal|capital|local|central|sanit|'
    'stabil|neutral|real|author|final|canonical|equal|plural|maxim|minim|'
    'emphas|penal|popular|weapon|alphabet|categor|regular|character|digit|'
    'parallel|linear|optim|synchron|organ|visual|styl|token|human|miniatur|'
    'monopol|custom|util|priorit|standard|apolog|amort|memor|polar|random|'
    'vector|modern|mobil|harmon|item|legal|special|symbol|global|critic|'
    'econom|energ|steril|magnet|container|discret|formal|homogen|individual|'
    'marginal|modular|national|privat|binar|virtual|trivial|rational|'
    'personal|sensit|public|decimal|factor|anonym|natural|ion';

/// British spellings as whole words, with an optional un-/re-/de-/mis- prefix.
final british = RegExp(
  r'\b(?:un|re|de|mis|non)?(?:'
  r'colour(?:s|ed|ing|ful|less|is(?:e|ed)|maps?)?|centre(?:s|d|line)?|'
  r'centring|behaviour(?:s|al|ally)?|'
  r'favour(?:s|ed|ing|ite|ites|able)?|honour(?:s|ed|ing|able)?|'
  r'neighbour(?:s|ing|hoods?)?|flavour(?:s|ed)?|labour|humour|rumour|vapour|'
  r'armour|endeavour|odour|rigour|vigour|harbour|'
  r'grey(?:s|ed|ing|scale|ish|er)?|cancell(?:ed|ing|ers?|able)|licence[sd]?|'
  r'catalogu(?:e|es|ed|ing)|dialogues?|analogues?|programmes?|theatres?|'
  r'(?:kilo|milli|centi|micro|nano)?metres?|litres?|fibres?|calibre|spectre|'
  r'lustre|meagre|sombre|manoeuvr(?:e|es|ing)|defences?|offences?|pretence|'
  r'(?:label|model|level|travel|signal|channel|marshal|tunnel|fuel|total|'
  r'dial|counsel|panel|equal|funnel|journal)l(?:ed|ing|ers?)|'
  r'fulfil(?:s|ment)?|enrol(?:s|ment)?|instalment|skilful|wilful|'
  r'judgements?|acknowledgements?|ageing|artefacts?|sceptic(?:al|ism)?|'
  r'aluminium|sulphur|practis(?:e|ed|ing)|focuss(?:ed|ing)|'
  r'benefitt(?:ed|ing)|specialit(?:y|ies)|orientated|learnt|misspelt|whilst|'
  r'amongst|enquir(?:y|ies|e)|analys(?:e|ed|ing|ers?)|paralys(?:e|ed)|'
  r'catalys(?:e|ed)|'
  r'(?:'
  '$_iseStems'
  r')is(?:e|ed|es|ing|ations?|ers?|able)'
  r')\b',
  caseSensitive: false,
);

/// Kept British words: `path` (from the repository root) -> words, each
/// with the reason it stays.
const _kept = <String, Map<String, String>>{
  // Wire values, keys and messages another system matches.
  'apps/desktop/lib/headless_api/handlers/device_handlers/camera_handlers.dart':
      {'cancelled': 'matches the native "Exposure cancelled" error'},
  'apps/desktop/lib/headless_api/handlers/safety_monitor_handlers.dart': {
    'cancelled': 'job state on the wire',
    'acknowledgement': 'settings key and REST route',
  },
  'apps/desktop/lib/headless_api/handlers/sequencer/sequencer_lifecycle_handlers.dart':
      {'cancelled': 'run state on the wire'},
  'apps/desktop/lib/headless_api/handlers/update_handlers.dart': {
    'cancelled': 'job error codes',
  },
  'apps/desktop/lib/headless_api/job_manager.dart': {
    'cancelled': 'job state and error codes on the wire',
  },
  'apps/desktop/lib/headless_api/run_state_script.dart': {
    'cancelled': 'run state on the wire',
  },
  'packages/skotiq_app/lib/screens/settings/widgets/update_settings.dart': {
    'cancelling': 'updater state on the wire',
    'cancelled': 'a variable inside an interpolation',
  },
  'packages/skotiq_astro/lib/src/filters/filter_names.dart': {
    'sulphur': 'matches filter names users type',
  },
  'packages/skotiq_app/lib/services/night_session/night_recent_solves.dart': {
    'cancelled': 'solve status stored in the database',
  },
  'packages/skotiq_astro/lib/src/catalogs/catalog_installer.dart': {
    'cancelled': 'install error and phase values',
  },
  'packages/skotiq_bridge/lib/src/event_display.dart': {
    'cancelled': 'native "Exposure cancelled" message, matched by the host',
  },
  'packages/skotiq_bridge/lib/src/event_wire/event_wire_custom.dart': {
    'cancelled': 'stop reason on the wire',
  },
  'packages/skotiq_core/lib/services.dart': {
    'neighbour': 'file name nearest_neighbour_matching.dart',
  },
  'packages/skotiq_core/lib/src/backend/demo_backend/demo_backend_camera.dart':
      {'cancelled': 'mirrors the native "Exposure cancelled" error'},
  'packages/skotiq_core/lib/src/backend/network_backend/remote_operations.dart':
      {'cancelled': 'host job state on the wire'},
  'packages/skotiq_core/lib/src/backend/sequencer_run_events.dart': {
    'cancelled': 'node status on the wire',
  },
  'packages/skotiq_core/lib/src/database/legacy_darkroom_state.dart': {
    'cancelled': 'stored job state',
  },
  'packages/skotiq_core/lib/src/errors/bridge_error_message.dart': {
    'cancelled': 'native "Operation cancelled" message',
  },
  'packages/skotiq_core/lib/src/errors/skotiq_error.dart': {
    'cancelled': 'matches either spelling of a native cancel message',
  },
  'packages/skotiq_core/lib/src/errors/skotiq_exception.dart': {
    'cancelled': 'native "Exposure cancelled" message',
  },
  'packages/skotiq_core/lib/src/models/darkroom/darkroom_job.dart': {
    'cancelled': 'job state on the wire',
  },
  'packages/skotiq_core/lib/src/models/focuser_backlash_progress.dart': {
    'analysing': 'calibration phase on the wire',
  },
  'packages/skotiq_core/lib/src/models/sequence/run_stop_classification.dart': {
    'cancelled': 'native "Sequence cancelled" notice and quoted native faults',
  },
  'packages/skotiq_core/lib/src/providers/autofocus_progress_provider.dart': {
    'cancelled': 'native autofocus status value',
  },
  'packages/skotiq_core/lib/src/providers/runtime_mirror/channels/autofocus_run_channel.dart':
      {'cancelled': 'mirror outcome value on the wire'},
  'packages/skotiq_core/lib/src/services/darkroom_autopilot/darkroom_seam.dart':
      {'cancelled': 'native outcome kind'},
  'packages/skotiq_core/lib/src/services/stack_and_share_runner.dart': {
    'cancelled': 'job error code',
  },
  'packages/skotiq_core/lib/src/services/science/default_science_backend.dart':
      {'neighbour': 'file name nearest_neighbour_matching.dart'},
  'packages/skotiq_remote_protocol/lib/src/rest/imaging.dart': {
    'flavour': 'JSON key',
  },
  'packages/skotiq_remote_protocol/lib/src/wire/routes/safety_monitor_api.dart':
      {'acknowledgement': 'REST route'},
  'tools/production/narrative_comment_audit.dart': {
    'colour': 'sample comment the audit tests itself against',
  },
  'tools/production/ui_consistency_audit.dart': {
    'grey': 'matches the Flutter Colors.grey name',
  },
  // Comments that name an enum variant or quote a value.
  'native/skotiq_native/bridge/src/api/sequencer/lifecycle.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/executor/start/recovery_driver.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/executor/start/run.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/executor/target_scheduler.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/node/context.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/node/instructions/plugin_node.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/node/logic/parallel.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/node/logic/sequential.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/node/logic/target_header.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/node/logic/target_scheduler.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/node/runtime.rs': {
    'cancelled': 'names NodeStatus::Cancelled',
  },
  'native/skotiq_native/sequencer/src/recovery/mod.rs': {
    'cancelled': 'names the Cancelled status',
  },
  'native/skotiq_native/sequencer/src/triggers/state/imaging_train.rs': {
    'cancelled': 'names the Cancelled outcome',
  },
  'native/skotiq_native/imaging/src/calibration_masters.rs': {
    'centre': 'pseudo-code naming the centre_adu variable',
  },
  // Proper names.
  'docs/features/planetarium.md': {
    'catalogue': 'New General Catalogue and Index Catalogue are titles',
  },
};

bool _isKept(String path, String word) =>
    _kept[path]?.containsKey(word.toLowerCase()) ?? false;

/// Generated files say so in their first lines.
bool _isGenerated(String path) {
  final head =
      File('$_root/$path').readAsLinesSync().take(6).join('\n').toLowerCase();
  return head.contains('generated') &&
      (head.contains('do not edit') || head.contains('automatically'));
}

/// Folders and files that are not scanned (see the header).
final _skipped = RegExp(
  r'(^|/)(test|tests|test_fixtures|test-fixtures|fixtures|integration_test|'
  r'third_party|hook|build|target|node_modules|\.dart_tool|graphify-out)/|'
  r'_test\.dart$|_tests?\.rs$|(^|/)tests?\.rs$|\.g\.dart$|\.freezed\.dart$|'
  r'frb_generated|generated_plugin|^\.github/workflows/|'
  r'^docs/production-readiness/|THIRD_PARTY|-commits\.md$|^tools/harness/|'
  r'^packages/skotiq_core/lib/src/utils/atomic_file\.dart$|depthlock_service/|'
  r'^native/skotiq_native/sequencer/src/node\.rs$',
);

final _scanned = RegExp(
  r'\.(dart|rs|js|mjs|css|html|md|py|sh|ya?ml|toml)$',
);

/// Tracked files, relative to the repository root.
List<String> _trackedFiles() {
  final result = Process.runSync('git', ['ls-files'], workingDirectory: _root);
  if (result.exitCode != 0) {
    throw StateError('git ls-files failed: ${result.stderr}');
  }
  return (result.stdout as String)
      .split('\n')
      .where(
        (f) =>
            f.isNotEmpty &&
            _scanned.hasMatch(f) &&
            !_skipped.hasMatch(f) &&
            !_isGenerated(f),
      )
      .toList();
}

/// Text that quotes code or a value rather than being prose.
final _quoted = RegExp(
  r'`[^`\n]*`|\]\([^)\n]*\)|\[[A-Za-z_][\w.$<>,: ]*\]|https?://\S+|'
  r"'[^'\n]{0,80}'|"
  r'"[^"\n]{0,80}"|<[^>\n]*>',
);

/// The British words in a run of prose, skipping quoted code and words glued
/// to code characters.
Iterable<String> _britishWords(String prose) sync* {
  final text = prose.replaceAllMapped(_quoted, (m) => ' ' * m[0]!.length);
  for (final m in british.allMatches(text)) {
    final before = m.start > 0 ? text[m.start - 1] : ' ';
    final after = m.end < text.length ? text[m.end] : ' ';
    final nextAfter = m.end + 1 < text.length ? text[m.end + 1] : ' ';
    if ('_\$.@#\\'.contains(before) || '_\$('.contains(after)) continue;
    if (after == '.' && RegExp(r'\w').hasMatch(nextAfter)) continue;
    if (before == ':' || (after == ':' && nextAfter == ':')) continue;
    final word = m[0]!;
    if (word != word.toLowerCase() &&
        word != word.toUpperCase() &&
        word.substring(1) != word.substring(1).toLowerCase()) {
      continue; // camelCase: an identifier
    }
    yield word;
  }
}

/// The comment text of one source line, or null when the line has none.
String? _comment(String path, String line) {
  final t = line.trimLeft();
  if (path.endsWith('.py') ||
      path.endsWith('.sh') ||
      path.endsWith('.yaml') ||
      path.endsWith('.yml') ||
      path.endsWith('.toml')) {
    return t.startsWith('#') ? t : null;
  }
  if (t.startsWith('//') ||
      t.startsWith('/*') ||
      t.startsWith('* ') ||
      t == '*' ||
      t.startsWith('<!--')) {
    return t;
  }
  // A trailing `//` comment after code with no string on the line.
  final i = line.indexOf(' // ');
  if (i > 0 && !line.substring(0, i).contains(RegExp('[\'"`]'))) {
    return line.substring(i);
  }
  return null;
}

/// Markdown prose: everything outside fenced code blocks.
Iterable<(int, String)> _markdownProse(List<String> lines) sync* {
  var fenced = false;
  for (var i = 0; i < lines.length; i++) {
    final t = lines[i].trimLeft();
    if (t.startsWith('```') || t.startsWith('~~~')) {
      fenced = !fenced;
      continue;
    }
    if (!fenced) yield (i + 1, lines[i]);
  }
}

void main() {
  test('the text in every lib folder uses American spelling', () {
    final libs = [
      for (final f in _trackedFiles())
        if (f.endsWith('.dart') && f.contains('/lib/')) f,
    ];
    final roots = {
      for (final f in libs) f.substring(0, f.indexOf('/lib/') + 4),
    }.toList()
      ..sort();
    final offenders = <String>[];
    for (final root in roots) {
      for (final literal in sourceLiterals(['$_root/$root'])) {
        final path = p.posix.relative(literal.path, from: _root);
        if (_skipped.hasMatch(path) || _isGenerated(path)) continue;
        for (final m in british.allMatches(literal.text)) {
          final before = m.start > 0 ? literal.text[m.start - 1] : ' ';
          final after = m.end < literal.text.length ? literal.text[m.end] : ' ';
          if (before == '_' || after == '_') continue;
          if (_isKept(path, m[0]!)) continue;
          offenders.add('$path:${literal.line}: ${literal.text}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('comments and docs use American spelling', () {
    final offenders = <String>[];
    for (final path in _trackedFiles()) {
      final lines = File('$_root/$path').readAsLinesSync();
      final Iterable<(int, String)> prose;
      if (path.endsWith('.md')) {
        prose = _markdownProse(lines);
      } else {
        prose = [
          for (var i = 0; i < lines.length; i++)
            if (_comment(path, lines[i]) case final c?) (i + 1, c),
        ];
      }
      for (final (line, text) in prose) {
        for (final word in _britishWords(text)) {
          if (_isKept(path, word)) continue;
          offenders.add('$path:$line: $word: ${text.trim()}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
