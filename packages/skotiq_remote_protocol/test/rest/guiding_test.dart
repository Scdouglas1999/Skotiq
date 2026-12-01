import 'package:skotiq_remote_protocol/wire.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a guide pixel reads back what it writes', () {
    final pixel = GuidePixel.fromJson(const GuidePixel(12.5, 7).toJson());
    expect((pixel.x, pixel.y), (12.5, 7.0));
  });

  test('a guide pixel without a coordinate is refused', () {
    expect(() => GuidePixel.fromJson({'x': 1}), throwsFormatException);
  });

  test('the dither body carries its settle words', () {
    const body = GuideDitherRequest(
      amount: 5,
      raOnly: true,
      settle: GuideSettleRequest(pixels: 1.5, time: 10, timeout: 60),
    );
    expect(body.toJson(), {
      'amount': 5.0,
      'raOnly': true,
      'settlePixels': 1.5,
      'settleTime': 10.0,
      'settleTimeout': 60.0,
    });
  });

  test('algo param answers read back', () {
    final names = Phd2AlgoParamNames.fromJson(
      const Phd2AlgoParamNames(axis: 'ra', names: ['Hysteresis', '']).toJson(),
    );
    expect(names.names, ['Hysteresis', '']);
    final value = Phd2AlgoParamValue.fromJson(
      const Phd2AlgoParamValue(
        axis: 'dec',
        name: 'Aggression',
        value: 0.7,
      ).toJson(),
    );
    expect(value.value, 0.7);
    expect(
      () => Phd2AlgoParamNames.fromJson({
        'axis': 'ra',
        'names': [1],
      }),
      throwsFormatException,
    );
  });

  test('phd2 running refuses a body without the flag', () {
    expect(Phd2Running.fromJson({'running': true}).running, isTrue);
    expect(() => Phd2Running.fromJson({}), throwsFormatException);
  });
}
