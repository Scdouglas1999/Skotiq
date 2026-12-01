import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  const settings = HomeAssistantHostSettings(
    config: HomeAssistantDiscoveryConfig(
      enabled: true,
      deviceName: 'Backyard Observatory',
      allowControl: false,
      discoveryPrefix: 'homeassistant',
    ),
    broker: MqttTransportConfig(
      host: 'mqtt.internal',
      port: 1883,
      topic: 'skotiq/state',
      clientId: 'skotiq-host',
    ),
    brokerPasswordConfigured: true,
  );

  test('Home Assistant host settings read back what the host wrote', () {
    final read = HomeAssistantHostSettings.fromJson(settings.toJson());
    expect(read.toJson(), settings.toJson());
    expect(read.brokerPasswordConfigured, isTrue);
  });

  test('settings that do not say whether a broker password is set are '
      'refused', () {
    expect(
      () => HomeAssistantHostSettings.fromJson(
        settings.toJson()..remove('brokerPasswordConfigured'),
      ),
      throwsFormatException,
    );
  });
}
