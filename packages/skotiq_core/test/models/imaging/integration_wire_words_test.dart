import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

import '../../harness/fixture.dart';

List<String> _words(String file) =>
    (fixture('wire_words/$file') as List).cast<String>();

void main() {
  // imaging/tests/wire_words.rs writes these files from the engine's own
  // words, so a word changed on either side fails one of the two tests.
  test('every integration setting sends a word the engine knows', () {
    expect([
      for (final v in Resampler.values) v.wire,
    ], _words('resamplers.json'));
    expect([
      for (final v in TransformModel.values) v.wire,
    ], _words('transform_models.json'));
    expect([
      for (final v in DrizzleKernel.values) v.wire,
    ], _words('drizzle_kernels.json'));
    expect([
      for (final v in CombineMode.values) v.wire,
    ], _words('combine_modes.json'));
    expect([
      for (final v in WeightFormula.values) v.wire,
    ], _words('weight_formulas.json'));
    expect([
      for (final v in NormalizationMode.values) v.wire,
    ], _words('normalization_modes.json'));
  });

  test('every engine word reads back as its setting', () {
    for (final word in _words('resamplers.json')) {
      expect(Resampler.fromWire(word).wire, word);
    }
    for (final word in _words('transform_models.json')) {
      expect(TransformModel.fromWire(word).wire, word);
    }
    for (final word in _words('drizzle_kernels.json')) {
      expect(DrizzleKernel.fromWire(word).wire, word);
    }
    for (final word in _words('combine_modes.json')) {
      expect(CombineMode.fromWire(word).wire, word);
    }
    for (final word in _words('weight_formulas.json')) {
      expect(WeightFormula.fromWire(word).wire, word);
    }
    for (final word in _words('normalization_modes.json')) {
      expect(NormalizationMode.fromWire(word).wire, word);
    }
  });
}
