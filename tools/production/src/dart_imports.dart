import 'dart:convert';
import 'dart:io';

/// The workspace's Dart packages, their pubspecs and the directives of their
/// files: the one scanner the architecture, bridge-boundary and
/// dependency-hygiene audits read imports through.

final _directive = RegExp(r'''^\s*(import|export|part)\s+['"]([^'"]+)['"]''');
final _packageUri = RegExp(r'^package:([a-z_][a-z0-9_]*)/(.*)$');
final _boundaryMarker = RegExp(r'^\s*//\s*bridge-boundary:\s*([\w.-]+)\s*$');

/// One `import`, `export` or `part` directive of a Dart file.
class DartDirective {
  const DartDirective({
    required this.line,
    required this.keyword,
    required this.uri,
    this.boundaryMarker,
  });

  /// 1-based line of the directive.
  final int line;
  final String keyword;
  final String uri;

  /// The id of a `// bridge-boundary: <id>` comment on the line above: the
  /// reviewed exception an import of skotiq_bridge outside skotiq_core needs.
  final String? boundaryMarker;

  bool get isPart => keyword == 'part';

  /// The package a `package:` URI names, null for other URIs.
  String? get package => _packageUri.firstMatch(uri)?.group(1);

  /// The path inside the package a `package:` URI names.
  String? get packagePath => _packageUri.firstMatch(uri)?.group(2);
}

/// The directives of a Dart file, one per line that starts with one.
List<DartDirective> dartDirectives(List<String> lines) => [
  for (var i = 0; i < lines.length; i++)
    if (_directive.firstMatch(lines[i]) case final m?)
      DartDirective(
        line: i + 1,
        keyword: m.group(1)!,
        uri: m.group(2)!,
        boundaryMarker: i == 0
            ? null
            : _boundaryMarker.firstMatch(lines[i - 1])?.group(1),
      ),
];

/// The reviewed bridge-boundary exceptions: id -> reason, from the
/// `allow` list of `tools/production/bridge_boundary_whitelist.json`. A
/// missing file grants none.
Map<String, String> loadBridgeExceptions(String path) {
  final file = File(path);
  if (!file.existsSync()) return const {};
  final decoded = jsonDecode(file.readAsStringSync());
  final result = <String, String>{};
  if (decoded is Map && decoded['allow'] is List) {
    for (final entry in decoded['allow'] as List) {
      if (entry is Map && entry['id'] is String) {
        result[entry['id'] as String] =
            (entry['reason'] as String?) ?? 'no reason given';
      }
    }
  }
  return result;
}

const defaultBridgeExceptionsPath =
    'tools/production/bridge_boundary_whitelist.json';

/// What a pubspec says about the package.
class Pubspec {
  const Pubspec({
    required this.name,
    required this.dependencies,
    required this.overrides,
  });

  final String? name;

  /// `dependencies` and `dev_dependencies`: name -> 1-based pubspec line.
  final Map<String, int> dependencies;

  /// `dependency_overrides`.
  final Set<String> overrides;

  static Pubspec read(String path) => parse(File(path).readAsLinesSync());

  static Pubspec parse(List<String> lines) {
    String? name;
    var section = '';
    final dependencies = <String, int>{};
    final overrides = <String>{};
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].replaceAll('\t', '  ');
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final indent = line.length - line.trimLeft().length;
      final colon = trimmed.indexOf(':');
      if (indent == 0 && colon > 0) {
        final key = trimmed.substring(0, colon).trim();
        if (key == 'name') {
          name = _stripQuotes(trimmed.substring(colon + 1).trim());
        }
        section = trimmed.endsWith(':') ? key : '';
        continue;
      }
      if (indent != 2 || colon <= 0) continue;
      final dependency = trimmed.substring(0, colon).trim();
      if (section == 'dependencies' || section == 'dev_dependencies') {
        dependencies[dependency] = i + 1;
      } else if (section == 'dependency_overrides') {
        overrides.add(dependency);
      }
    }
    return Pubspec(
      name: name,
      dependencies: dependencies,
      overrides: overrides,
    );
  }

  static String _stripQuotes(String value) {
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      return value.substring(1, value.length - 1);
    }
    return value;
  }
}

/// The folders directly under [roots] (relative to [base]) that hold a
/// pubspec.yaml, sorted.
List<String> dartPackageDirs(List<String> roots, {String base = '.'}) {
  final out = <String>[];
  for (final root in roots) {
    final dir = Directory(base == '.' ? root : '$base/$root');
    if (!dir.existsSync()) continue;
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! Directory) continue;
      final name = entity.path.replaceAll('\\', '/').split('/').last;
      if (File('${entity.path}/pubspec.yaml').existsSync()) {
        out.add('$root/$name');
      }
    }
  }
  return out..sort();
}
