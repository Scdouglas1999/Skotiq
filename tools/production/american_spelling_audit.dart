// American spelling audit.
//
// Skotiq is written in American English: color, center, behavior, gray,
// canceled, license, catalog, organize/customize/optimize, analyze, theater,
// program, dialog, meter, artifact, modeling, traveled. That holds for
// identifiers, string values, keys, wire names, routes, UI text, comments and
// docs alike.
//
// Every tracked source and doc file is split into words: identifiers break at
// `_`, digits and camelCase humps, so `ExposureCancelled`, `exposure_cancelled`
// and "Exposure cancelled" all yield `cancelled`. A British word is a finding
// unless the allowlist keeps it. The allowlist holds what Skotiq does not own
// (vendor SDK symbols, FITS and driver names, external catalog files, quoted
// titles), what is frozen (shipped release notes, old schema dumps, recorded
// fixtures) and the wire values a host or phone on an older release still
// reads.
//
// Allowlist lines are `<path glob> | <word or *> | <reason>`; `**` in a glob
// spans folders, `*` stays inside one. An entry that keeps nothing is itself a
// finding, so the list only shrinks.
//
// Usage:
//   dart run tools/production/american_spelling_audit.dart
//   dart run tools/production/american_spelling_audit.dart --allowlist <file>
//   dart run tools/production/american_spelling_audit.dart --self-test <dir>

import 'dart:io';

import 'src/cli.dart';

const _defaultAllowlist = 'tools/production/american_spelling_allowlist.txt';

const _iseStems =
    'normal|serial|recogn|initial|raster|general|material|quant|parameter|'
    'parametr|synthes|memo|ellips|summar|ideal|capital|local|central|sanit|'
    'stabil|neutral|real|author|final|canonical|equal|plural|maxim|minim|'
    'emphas|penal|popular|alphabet|categor|regular|character|digit|'
    'parallel|linear|optim|synchron|organ|visual|styl|token|human|miniatur|'
    'monopol|custom|util|priorit|standard|apolog|memor|polar|random|'
    'vector|modern|mobil|harmon|item|legal|special|symbol|global|critic|'
    'econom|energ|steril|magnet|container|discret|formal|homogen|individual|'
    'marginal|modular|national|privat|binar|virtual|trivial|rational|'
    'personal|sensit|public|decimal|factor|anonym|natural|ion|normal';

/// One British word, whole, with an optional un-/re-/de-/mis-/non- prefix.
final RegExp britishWord = RegExp(
  r'^(?:un|re|de|mis|non)?(?:'
  r'colour(?:s|ed|ing|ful|less|is(?:e|ed)|maps?|space)?|centre(?:s|d|line)?|'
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
  r'benefitt(?:ed|ing)|specialit(?:y|ies)|orientated|learnt|misspelt|'
  r'enquir(?:y|ies|e)|analys(?:e|ed|ing|ers?)|paralys(?:e|ed)|'
  r'catalys(?:e|ed)|'
  '(?:$_iseStems)'
  r'is(?:e|ed|es|ing|ations?|ers?|able)'
  r')$',
  caseSensitive: false,
);

/// The file types the audit reads.
final _scanned = RegExp(
  r'\.(dart|rs|js|mjs|ts|html|css|arb|ya?ml|json|md|py|sql|sh|ps1|toml|kt|'
  r'swift|c|cc|h)$',
);

final _token = RegExp(r'[A-Za-z0-9_]+');
final _hump = RegExp(r'[A-Z]+(?![a-z])|[A-Z]?[a-z]+');

/// The words of one line: tokens split at `_`, digits and camelCase humps.
Iterable<String> wordsOf(String line) sync* {
  for (final token in _token.allMatches(line)) {
    for (final part in token[0]!.split(RegExp(r'[_0-9]+'))) {
      if (part.isEmpty) continue;
      if (part == part.toLowerCase() || part == part.toUpperCase()) {
        yield part;
      } else {
        for (final hump in _hump.allMatches(part)) {
          yield hump[0]!;
        }
      }
    }
  }
}

class AllowEntry {
  final String glob;
  final RegExp path;
  final String word;
  final String reason;
  final int line;
  int kept = 0;

  AllowEntry(this.glob, this.word, this.reason, this.line)
    : path = _globToRegExp(glob);

  bool keeps(String file, String found) =>
      (word == '*' || word == found.toLowerCase()) && path.hasMatch(file);
}

RegExp _globToRegExp(String glob) {
  final out = StringBuffer('^');
  for (var i = 0; i < glob.length; i++) {
    final c = glob[i];
    if (c == '*' && i + 1 < glob.length && glob[i + 1] == '*') {
      out.write('.*');
      i++;
      if (i + 1 < glob.length && glob[i + 1] == '/') i++;
    } else if (c == '*') {
      out.write('[^/]*');
    } else {
      out.write(RegExp.escape(c));
    }
  }
  out.write(r'$');
  return RegExp(out.toString());
}

/// Reads the allowlist; a malformed line is a configuration error.
List<AllowEntry> readAllowlist(String path) {
  final entries = <AllowEntry>[];
  final lines = File(path).readAsLinesSync();
  for (var i = 0; i < lines.length; i++) {
    final text = lines[i].trim();
    if (text.isEmpty || text.startsWith('#')) continue;
    final parts = text.split('|').map((s) => s.trim()).toList();
    if (parts.length != 3 || parts.any((s) => s.isEmpty)) {
      stderr.writeln('$path:${i + 1}: expected "<glob> | <word> | <reason>"');
      exit(2);
    }
    entries.add(AllowEntry(parts[0], parts[1].toLowerCase(), parts[2], i + 1));
  }
  return entries;
}

/// A British word found at [file]:[line].
typedef Finding = ({String file, int line, String word});

/// Scans [files] (relative to [root]) and returns the findings the
/// [allowlist] does not keep, and how many it kept.
({List<Finding> findings, int kept}) scan(
  String root,
  Iterable<String> files,
  List<AllowEntry> allowlist,
) {
  final findings = <Finding>[];
  var kept = 0;
  for (final file in files) {
    final String text;
    try {
      text = File('$root/$file').readAsStringSync();
    } on FileSystemException {
      continue;
    } on FormatException {
      continue;
    }
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      for (final word in wordsOf(lines[i])) {
        if (!britishWord.hasMatch(word)) continue;
        final entry = allowlist.where((e) => e.keeps(file, word)).firstOrNull;
        if (entry != null) {
          entry.kept++;
          kept++;
        } else {
          findings.add((file: file, line: i + 1, word: word));
        }
      }
    }
  }
  return (findings: findings, kept: kept);
}

/// Tracked files and new ones git does not ignore, relative to [root].
List<String> _trackedFiles(String root) {
  final result = Process.runSync('git', [
    'ls-files',
    '-z',
    '--cached',
    '--others',
    '--exclude-standard',
  ], workingDirectory: root);
  if (result.exitCode != 0) {
    stderr.writeln('git ls-files failed: ${result.stderr}');
    exit(2);
  }
  return (result.stdout as String)
      .split('\x00')
      .where((f) => f.isNotEmpty && _scanned.hasMatch(f))
      .toSet()
      .toList();
}

int _report(
  List<Finding> findings,
  int kept,
  List<AllowEntry> allowlist,
  String allowPath,
) {
  final unused = allowlist.where((e) => e.kept == 0).toList();
  for (final f in findings) {
    stdout.writeln('${f.file}:${f.line}: ${f.word}');
  }
  for (final e in unused) {
    stdout.writeln(
      '$allowPath:${e.line}: keeps nothing (${e.glob} | ${e.word}); '
      'remove it',
    );
  }
  stdout.writeln(
    'American spelling: ${findings.length} British word(s) to fix, '
    '$kept kept by ${allowlist.length} allowlist entries'
    '${unused.isEmpty ? '' : ', ${unused.length} unused entries'}.',
  );
  return findings.isEmpty && unused.isEmpty ? 0 : 1;
}

void _selfTest(String dir) {
  final root = Directory(dir)..createSync(recursive: true);
  void write(String path, String text) => File('${root.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  write('lib/a.dart', '''
final exposureCancelled = 'Colour';
// The centre of the frame.
const color = 'canceled';
''');
  write('native/b.rs', 'fn is_cancelled() {} // ARTEMIS_COLOUR_RGGB\n');
  write('docs/c.md', 'Behaviour is an artefact of the Grey world.\n');
  write('allow.txt', '''
# comment
native/** | colour | vendor SDK constant
docs/*.md | * | frozen
lib/** | sulphur | keeps nothing
''');
  final allow = readAllowlist('${root.path}/allow.txt');
  final result = scan(root.path, [
    'lib/a.dart',
    'native/b.rs',
    'docs/c.md',
  ], allow);
  final got = [
    for (final f in result.findings) '${f.file}:${f.line}:${f.word}',
  ];
  const want = [
    'lib/a.dart:1:Cancelled',
    'lib/a.dart:1:Colour',
    'lib/a.dart:2:centre',
    'native/b.rs:1:cancelled',
  ];
  final problems = <String>[
    if (got.join(',') != want.join(',')) 'findings: got $got, want $want',
    if (result.kept != 4) 'kept: got ${result.kept}, want 4',
    if (allow.where((e) => e.kept == 0).length != 1)
      'one entry should keep nothing',
    for (final (input, words) in [
      ('ExposureCancelled', ['Exposure', 'Cancelled']),
      ('HTTPColourSpace2', ['HTTP', 'Colour', 'Space']),
      ('nearest_neighbour_matching', ['nearest', 'neighbour', 'matching']),
    ])
      if (wordsOf(input).join(',') != words.join(','))
        'wordsOf($input): ${wordsOf(input).toList()}',
    for (final w in ['color', 'canceled', 'gray', 'realize', 'analysis'])
      if (britishWord.hasMatch(w)) '$w is American',
    for (final w in ['colour', 'cancelled', 'grey', 'realise', 'analyse'])
      if (!britishWord.hasMatch(w)) '$w is British',
  ];
  if (problems.isNotEmpty) {
    stderr.writeln(problems.join('\n'));
    exit(1);
  }
  stdout.writeln('american_spelling_audit self-test passed');
}

void main(List<String> args) {
  final selfTest = argValue(args, '--self-test');
  if (selfTest != null) {
    _selfTest(selfTest);
    return;
  }
  final root = findRepoRoot() ?? '.';
  final allowPath = argValue(args, '--allowlist') ?? _defaultAllowlist;
  final allowlist = readAllowlist('$root/$allowPath');
  final result = scan(root, _trackedFiles(root), allowlist);
  exitCode = _report(result.findings, result.kept, allowlist, allowPath);
}
