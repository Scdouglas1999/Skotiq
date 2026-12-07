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
      expect(
        androidSystemBarsFor(preference: false, size: size),
        AndroidSystemBars.shown,
      );
      expect(
        androidSystemBarsFor(preference: true, size: size),
        AndroidSystemBars.immersive,
      );
    });

    test('a phone on its side hides the status bar only', () async {
      for (final size in const [Size(960, 411), Size(854, 360)]) {
        expect(
          androidSystemBarsFor(preference: false, size: size),
          AndroidSystemBars.statusHidden,
        );
      }
      await applyAndroidSystemBars(AndroidSystemBars.statusHidden);
      expect(calls.single.method, 'SystemChrome.setEnabledSystemUIOverlays');
      expect(calls.single.arguments, ['SystemUiOverlay.bottom']);
    });

    test('a foldable inner screen or tablet in landscape keeps them', () {
      for (final size in const [Size(1000, 880), Size(1280, 800)]) {
        expect(
          androidSystemBarsFor(preference: false, size: size),
          AndroidSystemBars.shown,
        );
      }
    });
  });
}
