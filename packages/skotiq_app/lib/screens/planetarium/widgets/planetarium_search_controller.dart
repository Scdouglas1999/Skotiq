import 'dart:async';

import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/utils.dart';

/// Coordinates typed into the planetarium search, such as
/// "RA 5h 35m, Dec -5d 23'" or "RA 5h 35m Dec -5 23"; null for anything else.
CelestialCoordinate? parsePlanetariumSearchCoordinates(String input) {
  final pattern = RegExp(
    r"^\s*RA\s*(\d+)\s*h\s*(\d+)\s*m?\s*,?\s*Dec\s*([+-]?)\s*(\d+)\s*[°d]?\s*(\d+)\s*['m]?\s*$",
    caseSensitive: false,
  );
  final match = pattern.firstMatch(input);
  if (match == null) return null;

  final ra = CoordinateParser.parseRa('${match.group(1)}:${match.group(2)}:0');
  final dec = CoordinateParser.parseDec(
    '${match.group(3)}${match.group(4)}:${match.group(5)}:0',
  );
  if (ra == null || dec == null) return null;
  return CelestialCoordinate(ra: ra, dec: dec);
}

/// What the planetarium's search fields do with each edit: coordinates are
/// offered as a place to go, two or more characters are searched once typing
/// pauses for [debounce], and shorter text drops the previous results when
/// [clearsShortQuery].
class PlanetariumSearchController {
  PlanetariumSearchController({
    required this.search,
    required this.clear,
    required this.debounce,
    required this.clearsShortQuery,
    required this.parsesCoordinates,
  });

  final void Function(String query) search;
  final void Function() clear;
  final Duration debounce;
  final bool clearsShortQuery;
  final bool parsesCoordinates;

  Timer? _pending;
  CelestialCoordinate? _coordinate;

  /// The coordinates the current text names, if it names any.
  CelestialCoordinate? get coordinate => _coordinate;

  /// Takes the field's new [text]. [onSearched] runs after a debounced search
  /// was sent.
  void textChanged(String text, {void Function()? onSearched}) {
    _pending?.cancel();
    _coordinate =
        parsesCoordinates ? parsePlanetariumSearchCoordinates(text) : null;
    if (_coordinate != null) return;
    if (text.length >= 2) {
      _pending = Timer(debounce, () {
        search(text);
        onSearched?.call();
      });
    } else if (clearsShortQuery) {
      clear();
    }
  }

  /// Drops a search that has not been sent yet.
  void cancel() => _pending?.cancel();

  void dispose() => cancel();
}
