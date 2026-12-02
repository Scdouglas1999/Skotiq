import 'dart:io';

import 'package:path/path.dart' as p;

/// Every bare `InkWell(` / `GestureDetector(` under [dirs] (paths relative to
/// the skotiq_app package root) with no `Semantics(` / `MergeSemantics(` in
/// the fifteen lines that open it, as `path:line` with `/` separators.
///
/// A bare `InkWell`/`GestureDetector` publishes a tap action with no role and
/// no enabled flag, and AT-SPI reads an absent enabled flag as "disabled":
/// a screen-reader user hears a working control announced as unavailable.
/// Fifteen lines back covers every wrapping style in this tree, from
/// `return Semantics(` through `Tooltip(message: …, child: Semantics(`.
/// Files whose path ends with an entry of [pointerOnly] are skipped: those
/// gestures pick a point or drag and have no button role to declare.
List<String> tapsWithoutRole(
  List<String> dirs, {
  List<String> pointerOnly = const [],
}) {
  final opener = RegExp(r'\b(InkWell|GestureDetector)\(');
  final offenders = <String>[];
  for (final dir in dirs) {
    final root = Directory(dir);
    if (!root.existsSync()) continue;
    for (final entity in root.listSync(recursive: true)) {
      final path = p.posix.joinAll(p.split(entity.path));
      if (entity is! File || !path.endsWith('.dart')) continue;
      if (pointerOnly.any(path.endsWith)) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (!opener.hasMatch(lines[i].split('//').first)) continue;
        final window = lines.sublist(i < 15 ? 0 : i - 15, i + 1).join('\n');
        if (window.contains('Semantics(')) continue;
        offenders.add('$path:${i + 1}');
      }
    }
  }
  offenders.sort();
  return offenders;
}
