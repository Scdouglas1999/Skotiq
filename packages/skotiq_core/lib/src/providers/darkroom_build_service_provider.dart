import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'database_provider.dart';
import 'temporal_flat_reference_provider.dart';
import '../services/darkroom_build_service.dart';
import 'calibration_library_service_providers.dart';
import '../errors/bridge_error_message.dart';

final darkroomBuildServiceProvider = Provider(
  (ref) => DarkroomBuildService(
    operation: (op, request) async {
      final argsJson = jsonEncode(request);
      final reply = await bridgeJsonReply(
        () => switch (op) {
          DarkroomNativeOp.checkCalibration => bridge.apiCheckBuildCalibration(
            argsJson: argsJson,
          ),
          DarkroomNativeOp.registrationPreview => bridge.apiRegistrationPreview(
            argsJson: argsJson,
          ),
          DarkroomNativeOp.build => bridge.apiMasterBuild(argsJson: argsJson),
          DarkroomNativeOp.deliverUniform => bridge.apiDeliverUniformMasters(
            argsJson: argsJson,
          ),
        },
      );
      return Map<String, dynamic>.from(jsonDecode(reply) as Map);
    },
    findTemporalFlat: ref
        .watch(temporalFlatReferenceServiceProvider)
        .findForLight,
    processingSettings: () =>
        DarkroomProcessingOptions.load(ref.read(settingsDaoProvider)),
    library: ref.watch(calibrationLibraryProvider),
    masters: ref.watch(integratedMastersDaoProvider),
  ),
);
