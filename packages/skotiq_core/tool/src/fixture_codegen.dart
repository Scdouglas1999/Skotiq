/// What the fixture-to-Dart generators in `tool/` share: Dart literals for
/// fixture values and the write-or `--check` entry point.
library;

import 'dart:io';

/// [value] as a single-quoted Dart string literal.
String dartString(String value) {
  final escaped = value
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(r'$', r'\$');
  return "'$escaped'";
}

/// The lowerCamelCase Dart name of a PascalCase or snake_case wire word.
String dartName(String word) {
  final parts = word.split('_').where((part) => part.isNotEmpty).toList();
  final camel = StringBuffer();
  for (final (index, part) in parts.indexed) {
    final head = index == 0 ? part[0].toLowerCase() : part[0].toUpperCase();
    camel
      ..write(head)
      ..write(part.substring(1));
  }
  return camel.toString();
}

/// Writes each generated file (path -> content, paths relative to the
/// working directory), or with `--check` in [args] writes nothing and sets
/// exit code 1 when one is missing or differs.
void writeOrCheck(List<String> args, Map<String, String> files) {
  final check = args.contains('--check');
  for (final MapEntry(key: path, value: content) in files.entries) {
    final file = File(path);
    if (!check) {
      file.writeAsStringSync(content);
    } else if (!file.existsSync() || file.readAsStringSync() != content) {
      stderr.writeln('$path is stale; run without --check.');
      exitCode = 1;
    }
  }
}
