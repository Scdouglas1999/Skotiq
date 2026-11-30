import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/lan_update_push.dart';

// Installed releases listen on these ports and answer these words; a new
// release that moves one can no longer find or update them.
void main() {
  test('ports', () {
    expect(kDefaultHeadlessPort, 8080);
    expect(kDefaultSignalingPort, 45678);
    expect(kDiscoveryPort, 45679);
    expect(kLanUpdatePushPort, 45680);
    expect(kLanPushDefaultPort, 45681);
  });

  test('update-push probe words', () {
    expect(kUpdatePushProbe, 'SKOTIQ_UPDATE_PUSH');
    expect(kUpdatePushReplyPrefix, 'SKOTIQ_UPDATE_TARGET:');
  });
}
