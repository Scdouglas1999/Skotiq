// A panel flat run moves the cover only when it starts and ends, opens it
// again only when it closed it, and always tries to turn the light off.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

class _FakePanel implements FlatPanel {
  _FakePanel({this.cover = CoverStatus.open, this.readsToSettle = 2});

  CoverStatus cover;
  CalibratorStatus light = CalibratorStatus.off;
  int brightness = 0;
  final int readsToSettle;
  final List<String> commands = [];
  CoverStatus? _coverTarget;
  CalibratorStatus? _lightTarget;
  int _pending = 0;
  bool failCommands = false;

  @override
  String get name => 'Test panel';

  @override
  Future<CoverCalibratorReading> read() async {
    if (_pending > 0) {
      _pending--;
      if (_pending == 0) {
        if (_coverTarget != null) cover = _coverTarget!;
        if (_lightTarget != null) light = _lightTarget!;
        _coverTarget = null;
        _lightTarget = null;
      }
    }
    return CoverCalibratorReading(
      connected: true,
      cover: cover,
      calibrator: light,
      brightness: brightness,
      maxBrightness: 255,
    );
  }

  void _move({CoverStatus? toCover, CalibratorStatus? toLight}) {
    if (toCover != null) {
      cover = CoverStatus.moving;
      _coverTarget = toCover;
    }
    if (toLight != null) {
      light = CalibratorStatus.notReady;
      _lightTarget = toLight;
    }
    _pending = readsToSettle;
  }

  @override
  Future<void> closeCover() async {
    commands.add('close');
    _move(toCover: CoverStatus.closed);
  }

  @override
  Future<void> openCover() async {
    commands.add('open');
    if (failCommands) throw StateError('cover jammed');
    _move(toCover: CoverStatus.open);
  }

  @override
  Future<void> lightOn(int value) async {
    commands.add('on $value');
    brightness = value;
    _move(toLight: CalibratorStatus.ready);
  }

  @override
  Future<void> lightOff() async {
    commands.add('off');
    if (failCommands) throw StateError('no answer');
    _move(toLight: CalibratorStatus.off);
  }
}

FlatPanelSession _session(_FakePanel panel, [List<FlatPanelView>? views]) =>
    FlatPanelSession(panel, onChanged: views?.add, pollInterval: Duration.zero);

void main() {
  test('closes an open cover, lights the panel, then puts it back', () async {
    final panel = _FakePanel();
    final views = <FlatPanelView>[];
    final session = _session(panel, views);

    await session.prepare();
    expect(panel.cover, CoverStatus.closed);
    await session.setBrightness(120);
    expect(panel.light, CalibratorStatus.ready);
    final problems = await session.finish(leaveCoverClosed: false);

    expect(problems, isEmpty);
    expect(panel.commands, ['close', 'on 120', 'off', 'open']);
    expect(panel.cover, CoverStatus.open);
    expect(panel.light, CalibratorStatus.off);
    expect(views.map((v) => v.activity), contains('Closing the cover'));
    expect(views.last.cover, CoverStatus.open);
  });

  test('a cover already closed is not moved at either end', () async {
    final panel = _FakePanel(cover: CoverStatus.closed);
    final session = _session(panel);

    await session.prepare();
    await session.setBrightness(50);
    await session.finish(leaveCoverClosed: false);

    expect(panel.commands, ['on 50', 'off']);
  });

  test('leave the cover closed keeps it closed', () async {
    final panel = _FakePanel();
    final session = _session(panel);

    await session.prepare();
    await session.setBrightness(50);
    await session.finish(leaveCoverClosed: true);

    expect(panel.commands, ['close', 'on 50', 'off']);
    expect(panel.cover, CoverStatus.closed);
  });

  test('a panel without a cover only switches its light', () async {
    final panel = _FakePanel(cover: CoverStatus.notPresent);
    final session = _session(panel);

    await session.prepare();
    await session.setBrightness(10);
    await session.finish(leaveCoverClosed: false);

    expect(panel.commands, ['on 10', 'off']);
  });

  for (final status in [
    CoverStatus.unknown,
    CoverStatus.moving,
    CoverStatus.error,
  ]) {
    test('a cover reading ${status.name} stops before any command', () async {
      final panel = _FakePanel(cover: status);
      final session = _session(panel);

      await expectLater(session.prepare(), throwsA(isA<FlatPanelException>()));
      expect(panel.commands, isEmpty);
      expect(await session.finish(leaveCoverClosed: false), isEmpty);
      expect(panel.commands, isEmpty);
    });
  }

  test('a cancel before the cover moves leaves it open', () async {
    final panel = _FakePanel();
    final session = _session(panel);

    await session.prepare(cancelled: () => true);
    await session.finish(leaveCoverClosed: false);

    expect(panel.commands, isEmpty);
  });

  test('finish tries every step and reports what failed', () async {
    final panel = _FakePanel();
    final session = _session(panel);
    await session.prepare();
    await session.setBrightness(80);
    panel.failCommands = true;

    final problems = await session.finish(leaveCoverClosed: false);

    expect(panel.commands, ['close', 'on 80', 'off', 'open']);
    expect(problems, hasLength(2));
    expect(problems.first, contains('light may still be on'));
    expect(problems.last, contains('cover did not open'));
  });
}
