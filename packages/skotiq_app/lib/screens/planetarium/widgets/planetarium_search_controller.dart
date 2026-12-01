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
/// pauses, and shorter text, which cannot be searched, drops the previous
/// results instead of showing them under unrelated input.
class PlanetariumSearchController {
  PlanetariumSearchController({required this.search, required this.clear});

  static const debounce = Duration(milliseconds: 250);

  final void Function(String query) search;
  final void Function() clear;

  Timer? _pending;
  CelestialCoordinate? _coordinate;
  String _text = '';

  /// The coordinates the current text names, if it names any.
  CelestialCoordinate? get coordinate => _coordinate;

  /// Takes the field's [text]. Text equal to the last call's (a caret or
  /// selection move) changes nothing. [onSearched] runs after a debounced
  /// search was sent.
  void textChanged(String text, {void Function()? onSearched}) {
    if (text == _text) return;
    _text = text;
    _pending?.cancel();
    _coordinate = parsePlanetariumSearchCoordinates(text);
    if (_coordinate != null) return;
    if (text.length >= 2) {
      _pending = Timer(debounce, () {
        search(text);
        onSearched?.call();
      });
    } else {
      clear();
    }
  }

  /// Drops a search that has not been sent yet and forgets the text, for a
  /// field its owner emptied.
  void reset() {
    _pending?.cancel();
    _text = '';
    _coordinate = null;
  }

  void dispose() => _pending?.cancel();
}
