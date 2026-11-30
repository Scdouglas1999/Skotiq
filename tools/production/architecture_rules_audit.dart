import 'dart:convert';
import 'dart:io';

import 'src/audit_scope.dart';

/// Architecture rules audit: the structural rules of the codebase that a
/// machine can check, each failure naming where the change belongs instead.
///
/// Rules:
///   package-direction   A Dart package or Rust crate uses only the packages
///                       below it (`_dartPackages`, `_rustCrates`), and
///                       skotiq_astro stays pure Dart.
///   backend-class       Only the backend files test or cast a backend's
///                       class (`is NetworkBackend`, `as FfiBackend`, ...).
///   src-import          No file imports another package's `src/` files.
///   node-dispatch       No new per-node-type dispatch (a switch, `is` chain
///                       or Rust `match` naming [_dispatchThreshold] or more
///                       node types) outside the node table.
///   core-layers         skotiq_core's `lib/src/` directories are layered
///                       ([_coreLayers], lowest first) and a file imports
///                       only its own layer and the layers below it.
///   core-services-riverpod
///                       No file under skotiq_core's `lib/src/services/`
///                       imports Riverpod: a service takes its collaborators
///                       as arguments and the provider that builds it passes
///                       them.
///   core-barrels        skotiq_core has one barrel per `lib/src/` directory
///                       and no union of them: a barrel exports only its own
///                       directory, nothing under `src/` re-exports another
///                       layer or imports a barrel, and no import of a core
///                       barrel carries `hide`.
///   app-shared          skotiq_app's shared folders (widgets/, services/,
///                       utils/, tours/, localization/ and the route table
///                       in router/) import no screen and none of the files
///                       that put the app together.
///   host-screens        apps/desktop (the host, its headless API and their
///                       tests) imports no skotiq_app screen: what the host
///                       serves cannot change when a screen folder moves.
///   app-feedback        A transient notice is a snackbar shown through
///                       skotiq_app's utils/snackbar_helper.dart, which places
///                       it clear of the shell's bottom chrome; no other
///                       library code calls `showSnackBar` or shows a toast, or
///                       shows a failure as an info snackbar.
///   leaf-logger         A `package:logging` logger in library code is
///                       built as `Logger('skotiq.<Name>')`: the app log
///                       takes only records under `skotiq.`. An app's
///                       `main` starts with `Log.listen();`, so records
///                       logged before the logging service exists are kept.
///   one-helper          A helper kept once ([_oneHelpers]) is declared or
///                       called only where it lives: a second copy of it, or
///                       a hand-rolled use, goes through the one copy. An
///                       exposure length is shown through
///                       QuantityFormat.exposure, never interpolated by hand
///                       before a unit ([_handExposureLabel]).
///
/// Sites that existed when a rule was introduced are listed, by count, in the
/// baseline file (`tools/production/architecture_rules_baseline.json`). A key
/// names the package and import (src-import), the layer and file name
/// (core-layers, core-services-riverpod) or the file name and enclosing declaration (the other two),
/// never a line number, so moving code does not touch the baseline. Only a
/// count above the baseline fails.
///
/// Usage (from the repository root):
///   dart run tools/production/architecture_rules_audit.dart
///       [--baseline <file>] [--scope <audit-scope.yaml>] [--sync-baseline]
///       [--list-sites]
///
/// `--list-sites` prints every counted site (location -> baseline key) as
/// JSON and exits, for reviewing the baseline.
///
/// `--sync-baseline` lowers counts to what the tree still has and drops
/// entries that are gone. It never adds an entry: a new allowed site is a
/// hand edit with a reason.
///
/// Exit code: 0 clean, 1 violations, 2 configuration error.
const _defaultBaselinePath =
    'tools/production/architecture_rules_baseline.json';

const _nodeTablePath =
    'packages/skotiq_core/lib/src/models/sequence/sequence_models/node_kinds.dart';

/// A switch, `is` chain or `match` that names this many node types or more is
/// a per-node-type dispatch. Domain predicates ("steps that capture", "steps
/// that move the mount") name fewer.
const _dispatchThreshold = 8;

/// Lines between two `is <NodeType>` tests that still belong to one chain.
const _isChainGap = 60;

class _DartPackage {
  const _DartPackage(this.mayUse, {this.pureDart = false, this.instead = ''});

  /// Workspace packages this package may depend on and import.
  final Set<String> mayUse;

  /// Library code may not import Flutter (`package:flutter/`, `dart:ui`).
  final bool pureDart;

  /// What to do instead when the package reaches above itself.
  final String instead;
}

/// The layering of the Dart workspace, lowest first. A package may use only
/// the packages listed for it. Adding a package: add its row here with the
/// packages below it.
const _dartPackages = <String, _DartPackage>{
  'skotiq_astro': _DartPackage(
    {},
    pureDart: true,
    instead:
        'skotiq_astro is the pure-Dart bottom layer (astronomy, catalogs, '
        'formatters). Keep it free of Flutter and of other Skotiq packages; '
        'callers pass in what it needs.',
  ),
  'skotiq_design': _DartPackage({'skotiq_astro'}),
  'skotiq_relay': _DartPackage(
    {},
    pureDart: true,
    instead:
        'skotiq_relay also runs alone as the relay server (bin/relay.dart, '
        'Dockerfile). Keep it free of Flutter and of other Skotiq packages.',
  ),
  'skotiq_remote_protocol': _DartPackage(
    {},
    instead:
        'skotiq_remote_protocol holds the wire (routes, DTOs, error body, '
        'the codec kit) shared by host and client; it depends on nothing '
        'above it.',
  ),
  // The event codec reads its fields with the codec kit's wire readers.
  'skotiq_bridge': _DartPackage(
    {'skotiq_remote_protocol'},
    instead:
        'skotiq_bridge is generated by flutter_rust_bridge; change the Rust '
        'API under native/skotiq_native/bridge/src/api and regenerate.',
  ),
  'skotiq_plugins': _DartPackage({}),
  'skotiq_updater': _DartPackage({'skotiq_remote_protocol'}),
  'skotiq_ui': _DartPackage(
    {'skotiq_astro', 'skotiq_design'},
    instead:
        'skotiq_ui is the design system and sits beside skotiq_core, not '
        'above it: take data through constructor parameters, or move shared '
        'pure logic down into skotiq_astro.',
  ),
  'skotiq_planetarium': _DartPackage(
    {'skotiq_astro', 'skotiq_design'},
    instead:
        'skotiq_planetarium renders the sky from skotiq_astro data; app '
        'state reaches it through parameters from skotiq_app.',
  ),
  'skotiq_core': _DartPackage(
    {
      'skotiq_astro',
      'skotiq_bridge',
      'skotiq_plugins',
      'skotiq_remote_protocol',
    },
    instead:
        'skotiq_core holds logic, providers and backends, no widgets: put the '
        'widget in skotiq_app (or a generic component in skotiq_ui) and let '
        'it read the core provider.',
  ),
  'skotiq_app': _DartPackage(
    {
      'skotiq_astro',
      'skotiq_bridge',
      'skotiq_core',
      'skotiq_design',
      'skotiq_planetarium',
      'skotiq_plugins',
      'skotiq_remote_protocol',
      'skotiq_ui',
      'skotiq_updater',
    },
    instead:
        'skotiq_app is shared UI; desktop- or phone-only entry code goes in '
        'apps/desktop or apps/mobile.',
  ),
  'skotiq_desktop': _DartPackage({
    'skotiq_app',
    'skotiq_astro',
    'skotiq_bridge',
    'skotiq_core',
    'skotiq_design',
    'skotiq_planetarium',
    'skotiq_plugins',
    'skotiq_relay',
    'skotiq_remote_protocol',
    'skotiq_ui',
    'skotiq_updater',
  }),
  'skotiq_mobile': _DartPackage({
    'skotiq_app',
    'skotiq_astro',
    'skotiq_bridge',
    'skotiq_core',
    'skotiq_design',
    'skotiq_planetarium',
    'skotiq_plugins',
    'skotiq_relay',
    'skotiq_remote_protocol',
    'skotiq_ui',
    'skotiq_updater',
  }),
  'skotiq_mobile_e2e': _DartPackage({
    'skotiq_app',
    'skotiq_astro',
    'skotiq_core',
    'skotiq_desktop',
    'skotiq_mobile',
    'skotiq_remote_protocol',
    'skotiq_ui',
  }),
};

/// The layering of the Rust workspace (`native/skotiq_native`), lowest first.
const _rustCrates = <String, Set<String>>{
  _rustTestSupport: {},
  // Positional astronomy: sidereal time, precession, alt/az, refraction,
  // separation. Below every crate that points a telescope or reads a sky
  // position, so a driver and the sequencer share one sky.
  'skotiq_astro_math': {},
  // The frame vocabulary: the color filter array a camera reports and the
  // imaging code demosaics, and the filter-name rule, one crate below both.
  'skotiq_frame': {},
  'skotiq_device': {'skotiq_frame'},
  // A frame and its files: pixels, FITS header, the FITS, XISF and camera raw
  // codecs. Below imaging and the drivers, so a driver decodes what its camera
  // sends without the processing code.
  'skotiq_frame_codec': {'skotiq_frame'},
  'skotiq_imaging': {'skotiq_astro_math', 'skotiq_frame', 'skotiq_frame_codec'},
  // Runs a program to its exit status in a host whose runtime collects
  // every child process.
  'skotiq_process': {},
  'skotiq_phd2': {'skotiq_process'},
  'skotiq_updater': {},
  'skotiq_platesolve': {'skotiq_imaging', 'skotiq_process'},
  'skotiq_processing': {
    'skotiq_astro_math',
    'skotiq_imaging',
    'skotiq_platesolve',
  },
  'skotiq_alpaca': {'skotiq_device'},
  'skotiq_ascom': {'skotiq_device'},
  // An INDI camera sends its frames as FITS or XISF files, which the frame
  // codecs decode, as the native drivers' camera raw files.
  'skotiq_indi': {'skotiq_device', 'skotiq_frame_codec'},
  'skotiq_native': {
    'skotiq_astro_math',
    'skotiq_frame',
    'skotiq_frame_codec',
    'skotiq_device',
  },
  'skotiq_sequencer': {
    'skotiq_astro_math',
    'skotiq_frame',
    'skotiq_device',
    'skotiq_imaging',
    'skotiq_platesolve',
    'skotiq_process',
  },
  'skotiq_bridge': {
    'skotiq_alpaca',
    'skotiq_astro_math',
    'skotiq_ascom',
    'skotiq_frame',
    'skotiq_device',
    'skotiq_imaging',
    'skotiq_indi',
    'skotiq_native',
    'skotiq_phd2',
    'skotiq_platesolve',
    'skotiq_processing',
    'skotiq_sequencer',
  },
};

/// Test support only: the fixture pins the crates' tests share with the app's
/// tests. Every crate may take it as a dev-dependency, none as a dependency.
const _rustTestSupport = 'skotiq_wire_fixtures';

const _rustInstead =
    'Driver crates speak the skotiq_device vocabulary and know nothing of the '
    'sequencer or the bridge; the sequencer reaches devices through its '
    'DeviceOps traits, and only the bridge crate wires crates together.';

/// Files that own the backend classes and may name them.
bool _mayNameBackendClass(String path) =>
    path == 'packages/skotiq_core/lib/src/backend/remote_host.dart' ||
    path == 'packages/skotiq_core/lib/src/backend/network_backend.dart' ||
    path == 'packages/skotiq_core/lib/src/backend/ffi_backend.dart' ||
    path == 'packages/skotiq_core/lib/src/backend/disconnected_backend.dart' ||
    path == 'packages/skotiq_core/lib/src/providers/backend_provider.dart' ||
    path.startsWith('packages/skotiq_core/lib/src/backend/network_backend/') ||
    path.startsWith('packages/skotiq_core/lib/src/backend/ffi_backend/') ||
    path.startsWith('packages/skotiq_core/lib/src/backend/demo_backend/');

const _backendInstead =
    'Ask the backend, not its class: `backend.remoteHost?.<role>` for host '
    'data, `backend.hostPlace` (packages/skotiq_core/lib/src/backend/host_place.dart) '
    'or `isRemoteModeProvider` '
    '(packages/skotiq_core/lib/src/backend/remote_host.dart). Something only '
    'a linked host has becomes a role in backend/roles/host_data/ with a '
    'getter on RemoteHost.';

const _srcImportInstead =
    'Import the package\'s public library (package:<pkg>/<pkg>.dart, or a '
    'named library such as package:skotiq_remote_protocol/wire.dart). If the '
    'name you need is not exported, export it from that library.';

/// The node table itself, in Dart and in Rust.
const _nodeTableFiles = {
  'packages/skotiq_core/lib/src/models/sequence/sequence_models/node_kinds.dart',
  'packages/skotiq_core/lib/src/models/sequence/sequence_models/node_kind.dart',
  'native/skotiq_native/sequencer/src/lib.rs',
  'native/skotiq_native/sequencer/src/node/registry.rs',
};

const _dispatchInstead =
    'Put the per-type fact on the node table: a field of NodeKind '
    '(packages/skotiq_core/lib/src/models/sequence/sequence_models/'
    'node_kind.dart), set per type in node_kinds.dart, read as '
    '`node.kind.<field>`. In Rust it belongs on NodeType '
    '(sequencer/src/lib.rs) or in execute_instruction (sequencer/src/node/'
    'registry.rs). When the compiler\'s exhaustiveness check is the point '
    '(a widget per type), add the site to the baseline with a reason.';

const _coreLib = 'packages/skotiq_core/lib/';
const _coreSrc = '${_coreLib}src/';

/// Barrels that are not named after a `lib/src/` directory, and the directory
/// each exports.
const _coreExtraBarrels = {'bridge_events': 'backend'};

const _coreBarrelsInstead =
    'skotiq_core has one barrel per lib/src/ directory (backend.dart, '
    'database.dart, errors.dart, models.dart, providers.dart, services.dart, '
    'settings.dart, utils.dart), so an import says which layer a file depends '
    'on. Export a file from the barrel of the directory it is in; inside '
    'lib/src/ import the file that declares a name, not a barrel and not a '
    're-export from another layer. When two layers want the same name, '
    'rename one where it is declared; do not hide it at the import.';

/// The layers of skotiq_core, one per `lib/src/` directory, lowest first. A
/// file may import its own layer and the layers before it. Importing a
/// layer's barrel (`package:skotiq_core/<layer>.dart`) is the same dependency
/// as importing one of its files.
const _coreLayers = [
  'utils',
  'errors',
  'models',
  'settings',
  'database',
  'backend',
  'services',
  'providers',
];

const _coreLayersInstead =
    'skotiq_core is layered utils, errors, models, settings, database, '
    'backend, services, providers (lowest first), and a file imports only its '
    'own layer and the ones below. A value type, enum or pure function that a '
    'lower layer needs moves down to the lowest layer that uses it (plain '
    'values to models/); an interface moves down to the layer of its lowest '
    'implementer; a call upward becomes a parameter or a callback the higher '
    'layer passes in. A service takes what it reads from a provider as a '
    'constructor or function argument (a reader closure when the value can '
    'change), and the provider that builds the service passes it; a class that '
    'only wires providers together belongs in providers/.';

const _riverpodPackages = {'flutter_riverpod', 'riverpod', 'hooks_riverpod'};

const _coreServicesRiverpodInstead =
    'Services are plain Dart. Take the collaborators the service reads as '
    'constructor or function arguments (a `T Function()` reader where the '
    'value changes under the service, a callback for a write) and build the '
    'service in a provider under providers/, which reads and watches the '
    'other providers. Declare providers in providers/, not beside the service. '
    'A class that only wires providers together belongs in providers/.';

const _appLib = 'packages/skotiq_app/lib/';

/// The folders of skotiq_app that any feature may import.
const _appSharedFolders = {
  'widgets',
  'services',
  'utils',
  'tours',
  'localization',
  'router',
};

/// The files that put the app together, and so know every screen.
const _appComposition = {
  '${_appLib}app.dart',
  '${_appLib}skotiq_app.dart',
  '${_appLib}router/app_router.dart',
};

const _appSharedInstead =
    'A file under widgets/, services/, utils/, tours/, localization/ or '
    'router/ is used by two or more features and imports no screen. If only '
    'one feature uses it, move it into screens/<feature>/. If it needs '
    'something a screen declares, move that declaration down beside it (a '
    'route or tab enum goes in router/), or pass the value in.';

const _hostScreensInstead =
    'The host reads state and APIs that live in skotiq_app/services or '
    'skotiq_core. Move the declaration the host needs out of screens/ into '
    'services/ (a screen keeps its view models and imports it from there).';

const _snackbarHelper = '${_appLib}utils/snackbar_helper.dart';

const _appFeedbackInstead =
    'Show it with context.showInfoSnackBar, showSuccessSnackBar, '
    'showWarningSnackBar or showErrorSnackBar from utils/snackbar_helper.dart '
    '(the same methods exist on a ScaffoldMessengerState kept across an '
    'await). The helper keeps the snackbar off the shell\'s bottom bar and any '
    'bar the screen declares, colors it by its tone and keeps it up long '
    'enough to read.';

const _leafLoggerInstead =
    "Name it Logger('skotiq.<Name>'), a string literal starting with "
    "'skotiq.'. Leaf packages cannot import skotiq_core's Log, so they log "
    'through package:logging, and Log forwards only records whose logger '
    "name starts with 'skotiq.' to the app log (file, Log Viewer, remote "
    'tail). Any other name, and a detached logger, is dropped. A worker '
    'isolate has no forwarder: log there with dart:developer, or send the '
    'message back to the main isolate. See docs/architecture/logging.md.';

const _mainListensInstead =
    'Make Log.listen(); the first statement of main. Leaf records logged '
    'before the logging service exists (catalogs opening, network set-up) '
    'are lost unless the forwarder is already listening. See '
    'docs/architecture/logging.md.';

class _OneHelper {
  const _OneHelper(
    this.name,
    this.identifiers,
    this.owners,
    this.instead, {
    this.callersAnywhere = true,
  });

  final String name;

  /// The classes and functions it is made of.
  final List<String> identifiers;

  /// Where it lives, first; the other files may call it but not declare it.
  final List<String> owners;
  final String instead;

  /// Any file may call it. When false only [owners] call it, and every other
  /// file goes through a helper built on it.
  final bool callersAnywhere;
}

const _oneHelpers = <_OneHelper>[
  _OneHelper(
    'AlignedTicker',
    ['AlignedTicker', 'delayToNextBoundary'],
    ['packages/skotiq_astro/lib/src/util/aligned_ticker.dart'],
    'Use AlignedTicker from skotiq_astro (package:skotiq_astro/skotiq_astro.dart). '
        'It runs on package:clock, so a test under fake time moves it.',
  ),
  _OneHelper(
    'step time of day',
    ['nextLocalTimeOfDay'],
    [
      'packages/skotiq_core/lib/src/utils/local_time_of_day.dart',
      'packages/skotiq_core/lib/src/providers/clock_provider.dart',
    ],
    'Pick a step time with pickStepTimeOfDay (skotiq_app '
        'widgets/step_time_picker.dart) and show it with Clock.timeOfDay, or '
        'use Clock.nextTimeOfDay: a step time is read on the clock the run '
        'times print on (Settings > Location timezone).',
    callersAnywhere: false,
  ),
  _OneHelper(
    'temperature clusters',
    ['temperatureClusters'],
    [
      'packages/skotiq_core/lib/src/services/calibration/calibration_frame_groups.dart',
      'packages/skotiq_core/lib/src/services/darkroom_build_service.dart',
    ],
    'Split frames by sensor temperature with temperatureClusters from '
        'services/calibration/calibration_frame_groups.dart.',
  ),
];

/// An exposure value interpolated straight before a unit: `${x.exposureSecs}s`,
/// `${exposure.toStringAsFixed(1)} s`, `${node.durationSecs.round()}s`,
/// `$exposure ms`. A `\${` (a template for another formatter) is not one.
final _handExposureLabel = RegExp(
  r'(?<!\\)\$\{[^{}]*(?:[Ee]xpos|[Ee]xptime|\.durationSecs\b)[^{}]*\}'
  r'\s?(?:s|ms|sec|secs|seconds)\b'
  r'|(?<!\\)\$\w*(?:[Ee]xpos|[Ee]xptime)\w*(?!\w)\s(?:s|ms|seconds)\b',
);

/// Any value interpolated straight before a seconds unit, flagged on a line
/// whose text speaks of an exposure or a sub, so a value named `seconds`, `min`
/// or `max` is caught too: `'sub length ${seconds.toStringAsFixed(0)}s'`.
final _secondsBeforeUnit = RegExp(
  r'(?<!\\)\$\{[^{}]*\}\s?(?:s|ms|sec|secs|seconds)\b',
);
final _exposureWording = RegExp(
  r'[Ee]xposure|\bsubs?\b|\bsub length\b|nominal duration',
);

/// Files whose exposure number is not a label.
const _handExposureExempt = {
  // A master's file name: `MasterDark_2p5s_...` is read back by name.
  'packages/skotiq_core/lib/src/services/calibration_master_builder.dart',
  // A Darkroom group label goes into the processing plan the native side reads.
  'packages/skotiq_core/lib/src/services/darkroom_build_service.dart',
  'packages/skotiq_astro/lib/src/format/quantity_format.dart',
  // A sequence diff shows the stored number as written ("180.0s").
  'packages/skotiq_core/lib/src/models/sequence/sequence_models/node_kinds.dart',
};

const _handExposureInstead =
    'Show the exposure with QuantityFormat.exposure (package:skotiq_astro/'
    'format.dart; `space: false` for "300s"). It switches to milliseconds below '
    'a tenth of a second, so a 5 ms flat never reads "0s".';

List<_Violation> _checkHandExposureLabels(List<String> files) {
  final out = <_Violation>[];
  for (final path in files) {
    if (!_libraryCode.hasMatch(path)) continue;
    if (path.endsWith('.g.dart') || path.endsWith('.freezed.dart')) continue;
    if (_handExposureExempt.contains(path)) continue;
    final lines = _readLines(path);
    for (var i = 0; i < lines.length; i++) {
      final code = lines[i].trimLeft();
      if (code.startsWith('//')) continue;
      if (!_handExposureLabel.hasMatch(code) &&
          !(_secondsBeforeUnit.hasMatch(code) &&
              _exposureWording.hasMatch(code))) {
        continue;
      }
      out.add(
        _Violation(
          _Rule.oneHelper,
          '$path:${i + 1}',
          'formats an exposure by hand',
          _handExposureInstead,
        ),
      );
    }
  }
  return out;
}

/// A statement keyword that can stand before a call where a declaration's
/// return type would.
const _notAType =
    r'(?!(?:return|await|final|var|const|yield|throw|else|if|case|late)\b)';

List<_Violation> _checkOneHelper(List<String> files) {
  final out = <_Violation>[];
  for (final helper in _oneHelpers) {
    final names = helper.identifiers.join('|');
    final use = RegExp('\\b(?:class\\s+)?_?(?:$names)\\b\\s*[({<]?');
    final declaration = RegExp(
      '\\bclass\\s+_?(?:$names)\\b|'
      '^\\s*$_notAType[\\w<>?,]+(?:\\s+[\\w<>?,]+)*\\s+_?(?:$names)\\s*[(<]',
    );
    for (final path in files) {
      if (!_libraryCode.hasMatch(path)) continue;
      if (path.endsWith('.g.dart') || path.endsWith('.freezed.dart')) continue;
      if (path == helper.owners.first) continue;
      final lines = _readLines(path);
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        final declares = declaration.hasMatch(code);
        if (!declares) {
          if (helper.callersAnywhere || helper.owners.contains(path)) continue;
          if (!(use.hasMatch(code) && code.contains('('))) continue;
        }
        out.add(
          _Violation(
            _Rule.oneHelper,
            '$path:${i + 1}',
            'keeps its own ${helper.name}',
            helper.instead,
          ),
        );
      }
    }
  }
  return out;
}

void main(List<String> args) {
  final scope = AuditScope.fromArgs(args);
  final baselinePath = argValue(args, '--baseline') ?? _defaultBaselinePath;
  final baseline = _Baseline.load(baselinePath);

  final dartPackages = _findDartPackages();
  final dartFiles = scope
      .policyFiles()
      .where(
        (p) =>
            p.endsWith('.dart') &&
            (p.startsWith('apps/') || p.startsWith('packages/')),
      )
      .toList();
  final runtimeDart = scope
      .runtimeFiles(extensions: {'.dart'})
      .where((p) => !p.endsWith('.g.dart') && !p.endsWith('.freezed.dart'))
      .toList();
  final runtimeRust = scope.runtimeFiles(extensions: {'.rs'});

  final violations = <_Violation>[];
  violations.addAll(_checkDartDirection(dartPackages, dartFiles));
  violations.addAll(_checkRustDirection());
  violations.addAll(_checkCoreBarrels(dartFiles));
  violations.addAll(_checkAppShared(dartFiles));
  violations.addAll(_checkHostScreens(dartFiles));
  violations.addAll(_checkAppFeedback(dartFiles));
  violations.addAll(_checkLeafLogger(dartFiles));
  violations.addAll(_checkOneHelper(dartFiles));
  violations.addAll(_checkHandExposureLabels(dartFiles));
  violations.addAll(_checkMainListens(dartFiles));

  final backendSites = _backendClassSites(runtimeDart);
  final srcImportSites = _srcImportSites(dartPackages, dartFiles);
  final dispatchSites = [
    ..._dartDispatchSites(runtimeDart),
    ..._rustDispatchSites(runtimeRust),
  ];
  final coreLayerSites = _coreLayerSites(runtimeDart);
  final servicesRiverpodSites = _coreServicesRiverpodSites(runtimeDart);
  final hostStoreSites = _hostStoreSites(runtimeDart);
  final remoteModeSites = _remoteModeReadSites(runtimeDart);

  final counted = {
    _Rule.backendClass: backendSites,
    _Rule.srcImport: srcImportSites,
    _Rule.nodeDispatch: dispatchSites,
    _Rule.coreLayers: coreLayerSites,
    _Rule.coreServicesRiverpod: servicesRiverpodSites,
    _Rule.hostStore: hostStoreSites,
    _Rule.remoteModeRead: remoteModeSites,
  };
  final current = <_Rule, Map<String, int>>{};
  for (final MapEntry(key: rule, value: sites) in counted.entries) {
    final byKey = <String, List<_Site>>{};
    for (final site in sites) {
      byKey.putIfAbsent(site.key, () => []).add(site);
    }
    current[rule] = {for (final e in byKey.entries) e.key: e.value.length};
    for (final MapEntry(key: key, value: list) in byKey.entries) {
      final allowed = baseline.count(rule, key);
      if (list.length <= allowed) continue;
      for (final site in list) {
        violations.add(
          _Violation(
            rule,
            site.location,
            '${site.what}${allowed > 0 ? ' (baseline allows $allowed under "$key", found ${list.length})' : ''}',
            rule.instead,
          ),
        );
      }
    }
  }

  if (args.contains('--list-sites')) {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert({
        for (final rule in _Rule.counted)
          rule.id: {for (final site in counted[rule]!) site.location: site.key},
      }),
    );
    return;
  }

  final prunable = <String>[];
  for (final rule in _Rule.counted) {
    for (final MapEntry(key: key, value: allowed)
        in baseline.counts(rule).entries) {
      final now = current[rule]![key] ?? 0;
      if (now < allowed) {
        prunable.add('${rule.id}: "$key" allows $allowed, the tree has $now');
      }
    }
  }

  if (args.contains('--sync-baseline')) {
    baseline.shrinkTo(current);
    baseline.save(baselinePath);
    stdout.writeln('Baseline synced: $baselinePath');
  }

  stdout.writeln('Architecture rules audit');
  stdout.writeln(
    '  scanned ${dartFiles.length} Dart files, ${runtimeRust.length} Rust '
    'files, ${dartPackages.length} Dart packages, ${_rustCrates.length} '
    'Rust crates',
  );
  for (final rule in _Rule.counted) {
    final allowed = baseline.counts(rule).values.fold(0, (a, b) => a + b);
    stdout.writeln(
      '  ${rule.id}: ${counted[rule]!.length} site(s) in the tree, '
      '$allowed allowed by the baseline',
    );
  }
  if (prunable.isNotEmpty && !args.contains('--sync-baseline')) {
    stdout.writeln(
      'Baseline entries above what the tree has (run with --sync-baseline '
      'to lower them):',
    );
    for (final line in prunable) {
      stdout.writeln('  $line');
    }
  }

  if (violations.isEmpty) {
    stdout.writeln('Architecture rules audit passed.');
    return;
  }

  violations.sort((a, b) => a.location.compareTo(b.location));
  final byRule = <_Rule, List<_Violation>>{};
  for (final v in violations) {
    byRule.putIfAbsent(v.rule, () => []).add(v);
  }
  stderr.writeln(
    'Architecture rules audit FAILED: ${violations.length} '
    'violation(s).',
  );
  for (final MapEntry(key: rule, value: list) in byRule.entries) {
    stderr.writeln('');
    stderr.writeln('[${rule.id}] ${rule.summary}');
    final byHint = <String, List<_Violation>>{};
    for (final v in list) {
      byHint.putIfAbsent(v.instead, () => []).add(v);
    }
    for (final MapEntry(key: hint, value: group) in byHint.entries) {
      for (final v in group) {
        stderr.writeln('  ${v.location}: ${v.what}');
      }
      stderr.writeln('  Where it goes instead: $hint');
    }
  }
  exit(1);
}

enum _Rule {
  packageDirection(
    'package-direction',
    'A package uses only the packages below it.',
    '',
  ),
  backendClass(
    'backend-class',
    'Only the backend files name a backend class.',
    _backendInstead,
  ),
  srcImport(
    'src-import',
    'No file imports another package\'s src/ files.',
    _srcImportInstead,
  ),
  nodeDispatch(
    'node-dispatch',
    'Per-node-type facts live on the node table.',
    _dispatchInstead,
  ),
  coreLayers(
    'core-layers',
    'A core layer imports only itself and the layers below it.',
    _coreLayersInstead,
  ),
  coreServicesRiverpod(
    'core-services-riverpod',
    'A core service does not depend on Riverpod.',
    _coreServicesRiverpodInstead,
  ),
  hostStore(
    'host-store',
    'One owner picks which store serves host data.',
    _hostStoreInstead,
  ),
  remoteModeRead(
    'remote-mode-read',
    'Core asks "is the host elsewhere" no more often than it does now.',
    _remoteModeReadInstead,
  ),
  coreBarrels(
    'core-barrels',
    'An import of skotiq_core names the layer it depends on.',
    _coreBarrelsInstead,
  ),
  appShared(
    'app-shared',
    'A shared folder of skotiq_app imports no screen.',
    _appSharedInstead,
  ),
  hostScreens(
    'host-screens',
    'The host imports no skotiq_app screen.',
    _hostScreensInstead,
  ),
  appFeedback(
    'app-feedback',
    'A snackbar is shown through the one feedback helper.',
    _appFeedbackInstead,
  ),
  leafLogger(
    'leaf-logger',
    'Leaf package log records reach the app log.',
    _leafLoggerInstead,
  ),
  oneHelper(
    'one-helper',
    'A helper kept once is used through its one copy.',
    '',
  );

  const _Rule(this.id, this.summary, this.instead);

  final String id;
  final String summary;
  final String instead;

  static const counted = [
    backendClass,
    srcImport,
    nodeDispatch,
    coreLayers,
    coreServicesRiverpod,
    hostStore,
    remoteModeRead,
  ];
}

class _Violation {
  _Violation(this.rule, this.location, this.what, this.instead);

  final _Rule rule;
  final String location;
  final String what;
  final String instead;
}

/// One occurrence of a baselined shape.
class _Site {
  _Site(this.key, this.location, this.what);

  final String key;
  final String location;
  final String what;
}

// ---------------------------------------------------------------------------
// package-direction

/// Package name -> package directory, for the workspace's packages: `apps/*`,
/// `packages/*` and the relay (the `packages` globs of `melos.yaml`).
Map<String, String> _findDartPackages() {
  final out = <String, String>{};
  void add(Directory directory) {
    final pubspec = File('${directory.path}/pubspec.yaml');
    if (!pubspec.existsSync()) return;
    final name = _yamlName(pubspec.readAsLinesSync());
    if (name != null) out[name] = _norm(directory.path);
  }

  for (final root in const ['apps', 'packages']) {
    final dir = Directory(root);
    if (!dir.existsSync()) continue;
    dir.listSync().whereType<Directory>().forEach(add);
  }
  add(Directory('tools/skotiq_relay'));
  return out;
}

String? _yamlName(List<String> lines) {
  for (final line in lines) {
    final m = RegExp(r'^name:\s*([\w]+)').firstMatch(line);
    if (m != null) return m.group(1);
  }
  return null;
}

/// Dependency name -> pubspec line, from `dependencies` and
/// `dev_dependencies`.
Map<String, int> _pubspecDependencies(List<String> lines) {
  final out = <String, int>{};
  var inDeps = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (RegExp(r'^\S').hasMatch(line)) {
      inDeps = RegExp(r'^(dependencies|dev_dependencies):').hasMatch(line);
      continue;
    }
    if (!inDeps) continue;
    final m = RegExp(r'^  ([a-z_][a-z0-9_]*):').firstMatch(line);
    if (m != null) out[m.group(1)!] = i + 1;
  }
  return out;
}

String? _packageOf(String path, Map<String, String> packages) {
  String? best;
  var bestLength = -1;
  for (final MapEntry(key: name, value: dir) in packages.entries) {
    if (path.startsWith('$dir/') && dir.length > bestLength) {
      best = name;
      bestLength = dir.length;
    }
  }
  return best;
}

final _packageImport = RegExp(
  r'''^\s*(?:import|export)\s+['"]package:([a-z_][a-z0-9_]*)/([^'"]*)['"]''',
);
final _flutterImport = RegExp(
  r'''^\s*(?:import|export)\s+['"](?:package:flutter/|dart:ui['"])''',
);

List<_Violation> _checkDartDirection(
  Map<String, String> packages,
  List<String> files,
) {
  final out = <_Violation>[];
  final workspace = packages.keys.toSet();
  for (final MapEntry(key: name, value: dir) in packages.entries) {
    final rule = _dartPackages[name];
    if (rule == null) {
      out.add(
        _Violation(
          _Rule.packageDirection,
          '$dir/pubspec.yaml',
          'package $name has no row in the layering table',
          'Add $name to _dartPackages in '
              'tools/production/architecture_rules_audit.dart with the '
              'packages below it that it may use.',
        ),
      );
      continue;
    }
    final deps = _pubspecDependencies(
      File('$dir/pubspec.yaml').readAsLinesSync(),
    );
    for (final MapEntry(key: dep, value: line) in deps.entries) {
      if (!workspace.contains(dep) || dep == name) continue;
      if (!rule.mayUse.contains(dep)) {
        out.add(_directionViolation('$dir/pubspec.yaml:$line', name, dep));
      }
    }
    if (rule.pureDart && deps.containsKey('flutter')) {
      out.add(
        _Violation(
          _Rule.packageDirection,
          '$dir/pubspec.yaml:${deps['flutter']}',
          '$name is pure Dart and may not depend on Flutter',
          rule.instead,
        ),
      );
    }
  }
  for (final path in files) {
    final name = _packageOf(path, packages);
    if (name == null) continue;
    final rule = _dartPackages[name];
    if (rule == null) continue;
    final lines = _readLines(path);
    final isLib =
        path.startsWith('${packages[name]}/lib/') ||
        path.startsWith('${packages[name]}/bin/');
    for (var i = 0; i < lines.length; i++) {
      final m = _packageImport.firstMatch(lines[i]);
      if (m != null) {
        final dep = m.group(1)!;
        if (workspace.contains(dep) &&
            dep != name &&
            !rule.mayUse.contains(dep)) {
          out.add(_directionViolation('$path:${i + 1}', name, dep));
        }
      }
      if (rule.pureDart && isLib && _flutterImport.hasMatch(lines[i])) {
        out.add(
          _Violation(
            _Rule.packageDirection,
            '$path:${i + 1}',
            '$name is pure Dart and may not import Flutter',
            rule.instead,
          ),
        );
      }
    }
  }
  return out;
}

_Violation _directionViolation(String location, String from, String to) {
  final rule = _dartPackages[from]!;
  final allowed = rule.mayUse.isEmpty
      ? 'no other Skotiq package'
      : (rule.mayUse.toList()..sort()).join(', ');
  return _Violation(
    _Rule.packageDirection,
    location,
    '$from uses $to; $from may use only $allowed',
    [
      if (rule.instead.isNotEmpty) rule.instead,
      'Move the shared code down to a package both may use, or pass the '
          'value in from the layer above.',
    ].join(' '),
  );
}

List<_Violation> _checkRustDirection() {
  final out = <_Violation>[];
  final root = Directory('native/skotiq_native');
  if (!root.existsSync()) return out;
  for (final entity in root.listSync()) {
    if (entity is! Directory) continue;
    final manifest = File('${entity.path}/Cargo.toml');
    if (!manifest.existsSync()) continue;
    final path = _norm(manifest.path);
    final lines = manifest.readAsLinesSync();
    String? name;
    String? section;
    final deps = <String, int>{};
    final shipped = <String>{};
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      final header = RegExp(r'^\[(.+)\]$').firstMatch(line);
      if (header != null) {
        section = header.group(1);
        final table = RegExp(
          r'(?:^|\.)(?:dependencies|dev-dependencies|build-dependencies)\.(skotiq_\w+)$',
        ).firstMatch(section!);
        if (table != null) {
          deps[table.group(1)!] = i + 1;
          if (!section.contains('dev-dependencies')) {
            shipped.add(table.group(1)!);
          }
        }
        continue;
      }
      if (section == 'package') {
        final m = RegExp(r'^name\s*=\s*"([^"]+)"').firstMatch(line);
        if (m != null) name = m.group(1);
      } else if (section != null &&
          RegExp(
            r'(?:^|\.)(?:dependencies|dev-dependencies|build-dependencies)$',
          ).hasMatch(section)) {
        final m = RegExp(r'^(skotiq_\w+)\s*[=.]').firstMatch(line);
        if (m != null) {
          deps[m.group(1)!] = i + 1;
          if (!section.endsWith('dev-dependencies')) shipped.add(m.group(1)!);
        }
      }
    }
    if (name == null) continue;
    final allowed = _rustCrates[name];
    if (allowed == null) {
      out.add(
        _Violation(
          _Rule.packageDirection,
          path,
          'crate $name has no row in the layering table',
          'Add $name to _rustCrates in '
              'tools/production/architecture_rules_audit.dart with the crates '
              'below it that it may use.',
        ),
      );
      continue;
    }
    for (final MapEntry(key: dep, value: line) in deps.entries) {
      if (dep == name || allowed.contains(dep)) continue;
      if (dep == _rustTestSupport && !shipped.contains(dep)) continue;
      final list = allowed.isEmpty
          ? 'no other Skotiq crate'
          : (allowed.toList()..sort()).join(', ');
      out.add(
        _Violation(
          _Rule.packageDirection,
          '$path:$line',
          '$name depends on $dep; $name may use only $list',
          _rustInstead,
        ),
      );
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// backend-class

const _backendClassNames =
    'NetworkBackend|FfiBackend|DisconnectedBackend|DemoBackend';

/// A type test, a cast, a pattern (`case NetworkBackend _`, a switch arm
/// `NetworkBackend() =>`) or a `runtimeType` comparison.
final _backendClassTest = RegExp(
  '\\b(?:is!?|as|case)\\s+(?:$_backendClassNames)\\b'
  '|\\b(?:$_backendClassNames)\\s*\\(\\s*\\)\\s*(?:=>|when\\b)'
  '|\\bruntimeType\\s*[!=]=\\s*(?:$_backendClassNames)\\b',
);

List<_Site> _backendClassSites(List<String> files) {
  final out = <_Site>[];
  for (final path in files) {
    if (_mayNameBackendClass(path)) continue;
    final source = _readText(path);
    if (!_backendClassTest.hasMatch(source)) continue;
    final code = _blankDart(source);
    final lines = code.split('\n');
    for (final m in _backendClassTest.allMatches(code)) {
      final line = _lineOf(code, m.start);
      out.add(
        _Site(
          '${_basename(path)}::${_dartEnclosing(lines, line)}',
          '$path:${line + 1}',
          '`${m.group(0)!.replaceAll(RegExp(r'\s+'), ' ')}`',
        ),
      );
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// remote-mode-read

const _remoteModeReadInstead =
    'Data that lives on the imaging host is declared with hostRoleProvider '
    '(packages/skotiq_core/lib/src/providers/host_role.dart), which also '
    'serves a client that is not linked yet; an isRemoteModeProvider pick '
    'gives that client its own machine\'s data. Keep isRemoteModeProvider for '
    'yes/no questions that are not about data (what to run here, what a '
    'control says), and lower the baseline when a read goes.';

final _remoteModeRead = RegExp(r'\bisRemoteModeProvider\b');

/// Every `isRemoteModeProvider` read in core outside its declaration. A read
/// that picks a store should be a host role; the count only goes down.
List<_Site> _remoteModeReadSites(List<String> files) {
  const declaration = '${_coreLib}src/providers/backend_provider.dart';
  final out = <_Site>[];
  for (final path in files) {
    if (!path.startsWith('${_coreLib}src/')) continue;
    final source = _readText(path);
    if (!source.contains('isRemoteModeProvider')) continue;
    final code = _blankDart(source);
    for (final m in _remoteModeRead.allMatches(code)) {
      if (path == declaration &&
          code.startsWith('final isRemoteModeProvider', m.start - 6)) {
        continue;
      }
      out.add(
        _Site(
          _hostStoreArea(path),
          '$path:${_lineOf(code, m.start) + 1}',
          '`isRemoteModeProvider` read',
        ),
      );
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// host-store

const _hostStoreInstead =
    'Declare the data set with hostRoleProvider '
    '(packages/skotiq_core/lib/src/providers/host_role.dart): an interface '
    'with a local and a remote implementation (database/stores/ when a DAO '
    'is the local side, backend/roles/host_data/ when a service is), '
    'which providers, services and widgets watch without asking which side '
    'they got. A yes/no question that is not about data reads '
    'isRemoteModeProvider. See .claude/skills/skotiq-dev/SKILL.md section 3.8.';

/// Files that may read `remoteHost`: the backend, the owner of the choice,
/// and the linked-client mirror, which is the part that talks to the host.
bool _mayReadRemoteHost(String path) {
  const core = 'packages/skotiq_core/lib/src/';
  return path.startsWith('${core}backend/') ||
      path == '${core}providers/host_role.dart' ||
      path == '${core}providers/backend_provider.dart' ||
      path == '${core}providers/host_link_provider.dart' ||
      path == '${core}providers/remote_sync_handler.dart' ||
      path == '${core}providers/remote_session_sync_provider.dart' ||
      path.startsWith('${core}providers/remote_sync/') ||
      path.startsWith('${core}providers/runtime_mirror/');
}

final _remoteHostRead = RegExp(r'\.remoteHost\b');

/// The area a `remoteHost` read is counted under: a core layer, an app
/// feature folder, or an app. Moving code inside an area changes no count.
String _hostStoreArea(String path) {
  final parts = path.split('/');
  if (parts.first == 'apps') return parts.take(2).join('/');
  final package = parts[1];
  final inLib = parts.skip(3).toList();
  if (package == 'skotiq_core' && inLib.length > 2 && inLib.first == 'src') {
    return '$package/${inLib[1]}';
  }
  if (inLib.length > 2 && inLib.first == 'screens') {
    return '$package/screens/${inLib[1]}';
  }
  return inLib.length > 1 ? '$package/${inLib.first}' : package;
}

/// A linked half read into a named argument, directly or through a local:
/// `remote: ref.watch(linkedHostPlanningProvider)`, or
/// `final remote = ref.watch(linkedHostCalibrationFramesProvider);` and later
/// `remote: remote`. The class it is handed to does the work itself on a host
/// and forwards it otherwise, with an `if` per member: the store choice
/// hostRoleProvider owns, made again inside the class.
final _linkedHalfArgument = RegExp(
  r'\b\w+:\s*ref\.(?:watch|read)\(\s*linkedHost\w+Provider\s*\)\s*[,)]',
);
final _linkedHalfLocal = RegExp(
  r'\bfinal\s+(\w+)\s*=\s*ref\.(?:watch|read)\(\s*linkedHost\w+Provider\s*\)',
);

List<_Site> _hostStoreSites(List<String> files) {
  final out = <_Site>[];
  for (final path in files) {
    if (_mayReadRemoteHost(path)) continue;
    final source = _readText(path);
    final readsRemoteHost = source.contains('.remoteHost');
    final readsLinkedHalf =
        path.startsWith(_coreLib) && source.contains('linkedHost');
    if (!readsRemoteHost && !readsLinkedHalf) continue;
    final code = _blankDart(source);
    for (final m in _remoteHostRead.allMatches(code)) {
      out.add(
        _Site(
          _hostStoreArea(path),
          '$path:${_lineOf(code, m.start) + 1}',
          '`remoteHost` read outside the host-role owner',
        ),
      );
    }
    if (!readsLinkedHalf) continue;
    final handed = <int>{
      for (final m in _linkedHalfArgument.allMatches(code)) m.start,
      for (final local in _linkedHalfLocal.allMatches(code))
        for (final use in RegExp(
          '\\b\\w+:\\s*${local[1]}\\s*[,)]',
        ).allMatches(code, local.end))
          use.start,
    };
    for (final offset in handed) {
      out.add(
        _Site(
          _hostStoreArea(path),
          '$path:${_lineOf(code, offset) + 1}',
          'a linked half handed to a class that picks the store itself',
        ),
      );
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// src-import

List<_Site> _srcImportSites(Map<String, String> packages, List<String> files) {
  final out = <_Site>[];
  final workspace = packages.keys.toSet();
  for (final path in files) {
    final from = _packageOf(path, packages);
    if (from == null) continue;
    final lines = _readLines(path);
    for (var i = 0; i < lines.length; i++) {
      final m = _packageImport.firstMatch(lines[i]);
      if (m == null) continue;
      final pkg = m.group(1)!;
      if (pkg == from || !workspace.contains(pkg)) continue;
      if (!m.group(2)!.startsWith('src/')) continue;
      final uri = 'package:$pkg/${m.group(2)}';
      out.add(_Site('$from -> $uri', '$path:${i + 1}', 'imports $uri'));
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// core-layers

final _directiveUri = RegExp(r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''');

List<_Site> _coreLayerSites(List<String> files) {
  final out = <_Site>[];
  for (final path in files) {
    if (!path.startsWith(_coreSrc)) continue;
    final layer = path.substring(_coreSrc.length).split('/').first;
    final rank = _coreLayers.indexOf(layer);
    if (rank < 0) continue;
    final lines = _readLines(path);
    for (var i = 0; i < lines.length; i++) {
      final m = _directiveUri.firstMatch(lines[i]);
      if (m == null) continue;
      final target = _coreTarget(path, m.group(1)!);
      if (target == null) continue;
      final targetLayer = _coreLayerOf(target);
      if (targetLayer == null || _coreLayers.indexOf(targetLayer) <= rank) {
        continue;
      }
      out.add(
        _Site(
          '$layer/${_basename(path)}',
          '$path:${i + 1}',
          'imports ${target.substring(_coreLib.length)} '
              '($layer/ is below $targetLayer/)',
        ),
      );
    }
  }
  return out;
}

List<_Site> _coreServicesRiverpodSites(List<String> files) {
  const services = '${_coreSrc}services/';
  final out = <_Site>[];
  for (final path in files) {
    if (!path.startsWith(services)) continue;
    final lines = _readLines(path);
    for (var i = 0; i < lines.length; i++) {
      final m = _directiveUri.firstMatch(lines[i]);
      if (m == null) continue;
      final uri = m.group(1)!;
      if (!uri.startsWith('package:')) continue;
      final package = uri.substring('package:'.length).split('/').first;
      if (!_riverpodPackages.contains(package)) continue;
      out.add(
        _Site('services/${_basename(path)}', '$path:${i + 1}', 'imports $uri'),
      );
    }
  }
  return out;
}

/// The layer a skotiq_core library path belongs to: its `lib/src/` directory,
/// or the directory a barrel exports. Null for anything else.
String? _coreLayerOf(String path) {
  if (path.startsWith(_coreSrc)) {
    final layer = path.substring(_coreSrc.length).split('/').first;
    return _coreLayers.contains(layer) ? layer : null;
  }
  final name = _basename(path).replaceFirst(RegExp(r'\.dart$'), '');
  final layer = _coreExtraBarrels[name] ?? name;
  return _coreLayers.contains(layer) ? layer : null;
}

/// The repository path [uri] names when imported from [from], for URIs into
/// skotiq_core; null for anything else.
String? _coreTarget(String from, String uri) {
  if (uri.startsWith('package:skotiq_core/')) {
    return '$_coreLib${uri.substring('package:skotiq_core/'.length)}';
  }
  if (uri.contains(':')) return null;
  final segments = from.split('/')..removeLast();
  for (final part in uri.split('/')) {
    if (part == '..') {
      segments.removeLast();
    } else if (part != '.') {
      segments.add(part);
    }
  }
  final path = segments.join('/');
  return path.startsWith(_coreLib) ? path : null;
}

// ---------------------------------------------------------------------------
// app-feedback

final _showSnackBarCall = RegExp(r'\.showSnackBar\s*\(');

/// A toast: a second transient notice beside the snackbar, as
/// `SomeToast.show(...)`, `SomeToastHelper.showInOverlay(...)` or
/// `showToast(...)`.
final _showToastCall = RegExp(
  r'\b\w*Toast\w*\.show\w*\s*\(|\bshow\w*Toast\s*\(',
);

/// Library code of skotiq_app and the apps, where a snackbar reaches a user.
bool _isAppLibrary(String path) =>
    path.startsWith(_appLib) || RegExp(r'^apps/[^/]+/lib/').hasMatch(path);

final _showInfoSnackBarCall = RegExp(r'\.showInfoSnackBar\s*\(');

/// Words of a message that says something failed: an `errorMessage`, or text
/// such as "Could not save" or "Server discovery failed".
final _failureMessage = RegExp(
  r'''\berrorMessage\b|['"](?:Could not|Couldn't|Can't|Cannot|Failed|Invalid|Unable)\b|\bfailed\b''',
);

/// The arguments of the call that opens at [start] on line [i] of [lines],
/// up to its closing parenthesis or eight lines, comments left out.
String _callArguments(List<String> lines, int i, int start) {
  final text = StringBuffer();
  var depth = 0;
  for (var j = i; j < lines.length && j < i + 8; j++) {
    final code = lines[j].split('//').first;
    for (var k = j == i ? start : 0; k < code.length; k++) {
      final char = code[k];
      text.write(char);
      if (char == '(') depth++;
      if (char == ')' && --depth == 0) return text.toString();
    }
    text.write(' ');
  }
  return text.toString();
}

List<_Violation> _checkAppFeedback(List<String> files) {
  final out = <_Violation>[];
  for (final path in files) {
    if (!_isAppLibrary(path) || path == _snackbarHelper) continue;
    final lines = _readLines(path);
    for (var i = 0; i < lines.length; i++) {
      final code = lines[i].split('//').first;
      final info = _showInfoSnackBarCall.firstMatch(code);
      final String what;
      if (_showSnackBarCall.hasMatch(code)) {
        what = 'calls showSnackBar directly';
      } else if (_showToastCall.hasMatch(code)) {
        what = 'shows a toast';
      } else if (info != null &&
          _failureMessage.hasMatch(_callArguments(lines, i, info.end - 1))) {
        what = 'shows a failure as an info snackbar (use showErrorSnackBar)';
      } else {
        continue;
      }
      out.add(
        _Violation(
          _Rule.appFeedback,
          '$path:${i + 1}',
          what,
          _appFeedbackInstead,
        ),
      );
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// leaf-logger

/// A `package:logging` logger built in code: `Logger(` or `Logger.detached(`,
/// prefixed or not, with the start of its first argument.
final _loggerConstruction = RegExp(
  r'''(?<!\w)Logger(\.detached)?\(\s*(['"]skotiq\.)?''',
);

final _libraryCode = RegExp(r'^(?:packages|apps)/[^/]+/lib/');

final _appMain = RegExp(r'^apps/[^/]+/lib/main[^/]*\.dart$');
final _mainDeclaration = RegExp(r'^(?:Future<void>|void)\s+main\s*\(');

List<_Violation> _checkMainListens(List<String> files) {
  final out = <_Violation>[];
  for (final path in files) {
    if (!_appMain.hasMatch(path)) continue;
    final lines = _readLines(path);
    final start = lines.indexWhere(_mainDeclaration.hasMatch);
    if (start < 0) continue;
    final first = lines
        .skip(start + 1)
        .map((line) => line.split('//').first.trim())
        .firstWhere((code) => code.isNotEmpty, orElse: () => '');
    if (first == 'Log.listen();') continue;
    out.add(
      _Violation(
        _Rule.leafLogger,
        '$path:${start + 1}',
        'main does not start with Log.listen()',
        _mainListensInstead,
      ),
    );
  }
  return out;
}

List<_Violation> _checkLeafLogger(List<String> files) {
  final out = <_Violation>[];
  for (final path in files) {
    if (!_libraryCode.hasMatch(path)) continue;
    if (path.endsWith('.g.dart') || path.endsWith('.freezed.dart')) continue;
    final lines = _readLines(path);
    for (var i = 0; i < lines.length; i++) {
      final code = lines[i].split('//').first;
      for (final m in _loggerConstruction.allMatches(code)) {
        final String what;
        if (m.group(1) != null) {
          what = 'builds a detached logger';
        } else if (m.group(2) == null) {
          final open = code.indexOf('(', m.start);
          final rest = _callArguments(lines, i, open).substring(1).trimLeft();
          if (rest.startsWith("'skotiq.") || rest.startsWith('"skotiq.')) {
            continue;
          }
          what = 'names a logger outside skotiq.';
        } else {
          continue;
        }
        out.add(
          _Violation(
            _Rule.leafLogger,
            '$path:${i + 1}',
            what,
            _leafLoggerInstead,
          ),
        );
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// app-shared

final _appDirectiveUri = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
);

bool _isAppShared(String path) {
  if (!path.startsWith(_appLib) || _appComposition.contains(path)) return false;
  final folder = path.substring(_appLib.length).split('/').first;
  return _appSharedFolders.contains(folder);
}

bool _isAboveAppShared(String target) =>
    target.startsWith('${_appLib}screens/') ||
    target.startsWith('${_appLib}startup/') ||
    _appComposition.contains(target);

List<_Violation> _checkAppShared(List<String> files) {
  final out = <_Violation>[];
  for (final path in files) {
    if (!_isAppShared(path)) continue;
    final lines = _readLines(path);
    for (var i = 0; i < lines.length; i++) {
      final m = _appDirectiveUri.firstMatch(lines[i]);
      if (m == null) continue;
      final target = _appTarget(path, m.group(1)!);
      if (target == null || !_isAboveAppShared(target)) continue;
      out.add(
        _Violation(
          _Rule.appShared,
          '$path:${i + 1}',
          'imports ${target.substring(_appLib.length)}',
          _appSharedInstead,
        ),
      );
    }
  }
  return out;
}

/// The repository path [uri] names when imported from [from], for URIs into
/// skotiq_app's lib; null for anything else.
String? _appTarget(String from, String uri) {
  if (uri.startsWith('package:skotiq_app/')) {
    return '$_appLib${uri.substring('package:skotiq_app/'.length)}';
  }
  if (uri.contains(':')) return null;
  final segments = from.split('/')..removeLast();
  for (final part in uri.split('/')) {
    if (part == '..') {
      segments.removeLast();
    } else if (part != '.') {
      segments.add(part);
    }
  }
  final path = segments.join('/');
  return path.startsWith(_appLib) ? path : null;
}

// ---------------------------------------------------------------------------
// host-screens

List<_Violation> _checkHostScreens(List<String> files) {
  final out = <_Violation>[];
  for (final path in files) {
    if (!path.startsWith('apps/desktop/')) continue;
    final lines = _readLines(path);
    for (var i = 0; i < lines.length; i++) {
      final m = _appDirectiveUri.firstMatch(lines[i]);
      if (m == null) continue;
      final uri = m.group(1)!;
      if (!uri.startsWith('package:skotiq_app/screens/')) continue;
      out.add(
        _Violation(
          _Rule.hostScreens,
          '$path:${i + 1}',
          'imports ${uri.substring('package:skotiq_app/'.length)}',
          _hostScreensInstead,
        ),
      );
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// core-barrels

final _coreBarrelImport = RegExp(
  r'''^\s*import\s+['"]package:skotiq_core/([a-z_0-9]+)\.dart['"]([^;]*);''',
  multiLine: true,
);
final _exportDirective = RegExp(
  r'''^\s*export\s+['"]([^'"]+)['"]([^;]*);''',
  multiLine: true,
);
final _hideCombinator = RegExp(r'\bhide\b');

List<_Violation> _checkCoreBarrels(List<String> files) {
  final out = <_Violation>[];
  void add(String path, String source, int offset, String what) => out.add(
    _Violation(
      _Rule.coreBarrels,
      '$path:${_lineOf(source, offset) + 1}',
      what,
      _coreBarrelsInstead,
    ),
  );

  for (final path in files) {
    final source = _readText(path);
    if (!source.contains('skotiq_core') && !path.startsWith(_coreLib)) {
      continue;
    }
    final inCoreLib = path.startsWith(_coreLib);
    final inCoreSrc = path.startsWith(_coreSrc);

    for (final m in _coreBarrelImport.allMatches(source)) {
      final barrel = m.group(1)!;
      if (barrel == 'skotiq_core') {
        add(
          path,
          source,
          m.start,
          'imports package:skotiq_core/skotiq_core.dart, the union of every '
          'layer',
        );
      } else if (inCoreSrc) {
        add(path, source, m.start, 'imports the $barrel.dart barrel');
      }
      if (_hideCombinator.hasMatch(m.group(2)!)) {
        add(path, source, m.start, 'hides a name of the $barrel.dart barrel');
      }
    }

    if (!inCoreLib) continue;
    final relative = path.substring(_coreLib.length);
    if (!relative.contains('/')) {
      final name = relative.substring(0, relative.length - '.dart'.length);
      final layer = _coreExtraBarrels[name] ?? name;
      if (!Directory('$_coreSrc$layer').existsSync()) {
        add(
          path,
          source,
          0,
          '$relative is not the barrel of a lib/src/ directory',
        );
        continue;
      }
      for (final m in _exportDirective.allMatches(source)) {
        final uri = m.group(1)!;
        if (!uri.startsWith('src/$layer/')) {
          add(path, source, m.start, 'exports $uri, outside src/$layer/');
        }
        if (_hideCombinator.hasMatch(m.group(2)!)) {
          add(path, source, m.start, 'exports $uri with hide');
        }
      }
    } else if (inCoreSrc) {
      final layer = path.substring(_coreSrc.length).split('/').first;
      for (final m in _exportDirective.allMatches(source)) {
        final target = _coreTarget(path, m.group(1)!);
        if (target == null) continue;
        if (!target.startsWith('$_coreSrc$layer/')) {
          add(
            path,
            source,
            m.start,
            're-exports ${target.substring(_coreLib.length)} from $layer/',
          );
        }
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// node-dispatch

List<String> _nodeTypeNames() {
  final file = File(_nodeTablePath);
  if (!file.existsSync()) {
    stderr.writeln(
      'Node table not found at $_nodeTablePath. If it moved, update '
      '_nodeTablePath in tools/production/architecture_rules_audit.dart.',
    );
    exit(2);
  }
  final names = RegExp(r'NodeKind<(\w+)>')
      .allMatches(file.readAsStringSync())
      .map((m) => m.group(1)!)
      .where((n) => n != 'N' && n != 'SequenceNode')
      .toSet()
      .toList();
  if (names.length < _dispatchThreshold) {
    stderr.writeln(
      'Read only ${names.length} node types from $_nodeTablePath; the '
      'table\'s shape changed. Update _nodeTypeNames.',
    );
    exit(2);
  }
  return names;
}

List<_Site> _dartDispatchSites(List<String> files) {
  final names = _nodeTypeNames();
  final nameAlternation = names.join('|');
  final anyName = RegExp('\\b($nameAlternation)\\b');
  final isTest = RegExp('\\bis!?\\s+($nameAlternation)\\b');
  // A node type in pattern position: at the start of an arm or after `case`
  // or `||`, followed by `(` or a binding name.
  final casePattern = RegExp(
    '(?:^|\\bcase\\s+|\\|\\|)\\s*($nameAlternation)'
    '(?:\\s*\\(|\\s+[A-Za-z_]\\w*\\s*(?:=>|\\|\\||&&|:|\\bwhen\\b))',
    multiLine: true,
  );
  final out = <_Site>[];
  for (final path in files) {
    if (_nodeTableFiles.contains(path)) continue;
    final source = _readText(path);
    if (!anyName.hasMatch(source)) continue;
    final code = _blankDart(source);
    final lines = code.split('\n');
    final spans = <({int start, int end, int types})>[];
    for (final m in RegExp(r'\bswitch\s*\(').allMatches(code)) {
      final open = _bodyOpen(code, m.end - 1);
      if (open < 0) continue;
      final close = _matchingBrace(code, open);
      final found = casePattern
          .allMatches(code.substring(open, close))
          .map((n) => n.group(1)!)
          .toSet();
      if (found.length < _dispatchThreshold) continue;
      spans.add((start: m.start, end: close, types: found.length));
    }
    // A switch nested in a flagged switch is the same dispatch; report the
    // innermost one, which is where the per-type arms are.
    final innermost = spans.where(
      (s) => !spans.any((o) => o.start > s.start && o.end <= s.end),
    );
    for (final span in innermost) {
      final line = _lineOf(code, span.start);
      out.add(
        _Site(
          '${_basename(path)}::${_dartEnclosing(lines, line)}',
          '$path:${line + 1}',
          'switch over ${span.types} node types',
        ),
      );
    }
    final tests = isTest
        .allMatches(code)
        .where((m) => !spans.any((s) => m.start > s.start && m.start < s.end))
        .toList();
    // A chain is the `is` tests of one declaration with no long gap between
    // them.
    var chain = <({String name, int line})>[];
    String? chainOwner;
    void flush() {
      final distinct = chain.map((t) => t.name).toSet();
      if (distinct.length >= _dispatchThreshold) {
        out.add(
          _Site(
            '${_basename(path)}::$chainOwner',
            '$path:${chain.first.line + 1}',
            '`is` chain over ${distinct.length} node types',
          ),
        );
      }
      chain = [];
    }

    for (final m in tests) {
      final line = _lineOf(code, m.start);
      final owner = _dartEnclosing(lines, line);
      if (chain.isNotEmpty &&
          (owner != chainOwner || line - chain.last.line > _isChainGap)) {
        flush();
      }
      chainOwner = owner;
      chain.add((name: m.group(1)!, line: line));
    }
    flush();
  }
  return out;
}

List<_Site> _rustDispatchSites(List<String> files) {
  final arm = RegExp(
    r'^\s*\|?\s*NodeType::(\w+)\s*(?:\(|\{|=>|\|)',
    multiLine: true,
  );
  final out = <_Site>[];
  for (final path in files) {
    if (_nodeTableFiles.contains(path)) continue;
    final source = _readText(path);
    if (!source.contains('NodeType::')) continue;
    final code = _blankRust(source);
    final lines = code.split('\n');
    for (final m in RegExp(r'\bmatch\b[^{;]*\{').allMatches(code)) {
      final open = m.end - 1;
      final close = _matchingBrace(code, open);
      final found = arm
          .allMatches(code.substring(open, close))
          .map((a) => a.group(1)!)
          .toSet();
      if (found.length < _dispatchThreshold) continue;
      final line = _lineOf(code, m.start);
      out.add(
        _Site(
          '${_basename(path)}::${_rustEnclosing(lines, line)}',
          '$path:${line + 1}',
          'match over ${found.length} NodeType variants',
        ),
      );
    }
  }
  return out;
}

/// The `{` that opens a switch body, given the `(` of its subject.
int _bodyOpen(String code, int paren) {
  var depth = 0;
  for (var i = paren; i < code.length; i++) {
    final c = code[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) {
        for (var j = i + 1; j < code.length; j++) {
          if (code[j] == '{') return j;
          if (code[j].trim().isNotEmpty) return -1;
        }
        return -1;
      }
    }
  }
  return -1;
}

int _matchingBrace(String code, int open) {
  var depth = 0;
  for (var i = open; i < code.length; i++) {
    if (code[i] == '{') depth++;
    if (code[i] == '}') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return code.length;
}

// ---------------------------------------------------------------------------
// Enclosing declarations (baseline keys)

const _statementWords = {
  'if',
  'else',
  'for',
  'while',
  'do',
  'switch',
  'case',
  'return',
  'await',
  'yield',
  'throw',
  'catch',
  'try',
  'assert',
  'new',
  'final',
  'var',
  'const',
};

final _dartMember = RegExp(
  r'^(?:@\w+\s+)?(?:(?:static|external|factory|abstract|covariant|late)\s+)*'
  r'([A-Za-z_][\w<>?,\[\]. ]*?)\s+(?:(?:get|set|operator)\s+)?'
  r'([A-Za-z_]\w*)\s*(?:<[^()]*>)?\s*(?:\(|\{|=>)',
);
final _dartGetter = RegExp(
  r'^(?:static\s+)?(?:[\w<>?,\[\]. ]+\s+)?get\s+(\w+)',
);
final _dartVariable = RegExp(
  r'^(?:static\s+)?(?:final|const|late|var)\s+(?:[\w<>?,\[\]. ]+\s+)?([A-Za-z_]\w*)\s*=',
);
final _dartType = RegExp(
  r'^(?:abstract\s+|sealed\s+|final\s+|base\s+|interface\s+|mixin\s+)*'
  r'(?:class|mixin|extension|enum|extension\s+type)\s+(\w+)',
);

/// The lines that open the blocks around [line], innermost first, found by
/// indentation. A line that starts with `)`, `]` or `}` closes a multi-line
/// signature or an `else`; the line that opened it at the same indentation
/// stands in for it.
List<String> _enclosingLines(List<String> lines, int line) {
  final out = <String>[];
  var indent = _indent(lines[line]);
  var closer = false;
  for (var i = line - 1; i >= 0 && (indent > 0 || closer); i--) {
    final trimmed = lines[i].trim();
    if (trimmed.isEmpty) continue;
    final ind = _indent(lines[i]);
    if (ind > indent || (ind == indent && !closer)) continue;
    indent = ind;
    closer = RegExp(r'^[)\]}]').hasMatch(trimmed);
    if (!closer) out.add(trimmed);
  }
  return out;
}

/// `Type.member` for the class-level member (or top-level declaration) that
/// holds [line].
String _dartEnclosing(List<String> lines, int line) {
  final enclosing = _enclosingLines(lines, line);
  final typeIndex = enclosing.indexWhere(_dartType.hasMatch);
  final type = typeIndex < 0
      ? null
      : _dartType.firstMatch(enclosing[typeIndex])!.group(1);
  final memberLine = typeIndex > 0
      ? enclosing[typeIndex - 1]
      : typeIndex < 0 && enclosing.isNotEmpty
      ? enclosing.last
      : null;
  final member =
      (memberLine == null ? null : _dartMemberName(memberLine)) ??
      _dartMemberName(lines[line].trim(), variables: false) ??
      'top';
  return type == null ? member : '$type.$member';
}

String? _dartMemberName(String trimmed, {bool variables = true}) {
  final variable = variables ? _dartVariable.firstMatch(trimmed) : null;
  if (variable != null) return variable.group(1);
  final getter = _dartGetter.firstMatch(trimmed);
  if (getter != null &&
      !_statementWords.contains(trimmed.split(RegExp(r'\s')).first)) {
    return getter.group(1);
  }
  final m = _dartMember.firstMatch(trimmed);
  if (m == null) return null;
  final first = m.group(1)!.split(RegExp(r'[\s<]')).first;
  if (_statementWords.contains(first) || _statementWords.contains(m.group(2))) {
    return null;
  }
  return m.group(2);
}

/// `Impl::fn` (or `fn`) for the function that holds [line].
String _rustEnclosing(List<String> lines, int line) {
  final fn = RegExp(r'\bfn\s+(\w+)');
  final impl = RegExp(r'^impl\b(?:<[^>]*>)?\s+(?:[\w:<>, ]+\s+for\s+)?(\w+)');
  final enclosing = _enclosingLines(lines, line);
  final fnIndex = enclosing.lastIndexWhere(fn.hasMatch);
  if (fnIndex < 0) return 'top';
  final name = fn.firstMatch(enclosing[fnIndex])!.group(1);
  for (final text in enclosing.skip(fnIndex + 1)) {
    final m = impl.firstMatch(text);
    if (m != null) return '${m.group(1)}::$name';
  }
  return name!;
}

// ---------------------------------------------------------------------------
// Source helpers

/// [source] with comments and string contents replaced by spaces, newlines
/// kept, so offsets and line numbers still match the file.
String _blankDart(String source) {
  final out = StringBuffer();
  var i = 0;
  final n = source.length;
  void blank(int end) {
    for (; i < end && i < n; i++) {
      out.write(source[i] == '\n' ? '\n' : ' ');
    }
  }

  while (i < n) {
    final c = source[i];
    final next = i + 1 < n ? source[i + 1] : '';
    if (c == '/' && next == '/') {
      final end = source.indexOf('\n', i);
      blank(end < 0 ? n : end);
    } else if (c == '/' && next == '*') {
      var depth = 0;
      var j = i;
      while (j < n) {
        if (source.startsWith('/*', j)) {
          depth++;
          j += 2;
        } else if (source.startsWith('*/', j)) {
          depth--;
          j += 2;
          if (depth == 0) break;
        } else {
          j++;
        }
      }
      blank(j);
    } else if (c == '\'' || c == '"') {
      final raw = i > 0 && source[i - 1] == 'r';
      final quote = source.startsWith('$c$c$c', i) ? '$c$c$c' : c;
      var close = i + quote.length;
      while (close < n &&
          !source.startsWith(quote, close) &&
          (quote.length == 3 || source[close] != '\n')) {
        close += !raw && source[close] == '\\' ? 2 : 1;
      }
      out.write(quote);
      i += quote.length;
      blank(close);
      if (source.startsWith(quote, i)) {
        out.write(quote);
        i += quote.length;
      }
    } else {
      out.write(c);
      i++;
    }
  }
  return out.toString();
}

/// Rust: comments and string literals blanked (lifetimes and char literals
/// are left alone; neither holds a brace that matters here except `'{'`).
String _blankRust(String source) {
  final out = StringBuffer();
  var i = 0;
  final n = source.length;
  void blank(int end) {
    for (; i < end && i < n; i++) {
      out.write(source[i] == '\n' ? '\n' : ' ');
    }
  }

  while (i < n) {
    final c = source[i];
    final next = i + 1 < n ? source[i + 1] : '';
    if (c == '/' && next == '/') {
      final end = source.indexOf('\n', i);
      blank(end < 0 ? n : end);
    } else if (c == '/' && next == '*') {
      final end = source.indexOf('*/', i + 2);
      blank(end < 0 ? n : end + 2);
    } else if (c == '\'' &&
        i + 2 < n &&
        (source[i + 2] == '\'' ||
            (source[i + 1] == '\\' && i + 3 < n && source[i + 3] == '\''))) {
      final end = source.indexOf('\'', i + 2) + 1;
      blank(end);
    } else if (c == '"') {
      var j = i + 1;
      while (j < n && source[j] != '"') {
        j += source[j] == '\\' ? 2 : 1;
      }
      blank(j + 1);
    } else {
      out.write(c);
      i++;
    }
  }
  return out.toString();
}

int _lineOf(String text, int offset) {
  var line = 0;
  for (var i = 0; i < offset && i < text.length; i++) {
    if (text.codeUnitAt(i) == 10) line++;
  }
  return line;
}

int _indent(String line) => line.length - line.trimLeft().length;

String _readText(String path) {
  try {
    return File(path).readAsStringSync();
  } on FileSystemException {
    return File(path).readAsStringSync(encoding: latin1);
  } on FormatException {
    return File(path).readAsStringSync(encoding: latin1);
  }
}

List<String> _readLines(String path) => _readText(path).split('\n');

String _basename(String path) => path.substring(path.lastIndexOf('/') + 1);

String _norm(String path) {
  var p = path.replaceAll('\\', '/');
  if (p.startsWith('./')) p = p.substring(2);
  return p;
}

// ---------------------------------------------------------------------------
// Baseline

class _Baseline {
  _Baseline(this._doc);

  final Map<String, dynamic> _doc;

  static const _sections = {
    _Rule.backendClass: 'backendClass',
    _Rule.srcImport: 'srcImport',
    _Rule.nodeDispatch: 'nodeDispatch',
    _Rule.coreLayers: 'coreLayers',
    _Rule.coreServicesRiverpod: 'coreServicesRiverpod',
    _Rule.hostStore: 'hostStore',
    _Rule.remoteModeRead: 'remoteModeRead',
  };

  static _Baseline load(String path) {
    final file = File(path);
    if (!file.existsSync()) {
      stderr.writeln('Baseline not found: $path');
      exit(2);
    }
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      stderr.writeln('Baseline $path is not a JSON object.');
      exit(2);
    }
    return _Baseline(decoded);
  }

  Map<String, dynamic> _allowed(_Rule rule) {
    final section = _doc[_sections[rule]];
    if (section is! Map<String, dynamic>) return {};
    final allowed = section['allowed'];
    return allowed is Map<String, dynamic> ? allowed : {};
  }

  Map<String, int> counts(_Rule rule) => {
    for (final MapEntry(key: key, value: value) in _allowed(rule).entries)
      key: _countOf(value),
  };

  int count(_Rule rule, String key) => _countOf(_allowed(rule)[key]);

  static int _countOf(Object? value) => switch (value) {
    int n => n,
    {'count': int n} => n,
    _ => 0,
  };

  void shrinkTo(Map<_Rule, Map<String, int>> current) {
    for (final rule in _Rule.counted) {
      final allowed = _allowed(rule);
      for (final key in allowed.keys.toList()) {
        final now = current[rule]![key] ?? 0;
        final was = _countOf(allowed[key]);
        if (now == 0) {
          allowed.remove(key);
        } else if (now < was) {
          final value = allowed[key];
          allowed[key] = value is Map<String, dynamic>
              ? {...value, 'count': now}
              : now;
        }
      }
    }
  }

  void save(String path) {
    File(path).writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(_doc)}\n',
    );
  }
}
