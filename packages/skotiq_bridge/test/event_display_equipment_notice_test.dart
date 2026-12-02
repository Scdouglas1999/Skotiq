// The equipment error payload also carries notices: a camera that does not
// report its pixel size is not a "Camera error"; its frames are taken and
// saved. The title names the device, as a toast must.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart';

SkotiqEvent _equipmentError(
  EventSeverity severity, {
  String deviceType = 'Camera',
}) => SkotiqEvent(
  eventId: BigInt.one,
  timestamp: 0,
  severity: severity,
  category: EventCategory.equipment,
  payload: EventPayload.equipment(
    EquipmentEvent.error(
      deviceType: deviceType,
      deviceId: 'native:fli:0',
      message: 'CCD47-10 does not report its pixel size',
    ),
  ),
);

void main() {
  test('an equipment error below error severity is titled as a notice', () {
    expect(
      {
        for (final severity in EventSeverity.values)
          severity: skotiqEventDisplayTitle(_equipmentError(severity)),
      },
      {
        EventSeverity.info: 'Camera notice',
        EventSeverity.warning: 'Camera notice',
        EventSeverity.error: 'Camera error',
        EventSeverity.critical: 'Camera error',
      },
    );
  });

  test('the title names the device kind, or says device without one', () {
    expect(
      skotiqEventDisplayTitle(
        _equipmentError(EventSeverity.error, deviceType: 'filter wheel'),
      ),
      'Filter wheel error',
    );
    expect(
      skotiqEventDisplayTitle(
        _equipmentError(EventSeverity.warning, deviceType: ''),
      ),
      'Device notice',
    );
  });
}
