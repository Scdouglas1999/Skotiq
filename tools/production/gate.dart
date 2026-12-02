import 'dart:io';

/// The gate: every check CI runs on a change, in one table.
///
/// Each CI job runs one stage (`--stage audits` is the Launch Gate job);
/// `melos run gate` runs every stage. Every selected check runs even after
/// another fails, and the gate exits 1 when any failed. The melos `audit:*`
/// scripts run single checks of this table (`--only <check>`).
///
/// Usage:
///   dart run tools/production/gate.dart                 # every stage
///   dart run tools/production/gate.dart --stage audits  # one stage (repeatable)
///   dart run tools/production/gate.dart --only placeholders
///   dart run tools/production/gate.dart --skip rust --out build/gate
///   dart run tools/production/gate.dart --list
///   dart run tools/production/gate.dart --only flutter-tests:skotiq_app --shard 2/4
///
/// `--skip` takes a stage or a check name. With `--out <dir>` each check's
/// output goes to `<dir>/<check>.log` and only the summary is printed (also
/// written to `<dir>/SUMMARY.txt`); without it, output is streamed.
///
/// `--shard <i>/<n>` runs the i-th of n parts of each check that splits its
/// test files (the two largest Flutter packages); the CI Dart Tests jobs run
/// the parts side by side. Other checks run whole.
///
/// Not here: the desktop build matrix and the license audit (CI only, see
/// .github/workflows/ci.yml), and the release workflows.
class Check {
  final String stage;
  final String name;
  final List<String> command;
  final String? workingDirectory;

  /// Environment variables whose values are paths relative to the repository
  /// root; the check gets them as absolute paths.
  final Map<String, String> pathEnvironment;

  /// A program the check needs that a developer machine may not have. When it
  /// is missing the check is reported as SKIPPED in the summary.
  final String? requires;

  /// Whether `--shard` splits this check's `test/` files between parts. The
  /// command then names the part's files; without `--shard` it runs them all.
  final bool sharded;

  const Check(
    this.stage,
    this.name,
    this.command, {
    this.workingDirectory,
    this.pathEnvironment = const {},
    this.requires,
    this.sharded = false,
  });
}

const _flutterTest = [
  'flutter',
  'test',
  '--exclude-tags',
  'golden',
  '--file-reporter',
  'json:test-results.json',
];

/// The packages whose Flutter tests run as their own checks, in parts: each
/// takes most of an hour in one piece.
const _shardedPackages = {
  'skotiq_app': 'packages/skotiq_app',
  'skotiq_core': 'packages/skotiq_core',
};

const _registerArgs = [
  '--register',
  'docs/production-readiness/behavioral-audit-register.md',
];

List<String> _tool(String name, [List<String> args = const []]) => [
  'dart',
  'run',
  'tools/production/$name.dart',
  ...args,
];

/// A self-test check: the package:test file of a tool under tools/test.
Check _toolTest(String stage, String check, String file) => Check(
  stage,
  '$check:self-test',
  ['dart', 'test', 'test/production/${file}_test.dart'],
  workingDirectory: 'tools',
);

final List<Check> checks = [
  // Analyze job.
  Check('analyze', 'ui-tokens', _tool('ui_consistency_audit', ['--tokens'])),
  _toolTest('analyze', 'ui-tokens', 'ui_tokens'),
  Check('analyze', 'nebula-light', [
    'python3',
    'tools/catalog_prep/nebula_light/test_build_nebula_light.py',
  ]),
  Check('analyze', 'release-scripts', [
    'python3',
    '-m',
    'unittest',
    'discover',
    '-s',
    'scripts',
    '-p',
    'test_*.py',
  ]),
  Check('analyze', 'live-rig-driver', [
    'python3',
    '-m',
    'unittest',
    'discover',
    '-s',
    'tools/live_rig',
    '-p',
    'test_*.py',
  ]),
  // The Dart generated from the bridge bindings and the native fixtures
  // (event wire codec, device models, step facts, word tables) is current.
  Check('analyze', 'generated-code', [
    'dart',
    'scripts/build.dart',
    'generate',
    '--check',
  ]),
  Check('analyze', 'dependency-hygiene', _tool('dependency_hygiene')),
  Check('analyze', 'version-consistency', _tool('version_consistency_audit')),
  _toolTest('analyze', 'version-consistency', 'version_consistency_audit'),
  Check('analyze', 'analyze-production', _tool('analyzer_rollup')),
  // Every workspace folder, tests and tools included (analyze-production
  // judges shipped code only, with its own policy; the hub stage analyzes
  // server/skotiq_hub after resolving it).
  Check('analyze', 'analyze-all', [
    'dart',
    'analyze',
    'packages',
    'apps',
    'tools',
  ]),

  // Launch Gate job: the audit gates and their self-tests.
  Check(
    'audits',
    'placeholders',
    _tool('placeholder_audit', [
      '--fail-on-new-highrisk',
      '--compare-highrisk-baseline',
      'docs/production-readiness/highrisk-baseline.txt',
    ]),
  ),
  Check(
    'audits',
    'behavioral',
    _tool('behavioral_audit', [
      ..._registerArgs,
      '--fail-on-unregistered',
      '--fail-on-open',
    ]),
  ),
  Check('audits', 'fail-closed', _tool('fail_closed_check')),
  _toolTest('audits', 'behavioral', 'behavioral_audit'),
  _toolTest('audits', 'placeholders', 'placeholder_audit'),
  _toolTest('audits', 'fail-closed', 'fail_closed_check'),
  Check('audits', 'bridge-boundary', _tool('bridge_boundary_audit')),
  _toolTest('audits', 'bridge-boundary', 'bridge_boundary_audit'),
  Check('audits', 'architecture', _tool('architecture_rules_audit')),
  _toolTest('audits', 'architecture', 'architecture_rules_audit'),
  Check(
    'audits',
    'headless-api-contract',
    _tool('headless_api_contract_audit'),
  ),
  Check(
    'audits',
    'headless-route-policy',
    _tool('headless_route_policy_audit'),
  ),
  Check(
    'audits',
    'headless-response-helpers',
    _tool('headless_response_helper_audit'),
  ),
  _toolTest(
    'audits',
    'headless-response-helpers',
    'headless_response_helper_audit',
  ),
  Check('audits', 'migration-regression', _tool('migration_regression_audit')),
  _toolTest('audits', 'migration-regression', 'migration_regression_audit'),
  Check('audits', 'docs-links', _tool('docs_link_audit')),
  _toolTest('audits', 'docs-links', 'docs_link_audit'),
  Check('audits', 'release-docs', _tool('release_docs_audit')),
  _toolTest('audits', 'release-docs', 'release_docs_audit'),
  Check('audits', 'american-spelling', _tool('american_spelling_audit')),
  _toolTest('audits', 'analyzer-rollup', 'analyzer_rollup'),
  _toolTest('audits', 'dependency-hygiene', 'dependency_hygiene'),
  _toolTest('audits', 'ui-consistency', 'ui_consistency_audit'),
  _toolTest('audits', 'oversized-files', 'oversized_file_audit'),
  _toolTest('audits', 'narrative-comments', 'narrative_comment_audit'),
  _toolTest('audits', 'american-spelling', 'american_spelling_audit'),
  _toolTest('audits', 'windows-bundle', 'windows_bundle_audit'),
  _toolTest('audits', 'headless-windows-smoke', 'headless_windows_smoke'),
  _toolTest(
    'audits',
    'linux-release-package-metadata',
    'linux_release_package_metadata',
  ),
  _toolTest('audits', 'settings-search-index', 'settings_search_index_gen'),
  _toolTest('audits', 'gate', 'gate'),
  _toolTest('audits', 'audit-scope', 'audit_scope'),
  // Reports: these print counts for review and exit 0 unless given a budget.
  Check(
    'audits',
    'design-tokens',
    _tool('ui_consistency_audit', ['--adoption']),
  ),
  Check('audits', 'semantics', _tool('semantics_audit')),
  Check('audits', 'ui-consistency', _tool('ui_consistency_audit')),
  Check('audits', 'oversized-files', _tool('oversized_file_audit')),
  Check('audits', 'narrative-comments', _tool('narrative_comment_audit')),

  // Dart Tests jobs. Golden pixel-diff tests are host-specific and excluded
  // (melos run test:golden runs them on the baseline host).
  for (final MapEntry(key: name, value: directory) in _shardedPackages.entries)
    Check(
      'dart-tests',
      'flutter-tests:$name',
      _flutterTest,
      workingDirectory: directory,
      sharded: true,
    ),
  Check('dart-tests', 'flutter-tests', [
    'dart',
    'run',
    'melos',
    'exec',
    '--concurrency=1',
    '--flutter',
    for (final name in _shardedPackages.keys) '--ignore=$name',
    '--',
    ..._flutterTest,
  ]),
  Check('dart-tests', 'pure-dart-tests', [
    'dart',
    'run',
    'melos',
    'exec',
    '--concurrency=1',
    '--no-flutter',
    '--dir-exists=test',
    // The tools' own tests run as the :self-test checks.
    '--ignore=skotiq_tools',
    '--',
    'dart',
    'test',
  ]),
  // The web dashboard and run-watch pages' own tests (node's built-in runner).
  // Node 22 and 24 read a bare directory argument as a script to run, so the
  // files are named by a pattern node expands itself.
  Check(
    'dart-tests',
    'dashboard-js-tests',
    ['node', '--test', 'test/*_test.js'],
    workingDirectory: 'apps/desktop/web_dashboard',
  ),
  Check(
    'dart-tests',
    'manual-migration',
    [
      'flutter',
      'test',
      'tool/production_migration_probe.dart',
      '--dart-define=REQUIRE_MIGRATION_ARTIFACT=true',
    ],
    workingDirectory: 'packages/skotiq_core',
    pathEnvironment: {
      'SKOTIQ_OLD_DATABASE':
          'packages/skotiq_core/test/fixtures/skotiq-v4.3.0-profile.db',
    },
  ),

  // Constellation Hub job (the hub is not a melos package).
  Check('hub', 'hub-pub-get', [
    'dart',
    'pub',
    'get',
  ], workingDirectory: 'server/skotiq_hub'),
  Check('hub', 'hub-analyze', [
    'dart',
    'analyze',
    '--fatal-infos',
  ], workingDirectory: 'server/skotiq_hub'),
  Check('hub', 'hub-tests', [
    'dart',
    'test',
  ], workingDirectory: 'server/skotiq_hub'),

  // Format Check job.
  Check('format', 'dart-format', [
    'dart',
    'run',
    'melos',
    'exec',
    '--',
    'dart',
    'format',
    '.',
    '--set-exit-if-changed',
    '--output=none',
  ]),
  Check('format', 'rust-format', ['bash', 'scripts/rust_checks.sh', 'fmt']),

  // Rust jobs (Linux and Windows) and Cargo Duplicate Versions. The CI Rust
  // jobs call scripts/rust_checks.sh directly, since they set up no Dart.
  Check('rust', 'rust-clippy', ['bash', 'scripts/rust_checks.sh', 'clippy']),
  Check('rust', 'rust-tests', ['bash', 'scripts/rust_checks.sh', 'test']),
  Check('rust', 'cargo-duplicates', [
    'bash',
    'scripts/rust_checks.sh',
    'duplicates',
  ], requires: 'jq'),
  // Not run in CI (the runners have no codegen installed).
  Check('codegen', 'bridge-codegen', [
    'bash',
    'scripts/check_bridge_codegen.sh',
  ], requires: 'flutter_rust_bridge_codegen'),
  // CI runs this through EmbarkStudios/cargo-deny-action (Rust License Audit).
  Check('rust', 'rust-licenses', [
    'cargo',
    'deny',
    '--manifest-path',
    'native/skotiq_native/Cargo.toml',
    '--all-features',
    'check',
    'licenses',
  ], requires: 'cargo-deny'),
];

List<String> get stages => {for (final check in checks) check.stage}.toList();

const _valueFlags = {'--stage', '--only', '--skip', '--out', '--shard'};

Future<void> main(List<String> args) async {
  for (var i = 0; i < args.length; i++) {
    if (_valueFlags.contains(args[i]) && i + 1 < args.length) {
      i++;
    } else if (args[i] != '--list' && args[i] != '--coverage') {
      stderr.writeln('gate: unknown argument "${args[i]}"');
      exit(2);
    }
  }
  final selectedStages = _values(args, '--stage');
  final only = _values(args, '--only');
  final skip = _values(args, '--skip');
  final out = _values(args, '--out').lastOrNull;
  // CI's Dart Tests job also collects coverage: the Flutter tests then write
  // coverage/lcov.info in each package.
  final coverage = args.contains('--coverage');
  final shardArg = _values(args, '--shard').lastOrNull;
  final shard = shardArg == null ? (1, 1) : _parseShard(shardArg);
  if (shard == null) {
    stderr.writeln('gate: --shard takes <i>/<n> with 1 <= i <= n');
    exit(2);
  }

  for (final name in [...selectedStages, ...skip]) {
    if (!stages.contains(name) && !checks.any((c) => c.name == name)) {
      stderr.writeln('gate: no stage or check named "$name"');
      exit(2);
    }
  }
  for (final name in only) {
    if (!checks.any((c) => c.name == name)) {
      stderr.writeln('gate: no check named "$name"');
      exit(2);
    }
  }

  final selected = [
    for (final check in checks)
      if ((only.isEmpty || only.contains(check.name)) &&
          (selectedStages.isEmpty || selectedStages.contains(check.stage)) &&
          !skip.contains(check.stage) &&
          !skip.contains(check.name))
        check,
  ];

  // One scratch data folder for every Dart test check of this run.
  Directory? testDataHome;

  if (args.contains('--list')) {
    for (final check in checks) {
      stdout.writeln(
        '${check.stage.padRight(11)} ${check.name.padRight(42)} '
        '${check.command.join(' ')}',
      );
    }
    return;
  }
  if (selected.isEmpty) {
    stderr.writeln('gate: nothing selected');
    exit(2);
  }

  final root = Directory.current.path;
  final outDir = out == null ? null : Directory(out);
  outDir?.createSync(recursive: true);
  final onCi = Platform.environment['GITHUB_ACTIONS'] == 'true';
  final results = <String>[];
  var failed = 0;

  for (final check in selected) {
    final requires = check.requires;
    if (requires != null && !await _onPath(requires)) {
      results.add('SKIPPED ${check.name} ($requires is not installed)');
      continue;
    }
    final watch = Stopwatch()..start();
    final environment = {
      for (final entry in check.pathEnvironment.entries)
        entry.key: '$root/${entry.value}',
      // Code that resolves the user's data folder from the environment (the
      // plugin file store) must not reach the real one from a test.
      if (check.stage == 'dart-tests')
        'XDG_DATA_HOME': (testDataHome ??= Directory.systemTemp.createTempSync(
          'skotiq-gate-data-',
        )).path,
    };
    final logFile = outDir == null
        ? null
        : File('${outDir.path}/${check.name.replaceAll(':', '_')}.log');
    final command = [
      ...check.command,
      if (coverage && check.name.startsWith('flutter-tests')) '--coverage',
      if (check.sharded && shard.$2 > 1)
        ..._shardFiles('$root/${check.workingDirectory}', shard),
    ];
    if (onCi) stdout.writeln('::group::${check.name}');
    if (logFile == null) {
      stdout.writeln('== ${check.name}: ${command.join(' ')}');
    }
    final int code;
    try {
      final process = await Process.start(
        command.first,
        command.skip(1).toList(),
        workingDirectory: check.workingDirectory == null
            ? root
            : '$root/${check.workingDirectory}',
        environment: environment,
        runInShell: Platform.isWindows,
        mode: logFile == null
            ? ProcessStartMode.inheritStdio
            : ProcessStartMode.normal,
      );
      if (logFile != null) {
        final sink = logFile.openWrite();
        await Future.wait([
          process.stdout.forEach(sink.add),
          process.stderr.forEach(sink.add),
        ]);
        await sink.close();
      }
      code = await process.exitCode;
    } on ProcessException catch (error) {
      if (onCi) stdout.writeln('::endgroup::');
      results.add('FAIL    ${check.name} (could not start: ${error.message})');
      failed++;
      continue;
    }
    if (onCi) stdout.writeln('::endgroup::');
    final seconds = (watch.elapsedMilliseconds / 1000).toStringAsFixed(0);
    if (code == 0) {
      results.add('PASS    ${check.name} (${seconds}s)');
    } else {
      failed++;
      final where = logFile == null ? '' : ', log ${logFile.path}';
      results.add('FAIL    ${check.name} (exit $code, ${seconds}s$where)');
      if (onCi) {
        stdout.writeln(
          '::error::gate check ${check.name} failed (exit $code): '
          '${command.join(' ')}',
        );
      }
    }
  }

  final skipped = results.where((r) => r.startsWith('SKIPPED')).length;
  final summary = [
    ...results,
    '${selected.length - failed - skipped} passed, $failed failed, '
        '$skipped skipped.',
  ].join('\n');
  stdout.writeln('\n$summary');
  if (outDir != null) {
    File('${outDir.path}/SUMMARY.txt').writeAsStringSync('$summary\n');
  }
  if (failed > 0) exit(1);
}

List<String> _values(List<String> args, String flag) => [
  for (var i = 0; i < args.length - 1; i++)
    if (args[i] == flag) args[i + 1],
];

(int, int)? _parseShard(String value) {
  final parts = value.split('/');
  if (parts.length != 2) return null;
  final index = int.tryParse(parts[0]);
  final count = int.tryParse(parts[1]);
  if (index == null || count == null || index < 1 || index > count) {
    return null;
  }
  return (index, count);
}

/// The test files of part `index` of `count` under [package]`/test`, relative
/// to the package: every count-th file in path order, so each part draws from
/// every directory.
List<String> _shardFiles(String package, (int, int) shard) {
  final (index, count) = shard;
  final files = [
    for (final entity in Directory('$package/test').listSync(recursive: true))
      if (entity is File && entity.path.endsWith('_test.dart'))
        entity.path.substring(package.length + 1),
  ]..sort();
  return [for (var i = index - 1; i < files.length; i += count) files[i]];
}

Future<bool> _onPath(String program) async {
  final result = await Process.run(Platform.isWindows ? 'where' : 'which', [
    program,
  ], runInShell: Platform.isWindows);
  return result.exitCode == 0;
}
