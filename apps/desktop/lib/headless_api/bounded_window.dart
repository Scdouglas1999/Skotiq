/// The two pieces the host's in-memory limiters share: a map that holds a
/// bounded number of keys, and the events of one key inside a trailing window.
library;

import 'dart:collection';

/// A map that holds at most [maxEntries] keys and drops the least recently
/// written one past that. Writing a key makes it the most recent; reading
/// does not.
///
/// The limiters key it on a client, a token or a path, which an
/// unauthenticated caller can mint at will, so the bound is what keeps a
/// flood from growing it.
class RecencyBoundedMap<K, V> extends MapBase<K, V> {
  RecencyBoundedMap({required this.maxEntries})
    : assert(maxEntries > 0, 'maxEntries must be positive');

  final int maxEntries;
  final LinkedHashMap<K, V> _entries = LinkedHashMap<K, V>();

  @override
  V? operator [](Object? key) => _entries[key];

  @override
  void operator []=(K key, V value) {
    _entries.remove(key);
    _entries[key] = value;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  @override
  V? remove(Object? key) => _entries.remove(key);

  @override
  void clear() => _entries.clear();

  @override
  Iterable<K> get keys => _entries.keys;

  @override
  int get length => _entries.length;
}

/// The times of the events that happened within the last [length].
class SlidingWindow {
  SlidingWindow(this.length, {this.countsEventAtEdge = true});

  final Duration length;

  /// Whether an event exactly [length] old is still inside the window.
  final bool countsEventAtEdge;

  final List<DateTime> _events = [];

  int get count => _events.length;
  bool get isEmpty => _events.isEmpty;
  DateTime get oldest => _events.first;

  void add(DateTime at) => _events.add(at);

  void clear() => _events.clear();

  /// Drops the events that have left the window at [now].
  void prune(DateTime now) {
    _events.removeWhere((at) {
      final age = now.difference(at);
      return countsEventAtEdge ? age > length : age >= length;
    });
  }
}
