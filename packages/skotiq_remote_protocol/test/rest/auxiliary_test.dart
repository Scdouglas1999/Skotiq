// The switch status the host writes is the one a client reads, through JSON
// text as it crosses the link.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire.dart';

Map<String, dynamic> _overTheLink(Map<String, Object?> body) =>
    jsonDecode(jsonEncode(body)) as Map<String, dynamic>;

const _status = SwitchDeviceStatus(
  deviceId: 'switch-1',
  deviceName: 'Power Box',
  switchCount: 3,
  switches: [
    SwitchChannelReading(
      id: 0,
      name: 'Mount Power',
      description: '12V relay',
      isBoolean: true,
      reading: 1,
      canWrite: false,
    ),
    SwitchChannelReading(
      id: 1,
      name: 'Dew Heater',
      description: 'PWM output',
      isBoolean: false,
      reading: 35,
      minValue: 0,
      maxValue: 100,
      step: 5,
      canWrite: true,
    ),
    SwitchChannelReading(
      id: 2,
      name: 'USB hub',
      description: '',
      isBoolean: true,
      reading: null,
      canWrite: true,
    ),
  ],
);

void main() {
  test('the host writes on/off values as booleans and marks a failed read', () {
    final body = _overTheLink(_status.toJson());
    final rows = (body['switches'] as List).cast<Map<String, dynamic>>();
    expect(body['connected'], isTrue);
    expect(rows[0]['value'], isTrue);
    expect(rows[0]['minValue'], isNull);
    expect(rows[1]['value'], 35);
    expect(rows[2]['value'], isNull);
    expect(rows[2]['readError'], 'read_failed');
    expect(rows[0].containsKey('readError'), isFalse);
  });

  test('a client reads back every channel the host wrote', () {
    final read = SwitchDeviceStatus.fromJson(_overTheLink(_status.toJson()));
    expect(read.deviceId, 'switch-1');
    expect(read.deviceName, 'Power Box');
    expect(read.switchCount, 3);
    expect([for (final s in read.switches) s.reading], [1, 35, null]);
    expect([for (final s in read.switches) s.isBoolean], [true, false, true]);
    expect(read.switches[1].maxValue, 100);
    expect(read.switches[1].step, 5);
    expect([for (final s in read.switches) s.canWrite], [false, true, true]);
  });

  test('a channel of an unknown type is refused', () {
    final body = _overTheLink(_status.toJson());
    (body['switches'] as List)[0]['type'] = 'dimmer';
    expect(() => SwitchDeviceStatus.fromJson(body), throwsFormatException);
  });

  test('the all-devices summary is not one device\'s status', () {
    expect(
      () => SwitchDeviceStatus.fromJson({'devicesConnected': 0}),
      throwsFormatException,
    );
  });

  test('a switch set names the device, channel and value', () {
    expect(
      _overTheLink(
        const SwitchSetRequest(
          deviceId: 'switch-1',
          switchId: 1,
          value: 60.0,
        ).toJson(),
      ),
      {'deviceId': 'switch-1', 'switchId': 1, 'value': 60.0},
    );
  });

  test('a cover status reads back as written, with its halves present', () {
    const status = CoverCalibratorStatusAnswer(
      connected: true,
      deviceId: 'cover-1',
      deviceName: 'Flip-flat',
      coverState: 'notPresent',
      calibratorState: 'ready',
      brightness: 77,
      maxBrightness: 255,
    );
    final body = _overTheLink(status.toJson());
    expect(body['hasCover'], isFalse);
    expect(body['hasCalibrator'], isTrue);
    final read = CoverCalibratorStatusAnswer.fromJson(body);
    expect(read.toJson(), status.toJson());
  });
}
