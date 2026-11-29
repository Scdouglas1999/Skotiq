// A filter is colored by the band the filter-name rule reads in its name, the
// rule the run moves the wheel by: every spelling of one filter has one color.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_design/skotiq_design.dart';

void main() {
  test('every spelling of a band has its color', () {
    for (final (name, color) in [
      ('H', FilterColors.hydrogenAlpha),
      ('Hydrogen', FilterColors.hydrogenAlpha),
      ('H-alpha', FilterColors.hydrogenAlpha),
      ('Baader Ha 7nm', FilterColors.hydrogenAlpha),
      ('Nitrogen', FilterColors.nitrogen),
      ('Sulfur II', FilterColors.sulfur),
      ('ZWO R', FilterColors.red),
      ('Astronomik G', FilterColors.green),
      ('O3', FilterColors.oxygen),
      ('Luminance', FilterColors.luminance),
    ]) {
      expect(FilterColors.knownColor(name), color, reason: name);
    }
  });

  test('a bandwidth glued to the band keeps the band color', () {
    expect(FilterColors.knownColor('Ha7nm'), FilterColors.hydrogenAlpha);
    expect(FilterColors.knownColor('Baader Ha7nm'), FilterColors.hydrogenAlpha);
    expect(FilterColors.knownColor('OIII6.5nm'), FilterColors.oxygen);
  });

  test(
    'a name that spells its bands as words takes the first one\'s color',
    () {
      for (final (name, color) in [
        ('Ha/OIII', FilterColors.hydrogenAlpha),
        ('Ha+OIII', FilterColors.hydrogenAlpha),
        ('OIII/Ha', FilterColors.oxygen),
        ('Sulfur II / Ha', FilterColors.sulfur),
      ]) {
        expect(FilterColors.knownColor(name), color, reason: name);
      }
    },
  );

  test('a name the rule reads as no band has no color', () {
    // A bare number glued to a band is not a bandwidth the rule reads, so
    // the wheel would not find "Ha7" as Ha and its color does not say Ha.
    for (final name in ['Ha7', 'OIII3', 'Baader SII7']) {
      expect(FilterColors.knownColor(name), isNull, reason: name);
    }
  });

  test('a product of several bands or a name of none has no color', () {
    for (final name in [
      'L-eXtreme',
      'L-Pro',
      'Optolong L-eXtreme',
      'UV/IR Cut',
      'Unfiltered',
      'Dark',
      'Hb',
      '',
    ]) {
      expect(FilterColors.knownColor(name), isNull, reason: name);
    }
  });
}
