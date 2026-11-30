import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'linked_host.dart';
import 'backend_provider.dart';
import 'calibration/auto_calibration_notice.dart';
import 'dark_library_provider.dart';
import 'database_provider.dart';
import 'logging_service_provider.dart';
import '../services/calibration/calibration_tools.dart';
import '../services/calibration_service.dart';

/// The imaging host's calibration libraries: this process's, or the linked
/// host's.
final calibrationToolsProvider = Provider<CalibrationTools>((ref) {
  final logger = ref.read(loggingServiceProvider);
  final host = ref.watch(linkedHostCalibrationToolsProvider);
  if (host != null) return LinkedCalibrationTools(host, logger: logger);
  return LocalCalibrationTools(
    darkLibrary: () => ref.read(darkLibraryServiceProvider),
    tolerances: () => ref.read(darkLibraryMatchTolerancesProvider),
    flats: () => ref.read(flatLibraryDaoProvider).getAllEntries(),
    logger: logger,
  );
});

final calibrationServiceProvider = Provider<CalibrationService>((ref) {
  ref.watch(backendProvider);
  return CalibrationService(ref, tools: ref.watch(calibrationToolsProvider));
});

/// Provider for calibration settings, loaded from app settings.
final calibrationSettingsProvider =
    StateNotifierProvider<CalibrationSettingsNotifier, CalibrationSettings>((
      ref,
    ) {
      return CalibrationSettingsNotifier(
        ref,
        remote: ref.watch(linkedHostCalibrationToolsProvider),
      );
    });

/// Captured lights kept uncalibrated while auto-calibration is on. A change to
/// the calibration settings may remove the cause, so it ends the notice; the
/// next frame says whether it did.
final autoCalibrationNoticeProvider =
    StateNotifierProvider<AutoCalibrationNotice, UncalibratedFrames?>((ref) {
      final notice = AutoCalibrationNotice();
      ref.listen(calibrationSettingsProvider, (_, _) => notice.resolved());
      return notice;
    });
