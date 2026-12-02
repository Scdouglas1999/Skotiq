// The client shows the host's grader counts only when the host sent them; a
// summary missing a count leaves the shown counts as they are.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/providers.dart';

void main() {
  late ProviderContainer container;
  setUp(() {
    container = ProviderContainer();
    container
        .read(runGradingProvider.notifier)
        .applyHost(
          const FrameGradeRunSummary(
            accepted: 7,
            rejected: 2,
            consecutiveRejects: 0,
          ),
        );
  });
  tearDown(() => container.dispose());

  test('a summary missing a count does not zero the shown counts', () {
    const RunGradingChannel().apply(RuntimeApplyContext(container), {
      'rejected': 3,
      'consecutiveRejects': 1,
    });
    final grading = container.read(runGradingProvider);
    expect(grading.accepted, 7);
    expect(grading.rejected, 2);
  });

  test('a last reject without its reason is not shown as a blank reject', () {
    const RunGradingChannel().apply(RuntimeApplyContext(container), {
      'accepted': 8,
      'rejected': 3,
      'consecutiveRejects': 1,
      'lastReject': {'frame': 4, 'total': 10, 'at': 1764644640000},
    });
    final grading = container.read(runGradingProvider);
    expect(grading.accepted, 8);
    expect(grading.lastReject, isNull);
  });
}
