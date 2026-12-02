// Suggestions read a target's goal progress the way the target's progress
// card counts it: accepted light frames against its integration goals.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/src/models/scheduler/integration_goal.dart';

void main() {
  test(
    'a target with goals reads its goal progress; one without, none',
    () async {
      final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final withGoal = await db
          .into(db.targets)
          .insert(TargetsCompanion.insert(name: 'M31', ra: 0.7, dec: 41.3));
      final withoutGoal = await db
          .into(db.targets)
          .insert(TargetsCompanion.insert(name: 'M42', ra: 5.6, dec: -5.4));
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      await container
          .read(integrationGoalServiceProvider)
          .upsert(
            IntegrationGoal(
              targetId: withGoal,
              filter: 'L',
              exposureSeconds: 60,
              frameCount: 10,
              priority: 0,
              createdAt: DateTime.utc(2026, 1, 1),
            ),
          );
      for (var i = 0; i < 4; i++) {
        await db
            .into(db.capturedImages)
            .insert(
              CapturedImagesCompanion.insert(
                filePath: 'l$i.fits',
                fileName: 'l$i.fits',
                exposureDuration: 60,
                capturedAt: DateTime.utc(2026, 1, 2),
                frameType: const Value('light'),
                targetId: Value(withGoal),
                filter: const Value('L'),
              ),
            );
      }
      final targets = await db.select(db.targets).get();
      final progress = FutureProvider((ref) => goalProgressOf(ref, targets));

      final read = await container.read(progress.future);

      expect(read, {withGoal: 0.4});
      expect(read.containsKey(withoutGoal), isFalse);
    },
  );
}
