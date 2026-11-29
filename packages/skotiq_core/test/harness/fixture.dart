import 'dart:convert';
import 'dart:io';

/// The repository's `test_fixtures/`: the words, keys and shapes Rust tests
/// write and the app's tests read. Found from the working directory up, so a
/// test in any package reads it the same way.
final Directory fixtureRoot = _findFixtureRoot();

Directory _findFixtureRoot() {
  var dir = Directory.current.absolute;
  while (true) {
    final candidate = Directory('${dir.path}/test_fixtures');
    if (candidate.existsSync()) return candidate;
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError(
        'no test_fixtures/ above ${Directory.current.absolute.path}',
      );
    }
    dir = parent;
  }
}

/// The fixture file `relative` (under `test_fixtures/`), also for a test that
/// writes it when regenerating.
File fixtureFile(String relative) => File('${fixtureRoot.path}/$relative');

/// The text of the committed fixture `relative`. A path that names no file
/// fails the test.
String fixtureText(String relative) {
  final file = fixtureFile(relative);
  if (!file.existsSync()) {
    throw StateError('no fixture file ${file.path}');
  }
  return file.readAsStringSync();
}

/// The committed fixture `relative`, decoded as JSON.
Object? fixture(String relative) => jsonDecode(fixtureText(relative));
