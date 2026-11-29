/// The value of [values] whose wire word is [raw], or null when none is or
/// [raw] is null. The word is the value's name unless [word] gives another;
/// [ignoreCase] also matches a word in another case.
T? enumFromWire<T extends Enum>(
  Iterable<T> values,
  String? raw, {
  String Function(T value)? word,
  bool ignoreCase = false,
}) {
  if (raw == null) return null;
  final wanted = ignoreCase ? raw.toLowerCase() : raw;
  for (final value in values) {
    final candidate = word?.call(value) ?? value.name;
    if ((ignoreCase ? candidate.toLowerCase() : candidate) == wanted) {
      return value;
    }
  }
  return null;
}
