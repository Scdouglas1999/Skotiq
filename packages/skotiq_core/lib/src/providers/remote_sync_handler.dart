import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_remote_protocol/codec.dart';

import '../backend/remote_host.dart';
import '../backend/skotiq_backend.dart';
import '../backend/bridge_event_codec.dart';
import '../backend/bridge_events.dart' as bridge;
import '../models/equipment/equipment_models.dart' show DeviceConnectionState;
import '../models/backend/host_mutation_event.dart';
import '../models/backend/host_runtime_update.dart';
import '../models/imaging/imaging_models.dart'
    show CapturePreviewSource, ExposureSettings, FramePurpose, FrameType;
import '../services/capture_preview_loader.dart'
    show capturedImageDataFromResult;
import '../services/imaging_service.dart'
    show currentImageProvider, exposureProgressProvider;
import '../utils/device_id.dart' show kPhd2CanonicalId, kPhd2DisplayName;
import 'current_frame_analysis_provider.dart' show hostFrameSolvesProvider;
import 'database_provider.dart';
import '../database/database.dart' show DbCapturedImage;
import '../services/local_imaging_records.dart' show imagingRecordsProvider;
import 'host_settings/host_settings_providers.dart'
    show hostSettingsStoreProvider;
import 'host_reread.dart';
import 'async_scope.dart';
import 'equipment_provider.dart';
import 'event_provider.dart' show eventHistoryProvider;
import 'guiding_provider.dart' show guidingStopReasonProvider;
import 'imaging_provider.dart'
    show exposureSettingsProvider, lastImageStatsProvider;
import 'profiles_provider.dart';
import 'runtime_mirror/client_runtime_mirror.dart';
import 'scheduler_provider.dart' show schedulerPreviewDecisionProvider;
import '../backend/sequencer_run_events.dart' show sequencerEventOf;
import 'sequence_provider.dart';
import 'session_provider.dart';
import 'target_progress_provider.dart' show targetProgressProvider;
import '../models/backend/backend_types.dart';
import 'capture_preview_loader_provider.dart';
import 'device_service_providers.dart';
import '../utils/logging_service.dart';
import '../models/backend/device_slot_kinds.dart';
import '../models/equipment/profile_guide_camera.dart';

part 'remote_sync/equipment_mirror.dart';
part 'remote_sync/imaging_mirror.dart';
part 'remote_sync/guiding_mirror.dart';
part 'remote_sync/sequencer_mirror.dart';
part 'remote_sync/host_mutation.dart';
part 'remote_sync/device_mapping.dart';
part 'remote_sync/session_hydration.dart';

/// The host's own window following what happened through its server: a
/// linked client connected a device, started a capture or changed stored
/// data, or the native side announced it while no service was listening.
void applyHostLocalSyncEvent(ProviderContainer container, SkotiqEvent event) =>
    _followHostEvent(container, event, linkedHost: null);

/// A linked client following one event of its host, [backend].
void applyHostEventOnClient(
  ProviderContainer container,
  SkotiqBackend backend,
  SkotiqEvent event,
) {
  if (container.backendScopeOver(backend).isStale) return;
  _followHostEvent(container, event, linkedHost: backend);
}

/// What one event of the imaging host changes here, by category: on the
/// host's own window ([linkedHost] null) or on a linked client of
/// [linkedHost].
///
/// The host applies a client's device and guider changes to its own state. A
/// client gets the host's devices, guider, run and the results only the host
/// computes as runtime channel values ([applyHostRuntimeUpdate]); a change to
/// stored data re-reads that data on both sides.
void _followHostEvent(
  ProviderContainer container,
  SkotiqEvent event, {
  required SkotiqBackend? linkedHost,
}) {
  final onClient = linkedHost != null;
  switch (event.category) {
    case EventCategory.system:
      if (event.eventType == hostStateChangedEventType) {
        final change = HostDataChange.of(event.data);
        if (change == null) return;
        switch (change.entityType) {
          case HostMutationEntity.equipment when !onClient:
            _applyEquipmentMutationFromHost(
              container,
              change.action,
              event.data,
            );
          case HostMutationEntity.guider when !onClient:
            _applyGuiderMutationFromHost(container, change.action, event.data);
          // The run's state arrives on its channel.
          case HostMutationEntity.sequencer when onClient:
            break;
          default:
            _rereadChangedHostData(container, change, event.data);
        }
      } else if (linkedHost != null &&
          event.eventType == hostRuntimeStateEventType) {
        final update = HostRuntimeUpdate.fromJson(event.data);
        if (update != null) {
          applyHostRuntimeUpdate(container, update, networkBackend: linkedHost);
        }
      }
    case EventCategory.equipment:
      if (!onClient) _applyEquipmentEvent(container, event);
    case EventCategory.guiding:
      if (!onClient) _applyGuidingEvent(container, event);
    case EventCategory.sequencer:
      // On the host the run's own events are folded by the executor attached
      // to it.
      if (_applySequenceLibraryNotice(container, event) || !onClient) return;
      _followHostRunEvent(container, event);
    case EventCategory.imaging:
      _rereadImagesAfter(container, event);
      // The capture publisher runs only on the host, so a client fetches the
      // host's frame when it says one is ready; a saved or captured frame
      // counts too, in case the ready event was missed.
      if (linkedHost == null) return;
      if (imagingEventOf(event)
          case bridge.ImagingEvent_ImageReady() ||
              bridge.ImagingEvent_ImageSaved()) {
        unawaited(_publishRemoteCurrentFrame(container, linkedHost));
      }
    case EventCategory.safety:
    case EventCategory.polarAlignment:
    case EventCategory.job:
    case EventCategory.session:
    case EventCategory.catalog:
      break;
  }
}

void _rereadImagesAfter(ProviderContainer container, SkotiqEvent event) {
  if (imagingEventOf(event) is bridge.ImagingEvent_ImageSaved) {
    _invalidateHostCapturedImages(container);
  }
}

/// Fetch the host's newest frame into this client's current image, as a frame
/// event from the host would. Coalesces with a fetch already running.
///
/// [hint] describes the frame the host announced; when the fetched frame has
/// its dimensions, it takes the host's saved path, target and capture settings,
/// which the last-frame endpoint does not carry.
/// The host took the frame off its screen. Drop the one shown here, and
/// do not let a download that already started put it back.
void clearHostCurrentFrame(ProviderContainer container) {
  final fetchState = container.read(_remoteFrameFetchStateProvider);
  fetchState.generation++;
  fetchState.pendingBackend = null;
  fetchState.hint = null;
  container.read(currentImageProvider.notifier).state = null;
  container.read(lastImageStatsProvider.notifier).state = null;
}

void requestHostCurrentFrame(
  ProviderContainer container,
  SkotiqBackend backend, {
  HostFrameHint? hint,
}) {
  final fetchState = container.read(_remoteFrameFetchStateProvider);
  fetchState.hint = hint;
  unawaited(_publishRemoteCurrentFrame(container, backend));
}
