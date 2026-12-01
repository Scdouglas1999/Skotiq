// The one build recipe for the native libraries, the desktop app, the release
// bundles and the generated code.
//
// Every other script, melos target and workflow that builds Skotiq calls this
// so the cargo, flutter and packaging invocations are written once.
//
//   dart scripts/build.dart bridge   [--target <triple>] [--unlocked]
//   dart scripts/build.dart updater  [--target <triple>] [--unlocked]
//   dart scripts/build.dart flutter  <linux|windows|macos> [--debug] [-- <flutter args>]
//   dart scripts/build.dart desktop  <linux|windows|macos> [--debug] [--unlocked] [-- <flutter args>]
//   dart scripts/build.dart release  <linux|windows> [--source <commit>] [-- <flutter args>]
//   dart scripts/build.dart generate [--check]
//
// `desktop` is `bridge` followed by `flutter`; on Windows it then stages the
// native DLLs the executable loads (scripts/stage_windows_release.ps1). The
// Rust side is always a release build: the Flutter runner bundles
// target/release whatever its own mode is. `--unlocked` drops cargo's `--locked` for the one case that needs
// it, a build that is meant to rewrite Cargo.lock.
//
// `release` builds the bundle the release workflows package. On Linux it is
// `desktop` followed by scripts/package_linux.sh (libraries, updater, glibc
// floor, licenses and SOURCE-COMMIT.txt naming `--source`, by default HEAD).
// On Windows it is `desktop` followed by the updater next to the executable.
//
// `generate` rewrites the Dart that is generated from the bridge bindings and
// the native fixtures (run it after flutter_rust_bridge_codegen); with
// `--check` it fails instead when any of it is stale.
//
// `--dry-run` prints the steps without running them.
//
// Uses dart:io only, so it runs before `melos bootstrap`.
import 'dart:ffi';
import 'dart:io';

const _nativeWorkspace = 'native/skotiq_native';
const _desktopApp = 'apps/desktop';
const _flutterPlatforms = {'linux', 'windows', 'macos'};
const _windowsRelease = '$_desktopApp/build/windows/x64/runner/Release';

/// The generators `generate` runs, in order: (working directory, script).
const _generators = [
  ('.', 'packages/skotiq_bridge/tool/generate_event_wire.dart'),
  ('packages/skotiq_core', 'tool/generate_device_models.dart'),
  ('packages/skotiq_core', 'tool/generate_node_facts.dart'),
  ('packages/skotiq_core', 'tool/generate_interpolation_catalog.dart'),
  ('packages/skotiq_core', 'tool/generate_wire_tables.dart'),
];

Future<void> main(List<String> args) async {
  final split = args.indexOf('--');
  final own = split < 0 ? args : args.sublist(0, split);
  final passthrough = split < 0 ? const <String>[] : args.sublist(split + 1);
  if (own.isEmpty) _usage();

  final command = own.first;
  String? target;
  String? platform;
  String? source;
  var debug = false;
  var locked = true;
  var check = false;
  var dryRun = false;
  for (var i = 1; i < own.length; i++) {
    final arg = own[i];
    if (arg == '--target' && i + 1 < own.length) {
      target = own[++i];
    } else if (arg == '--source' && i + 1 < own.length) {
      source = own[++i];
    } else if (arg == '--debug') {
      debug = true;
    } else if (arg == '--unlocked') {
      locked = false;
    } else if (arg == '--check') {
      check = true;
    } else if (arg == '--dry-run') {
      dryRun = true;
    } else if (_flutterPlatforms.contains(arg) && platform == null) {
      platform = arg;
    } else {
      _usage('unknown argument: $arg');
    }
  }

  final steps = switch (command) {
    'bridge' => [_cargo('skotiq_bridge', target: target, locked: locked)],
    'updater' => [_cargo('skotiq_updater', target: target, locked: locked)],
    'flutter' => [
      _flutter(
        platform ?? _usage('flutter needs a platform'),
        debug: debug,
        extra: passthrough,
      ),
    ],
    'desktop' => _desktop(
      platform ?? _usage('desktop needs a platform'),
      target: target,
      locked: locked,
      debug: debug,
      extra: passthrough,
    ),
    'release' => _release(
      platform ?? _usage('release needs a platform'),
      source: source,
      extra: passthrough,
    ),
    'generate' => [
      for (final (directory, script) in _generators)
        _Run('dart', [
          'run',
          script,
          if (check) '--check',
        ], workingDirectory: directory),
    ],
    _ => _usage('unknown command: $command'),
  };

  final root = File.fromUri(Platform.script).parent.parent.path;
  for (final step in steps) {
    stdout.writeln('==> $step');
    if (!dryRun) await step.run(root);
  }
}

List<_Step> _desktop(
  String platform, {
  required String? target,
  required bool locked,
  required bool debug,
  required List<String> extra,
}) => [
  _cargo('skotiq_bridge', target: target, locked: locked),
  _flutter(platform, debug: debug, extra: extra),
  if (platform == 'windows') _stageWindows(debug: debug),
];

List<_Step> _release(
  String platform, {
  required String? source,
  required List<String> extra,
}) {
  final build = _desktop(
    platform,
    target: null,
    locked: true,
    debug: false,
    extra: extra,
  );
  switch (platform) {
    case 'linux':
      final bundle = '$_desktopApp/build/linux/${_linuxArch()}/release/bundle';
      List<String> package(List<String> args) => [
        'scripts/package_linux.sh',
        ...args,
      ];
      return [
        ...build,
        _Run('bash', package(['libs', bundle, '--libraw', 'stage'])),
        _Run('bash', package(['updater', bundle])),
        _Run('bash', package(['glibc-floor', bundle, '--versioned-libs'])),
        _Run(
          'bash',
          package(['notices', bundle, source ?? _head(), '--desktop-entry']),
        ),
      ];
    case 'windows':
      return [
        ...build,
        _cargo('skotiq_updater', target: null, locked: true),
        _Copy(
          '$_nativeWorkspace/target/release/updater.exe',
          '$_windowsRelease/updater.exe',
        ),
      ];
    default:
      _usage('release builds linux or windows, not $platform');
  }
}

_Step _stageWindows({required bool debug}) => _Run(_powershell(), [
  '-ExecutionPolicy',
  'Bypass',
  '-File',
  'scripts/stage_windows_release.ps1',
  '-Profile',
  debug ? 'Debug' : 'Release',
]);

_Step _cargo(String package, {required String? target, required bool locked}) =>
    _Run('cargo', [
      'build',
      if (locked) '--locked',
      '--release',
      '--package',
      package,
      if (target != null) ...['--target', target],
    ], workingDirectory: _nativeWorkspace);

_Step _flutter(
  String platform, {
  required bool debug,
  required List<String> extra,
}) => _Run('flutter', [
  'build',
  platform,
  debug ? '--debug' : '--release',
  ...extra,
], workingDirectory: _desktopApp);

String _linuxArch() => Abi.current() == Abi.linuxArm64 ? 'arm64' : 'x64';

String _head() {
  final result = Process.runSync('git', ['rev-parse', 'HEAD']);
  if (result.exitCode != 0) _usage('release needs --source <commit>');
  return (result.stdout as String).trim();
}

/// PowerShell 7 where it is installed (the release runners), else Windows
/// PowerShell, which every Windows machine has.
String _powershell() {
  final which = Platform.isWindows ? 'where' : 'which';
  final found = Process.runSync(which, ['pwsh'], runInShell: true);
  return found.exitCode == 0 ? 'pwsh' : 'powershell';
}

sealed class _Step {
  const _Step();

  Future<void> run(String root);
}

final class _Run extends _Step {
  const _Run(this.executable, this.arguments, {this.workingDirectory = '.'});

  final String executable;
  final List<String> arguments;
  final String workingDirectory;

  @override
  Future<void> run(String root) async {
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: '$root/$workingDirectory',
      mode: ProcessStartMode.inheritStdio,
      // flutter is a .bat on Windows, which only a shell can start.
      runInShell: Platform.isWindows,
    );
    final code = await process.exitCode;
    if (code != 0) {
      stderr.writeln('build.dart: $executable exited with $code');
      exit(code);
    }
  }

  @override
  String toString() =>
      '$executable ${arguments.join(' ')}  ($workingDirectory)';
}

final class _Copy extends _Step {
  const _Copy(this.from, this.to);

  final String from;
  final String to;

  @override
  Future<void> run(String root) async {
    final source = File('$root/$from');
    if (!source.existsSync()) {
      stderr.writeln('build.dart: $from was not built');
      exit(1);
    }
    source.copySync('$root/$to');
  }

  @override
  String toString() => 'copy $from -> $to';
}

Never _usage([String? problem]) {
  if (problem != null) stderr.writeln('build.dart: $problem');
  stderr.writeln('''
usage: dart scripts/build.dart <command> [options] [-- <flutter args>]
  bridge    build the Rust bridge library (release)
  updater   build the Rust updater binary (release)
  flutter   <linux|windows|macos>  build the desktop app only
  desktop   <linux|windows|macos>  bridge, then flutter
  release   <linux|windows>        the release bundle: desktop, then packaging
  generate  rewrite the generated Dart (--check: fail when it is stale)
options: --target <triple>  --debug (flutter only)  --unlocked  --source <commit>
         --check  --dry-run''');
  exit(64);
}
