/// The filter-name rule. A filter's name stands for the bands it names: the
/// words (split at spaces, slashes, dashes, underscores, plus signs and bars)
/// and runs of up to three adjacent words that are a known band or product,
/// long spellings folded onto the short ones ("Luminance", "Clear" and "C" are L,
/// "Red" is R, "H-alpha" is HA, "Sulfur II" is SII, "L-eXtreme" is HA and
/// OIII). Every other word, a brand, a product line, "CCD", a bandwidth such
/// as "7nm", is not a band: "Baader Ha 7nm" is HA, "ZWO R" is R. A band with
/// its bandwidth glued on is that band ("Ha7nm" is HA). A name with no known
/// band is its whole name ("Dark", "UV/IR Pass"). Two names are the same
/// filter when their bands are the same; a name is never matched by a piece
/// of another ("R" is not "Dark").
///
/// `filter_name.rs` in the native `skotiq_frame` crate holds the same rule
/// for the run's wheel moves; both are tested against
/// `test_fixtures/filter_matching_cases.json`.
library;

/// Every known spelling, as the letters and digits of its words run
/// together, and the bands it names. Products are listed only where the
/// maker states their passbands; a broadband product is its own band so the
/// letter in its name ("L-Pro") does not make it a luminance filter.
const Map<String, List<String>> _knownBands = {
  'L': ['L'],
  'LUM': ['L'],
  'LUMA': ['L'],
  'LUMINANCE': ['L'],
  'LUMINOSITY': ['L'],
  'LRGBL': ['L'],
  'C': ['L'],
  'CL': ['L'],
  'CLEAR': ['L'],
  'R': ['R'],
  'RED': ['R'],
  'G': ['G'],
  'GREEN': ['G'],
  'B': ['B'],
  'BLUE': ['B'],
  'H': ['HA'],
  'HA': ['HA'],
  'HALPHA': ['HA'],
  'HYDROGEN': ['HA'],
  'HYDROGENALPHA': ['HA'],
  'HB': ['HB'],
  'HBETA': ['HB'],
  'HYDROGENBETA': ['HB'],
  'O': ['OIII'],
  'OIII': ['OIII'],
  'O3': ['OIII'],
  'OXYGEN': ['OIII'],
  'OXYGENIII': ['OIII'],
  'S': ['SII'],
  'SII': ['SII'],
  'S2': ['SII'],
  'SULFUR': ['SII'],
  'SULPHUR': ['SII'],
  'SULFURII': ['SII'],
  'SULPHURII': ['SII'],
  'NII': ['NII'],
  'N2': ['NII'],
  'NITROGEN': ['NII'],
  'NITROGENII': ['NII'],
  // Multi-band narrowband products, by their makers' stated passbands.
  'LEXTREME': ['HA', 'OIII'],
  'LULTIMATE': ['HA', 'OIII'],
  'LENHANCE': ['HA', 'HB', 'OIII'],
  'ALPT': ['HA', 'OIII'],
  'NBZ': ['HA', 'OIII'],
  'DUOBAND': ['HA', 'OIII'],
  'TRIADULTRA': ['HA', 'HB', 'OIII', 'SII'],
  // Broadband products, each its own band.
  'LPRO': ['LPRO'],
  'CLS': ['CLS'],
  'UHC': ['UHC'],
  'UHCS': ['UHC'],
  'UVIRCUT': ['UVIRCUT'],
  'IRCUT': ['UVIRCUT'],
  'UVIR': ['UVIRCUT'],
  'UVIRBLOCK': ['UVIRCUT'],
  'UVIRCUTOFF': ['UVIRCUT'],
};

final RegExp _separators = RegExp(r'[\s/\-_+|]+');
final RegExp _notAlphanumeric = RegExp(r'[^A-Za-z0-9]');

String _letters(String text) =>
    text.replaceAll(_notAlphanumeric, '').toUpperCase();

final RegExp _digits = RegExp(r'^\d+$');

/// The bands of a known spelling, given as [letters], with a bandwidth
/// ("7NM") glued on or not: "HA7NM" is HA. Of the splits a run of digits
/// allows, the longest known spelling wins ("O37NM" is O3, OIII).
List<String>? _bandsOf(String letters) {
  if (_knownBands[letters] case final bands?) return bands;
  if (!letters.endsWith('NM')) return null;
  final spelling = letters.substring(0, letters.length - 2);
  for (var end = spelling.length - 1; end > 0; end--) {
    if (!_digits.hasMatch(spelling.substring(end))) break;
    if (_knownBands[spelling.substring(0, end)] case final bands?) {
      return bands;
    }
  }
  return null;
}

/// The bands [name] names (see the library comment); empty for a blank name.
Set<String> filterBands(String name) {
  final whole = _letters(name);
  if (whole.isEmpty) return const {};
  if (_bandsOf(whole) case final bands?) return bands.toSet();
  final words = [
    for (final word in name.split(_separators))
      if (_letters(word).isNotEmpty) _letters(word),
  ];
  final bands = <String>{};
  var i = 0;
  while (i < words.length) {
    var taken = 1;
    for (var run = 3; run >= 1; run--) {
      if (i + run > words.length) continue;
      if (_bandsOf(words.sublist(i, i + run).join()) case final known?) {
        bands.addAll(known);
        taken = run;
        break;
      }
    }
    i += taken;
  }
  return bands.isEmpty ? {whole} : bands;
}

/// [name]'s bands as one key ("HA+OIII"), the same for every spelling of one
/// filter and empty for no filter. Records (frames, goals, campaigns, flats)
/// are the same filter exactly when their keys are equal.
String filterIdentity(String name) =>
    (filterBands(name).toList()..sort()).join('+');

/// Whether [a] and [b] are the same filter by the filter-name rule. Two blank
/// names are the same (no filter); a blank and a named filter are not.
bool sameFilter(String a, String b) => filterIdentity(a) == filterIdentity(b);

final RegExp _number = RegExp(r'^\d+(\.\d+)?$');

/// The bandwidth in nanometers [name] states ("Ha 3nm", "OIII 6.5nm",
/// "Ha 3 nm", "Ha7nm", "O37nm" is OIII at 7), or null when it states none.
double? filterBandwidthNm(String name) {
  final words = name.trim().split(_separators);
  for (var i = 0; i < words.length; i++) {
    final word = words[i];
    if (_number.hasMatch(word) &&
        i + 1 < words.length &&
        words[i + 1].toUpperCase() == 'NM') {
      return double.parse(word);
    }
    if (word.length < 3 || !word.toUpperCase().endsWith('NM')) continue;
    final body = word.substring(0, word.length - 2);
    if (_number.hasMatch(body)) return double.parse(body);
    for (var end = body.length - 1; end > 0; end--) {
      final width = body.substring(end);
      if (!_number.hasMatch(width)) break;
      if (_knownBands.containsKey(_letters(body.substring(0, end)))) {
        return double.parse(width);
      }
    }
  }
  return null;
}

/// The multi-band products [_knownBands] lists, as their letters.
const Set<String> _products = {
  'LEXTREME',
  'LULTIMATE',
  'LENHANCE',
  'ALPT',
  'NBZ',
  'DUOBAND',
  'TRIADULTRA',
};

Set<String> _productsOf(String name) {
  final letters = _letters(name);
  return {
    for (final product in _products)
      if (letters.contains(product)) product,
  };
}

bool _noFilter(String? name) => name == null || filterIdentity(name).isEmpty;

/// Whether [a] and [b] are one physical filter: [sameFilter], stating the same
/// bandwidth or neither ("Ha 3nm" and "Ha 7nm" are two filters, and "Ha" is
/// neither of them), and naming the same product or none ("L-eXtreme" is not
/// "L-Ultimate", though both pass Ha and OIII). Null is no filter. For records
/// that must be matched to the filter itself, such as flats.
bool sameFilterAndBandwidth(String? a, String? b) {
  if (a == null || b == null) return _noFilter(a) && _noFilter(b);
  if (!sameFilter(a, b)) return false;
  if (filterBandwidthNm(a) != filterBandwidthNm(b)) return false;
  final productsA = _productsOf(a);
  final productsB = _productsOf(b);
  return productsA.length == productsB.length &&
      productsA.containsAll(productsB);
}

/// The slots of [available] that [requested] could mean, closest first: the
/// slots with the same name ignoring case and surrounding space, else the
/// slots that are [sameFilter]. Empty for a blank request or no match.
List<int> filterSlotCandidates(String requested, List<String> available) {
  final identity = filterIdentity(requested);
  if (identity.isEmpty) return const [];
  final wanted = requested.trim().toLowerCase();
  final exact = [
    for (var i = 0; i < available.length; i++)
      if (available[i].trim().toLowerCase() == wanted) i,
  ];
  if (exact.isNotEmpty) return exact;
  return [
    for (var i = 0; i < available.length; i++)
      if (filterIdentity(available[i]) == identity) i,
  ];
}

/// Whether [requested] could mean more than one different slot of
/// [available] ("Ha" on a wheel with "Ha 3nm" and "Ha 7nm"). Such a request
/// names no slot; the operator has to say which.
bool isAmbiguousFilter(String requested, List<String> available) =>
    {
      for (final i in filterSlotCandidates(requested, available))
        available[i].trim().toLowerCase(),
    }.length >
    1;

/// The 0-based slot in [available] that [requested] means: the first slot
/// with the same name ignoring case and surrounding space, else the one slot
/// that is [sameFilter]. Null when no slot is, or when several are
/// ([isAmbiguousFilter]); a filter is never guessed.
///
/// The same rule as `match_filter_slot` in the native `filter_name.rs`, which
/// picks the slot at run time. Everything in the app that asks whether a
/// wheel has a filter, or which slot it is in, asks this.
int? matchingFilterIndex(String requested, List<String> available) {
  final candidates = filterSlotCandidates(requested, available);
  if (candidates.isEmpty || isAmbiguousFilter(requested, available)) {
    return null;
  }
  return candidates.first;
}

/// The name in [available] that [requested] means (see
/// [matchingFilterIndex]). Null when none.
String? matchingFilterName(String requested, Iterable<String> available) {
  final names = available.toList();
  final index = matchingFilterIndex(requested, names);
  return index == null ? null : names[index];
}

/// The filter sets astrophotographers name by their letters, by the bands of
/// their filters (one band each).
const Map<String, String> _namedSets = {
  'B+G+L+R': 'LRGB',
  'B+G+R': 'RGB',
  'B+G+HA+L+R': 'HaLRGB',
  'HA+OIII+SII': 'SHO',
  'HA+OIII': 'HOO',
};

/// The usual name of the set [filters] make ("LRGB", "SHO", "HOO"), or null
/// when they are not one of those sets: a filter that passes several bands, a
/// filter listed twice or a set with no common name.
String? filterSetName(Iterable<String> filters) {
  final bands = <String>[];
  for (final filter in filters) {
    final identity = filterIdentity(filter);
    if (identity.isEmpty || identity.contains('+')) return null;
    bands.add(identity);
  }
  final distinct = bands.toSet();
  if (distinct.length != bands.length) return null;
  return _namedSets[(distinct.toList()..sort()).join('+')];
}

/// The filters in the order every list of them follows, by band: L, R, G, B,
/// Ha, OIII, SII.
const List<String> _bandOrder = ['L', 'R', 'G', 'B', 'HA', 'OIII', 'SII'];

/// Where [name] sits in the filter order (see [compareFilterNames]); every
/// filter that is not one of its bands shares the last place.
int filterRank(String name) {
  final i = _bandOrder.indexOf(filterIdentity(name));
  return i < 0 ? _bandOrder.length : i;
}

/// Filters in the order astrophotographers list them: L, R, G, B, Ha, OIII,
/// SII by the bands they name ("Lum" with L, "H-alpha" with Ha), then the
/// others by name.
int compareFilterNames(String a, String b) {
  final byRank = filterRank(a).compareTo(filterRank(b));
  if (byRank != 0) return byRank;
  final byName = a.toLowerCase().compareTo(b.toLowerCase());
  return byName != 0 ? byName : a.compareTo(b);
}
