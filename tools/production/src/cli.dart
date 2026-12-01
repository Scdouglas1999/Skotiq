import 'dart:convert';
import 'dart:io';

// The plumbing every tool under tools/production shares. Tools run as
// `dart run tools/production/<tool>.dart` from the repository root, also in a
// checkout where tools/ was never resolved (the CI hub job, a fresh merge), so
// this file and every audit import only dart: libraries and files under src/.

/// The value of `--key value` or `--key=value`; the first one given wins.
String? argValue(List<String> args, String key) {
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == key && i + 1 < args.length) {
      return args[i + 1];
    }
    if (arg.startsWith('$key=')) {
      return arg.substring(key.length + 1);
    }
  }
  return null;
}

/// The nearest directory at or above the current one that holds melos.yaml.
String? findRepoRoot() {
  var dir = Directory.current;
  while (true) {
    if (File('${dir.path}/melos.yaml').existsSync()) return dir.path;
    final parent = dir.parent;
    if (parent.path == dir.path) return null;
    dir = parent;
  }
}

const _jsonEncoder = JsonEncoder.withIndent('  ');

/// Writes [value] as two-space-indented JSON, creating the parent folders.
void writeJsonReport(
  String path,
  Object? value, {
  bool trailingNewline = false,
}) {
  writeTextReport(
    path,
    '${_jsonEncoder.convert(value)}${trailingNewline ? '\n' : ''}',
  );
}

/// Writes [content] to [path], creating the parent folders.
void writeTextReport(String path, String content) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
}
