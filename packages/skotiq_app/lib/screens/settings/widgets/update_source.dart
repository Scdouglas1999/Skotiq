import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_updater/skotiq_updater.dart';

import '../../../services/app_update.dart';
import 'machine_section.dart';

/// The update steps a Settings page asks of one machine's updater, whichever
/// machine it is. On this machine a call returns when the step ends; on the
/// imaging computer it returns when the host has queued the step's job. Each
/// page follows the outcome through that machine's own update status.
abstract interface class UpdateSource {
  /// Look for a newer build now.
  Future<void> check();

  /// Fetch and stage the offered build.
  Future<void> download();

  /// Install the staged build and restart.
  Future<void> apply();
}

/// This app's own updater.
class ThisMachineUpdateSource implements UpdateSource {
  ThisMachineUpdateSource(this._updater);

  final UpdateNotifier _updater;

  @override
  Future<void> check() => _updater.checkForUpdates();

  @override
  Future<void> download() => _updater.downloadUpdate();

  @override
  Future<void> apply() => _updater.applyUpdate();
}

/// The linked imaging computer's updater. Each step queues a job on the host.
class HostUpdateSource implements UpdateSource {
  HostUpdateSource(this.host);

  final HostUpdates host;

  @override
  Future<void> check() => host.checkForUpdate();

  @override
  Future<void> download() => host.downloadUpdate();

  @override
  Future<void> apply() => host.applyUpdate();
}

/// The updater of [SettingsMachine]: this app's, or the linked host's (null
/// when no host is linked).
final updateSourceProvider =
    Provider.family<UpdateSource?, SettingsMachine>((ref, machine) {
  switch (machine) {
    case SettingsMachine.here:
      return ThisMachineUpdateSource(ref.watch(updateProvider.notifier));
    case SettingsMachine.imagingComputer:
      final host = ref.watch(linkedHostUpdatesProvider);
      return host == null ? null : HostUpdateSource(host);
  }
});
