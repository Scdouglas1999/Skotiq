import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

/// Reports of one transient detection: the files for AAVSO and the MPC, and
/// the submission to the TNS, made by whichever machine holds the detection
/// and the credentials.
abstract interface class TransientReports {
  Future<String> exportAavso(
    TransientDetectionRow detection,
    ScienceSettings settings, {
    required double magZeroPoint,
  });

  Future<String> exportMpcAdes(
    TransientDetectionRow detection,
    ScienceSettings settings,
  );

  Future<TnsSubmissionResult> submitToTns(
    TransientDetectionRow detection,
    ScienceSettings settings,
  );
}

final transientReportsProvider = hostRoleProvider<TransientReports>(
  here: _LocalTransientReports.new,
  linked: _HostTransientReports.new,
);

final class _LocalTransientReports implements TransientReports {
  _LocalTransientReports(this._ref);

  final Ref _ref;

  @override
  Future<String> exportAavso(
    TransientDetectionRow detection,
    ScienceSettings settings, {
    required double magZeroPoint,
  }) =>
      _ref.read(transientSubmissionServiceProvider).exportAavso(
            detection: detection,
            observerCode: settings.aavsoObserverCode,
            magZeroPoint: magZeroPoint,
          );

  @override
  Future<String> exportMpcAdes(
    TransientDetectionRow detection,
    ScienceSettings settings,
  ) =>
      _ref.read(transientSubmissionServiceProvider).exportMpcAdes(
            detection: detection,
            observatoryCode: settings.mpcObservatoryCode,
            observerName: settings.observerName,
            astrometricCatalog: settings.mpcAstrometricCatalog,
          );

  @override
  Future<TnsSubmissionResult> submitToTns(
    TransientDetectionRow detection,
    ScienceSettings settings,
  ) async {
    final apiKey =
        await _ref.read(secretsStoreProvider).read(SecretField.tnsApiKey);
    return _ref.read(transientSubmissionServiceProvider).submitToTns(
          detection: detection,
          creds: settings.tnsCredentials(apiKey: apiKey),
        );
  }
}

/// A linked host holds the detection, the observer codes and the TNS key, so
/// it builds each report; this machine only saves the file.
final class _HostTransientReports implements TransientReports {
  _HostTransientReports(this._ref, this._host);

  final Ref _ref;
  final RemoteHost _host;
  final _files = TransientReportService();

  @override
  Future<String> exportAavso(
    TransientDetectionRow detection,
    ScienceSettings settings, {
    required double magZeroPoint,
  }) async =>
      _files.writeReport(
        content: String.fromCharCodes(
          await _host.transients.exportFirstLightAavso(
            detection.id,
            magZeroPoint: magZeroPoint,
          ),
        ),
        fileName: 'aavso_transient_${detection.id}.txt',
      );

  @override
  Future<String> exportMpcAdes(
    TransientDetectionRow detection,
    ScienceSettings settings,
  ) async =>
      _files.writeReport(
        content: String.fromCharCodes(
          await _host.transients.exportFirstLightMpc(detection.id),
        ),
        fileName: 'mpc_ades_transient_${detection.id}.psv',
      );

  @override
  Future<TnsSubmissionResult> submitToTns(
    TransientDetectionRow detection,
    ScienceSettings settings,
  ) async {
    final result = await _host.transients.submitFirstLightToTns(detection.id);
    final success = result['success'] == true;
    // The host marked the detection reviewed; show that here too.
    if (success) _ref.invalidate(firstLightCandidatesProvider);
    return TnsSubmissionResult(
      success: success,
      atName: result['atName'] as String?,
      message: result['message']?.toString() ?? 'TNS submission done',
    );
  }
}
