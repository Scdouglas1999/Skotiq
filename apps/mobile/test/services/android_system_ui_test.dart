import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_mobile/services/android_system_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test(
    'disabled immersive preference keeps Android system bars visible',
    () async {
      await applyAndroidSystemUiPreference(false);

      // Both bars are shown first, since edge-to-edge alone never brings back
      // bars an immersive mode hid.
      expect(calls.map((c) => c.method), [
        'SystemChrome.setEnabledSystemUIOverlays',
        'SystemChrome.setEnabledSystemUIMode',
      ]);
      expect(calls.first.arguments, [
        'SystemUiOverlay.top',
        'SystemUiOverlay.bottom',
      ]);
      expect(calls.last.arguments, 'SystemUiMode.edgeToEdge');
    },
  );

  test('enabled immersive preference uses immersive sticky mode', () async {
    await applyAndroidSystemUiPreference(true);

    expect(calls, hasLength(1));
    expect(calls.single.method, 'SystemChrome.setEnabledSystemUIMode');
    expect(calls.single.arguments, 'SystemUiMode.immersiveSticky');
  });

  group('system bars on a phone on its side', () {
    test('a phone in portrait keeps the bars unless the user hides them', () {
      const size = Size(411, 960);
      expect(androidSystemBarsHidden(preference: false, size: size), isFalse);
      expect(androidSystemBarsHidden(preference: true, size: size), isTrue);
    });

    test('a phone on its side hides the bars', () {
      expect(
        androidSystemBarsHidden(preference: false, size: const Size(960, 411)),
        isTrue,
      );
      expect(
        androidSystemBarsHidden(preference: false, size: const Size(854, 360)),
        isTrue,
      );
    });

    test('a foldable inner screen or tablet in landscape keeps them', () {
      expect(
        androidSystemBarsHidden(preference: false, size: const Size(1000, 880)),
        isFalse,
      );
      expect(
        androidSystemBarsHidden(preference: false, size: const Size(1280, 800)),
        isFalse,
      );
    });
  });
}
