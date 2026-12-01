import 'package:path/path.dart' as p;
import 'package:skotiq_remote_protocol/codec.dart';

import '../backend/network_backend.dart' show HostLiveStack;
import '../models/imaging/live_stacking_models.dart';
import 'live_stack_master_library.dart';

/// Saves the live stack where it accumulates and puts the file at the
/// destination the operator picked.
abstract interface class LiveStackMasterSaver {
  /// Write the stack to [destination]. A FITS master is registered in the
  /// master library of the machine whose stack it is.
  ///
  /// [sourceFramePath] is a frame of the stack, read for the target and
  /// filter where the stack is this process's own.
  Future<LiveStackLibrarySave> save(
    String destination, {
    String? sourceFramePath,
    String? filterKey,
  });
}

/// The stack accumulates in this process: the library writes and registers
/// it here.
class LocalLiveStackMasterSaver implements LiveStackMasterSaver {
  LocalLiveStackMasterSaver(this._library);

  final LiveStackMasterLibrary _library;

  @override
  Future<LiveStackLibrarySave> save(
    String destination, {
    String? sourceFramePath,
    String? filterKey,
  }) => _library.save(
    destination,
    sourceFramePath: sourceFramePath,
    filterKey: filterKey,
  );
}

/// The host wrote the master into its library, but the copy to this device
/// did not finish.
class LiveStackMasterCopyFailed implements Exception {
  const LiveStackMasterCopyFailed({
    required this.hostFileName,
    required this.cause,
  });

  /// The master's file name on the imaging host.
  final String hostFileName;
  final Object cause;

  @override
  String toString() =>
      'The master was saved on the imaging host as $hostFileName, but the '
      'copy to this device failed: $cause';
}

/// The stack accumulates on the linked host: the host writes the FITS master
/// into its own library and this client copies the file to [save]'s
/// destination. A `.png` destination is the render, written here by [render]
/// and registered nowhere.
class LinkedLiveStackMasterSaver implements LiveStackMasterSaver {
  LinkedLiveStackMasterSaver({
    required HostLiveStack host,
    required LiveStackMasterLibrary render,
  }) : _host = host,
       _render = render;

  final HostLiveStack _host;
  final LiveStackMasterLibrary _render;

  @override
  Future<LiveStackLibrarySave> save(
    String destination, {
    String? sourceFramePath,
    String? filterKey,
  }) async {
    final trimmed = destination.trim();
    if (p.extension(trimmed).toLowerCase() == '.png') {
      return _render.save(trimmed, filterKey: filterKey);
    }
    const at = 'POST /api/stacking/masters';
    final saved = await _host.stackingSaveMaster(filterKey: filterKey);
    final masterId = requiredInt(saved, 'masterId', at, min: 1);
    final hostFileName = requiredString(saved, 'fileName', at);
    final target = p.extension(trimmed).isEmpty
        ? p.setExtension(trimmed, '.fits')
        : trimmed;
    try {
      await _host.stackingDownloadMaster(masterId, target);
    } on Exception catch (e) {
      throw LiveStackMasterCopyFailed(hostFileName: hostFileName, cause: e);
    }
    return LiveStackLibrarySave(
      saved: LiveStackingMasterSave(
        filePath: target,
        stackedFrameCount: requiredInt(saved, 'stackedFrameCount', at, min: 0),
        format: LiveStackingMasterFormat.fitsMaster,
        totalIntegrationSecs: optionalDouble(saved, 'totalIntegrationSecs', at),
      ),
      masterId: masterId,
      previewPath: null,
    );
  }
}
