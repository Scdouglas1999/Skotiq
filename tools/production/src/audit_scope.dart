import 'dart:io';

import 'cli.dart';

const defaultScopePath = 'docs/production-readiness/audit-scope.yaml';

/// Which test files a [AuditScope.files] query returns.
enum TestFiles { include, exclude }

/// The scan scope shared by the production audits, loaded from
/// `docs/production-readiness/audit-scope.yaml`. Every audit walks the tree
/// through it. All paths are relative to [root] (the repository root, the
/// current directory unless an audit takes `--root`) with forward slashes.
class AuditScope {
  final String path;
  final String root;
  final List<String> runtimeInclude;
  final Set<String> runtimeExcludeDirs;
  final List<String> runtimeExcludeGlobs;
  final List<String> policyRoots;
  final Set<String> policyExcludeDirs;
  final List<String> policyExcludeGlobs;
  final List<String> outOfScope;
  final List<String> generatedGlobs;
  final List<RegExp> _generated;

  AuditScope._({
    required this.path,
    required this.root,
    required this.runtimeInclude,
    required this.runtimeExcludeDirs,
    required this.runtimeExcludeGlobs,
    required this.policyRoots,
    required this.policyExcludeDirs,
    required this.policyExcludeGlobs,
    required this.outOfScope,
    required this.generatedGlobs,
  }) : _generated = generatedGlobs.map(globToRegExp).toList();

  /// Loads the scope named by `--scope`, or the default file. A missing or
  /// empty scope is a configuration error: the gates carry no built-in copy.
  static AuditScope fromArgs(List<String> args) =>
      load(argValue(args, '--scope') ?? defaultScopePath);

  /// The scope of the tree at [root], read from its own scope file.
  static AuditScope ofTree(String root) =>
      load('$root/$defaultScopePath', root: root);

  static AuditScope load(String path, {String root = '.'}) {
    final file = File(path);
    if (!file.existsSync()) {
      stderr.writeln('Audit scope file not found: $path');
      exit(2);
    }
    final doc = _parse(file.readAsLinesSync());
    List<String> list(String section, String key) =>
        doc[section]?[key] ?? const <String>[];
    final scope = AuditScope._(
      path: path,
      root: root,
      runtimeInclude: list('runtime', 'include'),
      runtimeExcludeDirs: list('runtime', 'exclude_dirs').toSet(),
      runtimeExcludeGlobs: list('runtime', 'exclude_globs'),
      policyRoots: list('policy', 'roots'),
      policyExcludeDirs: list('policy', 'exclude_dirs').toSet(),
      policyExcludeGlobs: list('policy', 'exclude_globs'),
      outOfScope: list('coverage', 'out_of_scope'),
      generatedGlobs: list('generated', 'globs'),
    );
    if (scope.runtimeInclude.isEmpty || scope.policyRoots.isEmpty) {
      stderr.writeln(
        'Audit scope $path must define runtime.include and policy.roots.',
      );
      exit(2);
    }
    return scope;
  }

  /// Files under [roots], sorted. A root is a directory or a file and may
  /// hold `*` segments (`packages/*/lib`). Directories named in [excludeDirs]
  /// (by default the policy's `exclude_dirs`) are not entered. Generated
  /// files are left out unless [generated] is true, and test files when
  /// [tests] is [TestFiles.exclude].
  List<String> files(
    Iterable<String> roots, {
    Set<String>? extensions,
    Set<String>? excludeDirs,
    bool generated = false,
    TestFiles tests = TestFiles.include,
  }) {
    final prune = excludeDirs ?? policyExcludeDirs;
    final out = <String>{};
    void accept(String path) {
      if (extensions != null && !extensions.contains(extensionOf(path))) {
        return;
      }
      if (!generated && isGenerated(path)) return;
      if (tests == TestFiles.exclude && isTestPath(path)) return;
      out.add(path);
    }

    for (final start in roots.expand(_expand)) {
      if (File(resolve(start)).existsSync()) {
        accept(start);
      } else {
        _walkUnder(start, prune, accept);
      }
    }
    return out.toList()..sort();
  }

  /// The existing paths a root glob names, its `*` segments matched against
  /// the directory listing one level at a time.
  List<String> _expand(String glob) {
    var paths = <String>['.'];
    for (final segment in glob.split('/')) {
      if (!segment.contains('*') && !segment.contains('?')) {
        paths = [for (final p in paths) p == '.' ? segment : '$p/$segment'];
        continue;
      }
      final pattern = globToRegExp(segment);
      paths = [
        for (final p in paths)
          if (Directory(resolve(p)).existsSync())
            for (final entity in Directory(
              resolve(p),
            ).listSync()..sort((a, b) => a.path.compareTo(b.path)))
              if (pattern.hasMatch(_basename(entity.path)))
                p == '.'
                    ? _basename(entity.path)
                    : '$p/${_basename(entity.path)}',
      ];
    }
    return [
      for (final p in paths)
        if (FileSystemEntity.typeSync(resolve(p), followLinks: false) !=
            FileSystemEntityType.notFound)
          p,
    ];
  }

  /// Whether a code generator wrote [path] (the scope's `generated` globs).
  bool isGenerated(String path) => _generated.any((g) => g.hasMatch(path));

  /// A file under a `test`/`tests` directory or named `*_test.dart`.
  static bool isTestPath(String path) {
    final segments = path.split('/');
    return segments.last.endsWith('_test.dart') ||
        segments.any((s) => s == 'test' || s == 'tests');
  }

  /// [relative] as a path from the current directory.
  String resolve(String relative) =>
      root == '.' ? relative : (relative == '.' ? root : '$root/$relative');

  void _walkUnder(
    String relative,
    Set<String> excludeDirs,
    void Function(String path) onFile,
  ) {
    final dir = Directory(resolve(relative));
    if (!dir.existsSync()) return;
    for (final entity in dir.listSync(followLinks: false)) {
      final name = _basename(entity.path);
      final path = relative == '.' ? name : '$relative/$name';
      if (entity is Directory) {
        if (!excludeDirs.contains(name)) {
          _walkUnder(path, excludeDirs, onFile);
        }
      } else if (entity is File) {
        onFile(path);
      }
    }
  }

  /// Runtime files, sorted. [extensions] are lower-case with the dot.
  List<String> runtimeFiles({Set<String>? extensions}) {
    final include = runtimeInclude.map(globToRegExp).toList();
    final exclude = runtimeExcludeGlobs.map(globToRegExp).toList();
    final out = <String>[];
    for (final root in runtimeInclude.map(_literalPrefix).toSet()) {
      _walkUnder(root, runtimeExcludeDirs, (path) {
        if (extensions != null && !extensions.contains(extensionOf(path))) {
          return;
        }
        if (!include.any((g) => g.hasMatch(path)) ||
            exclude.any((g) => g.hasMatch(path))) {
          return;
        }
        out.add(path);
      });
    }
    out.sort();
    return out;
  }

  /// Every file under the policy roots, sorted.
  List<String> policyFiles() {
    final exclude = policyExcludeGlobs.map(globToRegExp).toList();
    final out = <String>[];
    for (final root in policyRoots) {
      _walkUnder(root, policyExcludeDirs, (path) {
        if (!exclude.any((g) => g.hasMatch(path))) {
          out.add(path);
        }
      });
    }
    out.sort();
    return out;
  }

  bool isRuntimePath(String path) {
    if (path.split('/').any(runtimeExcludeDirs.contains)) {
      return false;
    }
    return runtimeInclude.any((g) => globToRegExp(g).hasMatch(path)) &&
        !runtimeExcludeGlobs.any((g) => globToRegExp(g).hasMatch(path));
  }

  /// Packages and crates that contribute no file to [scanned] and are not
  /// listed under `coverage.out_of_scope`.
  List<String> uncoveredUnits(Iterable<String> scanned) {
    final covered = <String>{};
    for (final path in scanned) {
      final segments = path.split('/');
      for (var i = 1; i < segments.length; i++) {
        covered.add(segments.sublist(0, i).join('/'));
      }
    }
    final prune = {...runtimeExcludeDirs, 'node_modules'};
    final units = <String>[];
    void visit(String dir) {
      final List<FileSystemEntity> entries;
      try {
        entries = Directory(dir).listSync(followLinks: false);
      } on FileSystemException {
        return;
      }
      final names = {for (final e in entries) _basename(e.path): e};
      if (dir != '.') {
        final isDartPackage =
            names['pubspec.yaml'] is File && names['lib'] is Directory;
        final isRustCrate =
            names['Cargo.toml'] is File && names['src'] is Directory;
        if (isDartPackage || isRustCrate) {
          units.add(dir);
        }
      }
      for (final entry in names.entries) {
        if (entry.value is! Directory ||
            entry.key.startsWith('.') ||
            prune.contains(entry.key)) {
          continue;
        }
        visit(dir == '.' ? entry.key : '$dir/${entry.key}');
      }
    }

    visit('.');
    units.sort();
    return units
        .where(
          (unit) =>
              !covered.contains(unit) &&
              !outOfScope.any((o) => unit == o || unit.startsWith('$o/')),
        )
        .toList();
  }

  /// Fails the process when the scan lost a package or crate, or when an
  /// explicit `--min-files` floor is not met.
  void assertCoverage(String gate, List<String> scanned, List<String> args) {
    final minFiles =
        argValue(args, '--min-files') ??
        argValue(args, '--assert-at-least-files-scanned');
    if (minFiles != null) {
      final required = int.tryParse(minFiles);
      if (required == null) {
        stderr.writeln('Invalid --min-files value: $minFiles');
        exit(2);
      }
      if (scanned.length < required) {
        stderr.writeln(
          '$gate scanned ${scanned.length} files; required >= $required',
        );
        exit(1);
      }
    }
    final uncovered = uncoveredUnits(scanned);
    if (uncovered.isNotEmpty) {
      stderr.writeln(
        '$gate scans no file from these packages/crates. Add them to '
        'runtime.include or coverage.out_of_scope in $path:',
      );
      for (final unit in uncovered) {
        stderr.writeln('  $unit');
      }
      exit(1);
    }
  }

  static String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    return normalized.substring(normalized.lastIndexOf('/') + 1);
  }

  /// The directory part of a glob before its first wildcard segment.
  static String _literalPrefix(String glob) {
    final literal = <String>[];
    for (final segment in glob.split('/')) {
      if (segment.contains('*') || segment.contains('?')) {
        break;
      }
      literal.add(segment);
    }
    return literal.isEmpty ? '.' : literal.join('/');
  }

  // Two-level YAML subset: `section:` / `  key:` / `    - value`.
  static Map<String, Map<String, List<String>>> _parse(List<String> lines) {
    final doc = <String, Map<String, List<String>>>{};
    String? section;
    String? key;
    for (final raw in lines) {
      final line = raw.replaceAll('\t', '  ');
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) {
        continue;
      }
      final indent = line.length - line.trimLeft().length;
      if (trimmed.startsWith('- ')) {
        if (section != null && key != null) {
          doc[section]![key]!.add(_scalar(trimmed.substring(2)));
        }
      } else if (trimmed.endsWith(':')) {
        final name = trimmed.substring(0, trimmed.length - 1).trim();
        if (indent == 0) {
          section = name;
          key = null;
          doc[name] = <String, List<String>>{};
        } else if (section != null) {
          key = name;
          doc[section]![name] = <String>[];
        }
      }
    }
    return doc;
  }

  static String _scalar(String value) {
    var v = value.trim();
    if (v.length >= 2 &&
        ((v.startsWith("'") && v.endsWith("'")) ||
            (v.startsWith('"') && v.endsWith('"')))) {
      return v.substring(1, v.length - 1);
    }
    final comment = v.indexOf(' #');
    if (comment >= 0) {
      v = v.substring(0, comment).trim();
    }
    return v;
  }
}

/// `**` matches across `/`, `*` within one segment, `?` one character.
RegExp globToRegExp(String glob) {
  final buf = StringBuffer('^');
  for (var i = 0; i < glob.length; i++) {
    final c = glob[i];
    if (c == '*') {
      if (i + 1 < glob.length && glob[i + 1] == '*') {
        buf.write('.*');
        i++;
      } else {
        buf.write('[^/]*');
      }
    } else if (c == '?') {
      buf.write('[^/]');
    } else if (r'.\+(){}|^$[]'.contains(c)) {
      buf.write('\\$c');
    } else {
      buf.write(c);
    }
  }
  buf.write(r'$');
  return RegExp(buf.toString());
}

String extensionOf(String path) {
  final dot = path.lastIndexOf('.');
  return dot < 0 ? '' : path.substring(dot).toLowerCase();
}
