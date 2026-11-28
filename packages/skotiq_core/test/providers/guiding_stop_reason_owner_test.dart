// A host with no guiding screen built (a headless host) never folded the
// guider's StopReason events: its run status said no reason after a run that
// failed while guiding, and the phone's Guide tab read that.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';

class _MockFfiBackend extends Mock implements FfiBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

SkotiqEvent _guiding(String type, [Map<String, dynamic>? data]) => SkotiqEvent(
  timestamp: 0,
  severity: EventSeverity.info,
  category: EventCategory.guiding,
  eventType: type,
  data: data ?? const {},
);

void main() {
  test(
    'a host follows why its guider stopped without a guiding screen',
    () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockFfiBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      final container = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          loggingServiceProvider.overrideWithValue(LoggingService()),
        ],
      );
      addTearDown(container.dispose);
      container.listen(guidingStopReasonProvider, (_, _) {});

      events.add(_guiding('StopReason', {'reason': 'run_failed'}));
      await Future<void>.delayed(Duration.zero);
      expect(container.read(guidingStopReasonProvider), 'run_failed');

      events.add(_guiding('GuidingStarted'));
      await Future<void>.delayed(Duration.zero);
      expect(container.read(guidingStopReasonProvider), isNull);
    },
  );
}
