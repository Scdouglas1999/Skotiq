// A linked client sees the side of pier the host's mount reports.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/backend/device_types.dart';
import 'package:skotiq_core/src/models/equipment/equipment_models.dart';
import 'package:skotiq_core/src/providers/equipment/device_slot_readings.dart';

MountState _through(MountState host) {
  final wire =
      jsonDecode(jsonEncode(mountReadings.encode(host)))
          as Map<String, dynamic>;
  return mountReadings.decode(const MountState(), wire)! as MountState;
}

void main() {
  test('each side of pier reaches the client as the host reads it', () {
    for (final side in PierSide.values) {
      expect(_through(MountState(sideOfPier: side)).sideOfPier, side);
    }
  });

  test('a reading the client does not know is an unknown side', () {
    final decoded =
        mountReadings.decode(const MountState(sideOfPier: PierSide.west), {
              'sideOfPier': 'pierside_west',
            })!
            as MountState;
    expect(decoded.sideOfPier, PierSide.unknown);
  });
}
